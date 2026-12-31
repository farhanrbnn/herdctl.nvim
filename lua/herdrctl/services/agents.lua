-- Configurable installed coding-agent detection, local and over hc on SSH,
-- plus model catalog listing for supported agents.

local E = require("herdrctl.core.errors")
local Cli = require("herdrctl.core.cli")
local Catalog = require("herdrctl.core.agent_catalog")
local Models = require("herdrctl.core.models")
local U = require("herdrctl.core.util")

local M = {}

local config = {}
local cli
local DEFAULT_MODELS_TIMEOUT_MS = 10000

local function rebuild()
  cli = Cli.new({
    hc_path = config.hc_path,
    timeout_ms = config.timeout_ms,
    env = config.env,
    cwd = config.cwd,
  })
end

function M.configure(input)
  config = vim.deepcopy(type(input) == "table" and input or {})
  rebuild()
  return M
end

rebuild()

-- Effective candidate catalog shared with projects.launch_manager.
function M.get_candidates(override)
  local source
  if type(override) == "table" and override.candidates ~= nil then
    source = override.candidates
  elseif config.candidates ~= nil then
    source = config.candidates
  end
  if source == nil then
    return vim.deepcopy(Catalog.defaults), nil
  end
  local normalized, err = Catalog.normalize(source)
  if not normalized then
    return nil, E.new("invalid_input", "Invalid agent candidates configuration: " .. tostring(err), {
      field = "candidates",
    })
  end
  return normalized, nil
end

local function local_executable(command, path_value)
  if type(command) ~= "string" or command == "" then
    return nil
  end
  local old_path = vim.env.PATH
  local changed = false
  if type(path_value) == "string" and path_value ~= "" and not command:find("/", 1, true) then
    vim.env.PATH = path_value
    changed = true
  end
  local ok, executable = pcall(vim.fn.executable, command)
  local resolved
  if ok and executable == 1 then
    local ep_ok, ep = pcall(vim.fn.exepath, command)
    if ep_ok and type(ep) == "string" and ep ~= "" then
      resolved = ep
    elseif command:find("/", 1, true) then
      resolved = vim.fn.fnamemodify(command, ":p")
    else
      resolved = command
    end
  end
  if changed then
    vim.env.PATH = old_path
  end
  return resolved
end

local function resolve_path(input)
  local path_value = type(input) == "table" and input.path or nil
  if type(path_value) ~= "string" or path_value == "" then
    path_value = config.path
  end
  if (type(path_value) ~= "string" or path_value == "") and type(config.env) == "table" then
    path_value = config.env.PATH
  end
  if type(path_value) ~= "string" or path_value == "" then
    path_value = vim.env.PATH or os.getenv("PATH") or ""
  end
  return path_value
end

local function timeout_ms_for_models(input)
  if type(input) == "table" and type(input.timeout_ms) == "number" and input.timeout_ms > 0 then
    return input.timeout_ms
  end
  if type(config.models_timeout_ms) == "number" and config.models_timeout_ms > 0 then
    return config.models_timeout_ms
  end
  if type(config.timeout_ms) == "number" and config.timeout_ms > 0 then
    return config.timeout_ms
  end
  return DEFAULT_MODELS_TIMEOUT_MS
end

local function max_output_bytes_for_models(input)
  local value
  if type(input) == "table" then
    value = input.max_output_bytes
  end
  if type(value) ~= "number" or value <= 0 then
    value = config.models_max_output_bytes
  end
  if type(value) == "number" and value > 0 then
    return math.floor(value)
  end
  return Models.DEFAULT_MAX_OUTPUT_BYTES
end

local function max_models_for_models(input)
  local value
  if type(input) == "table" then
    value = input.max_models
  end
  if type(value) ~= "number" or value <= 0 then
    value = config.models_max_models
  end
  if type(value) == "number" and value > 0 then
    return math.floor(value)
  end
  return Models.DEFAULT_MAX_MODELS
end

local function truncate_text(text, max_length)
  text = U.trim(text) or ""
  if #text > max_length then
    return text:sub(1, max_length - 3) .. "..."
  end
  return text
end

local function agent_record(candidate, path, machine_id)
  local record = {
    id = candidate.id,
    kind = candidate.kind,
    name = candidate.name,
    command = candidate.command,
    executable = candidate.command,
    path = path,
    installed = true,
    available = true,
    machine_id = machine_id,
  }
  if candidate.models ~= nil then
    record.models = vim.deepcopy(candidate.models)
  end
  return record
end

local function decode_b64(value)
  if type(value) ~= "string" or value == "" then
    return ""
  end
  local ok, decoded = pcall(vim.base64.decode, value)
  if ok and type(decoded) == "string" then
    return decoded
  end
  -- Be tolerant of fixtures that supply plain text instead of base64.
  return value
end

local function remote_detection_script()
  return [[for c in "$@"; do p=$(command -v "$c" 2>/dev/null) || continue; if [ -n "$p" ]; then printf '%s\t%s\n' "$c" "$p"; fi; done; exit 0]]
end

local function detect_remote(candidates, machine_id, finish)
  local args = { "exec", "--on", machine_id, "--json", "--", "sh", "-c", remote_detection_script(), "sh" }
  for _, candidate in ipairs(candidates) do
    args[#args + 1] = candidate.command
  end
  cli:json(args, function(err, result)
    if err then
      if E.is_interactive_auth_error(err) then
        local login_argv = cli:command({ "machine", "login", machine_id })
        local command = U.command_string(login_argv)
        return finish(E.interactive(err, {
          interactive = {
            argv = login_argv,
            command = command,
            description = string.format("Run `%s` in an interactive terminal to reconnect machine '%s', then retry.", command, machine_id),
            login_argv = login_argv,
            login_command = command,
            label = machine_id,
          },
          message = string.format("Detecting coding agents on machine '%s' requires an interactive SSH login. Run `%s` in an interactive terminal, finish login, then retry.", machine_id, command),
          hint = string.format("Run `%s` in an interactive terminal, finish login, then retry.", command),
          include_original_message = true,
        }))
      end
      return finish(err)
    end
    if type(result) ~= "table" then
      return finish(E.new("invalid_output", "hc exec returned malformed data while detecting agents.", {
        machine_id = machine_id,
      }))
    end
    if result.timed_out == true then
      return finish(E.new("timeout", "Coding-agent detection timed out on machine '" .. machine_id .. "'.", {
        machine_id = machine_id,
      }))
    end
    if type(result.code) ~= "number" then
      return finish(E.new("invalid_output", "hc exec did not report an exit code while detecting agents.", {
        machine_id = machine_id,
      }))
    end
    local stderr = U.trim(decode_b64(result.stderr)) or ""
    if result.code ~= 0 then
      local message = string.format("Coding-agent detection failed on machine '%s' (exit code %s)", machine_id, tostring(result.code))
      if stderr ~= "" then
        message = message .. ": " .. stderr
      end
      return finish(E.new("hc_failed", message, {
        machine_id = machine_id,
        exit_code = result.code,
        stderr = stderr,
      }))
    end
    local stdout = decode_b64(result.stdout)
    local found = {}
    for command, path in stdout:gmatch("([^\t\r\n]+)\t([^\r\n]+)") do
      local key = U.trim(command)
      local value = U.trim(path)
      if key and key ~= "" and value and value ~= "" then
        found[key] = value
      end
    end
    local agents = {}
    for _, candidate in ipairs(candidates) do
      local path = found[candidate.command] or found[candidate.kind] or found[candidate.id]
      if path then
        agents[#agents + 1] = agent_record(candidate, path, machine_id)
      end
    end
    finish(nil, { agents = agents })
  end)
end

function M.detect(input, cb)
  input, cb = U.normalize_args(input, cb)
  local finish = U.once(cb)
  U.spawn(function()
    if type(input) ~= "table" then
      return finish(E.new("invalid_input", "agents.detect input must be a table"))
    end
    local machine_id = input.machine_id
    if machine_id == nil or machine_id == "" then
      machine_id = "local"
    end
    if type(machine_id) ~= "string" then
      return finish(E.new("invalid_input", "machine_id must be a string.", { field = "machine_id" }))
    end
    local candidates, candidates_err = M.get_candidates(input)
    if not candidates then
      return finish(candidates_err)
    end

    if machine_id ~= "local" then
      detect_remote(candidates, machine_id, finish)
      return
    end

    local path_value = resolve_path(input)

    local installed = {}
    for _, candidate in ipairs(candidates) do
      local path = local_executable(candidate.command, path_value)
      if path then
        installed[#installed + 1] = agent_record(candidate, path, "local")
      end
    end
    finish(nil, { agents = installed })
  end, function(err) finish(err) end)
end

local function fail_with_meta(err, meta)
  if not E.is_error(err) then
    err = E.new("error", tostring(err))
  end
  return E.copy(err, meta)
end

local function run_local_argv(argv, timeout_ms, max_output_bytes, cb)
  if type(max_output_bytes) ~= "number" or max_output_bytes <= 0 then
    max_output_bytes = Models.DEFAULT_MAX_OUTPUT_BYTES
  end
  local done = false
  local proc
  local timer
  local proc_terminated = false
  local stdout_chunks = {}
  local stderr_chunks = {}
  local total_bytes = 0

  local timeout_error = E.new("timeout", string.format("Model listing timed out after %s ms.", tostring(timeout_ms)), {
    hint = "The coding-agent model listing command did not finish in time; retry or check the agent installation.",
    timeout_ms = timeout_ms,
  })
  local output_error = E.new("output_too_large", string.format("Model listing exceeded the %d byte output limit.", max_output_bytes), {
    max_output_bytes = max_output_bytes,
  })

  local function stop_process()
    if proc_terminated or not proc then
      return
    end
    proc_terminated = true
    if proc and proc.kill then
      pcall(proc.kill, proc, "sigterm")
    end
    vim.defer_fn(function()
      if proc and proc.kill then
        pcall(proc.kill, proc, "sigkill")
      end
    end, 100)
  end

  local function finish(err, result)
    if done then
      return
    end
    done = true
    if timer then
      pcall(timer.stop, timer)
      pcall(timer.close, timer)
      timer = nil
    end
    vim.schedule(function()
      cb(err, result)
    end)
  end

  local function collect(chunks)
    return function(_err, data)
      if done then
        return
      end
      if type(data) ~= "string" or data == "" then
        return
      end
      local next_total = total_bytes + #data
      if next_total > max_output_bytes then
        stop_process()
        finish(output_error, nil)
        return
      end
      total_bytes = next_total
      chunks[#chunks + 1] = data
    end
  end

  local system_opts = {
    text = true,
    stdin = "",
    stdout = collect(stdout_chunks),
    stderr = collect(stderr_chunks),
  }
  local env = {}
  if type(config.env) == "table" then
    for k, v in pairs(config.env) do
      env[k] = v
    end
  end
  if next(env) ~= nil then
    system_opts.env = env
  end

  local ok, spawn = pcall(vim.system, argv, system_opts, function(out)
    if done then
      return
    end
    out = out or {}
    finish(nil, {
      code = out.code or 0,
      signal = out.signal,
      stdout = table.concat(stdout_chunks),
      stderr = table.concat(stderr_chunks),
    })
  end)
  if not ok then
    local spawn_error = tostring(spawn)
    local kind = spawn_error:find("ENOENT", 1, true) and "agent_not_installed" or "agent_models_failed"
    finish(E.new(kind, "Failed to start model listing command: " .. spawn_error, {
      hint = "Check the coding agent installation and PATH.",
    }), nil)
    return
  end
  proc = spawn

  if type(timeout_ms) == "number" and timeout_ms > 0 then
    timer = vim.uv.new_timer()
    if timer then
      timer:start(timeout_ms, 0, vim.schedule_wrap(function()
        if done then
          return
        end
        stop_process()
        finish(timeout_error, nil)
      end))
    end
  end
end

local function interactive_models_login_error(err, candidate, machine_id)
  local login_argv = cli:command({ "machine", "login", machine_id })
  local command = U.command_string(login_argv)
  return E.interactive(err, {
    interactive = {
      argv = login_argv,
      command = command,
      description = string.format("Run `%s` in an interactive terminal to reconnect machine '%s', then retry.", command, machine_id),
      login_argv = login_argv,
      login_command = command,
      label = machine_id,
    },
    message = string.format("Listing models for coding agent '%s' on machine '%s' requires an interactive SSH login. Run `%s` in an interactive terminal, finish login, then retry.", candidate.id, machine_id, command),
    hint = string.format("Run `%s` in an interactive terminal, finish login, then retry.", command),
    include_original_message = true,
  })
end

local function list_models_local(candidate, source, input, finish, machine_id)
  local meta = { source = source, machine_id = machine_id, agent_kind = candidate.id }
  local path_value = resolve_path(input)
  local executable = local_executable(candidate.command, path_value)
  if not executable then
    return finish(fail_with_meta(E.new("agent_not_installed", string.format("Coding agent '%s' is not installed on machine 'local'.", candidate.id), {
      hint = string.format("Install '%s' or configure its PATH.", candidate.command),
      field = "agent_kind",
    }), meta), nil)
  end
  local argv = { executable }
  for _, arg in ipairs(Models.args_for(source) or {}) do
    argv[#argv + 1] = arg
  end
  local timeout_ms = timeout_ms_for_models(input)
  local max_output = max_output_bytes_for_models(input)
  local max_models = max_models_for_models(input)
  run_local_argv(argv, timeout_ms, max_output, function(err, out)
    if err then
      return finish(fail_with_meta(err, meta), nil)
    end
    if type(out) ~= "table" then
      return finish(fail_with_meta(E.new("invalid_output", "Model listing command returned malformed process data.", {}), meta), nil)
    end
    if out.code ~= 0 then
      local stderr = truncate_text(out.stderr, 2000)
      local message = string.format("Listing models for coding agent '%s' failed with exit code %s", candidate.id, tostring(out.code))
      if stderr ~= "" then
        message = message .. ": " .. stderr
      end
      return finish(fail_with_meta(E.new("agent_models_failed", message, {
        exit_code = out.code,
        signal = out.signal,
        stderr = stderr,
      }), meta), nil)
    end
    local stdout = type(out.stdout) == "string" and out.stdout or ""
    if #stdout > max_output then
      return finish(fail_with_meta(E.new("output_too_large", string.format("Model listing for coding agent '%s' exceeded the %d byte output limit.", candidate.id, max_output), {
        max_output_bytes = max_output,
      }), meta), nil)
    end
    local models, parse_err = Models.parse_output(source, stdout, { max_models = max_models })
    if parse_err then
      return finish(fail_with_meta(parse_err, meta), nil)
    end
    finish(nil, {
      models = models,
      source = source,
      available = true,
      agent_kind = candidate.id,
      machine_id = machine_id,
    })
  end)
end

local function list_models_remote(candidate, source, input, finish, machine_id)
  local meta = { source = source, machine_id = machine_id, agent_kind = candidate.id }
  local timeout_ms = timeout_ms_for_models(input)
  local timeout_seconds = math.min(600, math.max(1, math.ceil(timeout_ms / 1000)))
  local args = { "exec", "--on", machine_id, "--json", "--timeout", tostring(timeout_seconds), "--", candidate.command }
  for _, arg in ipairs(Models.args_for(source) or {}) do
    args[#args + 1] = arg
  end
  local max_output = max_output_bytes_for_models(input)
  local max_models = max_models_for_models(input)

  cli:json(args, { timeout_ms = timeout_ms }, function(err, result)
    if err then
      if E.is_interactive_auth_error(err) then
        return finish(fail_with_meta(interactive_models_login_error(err, candidate, machine_id), meta), nil)
      end
      if err.kind == "spawn_failed" then
        return finish(fail_with_meta(E.new("agent_not_installed", string.format("Coding agent '%s' is not installed on machine '%s'.", candidate.id, machine_id), {
          hint = string.format("Install '%s' on that machine or check its PATH.", candidate.command),
          field = "agent_kind",
          cause_kind = err.kind,
        }), meta), nil)
      end
      return finish(fail_with_meta(err, meta), nil)
    end
    if type(result) ~= "table" then
      return finish(fail_with_meta(E.new("invalid_output", "hc exec returned malformed data while listing models.", {
        machine_id = machine_id,
      }), meta), nil)
    end
    if result.timed_out == true then
      return finish(fail_with_meta(E.new("timeout", string.format("Model listing for coding agent '%s' on machine '%s' timed out.", candidate.id, machine_id), {
        machine_id = machine_id,
      }), meta), nil)
    end
    if result.truncated == true then
      return finish(fail_with_meta(E.new("output_too_large", string.format("Model listing for coding agent '%s' on machine '%s' was truncated by hc.", candidate.id, machine_id), {
        max_output_bytes = max_output,
      }), meta), nil)
    end
    if result.stdout ~= nil and type(result.stdout) ~= "string" then
      return finish(fail_with_meta(E.new("invalid_output", "hc exec returned a non-string stdout while listing models.", {
        machine_id = machine_id,
      }), meta), nil)
    end
    if result.stderr ~= nil and type(result.stderr) ~= "string" then
      return finish(fail_with_meta(E.new("invalid_output", "hc exec returned a non-string stderr while listing models.", {
        machine_id = machine_id,
      }), meta), nil)
    end
    if type(result.code) ~= "number" then
      return finish(fail_with_meta(E.new("invalid_output", "hc exec did not report an exit code while listing models.", {
        machine_id = machine_id,
      }), meta), nil)
    end
    if result.code ~= 0 then
      local stderr = truncate_text(decode_b64(result.stderr), 2000)
      local lower = stderr:lower()
      if result.code == 127
        or lower:find("not found", 1, true)
        or lower:find("no such file", 1, true)
        or lower:find("command not found", 1, true) then
        return finish(fail_with_meta(E.new("agent_not_installed", string.format("Coding agent '%s' is not installed on machine '%s'.", candidate.id, machine_id), {
          hint = string.format("Install '%s' on that machine or check its PATH.", candidate.command),
          field = "agent_kind",
          exit_code = result.code,
        }), meta), nil)
      end
      local message = string.format("Listing models for coding agent '%s' on machine '%s' failed with exit code %s", candidate.id, machine_id, tostring(result.code))
      if stderr ~= "" then
        message = message .. ": " .. stderr
      end
      return finish(fail_with_meta(E.new("agent_models_failed", message, {
        exit_code = result.code,
        signal = result.signal,
        stderr = stderr,
      }), meta), nil)
    end
    local stdout = decode_b64(result.stdout)
    if #stdout > max_output then
      return finish(fail_with_meta(E.new("output_too_large", string.format("Model listing for coding agent '%s' on machine '%s' exceeded the %d byte output limit.", candidate.id, machine_id, max_output), {
        max_output_bytes = max_output,
      }), meta), nil)
    end
    local models, parse_err = Models.parse_output(source, stdout, { max_models = max_models })
    if parse_err then
      return finish(fail_with_meta(parse_err, meta), nil)
    end
    finish(nil, {
      models = models,
      source = source,
      available = true,
      agent_kind = candidate.id,
      machine_id = machine_id,
    })
  end)
end

function M.models(input, cb)
  input, cb = U.normalize_args(input, cb)
  local finish = U.once(cb)
  U.spawn(function()
    if type(input) ~= "table" then
      return finish(E.new("invalid_input", "agents.models input must be a table"))
    end
    local machine_id = input.machine_id
    if machine_id == nil or machine_id == "" then
      machine_id = "local"
    end
    if type(machine_id) ~= "string" then
      return finish(E.new("invalid_input", "machine_id must be a string.", { field = "machine_id" }))
    end
    machine_id = U.trim(machine_id) or ""
    if machine_id == "" then
      machine_id = "local"
    end
    local agent_kind = U.trim(input.agent_kind)
    if type(agent_kind) ~= "string" or agent_kind == "" then
      return finish(E.new("invalid_input", "agent_kind is required.", { field = "agent_kind" }))
    end
    local candidates, candidates_err = M.get_candidates(input)
    if not candidates then
      return finish(candidates_err)
    end
    local candidate = Catalog.find(candidates, agent_kind)
    if not candidate then
      local available = {}
      for _, entry in ipairs(candidates) do
        available[#available + 1] = entry.id
      end
      return finish(E.new("unknown_agent", string.format("Unknown coding agent '%s'.", agent_kind), {
        field = "agent_kind",
        agent_kind = agent_kind,
        available = available,
        hint = "Choose a configured agent kind, for example: " .. table.concat(available, ", ") .. ".",
      }))
    end

    if candidate.models ~= nil then
      local models, configured_err = Models.normalize_configured(candidate.models, {
        max_models = max_models_for_models(input),
      })
      if not models then
        return finish(E.copy(configured_err, {
          agent_kind = candidate.id,
          source = "configured",
          machine_id = machine_id,
        }))
      end
      return finish(nil, {
        models = models,
        source = "configured",
        available = true,
        agent_kind = candidate.id,
        machine_id = machine_id,
      })
    end

    local source = Models.source_for(candidate)
    if not source then
      return finish(nil, {
        models = {},
        source = "unavailable",
        available = false,
        reason = string.format("Model listing is not supported for coding agent '%s'. Configure candidate.models to provide a model list.", candidate.id),
        agent_kind = candidate.id,
        machine_id = machine_id,
      })
    end

    if machine_id ~= "local" then
      list_models_remote(candidate, source, input, finish, machine_id)
    else
      list_models_local(candidate, source, input, finish, machine_id)
    end
  end, function(err) finish(err) end)
end

return M
