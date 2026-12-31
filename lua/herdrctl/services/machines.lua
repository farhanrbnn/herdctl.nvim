-- Local and SSH machine listing, status and registration.
-- Uses the `hc machine` CLI asynchronously; the local machine is always
-- present and can carry a locally persisted label.

local E = require("herdrctl.core.errors")
local Cli = require("herdrctl.core.cli")
local Storage = require("herdrctl.core.storage")
local U = require("herdrctl.core.util")

local M = {}

local config = {}
local cli
local meta_store

local function rebuild()
  cli = Cli.new({
    hc_path = config.hc_path,
    timeout_ms = config.timeout_ms,
    env = config.env,
    cwd = config.cwd,
  })
  meta_store = Storage.new({
    path = config.machines_path or Storage.default_machines_path({ data_dir = config.data_dir }),
  })
end

function M.configure(input)
  config = vim.deepcopy(type(input) == "table" and input or {})
  rebuild()
  return M
end

rebuild()

local function load_meta()
  local default_label = config.local_label or "Local"
  local data, err = meta_store:load({
    version = 1,
    ["local"] = { label = default_label },
  })
  if err then
    return nil, err
  end
  if type(data) ~= "table" then
    return nil, E.new("storage_corrupt", "Machine metadata storage must contain a JSON object: " .. tostring(meta_store.path), {
      path = meta_store.path,
    })
  end
  local meta = { version = 1, ["local"] = { label = default_label } }
  local saved_local = data["local"]
  if type(saved_local) == "table" and type(saved_local.label) == "string" and saved_local.label ~= "" then
    meta["local"].label = saved_local.label
  elseif type(saved_local) == "string" and saved_local ~= "" then
    meta["local"].label = saved_local
  end
  return meta, nil
end

local function save_meta(meta)
  local ok, err = meta_store:save(meta)
  if not ok then
    return nil, err
  end
  return true, nil
end

local function make_interactive(label, target, primary)
  local add_argv = cli:command({ "machine", "add", "--name", label, target or "" })
  local login_argv = cli:command({ "machine", "login", label })
  local primary_argv = primary == "login" and login_argv or add_argv
  local info = {
    argv = primary_argv,
    command = U.command_string(primary_argv),
    description = primary == "login"
      and string.format("Run `%s` in an interactive terminal to reconnect machine '%s', then retry.", U.command_string(login_argv), label)
      or string.format("Run `%s` in an interactive terminal to complete SSH authentication for '%s', then retry.", U.command_string(add_argv), label),
    login_argv = login_argv,
    login_command = U.command_string(login_argv),
  }
  if target and target ~= "" then
    info.target = target
  end
  info.label = label
  return info
end

local function local_record(status, label)
  if type(status) ~= "table" or type(status.core) ~= "table" or type(status.core.name) ~= "string" then
    return nil, E.new("invalid_output", "hc server status returned malformed data (missing core identity).", {
      hint = "Check the installed hc version and make sure `hc server status --json` works.",
    })
  end
  local core = status.core
  local hostname = core.name
  return {
    id = "local",
    label = label or config.local_label or "Local",
    name = hostname,
    kind = "local",
    target = "local",
    host = hostname,
    state = "connected",
    status = "connected",
    online = true,
    is_local = true,
    core_id = core.id,
    version = status.version,
    pid = status.pid,
    live = status.live,
    finished = status.finished,
    uptime_ms = status.uptime_ms,
    keeps_running_after_logout = status.keeps_running_after_logout,
    logout_linger_user = status.logout_linger_user,
  }, nil
end

local function ssh_record(raw)
  if type(raw) ~= "table" or type(raw.name) ~= "string" or raw.name == "" then
    return nil, E.new("invalid_output", "hc machine output is malformed (missing machine name).", {
      hint = "Check the installed hc version and `hc machine ls --json` output.",
    })
  end
  local name = raw.name
  local state = type(raw.state) == "string" and raw.state or "connected"
  local record = {
    id = name,
    label = type(raw.label) == "string" and raw.label ~= "" and raw.label or name,
    name = name,
    kind = "ssh",
    target = raw.target,
    host = raw.host,
    state = state,
    status = state,
    online = state == "connected",
    is_local = false,
    core_id = raw.id,
    version = raw.version,
    session = raw.session,
    temporary = raw.temporary == true,
    via = raw.via == true,
    since_ms = raw.since_ms,
    why = raw.why,
    keeps_running_after_logout = raw.keeps_running_after_logout,
    logout_linger_user = raw.logout_linger_user,
  }
  if state == "needs_login"
    or E.is_interactive_auth_error({ kind = state, message = raw.why or "", hint = "" }) then
    record.interactive = make_interactive(name, raw.target, "login")
    record.interactive_command = record.interactive.command
    record.needs_terminal = true
  end
  return record, nil
end

local function validate_machine_list(result)
  if type(result) ~= "table" or type(result.machines) ~= "table" then
    return nil, E.new("invalid_output", "hc machine ls returned malformed data (missing machines list).", {
      hint = "Check the installed hc version and `hc machine ls --json` output.",
    })
  end
  return result.machines, nil
end

function M.list(input, cb)
  input, cb = U.normalize_args(input, cb)
  local finish = U.once(cb)
  U.spawn(function()
    if type(input) ~= "table" then
      return finish(E.new("invalid_input", "machines.list input must be a table"))
    end
    local meta, meta_err = load_meta()
    if meta_err then
      return finish(meta_err)
    end
    local pending = 2
    local failed = false
    local machine_result
    local status_result
    local function step()
      pending = pending - 1
      if pending > 0 or failed then
        return
      end
      local raw_machines, list_err = validate_machine_list(machine_result)
      if list_err then
        return finish(list_err)
      end
      local local_machine, local_machine_err = local_record(status_result, meta["local"].label)
      if local_machine_err then
        return finish(local_machine_err)
      end
      local machines = { local_machine }
      for _, raw in ipairs(raw_machines) do
        local record, rec_err = ssh_record(raw)
        if rec_err then
          return finish(rec_err)
        end
        machines[#machines + 1] = record
      end
      finish(nil, { machines = machines })
    end

    cli:json({ "machine", "ls", "--json" }, function(err, result)
      if failed then
        return
      end
      if err then
        failed = true
        return finish(err)
      end
      machine_result = result
      step()
    end)
    cli:json({ "server", "status", "--json" }, function(err, result)
      if failed then
        return
      end
      if err then
        failed = true
        return finish(err)
      end
      status_result = result
      step()
    end)
  end, function(err) finish(err) end)
end

function M.status(input, cb)
  input, cb = U.normalize_args(input, cb)
  local finish = U.once(cb)
  U.spawn(function()
    if type(input) ~= "table" then
      return finish(E.new("invalid_input", "machines.status input must be a table"))
    end
    local id = input.id
    if id ~= nil and type(id) ~= "string" then
      return finish(E.new("invalid_input", "Machine id must be a string.", { field = "id" }))
    end
    if id == nil or id == "" or id == "local" then
      cli:json({ "server", "status", "--json" }, function(err, result)
        if err then
          return finish(err)
        end
        local meta, meta_err = load_meta()
        if meta_err then
          return finish(meta_err)
        end
        local record, rec_err = local_record(result, meta["local"].label)
        if rec_err then
          return finish(rec_err)
        end
        record.checked_at = U.iso8601()
        finish(nil, record)
      end)
      return
    end

    cli:json({ "machine", "ls", "--json" }, function(err, result)
      if err then
        return finish(err)
      end
      local raw_machines, list_err = validate_machine_list(result)
      if list_err then
        return finish(list_err)
      end
      local found
      for _, raw in ipairs(raw_machines) do
        if type(raw) == "table" and (raw.name == id or raw.id == id or raw.label == id) then
          found = raw
          break
        end
      end
      if not found then
        return finish(E.new("machine_unknown", "Machine not found: " .. tostring(id), {
          hint = "Refresh the machine list and try again.",
          machine_id = id,
        }))
      end
      local record, rec_err = ssh_record(found)
      if rec_err then
        return finish(rec_err)
      end
      record.checked_at = U.iso8601()
      finish(nil, record)
    end)
  end, function(err) finish(err) end)
end

function M.add(input, cb)
  input, cb = U.normalize_args(input, cb)
  local finish = U.once(cb)
  U.spawn(function()
    if type(input) ~= "table" then
      return finish(E.new("invalid_input", "machines.add input must be a table"))
    end
    local label = U.trim(input.label)
    if type(label) ~= "string" or label == "" then
      return finish(E.new("invalid_input", "Machine label is required.", { field = "label" }))
    end
    local kind = input.kind or "local"
    if kind ~= "local" and kind ~= "ssh" then
      return finish(E.new("invalid_input", "Machine kind must be 'local' or 'ssh'.", { field = "kind" }))
    end

    if kind == "local" then
      cli:json({ "server", "status", "--json" }, function(err, result)
        if err then
          return finish(err)
        end
        local meta, meta_err = load_meta()
        if meta_err then
          return finish(meta_err)
        end
        local ok, save_err = save_meta({ version = 1, ["local"] = { label = label } })
        if not ok then
          return finish(save_err)
        end
        local record, rec_err = local_record(result, label)
        if rec_err then
          return finish(rec_err)
        end
        finish(nil, record)
      end)
      return
    end

    local target = U.trim(input.target)
    if type(target) ~= "string" or target == "" then
      return finish(E.new("invalid_input", "SSH target is required for an SSH machine.", { field = "target" }))
    end
    local args = { "machine", "add", "--json", "--name", label }
    if input.install == true then
      args[#args + 1] = "--install"
    end
    if input.temporary == true then
      args[#args + 1] = "--temp"
    end
    if type(input.session) == "string" and input.session ~= "" then
      args[#args + 1] = "--session"
      args[#args + 1] = input.session
    end
    if type(input.via) == "string" and input.via ~= "" then
      args[#args + 1] = "--via"
      args[#args + 1] = input.via
    end
    args[#args + 1] = target

    cli:json(args, { timeout_ms = config.timeout_ms or 120000 }, function(err, result)
      if err then
        if E.is_interactive_auth_error(err) then
          local info = make_interactive(label, target, "add")
          return finish(E.interactive(err, {
            interactive = info,
            message = string.format("Adding SSH machine '%s' requires an interactive SSH login. Run `%s` in an interactive terminal, finish login, then retry.", label, info.command),
            hint = string.format("Run `%s` in an interactive terminal to finish SSH login, then retry.", info.command),
            include_original_message = true,
          }))
        end
        return finish(err)
      end
      if type(result) == "table" and type(result.machine) == "table" then
        result = result.machine
      end
      local record, rec_err = ssh_record(result)
      if rec_err then
        return finish(rec_err)
      end
      finish(nil, record)
    end)
  end, function(err) finish(err) end)
end

return M
