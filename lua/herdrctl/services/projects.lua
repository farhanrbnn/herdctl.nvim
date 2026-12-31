-- Project registry (atomic local JSON), manager launch/reconnect and worker
-- discovery by Herdr labels.

local E = require("herdrctl.core.errors")
local Cli = require("herdrctl.core.cli")
local Storage = require("herdrctl.core.storage")
local U = require("herdrctl.core.util")
local Normalize = require("herdrctl.core.normalize")
local Catalog = require("herdrctl.core.agent_catalog")
local WorkerWorkflow = require("herdrctl.core.worker_workflow")

local M = {}

local config = {}
local cli
local storage
local id_counter = 0
local manager_queues = {}

local function rebuild()
  cli = Cli.new({
    hc_path = config.hc_path,
    timeout_ms = config.timeout_ms,
    env = config.env,
    cwd = config.cwd,
  })
  storage = Storage.new({
    path = config.projects_path or Storage.default_projects_path({ data_dir = config.data_dir }),
  })
end

function M.configure(input)
  config = vim.deepcopy(type(input) == "table" and input or {})
  manager_queues = {}
  rebuild()
  return M
end

rebuild()

local function load_store()
  local data, err = storage:load({ version = 1, projects = {} })
  if err then
    return nil, err
  end
  if type(data) ~= "table" then
    return nil, E.new("storage_corrupt", "Project storage must contain a JSON object: " .. tostring(storage.path), {
      path = storage.path,
    })
  end
  local projects = data.projects
  if projects == nil then
    projects = {}
  end
  if type(projects) ~= "table" then
    return nil, E.new("storage_corrupt", "Project storage has a malformed projects list: " .. tostring(storage.path), {
      path = storage.path,
    })
  end
  return {
    version = type(data.version) == "number" and data.version or 1,
    projects = projects,
  }, nil
end

local function save_store(store)
  local ok, err = storage:save(store)
  if not ok then
    return nil, err
  end
  return true, nil
end

local function home_dir()
  local ok, home = pcall(vim.uv.os_homedir)
  if ok and type(home) == "string" and home ~= "" then
    return home
  end
  local from_env = os.getenv("HOME")
  if type(from_env) == "string" and from_env ~= "" then
    return from_env
  end
  return vim.fn.expand("~")
end

local function expand_local(raw)
  if raw == "~" then
    return home_dir()
  end
  if raw:sub(1, 2) == "~/" then
    return home_dir() .. raw:sub(2)
  end
  return raw
end

local function strip_trailing_slashes(path)
  local stripped = path:gsub("/+$", "")
  if stripped == "" then
    return "/"
  end
  return stripped
end

local function normalize_posix_path(path)
  if type(path) ~= "string" or path:sub(1, 1) ~= "/" then
    return path
  end
  local parts = {}
  for segment in path:gmatch("[^/]+") do
    if segment == "." then
      -- skip
    elseif segment == ".." then
      if #parts > 0 then
        table.remove(parts)
      end
    else
      parts[#parts + 1] = segment
    end
  end
  local out = "/" .. table.concat(parts, "/")
  if out == "" then
    out = "/"
  end
  return out
end

local function normalize_local_path(raw)
  local expanded = expand_local(raw)
  local abs
  if expanded:sub(1, 1) == "/" then
    abs = expanded
  else
    local cwd = vim.uv.cwd() or vim.fn.getcwd()
    abs = cwd .. "/" .. expanded
  end
  return normalize_posix_path(strip_trailing_slashes(abs))
end

local function canonical_local_path(raw)
  local lexical = normalize_local_path(raw)
  local real = vim.uv.fs_realpath(lexical)
  if type(real) == "string" and real ~= "" then
    real = normalize_posix_path(strip_trailing_slashes(real))
    if real ~= "" then
      return real
    end
  end
  return lexical
end

local function normalize_remote_path(raw)
  if raw:sub(1, 1) ~= "/" then
    return nil, E.new("invalid_path", string.format("Remote project path must be an absolute path starting with '/': %s", raw), {
      field = "path",
      path = raw,
    })
  end
  return normalize_posix_path(raw), nil
end

local function validate_local_path(raw)
  local abs = normalize_local_path(raw)
  local stat = vim.uv.fs_stat(abs)
  if not stat then
    return nil, nil, E.new("invalid_path", string.format("Project path does not exist: %s", raw), {
      field = "path",
      path = raw,
      resolved = abs,
    })
  end
  if stat.type ~= "directory" then
    return nil, nil, E.new("invalid_path", string.format("Project path is not a directory: %s", raw), {
      field = "path",
      path = raw,
      resolved = abs,
    })
  end
  return abs, canonical_local_path(abs), nil
end

local function decode_b64(value)
  if type(value) ~= "string" or value == "" then
    return ""
  end
  local ok, decoded = pcall(vim.base64.decode, value)
  if ok and type(decoded) == "string" then
    return decoded
  end
  return value
end

local function validate_remote_path(machine_id, path, cb)
  local script = [[test -d "$1" && test -r "$1" && test -x "$1"]]
  local args = { "exec", "--on", machine_id, "--json", "--", "sh", "-c", script, "sh", path }
  cli:json(args, function(err, result)
    if err then
      if E.is_interactive_auth_error(err) then
        local login_argv = cli:command({ "machine", "login", machine_id })
        local command = U.command_string(login_argv)
        return cb(E.interactive(err, {
          interactive = {
            argv = login_argv,
            command = command,
            description = string.format("Run `%s` in an interactive terminal to reconnect machine '%s', then retry.", command, machine_id),
            login_argv = login_argv,
            login_command = command,
            label = machine_id,
          },
          message = string.format("Validating the remote project path on machine '%s' requires an interactive SSH login. Run `%s` in an interactive terminal, finish login, then retry.", machine_id, command),
          hint = string.format("Run `%s` in an interactive terminal, finish login, then retry.", command),
          include_original_message = true,
        }), nil)
      end
      return cb(err, nil)
    end
    if type(result) ~= "table" then
      return cb(E.new("invalid_output", "hc exec returned malformed data while validating the remote project path.", {
        machine_id = machine_id,
        path = path,
      }), nil)
    end
    if result.timed_out == true then
      return cb(E.new("timeout", string.format("Timed out validating remote project path '%s' on machine '%s'.", path, machine_id), {
        machine_id = machine_id,
        path = path,
      }), nil)
    end
    if type(result.code) ~= "number" then
      return cb(E.new("invalid_output", "hc exec did not report an exit code while validating the remote project path.", {
        machine_id = machine_id,
        path = path,
      }), nil)
    end
    if result.code ~= 0 then
      local stderr = U.trim(decode_b64(result.stderr)) or ""
      local message = string.format("Remote project path does not exist or is not a directory on machine '%s': %s", machine_id, path)
      if stderr ~= "" then
        message = message .. " (" .. stderr .. ")"
      end
      return cb(E.new("invalid_path", message, {
        field = "path",
        machine_id = machine_id,
        path = path,
        exit_code = result.code,
        stderr = stderr,
      }), nil)
    end
    cb(nil, true)
  end)
end

local function find_conflict(projects, name, path, machine_id, canonical_path)
  local lowered_name = name:lower()
  local wanted_canonical = canonical_path or path
  for _, project in ipairs(projects) do
    if type(project) == "table" then
      if type(project.name) == "string" and project.name:lower() == lowered_name then
        return "name", project
      end
      local project_machine = project.machine_id or "local"
      if project_machine == machine_id and type(project.path) == "string" then
        local existing_canonical
        if project_machine == "local" then
          existing_canonical = canonical_local_path(project.path)
        else
          existing_canonical = project.path
        end
        if existing_canonical == wanted_canonical or project.path == path then
          return "path", project
        end
      end
    end
  end
  return nil, nil
end

local function new_project_id(name, path)
  id_counter = id_counter + 1
  local seed = table.concat({
    name,
    path,
    tostring(os.time()),
    tostring(vim.uv.hrtime()),
    tostring(vim.fn.getpid()),
    tostring(id_counter),
  }, "|")
  return "project-" .. U.file_sha256(seed):sub(1, 12)
end

function M.list(input, cb)
  input, cb = U.normalize_args(input, cb)
  local finish = U.once(cb)
  U.spawn(function()
    if type(input) ~= "table" then
      return finish(E.new("invalid_input", "projects.list input must be a table"))
    end
    local machine_id = input.machine_id
    if machine_id ~= nil and type(machine_id) ~= "string" then
      return finish(E.new("invalid_input", "machine_id must be a string.", { field = "machine_id" }))
    end
    local store, err = load_store()
    if not store then
      return finish(err)
    end
    local projects = {}
    for _, project in ipairs(store.projects) do
      if type(project) == "table" then
        local project_machine = project.machine_id or "local"
        if machine_id == nil or machine_id == "" or project_machine == machine_id then
          projects[#projects + 1] = project
        end
      end
    end
    finish(nil, { projects = projects })
  end, function(err) finish(err) end)
end

function M.add(input, cb)
  input, cb = U.normalize_args(input, cb)
  local finish = U.once(cb)
  U.spawn(function()
    if type(input) ~= "table" then
      return finish(E.new("invalid_input", "projects.add input must be a table"))
    end
    local name = U.trim(input.name)
    if type(name) ~= "string" or name == "" then
      return finish(E.new("invalid_input", "Project name is required.", { field = "name" }))
    end
    if #name > 120 then
      return finish(E.new("invalid_input", "Project name is too long (maximum 120 characters).", { field = "name" }))
    end
    local raw_path = U.trim(input.path)
    if type(raw_path) ~= "string" or raw_path == "" then
      return finish(E.new("invalid_input", "Project path is required.", { field = "path" }))
    end
    if raw_path:find("%z") then
      return finish(E.new("invalid_input", "Project path contains an invalid character.", { field = "path" }))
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

    local function persist(path, canonical_path)
      local store, load_err = load_store()
      if not store then
        return finish(load_err)
      end
      local conflict_kind, existing = find_conflict(store.projects, name, path, machine_id, canonical_path)
      if conflict_kind == "name" then
        return finish(E.new("duplicate_name", string.format("A project named '%s' already exists.", name), {
          field = "name",
          existing_id = existing.id,
          existing_project = vim.deepcopy(existing),
        }))
      elseif conflict_kind == "path" then
        return finish(E.new("duplicate_path", string.format("A project already exists at path '%s' on machine '%s'.", path, machine_id), {
          field = "path",
          machine_id = machine_id,
          path = path,
          existing_id = existing.id,
          existing_project = vim.deepcopy(existing),
        }))
      end
      local project = {
        id = new_project_id(name, path),
        name = name,
        path = path,
        machine_id = machine_id,
        created_at = U.iso8601(),
      }
      store.projects[#store.projects + 1] = project
      local ok, save_err = save_store(store)
      if not ok then
        return finish(save_err)
      end
      finish(nil, vim.deepcopy(project))
    end

    if machine_id == "local" then
      local path, canonical_path, path_err = validate_local_path(raw_path)
      if not path then
        return finish(path_err)
      end
      persist(path, canonical_path)
    else
      local path, path_err = normalize_remote_path(raw_path)
      if not path then
        return finish(path_err)
      end
      validate_remote_path(machine_id, path, function(err)
        if err then
          return finish(err)
        end
        persist(path, path)
      end)
    end
  end, function(err) finish(err) end)
end

function M.worker_workflow(input, cb)
  input, cb = U.normalize_args(input, cb)
  local finish = U.once(cb)
  U.spawn(function()
    if type(input) ~= "table" then
      return finish(E.new("invalid_input", "projects.worker_workflow input must be a table"))
    end
    local project_id = U.trim(input.project_id)
    if type(project_id) ~= "string" or project_id == "" then
      return finish(E.new("invalid_input", "project_id is required.", { field = "project_id" }))
    end
    local store, load_err = load_store()
    if not store then
      return finish(load_err)
    end
    local project
    for _, entry in ipairs(store.projects) do
      if type(entry) == "table" and entry.id == project_id then
        project = entry
        break
      end
    end
    if not project then
      return finish(E.new("not_found", "Project not found: " .. project_id, {
        field = "project_id",
        project_id = project_id,
      }))
    end
    finish(nil, { text = WorkerWorkflow.build(project) })
  end, function(err) finish(err) end)
end

local function find_live_manager(project_id, cb, project_name)
  cli:json({ "ls", "--json", "--label", "herdr.project=" .. project_id, "--label", "herdr.role=manager" }, function(err, result)
    if err then
      return cb(err, nil)
    end
    local terminals = Normalize.terminals_from_list(result)
    if not terminals then
      return cb(E.new("invalid_output", "hc ls returned malformed data (missing terminals list).", {}), nil)
    end
    for _, raw in ipairs(terminals) do
      if type(raw) == "table" and (raw.state == nil or raw.state ~= "finished") then
        local has_labels = type(raw.labels) == "table" and next(raw.labels) ~= nil
        local matches = not has_labels
          or (raw.labels["herdr.project"] == project_id and raw.labels["herdr.role"] == "manager")
        if matches then
          local manager = Normalize.session(raw, {
            role = "manager",
            kind = "manager",
            project_id = project_id,
            labels = {
              ["herdr.project"] = project_id,
              ["herdr.role"] = "manager",
              ["herdr.kind"] = "manager",
            },
          })
          manager.role = "manager"
          manager.kind = manager.agent_kind or manager.agent or "manager"
          manager.project_id = project_id
          manager.persistent = true
          if type(project_name) == "string" and project_name ~= "" then
            manager.name = project_name .. " manager"
            manager.title = project_name .. " manager"
          end
          return cb(nil, manager)
        end
      end
    end
    cb(nil, nil)
  end)
end

local function enqueue_manager_launch(project_id, task)
  local queue = manager_queues[project_id]
  if not queue then
    queue = { tasks = {} }
    manager_queues[project_id] = queue
  end
  queue.tasks[#queue.tasks + 1] = task
  if #queue.tasks > 1 then
    return
  end
  local function run_next()
    local current = queue.tasks[1]
    if not current then
      manager_queues[project_id] = nil
      return
    end
    local released = false
    local function release()
      if released then
        return
      end
      released = true
      table.remove(queue.tasks, 1)
      if #queue.tasks > 0 then
        vim.schedule(run_next)
      else
        manager_queues[project_id] = nil
      end
    end
    local ok, thrown = xpcall(function()
      current.run(release)
    end, debug.traceback)
    if not ok then
      release()
      if type(current.on_error) == "function" then
        current.on_error(E.new("internal_error", tostring(thrown)))
      end
    end
  end
  run_next()
end

local function run_launch(project_id, input, done)
  local agent_kind = input.agent_kind
  if agent_kind ~= nil then
    if type(agent_kind) ~= "string" or (U.trim(agent_kind) or "") == "" then
      return done(E.new("invalid_input", "agent_kind must be a non-empty string.", { field = "agent_kind" }))
    end
    agent_kind = U.trim(agent_kind)
  end
  local model = input.model
  if model ~= nil then
    if type(model) ~= "string" then
      return done(E.new("invalid_input", "model must be a string.", { field = "model" }))
    end
    model = U.trim(model)
    if model == "" then
      model = nil
    end
  end

  local store, load_err = load_store()
  if not store then
    return done(load_err)
  end
  local project
  for _, entry in ipairs(store.projects) do
    if type(entry) == "table" and entry.id == project_id then
      project = entry
      break
    end
  end
  if not project then
    return done(E.new("not_found", "Project not found: " .. project_id, {
      field = "project_id",
      project_id = project_id,
    }))
  end
  local machine_id = project.machine_id or "local"

  find_live_manager(project_id, function(find_err, existing)
    if find_err then
      return done(find_err)
    end
    if existing then
      return done(nil, { manager = existing, launched = false, reconnected = true })
    end

    local Agents = require("herdrctl.services.agents")
    Agents.detect({ machine_id = machine_id }, function(detect_err, detected)
      if detect_err then
        return done(detect_err)
      end
      local installed = type(detected) == "table" and type(detected.agents) == "table" and detected.agents or {}
      local candidates, cand_err = Agents.get_candidates()
      if not candidates then
        return done(cand_err)
      end
      local candidate
      local installed_match
      if agent_kind then
        candidate = Catalog.find(candidates, agent_kind)
        if not candidate then
          local available = {}
          for _, entry in ipairs(candidates) do
            available[#available + 1] = entry.id
          end
          return done(E.new("unknown_agent", string.format("Unknown coding agent '%s'.", agent_kind), {
            field = "agent_kind",
            agent_kind = agent_kind,
            available = available,
            hint = "Choose a configured agent kind, for example: " .. table.concat(available, ", ") .. ".",
          }))
        end
        for _, record in ipairs(installed) do
          if record.id == candidate.id or record.kind == candidate.kind then
            installed_match = record
            break
          end
        end
        if not installed_match then
          local ids = {}
          for _, record in ipairs(installed) do
            ids[#ids + 1] = record.id
          end
          return done(E.new("agent_not_installed", string.format("Coding agent '%s' is not installed on machine '%s'.", candidate.id, machine_id), {
            field = "agent_kind",
            agent_kind = candidate.id,
            machine_id = machine_id,
            installed = ids,
            hint = "Install the agent or configure another candidate in agent detection.",
          }))
        end
      else
        if #installed == 0 then
          return done(E.new("no_agent_installed", string.format("No supported coding agent is installed on machine '%s'.", machine_id), {
            machine_id = machine_id,
            hint = "Install a coding agent (for example codex, claude, opencode) or configure agent candidates.",
          }))
        end
        installed_match = installed[1]
        candidate = Catalog.find(candidates, installed_match.id)
          or Catalog.find(candidates, installed_match.kind)
          or Catalog.find(candidates, installed_match.command)
        if not candidate then
          candidate = {
            id = installed_match.id,
            kind = installed_match.kind or installed_match.id,
            name = installed_match.name or installed_match.id,
            command = installed_match.command or installed_match.executable,
            args = {},
            model_args = { "--model", "{model}" },
          }
        end
      end

      local workflow_text = WorkerWorkflow.build(project)
      local prompt = Catalog.supports_prompt(candidate) and workflow_text or nil
      local argv = Catalog.build_argv(candidate, model, prompt)
      if #argv == 0 then
        return done(E.new("internal_error", "Failed to build the agent launch command."))
      end

      local manager_labels = {
        { "herdr.project", project.id },
        { "herdr.role", "manager" },
        { "herdr.kind", "manager" },
        { "herdr.agent", candidate.id },
      }
      if model then
        manager_labels[#manager_labels + 1] = { "herdr.model", model }
      end
      local name = U.sanitize_name("herdr-mgr-" .. project.id, 32, "herdr-mgr")
      local args = { "run", "--bg", "--json", "--no-parent", "--outlive-parent", "--name", name }
      if type(project.path) == "string" and project.path ~= "" then
        args[#args + 1] = "--cwd"
        args[#args + 1] = project.path
      end
      if machine_id ~= "local" then
        args[#args + 1] = "--on"
        args[#args + 1] = machine_id
      end
      for _, pair in ipairs(manager_labels) do
        args[#args + 1] = "--label"
        args[#args + 1] = pair[1] .. "=" .. pair[2]
      end
      args[#args + 1] = "--"
      for _, arg in ipairs(argv) do
        args[#args + 1] = arg
      end

      cli:json(args, { timeout_ms = config.timeout_ms or 30000 }, function(run_err, result)
        if run_err then
          if run_err.kind == "name_taken" then
            return find_live_manager(project_id, function(check_err, race_manager)
              if check_err then
                return done(check_err)
              end
              if race_manager then
                return done(nil, { manager = race_manager, launched = false, reconnected = true })
              end
              done(run_err)
            end, project.name)
          end
          if machine_id ~= "local" and E.is_interactive_auth_error(run_err) then
            local login_argv = cli:command({ "machine", "login", machine_id })
            local command = U.command_string(login_argv)
            return done(E.interactive(run_err, {
              interactive = {
                argv = login_argv,
                command = command,
                description = string.format("Run `%s` in an interactive terminal to reconnect machine '%s', then retry.", command, machine_id),
                login_argv = login_argv,
                login_command = command,
                label = machine_id,
              },
              message = string.format("Launching the manager on machine '%s' requires an interactive SSH login. Run `%s` in an interactive terminal, finish login, then retry.", machine_id, command),
              hint = string.format("Run `%s` in an interactive terminal, finish login, then retry.", command),
              include_original_message = true,
            }))
          end
          return done(run_err)
        end
        if type(result) ~= "table" then
          return done(E.new("invalid_output", "hc run returned malformed data while launching the manager.", {}))
        end
        if type(result.terminal) == "table" then
          result = result.terminal
        end
        local session_labels = {
          ["herdr.project"] = project.id,
          ["herdr.role"] = "manager",
          ["herdr.kind"] = "manager",
          ["herdr.agent"] = candidate.id,
        }
        if model then
          session_labels["herdr.model"] = model
        end
        local manager = Normalize.session(result, {
          role = "manager",
          kind = "manager",
          project_id = project.id,
          machine_id = machine_id,
          labels = session_labels,
        })
        if type(manager.address) ~= "string" or manager.address == "" then
          return done(E.new("invalid_output", "hc run did not return a terminal address for the manager.", {}))
        end
        manager.role = "manager"
        manager.kind = candidate.id
        manager.project_id = project.id
        manager.agent = manager.agent or candidate.id
        manager.agent_kind = candidate.id
        manager.model = model or manager.model
        manager.name = project.name .. " manager"
        manager.title = project.name .. " manager"
        manager.status = manager.status or "idle"
        manager.persistent = true
        done(nil, { manager = manager, launched = true, reconnected = false })
      end)
    end)
  end, project.name)
end

function M.launch_manager(input, cb)
  input, cb = U.normalize_args(input, cb)
  local finish = U.once(cb)
  U.spawn(function()
    if type(input) ~= "table" then
      return finish(E.new("invalid_input", "projects.launch_manager input must be a table"))
    end
    local project_id = U.trim(input.project_id)
    if type(project_id) ~= "string" or project_id == "" then
      return finish(E.new("invalid_input", "project_id is required.", { field = "project_id" }))
    end
    enqueue_manager_launch(project_id, {
      run = function(release)
        local completed = false
        local function done(err, result)
          if completed then
            return
          end
          completed = true
          release()
          finish(err, result)
        end
        run_launch(project_id, input, done)
      end,
      on_error = function(err)
        finish(err)
      end,
    })
  end, function(err) finish(err) end)
end

function M.workers(input, cb)
  input, cb = U.normalize_args(input, cb)
  local finish = U.once(cb)
  U.spawn(function()
    if type(input) ~= "table" then
      return finish(E.new("invalid_input", "projects.workers input must be a table"))
    end
    local project_id = U.trim(input.project_id)
    if type(project_id) ~= "string" or project_id == "" then
      return finish(E.new("invalid_input", "project_id is required.", { field = "project_id" }))
    end
    local store, load_err = load_store()
    if not store then
      return finish(load_err)
    end
    local found = false
    local project_name
    for _, project in ipairs(store.projects) do
      if type(project) == "table" and project.id == project_id then
        found = true
        project_name = project.name
        break
      end
    end
    if not found then
      return finish(E.new("not_found", "Project not found: " .. project_id, {
        field = "project_id",
        project_id = project_id,
      }))
    end

    cli:json({ "ls", "--json", "--label", "herdr.project=" .. project_id, "--label", "herdr.role=worker" }, function(err, result)
      if err then
        return finish(err)
      end
      local terminals = Normalize.terminals_from_list(result)
      if not terminals then
        return finish(E.new("invalid_output", "hc ls returned malformed data (missing terminals list).", {}))
      end
      local workers = {}
      for _, raw in ipairs(terminals) do
        if type(raw) == "table" and (raw.state == nil or raw.state ~= "finished") then
          local has_labels = type(raw.labels) == "table" and next(raw.labels) ~= nil
          local matches = not has_labels
            or (raw.labels["herdr.project"] == project_id and raw.labels["herdr.role"] == "worker")
          if matches then
            local worker = Normalize.session(raw, {
              role = "worker",
              kind = "worker",
              project_id = project_id,
              labels = {
                ["herdr.project"] = project_id,
                ["herdr.role"] = "worker",
              },
            })
            worker.role = "worker"
            worker.kind = worker.agent_kind or worker.agent or "worker"
            worker.project_id = project_id
            worker.persistent = true
            workers[#workers + 1] = worker
          end
        end
      end
      find_live_manager(project_id, function(manager_err, manager)
        if manager_err then
          return finish(nil, { workers = workers })
        end
        local response = { workers = workers }
        if manager then
          response.manager = manager
        end
        finish(nil, response)
      end, project_name)
    end)
  end, function(err) finish(err) end)
end

return M
