-- Configurable installed coding-agent detection, local and over hc on SSH.

local E = require("herdrctl.core.errors")
local Cli = require("herdrctl.core.cli")
local Catalog = require("herdrctl.core.agent_catalog")
local U = require("herdrctl.core.util")

local M = {}

local config = {}
local cli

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

    local path_value = input.path
    if type(path_value) ~= "string" or path_value == "" then
      path_value = config.path
    end
    if (type(path_value) ~= "string" or path_value == "") and type(config.env) == "table" then
      path_value = config.env.PATH
    end
    if type(path_value) ~= "string" or path_value == "" then
      path_value = vim.env.PATH or os.getenv("PATH") or ""
    end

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

return M
