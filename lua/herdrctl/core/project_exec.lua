-- Shared project lookup, bounded subprocesses and local/remote project
-- command helpers used by Inbox, Dashboard and PR services.

local E = require("herdrctl.core.errors")
local Cli = require("herdrctl.core.cli")
local Storage = require("herdrctl.core.storage")
local Normalize = require("herdrctl.core.normalize")
local U = require("herdrctl.core.util")

local M = {}

local ProjectExec = {}
ProjectExec.__index = ProjectExec

M.DEFAULT_TIMEOUT_MS = 30000
M.DEFAULT_MAX_OUTPUT_BYTES = 2 * 1024 * 1024

local function positive_number(value, fallback)
  if type(value) == "number" and value > 0 then
    return value
  end
  return fallback
end

function M.decode_b64(value)
  if type(value) ~= "string" or value == "" then
    return ""
  end
  local ok, decoded = pcall(vim.base64.decode, value)
  if ok and type(decoded) == "string" then
    return decoded
  end
  return value
end

function M.strip_trailing_slashes(path)
  if type(path) ~= "string" then
    return path
  end
  local stripped = path:gsub("/+$", "")
  if stripped == "" then
    return "/"
  end
  return stripped
end

function M.normalize_posix_path(path)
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

-- Parse a GitHub remote URL into lower-case owner/repo.
function M.github_slug_from_remote_url(url)
  if type(url) ~= "string" then
    return nil
  end
  local text = U.trim(url) or ""
  if text == "" then
    return nil
  end
  local owner, repo
  local scp_owner, scp_repo = text:match("^[^@%s]+@[^:%s]+:([^/]+)/([^/]+)$")
  if scp_owner and scp_repo then
    owner, repo = scp_owner, scp_repo
  else
    local rest = text:match("^[%w+.-]+://[^/]+/(.+)$")
    if rest then
      local maybe_owner, maybe_repo = rest:match("^([^/]+)/([^/]+)")
      if maybe_owner and maybe_repo then
        owner = maybe_owner
        repo = maybe_repo:gsub("%.git$", "")
      end
    else
      local maybe_owner, maybe_repo = text:match("^([^/]+)/([^/]+)$")
      if maybe_owner and maybe_repo then
        owner = maybe_owner
        repo = maybe_repo:gsub("%.git$", "")
      end
    end
  end
  if not owner or not repo or owner == "" or repo == "" then
    return nil
  end
  return (owner .. "/" .. repo):lower()
end

function M.github_repo_from_pr_url(url)
  if type(url) ~= "string" then
    return nil
  end
  local host, owner, repo = url:match("^https?://([^/]+)/([^/]+)/([^/]+)/pull/%d+")
  if host and host:lower() == "github.com" and owner and repo then
    return (owner .. "/" .. repo):lower()
  end
  local api_owner, api_repo = url:match("^https?://api%.github%.com/repos/([^/]+)/([^/]+)/pulls/%d+")
  if api_owner and api_repo then
    return (api_owner .. "/" .. api_repo):lower()
  end
  return nil
end

function M.new(opts)
  opts = type(opts) == "table" and opts or {}
  local self = setmetatable({}, ProjectExec)
  self.config = opts
  self.timeout_ms = positive_number(opts.timeout_ms, M.DEFAULT_TIMEOUT_MS)
  self.max_output_bytes = positive_number(opts.max_output_bytes, M.DEFAULT_MAX_OUTPUT_BYTES)
  self.cli = Cli.new({
    hc_path = opts.hc_path,
    timeout_ms = self.timeout_ms,
    env = opts.env,
    cwd = opts.cwd,
  })
  self.storage = Storage.new({
    path = opts.projects_path or Storage.default_projects_path({ data_dir = opts.data_dir }),
  })
  return self
end

function ProjectExec:load_project(project_id)
  local data, err = self.storage:load({ version = 1, projects = {} })
  if err then
    return nil, err
  end
  if type(data) ~= "table" then
    return nil, E.new("storage_corrupt", "Project storage must contain a JSON object: " .. tostring(self.storage.path), {
      path = self.storage.path,
    })
  end
  local projects = data.projects
  if projects == nil then
    projects = {}
  end
  if type(projects) ~= "table" then
    return nil, E.new("storage_corrupt", "Project storage has a malformed projects list: " .. tostring(self.storage.path), {
      path = self.storage.path,
    })
  end
  for _, entry in ipairs(projects) do
    if type(entry) == "table" and entry.id == project_id then
      if type(entry.path) ~= "string" or entry.path == "" then
        return nil, E.new("storage_corrupt", "Project record is missing a path: " .. tostring(project_id), {
          project_id = project_id,
        })
      end
      local machine = entry.machine_id
      if machine == nil or machine == "" then
        machine = "local"
      end
      if type(machine) ~= "string" then
        return nil, E.new("storage_corrupt", "Project record has an invalid machine_id: " .. tostring(project_id), {
          project_id = project_id,
        })
      end
      return entry, nil
    end
  end
  return nil, E.new("not_found", "Project not found: " .. tostring(project_id), {
    field = "project_id",
    project_id = project_id,
  })
end

function M.project_machine(project)
  local machine = type(project) == "table" and project.machine_id or nil
  if type(machine) ~= "string" or machine == "" then
    return "local"
  end
  return machine
end

local function command_summary(argv)
  local parts = {}
  for _, value in ipairs(argv or {}) do
    parts[#parts + 1] = tostring(value)
  end
  local text = table.concat(parts, " ")
  if #text > 160 then
    text = text:sub(1, 157) .. "..."
  end
  return text
end

function ProjectExec:run_local(argv, opts, cb)
  opts = type(opts) == "table" and opts or {}
  if type(argv) ~= "table" or type(argv[1]) ~= "string" or argv[1] == "" then
    U.deliver(cb, E.new("invalid_input", "Subprocess argv must be a non-empty list."), nil)
    return
  end
  local timeout_ms = positive_number(opts.timeout_ms, self.timeout_ms)
  local max_output = positive_number(opts.max_output_bytes, self.max_output_bytes)
  local context = type(opts.context) == "string" and opts.context or "Command"
  local done = false
  local proc
  local timer
  local proc_terminated = false
  local stdout_chunks = {}
  local stderr_chunks = {}
  local total_bytes = 0

  local timeout_error = E.new("timeout", string.format("%s timed out after %s ms.", context, tostring(timeout_ms)), {
    hint = "The command did not finish in time; retry or check the tool and repository.",
    timeout_ms = timeout_ms,
    command = argv,
    source = "subprocess",
  })
  local output_error = E.new("output_too_large", string.format("%s exceeded the %d byte output limit.", context, max_output), {
    max_output_bytes = max_output,
    command = argv,
    source = "subprocess",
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
    U.deliver(cb, err, result)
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
      if next_total > max_output then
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
  if type(opts.cwd) == "string" and opts.cwd ~= "" then
    system_opts.cwd = opts.cwd
  end
  local env = {}
  if type(self.config.env) == "table" then
    for k, v in pairs(self.config.env) do
      env[k] = v
    end
  end
  if type(opts.env) == "table" then
    for k, v in pairs(opts.env) do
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
    local kind = spawn_error:find("ENOENT", 1, true) and "cli_missing" or "exec_failed"
    finish(E.new(kind, "Failed to start " .. tostring(argv[1]) .. ": " .. spawn_error, {
      hint = kind == "cli_missing" and ("Install '" .. tostring(argv[1]) .. "' or check PATH.") or nil,
      executable = argv[1],
      command = argv,
    }), nil)
    return
  end
  proc = spawn

  if timeout_ms > 0 then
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

function ProjectExec:interactive_auth_error(machine, err, context)
  local login_argv = self.cli:command({ "machine", "login", machine })
  local command = U.command_string(login_argv)
  return E.interactive(err, {
    interactive = {
      argv = login_argv,
      command = command,
      description = string.format("Run `%s` in an interactive terminal to reconnect machine '%s', then retry.", command, machine),
      login_argv = login_argv,
      login_command = command,
      label = machine,
    },
    message = string.format("%s on machine '%s' requires an interactive SSH login. Run `%s` in an interactive terminal, finish login, then retry.", context or "This operation", machine, command),
    hint = string.format("Run `%s` in an interactive terminal, finish login, then retry.", command),
    include_original_message = true,
  })
end

-- Execute a fixed shell script on a remote machine over hc exec. Caller args
-- are passed as separate positional arguments after `sh -c <script> sh`.
function ProjectExec:run_remote_script(machine, script, args, opts, cb)
  opts = type(opts) == "table" and opts or {}
  if type(machine) ~= "string" or machine == "" then
    U.deliver(cb, E.new("invalid_input", "Remote machine id is required."), nil)
    return
  end
  if type(script) ~= "string" or script == "" then
    U.deliver(cb, E.new("invalid_input", "Remote script is required."), nil)
    return
  end
  local argv = { "exec", "--on", machine, "--json", "--", "sh", "-c", script, "sh" }
  for _, value in ipairs(type(args) == "table" and args or {}) do
    argv[#argv + 1] = tostring(value)
  end
  local timeout_ms = positive_number(opts.timeout_ms, self.timeout_ms)
  local max_output = positive_number(opts.max_output_bytes, self.max_output_bytes)
  local context = type(opts.context) == "string" and opts.context or "Remote command"
  self.cli:json(argv, { timeout_ms = timeout_ms }, function(err, result)
    if err then
      if E.is_interactive_auth_error(err) then
        return cb(self:interactive_auth_error(machine, err, context), nil)
      end
      return cb(E.copy(err, { machine_id = machine }), nil)
    end
    if type(result) ~= "table" then
      return cb(E.new("invalid_output", string.format("%s returned malformed hc exec data.", context), {
        machine_id = machine,
      }), nil)
    end
    if result.timed_out == true then
      return cb(E.new("timeout", string.format("%s on machine '%s' timed out.", context, machine), {
        machine_id = machine,
        timeout_ms = timeout_ms,
      }), nil)
    end
    if result.truncated == true then
      return cb(E.new("output_too_large", string.format("%s on machine '%s' was truncated by hc.", context, machine), {
        machine_id = machine,
        max_output_bytes = max_output,
      }), nil)
    end
    if result.stdout ~= nil and type(result.stdout) ~= "string" then
      return cb(E.new("invalid_output", string.format("%s returned non-string stdout from hc exec.", context), {
        machine_id = machine,
      }), nil)
    end
    if result.stderr ~= nil and type(result.stderr) ~= "string" then
      return cb(E.new("invalid_output", string.format("%s returned non-string stderr from hc exec.", context), {
        machine_id = machine,
      }), nil)
    end
    if type(result.code) ~= "number" then
      return cb(E.new("invalid_output", string.format("%s did not report an exit code from hc exec.", context), {
        machine_id = machine,
      }), nil)
    end
    local stdout = M.decode_b64(result.stdout)
    local stderr = M.decode_b64(result.stderr)
    if #stdout + #stderr > max_output then
      return cb(E.new("output_too_large", string.format("%s on machine '%s' exceeded the %d byte output limit.", context, machine, max_output), {
        machine_id = machine,
        max_output_bytes = max_output,
      }), nil)
    end
    cb(nil, {
      code = result.code,
      signal = result.signal,
      stdout = stdout,
      stderr = stderr,
    })
  end)
end

function ProjectExec:resolve_local_common_dir(path, cb)
  local git_cmd = type(self.config.git_path) == "string" and self.config.git_path ~= "" and self.config.git_path or "git"
  self:run_local({ git_cmd, "-C", path, "rev-parse", "--git-common-dir" }, {
    context = "Resolving Git common directory",
    timeout_ms = self.timeout_ms,
    max_output_bytes = math.min(self.max_output_bytes, 64 * 1024),
  }, function(err, out)
    if err then
      if err.kind == "cli_missing" then
        return cb(E.copy(err, {
          hint = "Install Git and make sure it is on PATH.",
          path = path,
        }), nil)
      end
      return cb(err, nil)
    end
    if out.code ~= 0 then
      local stderr = U.trim(out.stderr) or ""
      local message = string.format("Project path is not a Git repository: %s", path)
      if stderr ~= "" then
        message = message .. " (" .. stderr .. ")"
      end
      return cb(E.new("not_git_repo", message, {
        path = path,
        exit_code = out.code,
        stderr = stderr,
      }), nil)
    end
    local raw
    for line in tostring(out.stdout or ""):gmatch("[^\r\n]+") do
      local trimmed = U.trim(line)
      if trimmed and trimmed ~= "" then
        raw = trimmed
      end
    end
    if not raw then
      return cb(E.new("invalid_output", "git did not return a common directory for: " .. path, { path = path }), nil)
    end
    local common = raw
    if common:sub(1, 1) ~= "/" then
      local base = path == "/" and "/" or M.strip_trailing_slashes(path)
      common = base .. "/" .. common
    end
    common = M.normalize_posix_path(common)
    local real = vim.uv.fs_realpath(common)
    if type(real) == "string" and real ~= "" then
      common = M.normalize_posix_path(real)
    end
    local stat = vim.uv.fs_stat(common)
    if not stat or stat.type ~= "directory" then
      return cb(E.new("not_git_repo", "Git common directory is not accessible: " .. common, {
        path = path,
        common_dir = common,
      }), nil)
    end
    cb(nil, common)
  end)
end

-- Run `git remote get-url origin` locally and derive owner/repo; failure is
-- non-fatal because gh itself still resolves the repository from cwd.
function ProjectExec:resolve_local_repo_slug(path, cb)
  local git_cmd = type(self.config.git_path) == "string" and self.config.git_path ~= "" and self.config.git_path or "git"
  self:run_local({ git_cmd, "-C", path, "remote", "get-url", "origin" }, {
    context = "Resolving Git remote",
    timeout_ms = math.min(self.timeout_ms, 5000),
    max_output_bytes = 64 * 1024,
  }, function(err, out)
    if err or not out or out.code ~= 0 then
      return cb(nil, nil)
    end
    local slug = M.github_slug_from_remote_url(out.stdout)
    cb(slug, nil)
  end)
end

-- Live non-finished terminals for a project/role label query, normalized as
-- raw terminal tables. Present labels must match exactly; compact rows from
-- this filtered query without labels are trusted like projects.workers.
function ProjectExec:list_labeled_terminals(project_id, role, cb)
  self.cli:json({
    "ls", "--json",
    "--label", "herdr.project=" .. project_id,
    "--label", "herdr.role=" .. role,
  }, function(err, result)
    if err then
      return cb(err, nil)
    end
    local terminals = Normalize.terminals_from_list(result)
    if not terminals then
      return cb(E.new("invalid_output", "hc ls returned malformed data (missing terminals list).", {}), nil)
    end
    local out = {}
    for _, raw in ipairs(terminals) do
      if type(raw) == "table" and (raw.state == nil or raw.state ~= "finished") then
        local labels = type(raw.labels) == "table" and raw.labels or nil
        local has_labels = labels ~= nil and next(labels) ~= nil
        local matches = not has_labels
          or (labels["herdr.project"] == project_id and labels["herdr.role"] == role)
        if matches then
          out[#out + 1] = raw
        end
      end
    end
    cb(nil, out, result)
  end)
end

function ProjectExec:get_terminal(address, cb)
  self.cli:json({ "get", address, "--json" }, function(err, result)
    if err then
      return cb(err, nil)
    end
    if type(result) == "table" and type(result.terminal) == "table" then
      result = result.terminal
    end
    if type(result) ~= "table" then
      return cb(E.new("invalid_output", "hc get returned malformed terminal data.", {
        address = address,
      }), nil)
    end
    cb(nil, result)
  end)
end

return M
