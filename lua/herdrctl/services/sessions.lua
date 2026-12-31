-- Terminal session listing, creation, attach metadata and safe close/detach.
-- Closing or detaching only ends the local attachment; it never sends
-- hc kill/rm to a persistent Herdr terminal.

local E = require("herdrctl.core.errors")
local Cli = require("herdrctl.core.cli")
local U = require("herdrctl.core.util")
local Normalize = require("herdrctl.core.normalize")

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

local function interactive_login_error(err, machine_id)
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
    message = string.format("This operation on machine '%s' requires an interactive SSH login. Run `%s` in an interactive terminal, finish login, then retry.", machine_id, command),
    hint = string.format("Run `%s` in an interactive terminal, finish login, then retry.", command),
    include_original_message = true,
  })
end

function M.list(input, cb)
  input, cb = U.normalize_args(input, cb)
  local finish = U.once(cb)
  U.spawn(function()
    if type(input) ~= "table" then
      return finish(E.new("invalid_input", "sessions.list input must be a table"))
    end
    local machine_id = input.machine_id
    if machine_id ~= nil and type(machine_id) ~= "string" then
      return finish(E.new("invalid_input", "machine_id must be a string.", { field = "machine_id" }))
    end
    cli:json({ "ls", "--json" }, function(err, result)
      if err then
        return finish(err)
      end
      local terminals = Normalize.terminals_from_list(result)
      if not terminals then
        return finish(E.new("invalid_output", "hc ls returned malformed data (missing terminals list).", {}))
      end
      local sessions = {}
      for _, raw in ipairs(terminals) do
        if type(raw) == "table" and (raw.state == nil or raw.state ~= "finished") then
          local session = Normalize.session(raw)
          if machine_id == nil or machine_id == "" or machine_id == "all" or session.machine_id == machine_id then
            sessions[#sessions + 1] = session
          end
        end
      end
      finish(nil, { sessions = sessions })
    end)
  end, function(err) finish(err) end)
end

function M.create(input, cb)
  input, cb = U.normalize_args(input, cb)
  local finish = U.once(cb)
  U.spawn(function()
    if type(input) ~= "table" then
      return finish(E.new("invalid_input", "sessions.create input must be a table"))
    end
    local machine_id = input.machine_id
    if machine_id == nil or machine_id == "" then
      machine_id = "local"
    end
    if type(machine_id) ~= "string" then
      return finish(E.new("invalid_input", "machine_id must be a string.", { field = "machine_id" }))
    end
    machine_id = U.trim(machine_id)
    if machine_id == "" then
      machine_id = "local"
    end

    local cwd = input.cwd
    if cwd ~= nil then
      if type(cwd) ~= "string" then
        return finish(E.new("invalid_input", "cwd must be a string.", { field = "cwd" }))
      end
      cwd = U.trim(cwd)
      if cwd == "" then
        cwd = nil
      end
    end

    local title = input.title
    if title ~= nil then
      if type(title) ~= "string" then
        return finish(E.new("invalid_input", "title must be a string.", { field = "title" }))
      end
      title = U.trim(title)
      if title == "" then
        title = nil
      end
    end

    local base = U.sanitize_name("herdr-" .. (title or "shell"), 25, "herdr-shell")
    local name = base .. "-" .. U.short_token(6)
    if #name > 32 then
      name = name:sub(1, 32)
    end

    local labels = { { "herdr.kind", "shell" } }
    if title then
      labels[#labels + 1] = { "herdr.title", title }
    end
    local args = { "run", "--bg", "--json", "--no-parent", "--outlive-parent", "--name", name }
    if cwd then
      args[#args + 1] = "--cwd"
      args[#args + 1] = cwd
    end
    if machine_id ~= "local" then
      args[#args + 1] = "--on"
      args[#args + 1] = machine_id
    end
    for _, pair in ipairs(labels) do
      args[#args + 1] = "--label"
      args[#args + 1] = pair[1] .. "=" .. pair[2]
    end

    cli:json(args, { timeout_ms = config.timeout_ms or 30000 }, function(err, result)
      if err then
        if machine_id ~= "local" and E.is_interactive_auth_error(err) then
          return finish(interactive_login_error(err, machine_id))
        end
        return finish(err)
      end
      if type(result) ~= "table" then
        return finish(E.new("invalid_output", "hc run returned malformed data while creating a terminal session.", {}))
      end
      if type(result.terminal) == "table" then
        result = result.terminal
      end
      local session_labels = { ["herdr.kind"] = "shell" }
      if title then
        session_labels["herdr.title"] = title
      end
      local session = Normalize.session(result, {
        kind = "shell",
        role = "shell",
        machine_id = machine_id,
        labels = session_labels,
      })
      if type(session.address) ~= "string" or session.address == "" then
        return finish(E.new("invalid_output", "hc run did not return a terminal address for the new session.", {}))
      end
      session.kind = "shell"
      session.role = "shell"
      session.machine_id = machine_id
      session.persistent = true
      session.title = title or session.title or session.name
      session.name = session.name ~= "" and session.name or name
      finish(nil, session)
    end)
  end, function(err) finish(err) end)
end

function M.attach_info(input, cb)
  input, cb = U.normalize_args(input, cb)
  local finish = U.once(cb)
  U.spawn(function()
    if type(input) ~= "table" then
      return finish(E.new("invalid_input", "sessions.attach_info input must be a table"))
    end
    local id = U.trim(input.id)
    if type(id) ~= "string" or id == "" then
      return finish(E.new("invalid_input", "Session id is required.", { field = "id" }))
    end
    cli:json({ "get", id, "--json" }, function(err, result)
      if err then
        return finish(err)
      end
      if type(result) ~= "table" or type(result.address) ~= "string" or result.address == "" then
        return finish(E.new("invalid_output", "hc get returned malformed data (missing terminal address).", {
          session_id = id,
        }))
      end
      local session = Normalize.session(result)
      local attach_argv = cli:command({ "attach", session.address })
      local attach = {
        argv = attach_argv,
        command = U.command_string(attach_argv),
        detach_key = "ctrl+\\",
        persistent = true,
        id = session.address,
      }
      finish(nil, { session = session, attach = attach })
    end)
  end, function(err) finish(err) end)
end

local function lifecycle_result(input, cb, result_builder)
  input, cb = U.normalize_args(input, cb)
  local finish = U.once(cb)
  U.spawn(function()
    if type(input) ~= "table" then
      return finish(E.new("invalid_input", "Session input must be a table"))
    end
    local id = U.trim(input.id)
    if type(id) ~= "string" or id == "" then
      return finish(E.new("invalid_input", "Session id is required.", { field = "id" }))
    end
    -- Intentionally no hc CLI call: a persistent Herdr terminal must never be
    -- killed or removed by closing or detaching the Neovim attachment.
    finish(nil, result_builder(id))
  end, function(err) finish(err) end)
end

function M.close(input, cb)
  lifecycle_result(input, cb, function(id)
    return {
      id = id,
      closed = true,
      detached = true,
      killed = false,
      persistent = true,
    }
  end)
end

function M.detach(input, cb)
  lifecycle_result(input, cb, function(id)
    return {
      id = id,
      detached = true,
      killed = false,
      persistent = true,
    }
  end)
end

return M
