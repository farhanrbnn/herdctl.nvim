-- Atomic local JSON storage.
-- Writes go to a unique temporary file in the destination directory, are
-- flushed with fsync, then renamed into place. Readers never see partial JSON.

local E = require("herdrctl.core.errors")
local json = require("herdrctl.core.json")
local U = require("herdrctl.core.util")

local M = {}
local Storage = {}
Storage.__index = Storage

local write_counter = 0

local function default_data(value)
  if type(value) == "function" then
    return value()
  elseif value ~= nil then
    return vim.deepcopy(value)
  end
  return nil
end

function M.default_dir(opts)
  opts = opts or {}
  return opts.data_dir or os.getenv("HERDRCTL_DATA_DIR") or (vim.fn.stdpath("data") .. "/herdrctl")
end

function M.default_projects_path(opts)
  opts = opts or {}
  return opts.projects_path or (M.default_dir(opts) .. "/projects.json")
end

function M.default_machines_path(opts)
  opts = opts or {}
  return opts.machines_path or (M.default_dir(opts) .. "/machines.json")
end

function M.default_inbox_state_path(opts)
  opts = opts or {}
  return opts.inbox_state_path or (M.default_dir(opts) .. "/inbox-state.json")
end

function M.new(opts)
  opts = opts or {}
  local self = setmetatable({}, Storage)
  self.path = opts.path or M.default_projects_path(opts)
  self.fs = opts.fs or vim.uv
  return self
end

local function io_error(kind, message, path, cause)
  return E.new(kind, message, { path = path, cause = cause and tostring(cause) or nil })
end

local function ensure_parent_dir(path, fs)
  local dir = vim.fn.fnamemodify(path, ":h")
  if dir == "" or dir == "." then
    return true, nil
  end
  local existed = fs.fs_stat(dir)
  if not existed then
    local ok, mkdir_err = pcall(vim.fn.mkdir, dir, "p")
    if not ok or vim.fn.isdirectory(dir) ~= 1 then
      return nil, io_error("storage_error", "Failed to create storage directory: " .. dir .. " (" .. tostring(mkdir_err or "unknown error") .. ")", path)
    end
  elseif existed.type ~= "directory" then
    return nil, io_error("storage_error", "Storage parent path is not a directory: " .. dir, path)
  end
  return true, nil
end

local function fsync_dir(fs, path)
  local dir = vim.fn.fnamemodify(path, ":h")
  if dir == "" or dir == "." then
    return
  end
  local dfd = fs.fs_open(dir, "r", 0)
  if dfd then
    pcall(fs.fs_fsync, dfd)
    pcall(fs.fs_close, dfd)
  end
end

local function write_all(fs, fd, content, offset)
  offset = offset or 0
  local total = #content
  while offset < total do
    local chunk = content:sub(offset + 1)
    local written, write_err = fs.fs_write(fd, chunk, offset)
    if not written or written <= 0 then
      return nil, write_err
    end
    offset = offset + written
  end
  return true, nil
end

-- Atomically create a new durable JSON file (O_CREAT|O_EXCL) without
-- replacing an existing file. Returns nil with kind 'state_exists' when the
-- path already exists.
function M.create_exclusive(path, value, opts)
  opts = type(opts) == "table" and opts or {}
  local fs = opts.fs or vim.uv
  local mode = opts.mode or 384
  local encoded, encode_err = json.encode(value)
  if not encoded then
    return nil, io_error("storage_error", "Failed to encode state data: " .. tostring(encode_err), path)
  end
  local ready, parent_err = ensure_parent_dir(path, fs)
  if not ready then
    return nil, parent_err
  end
  local fd, open_err, err_name = fs.fs_open(path, "wx", mode)
  if not fd then
    local reason = tostring(open_err or "")
    local exists = err_name == "EEXIST"
      or reason:find("EEXIST", 1, true) ~= nil
      or reason:lower():find("file exists", 1, true) ~= nil
    local err = io_error(
      exists and "state_exists" or "storage_error",
      exists and ("State file already exists: " .. path) or ("Failed to create state file: " .. path .. " (" .. reason .. ")"),
      path,
      open_err
    )
    err.exists = exists
    return nil, err
  end
  local function cleanup()
    pcall(fs.fs_close, fd)
    pcall(fs.fs_unlink, path)
  end
  local wrote, write_err = write_all(fs, fd, encoded, 0)
  if not wrote then
    cleanup()
    return nil, io_error("storage_error", "Failed to write state file: " .. path, path, write_err)
  end
  local sync_ok, sync_err = fs.fs_fsync(fd)
  if not sync_ok then
    cleanup()
    return nil, io_error("storage_error", "Failed to fsync state file: " .. path, path, sync_err)
  end
  local close_ok, close_err = fs.fs_close(fd)
  if close_ok == nil then
    pcall(fs.fs_unlink, path)
    return nil, io_error("storage_error", "Failed to close state file: " .. path, path, close_err)
  end
  fsync_dir(fs, path)
  return true, nil
end

-- Acquire a cross-process lock file atomically with retry and stale-owner
-- recovery. Calls cb(err, release). Failure is fail-closed; release is
-- idempotent and verifies ownership token before removing the lock.
function M.acquire_lock(lock_path, opts, cb)
  opts = type(opts) == "table" and opts or {}
  local fs = opts.fs or vim.uv
  local timeout_ms = type(opts.timeout_ms) == "number" and opts.timeout_ms > 0 and opts.timeout_ms or 3000
  local stale_ms = type(opts.stale_ms) == "number" and opts.stale_ms > 0 and opts.stale_ms or 5000
  local retry_ms = type(opts.retry_ms) == "number" and opts.retry_ms > 0 and opts.retry_ms or 10
  local cb_fn = type(cb) == "function" and cb or function() end
  local token = U.short_token(16)
  local done = false
  local started_ms = vim.uv.hrtime()

  local function finish(err, release)
    if done then
      return
    end
    done = true
    cb_fn(err, release)
  end

  local ready, parent_err = ensure_parent_dir(lock_path, fs)
  if not ready then
    vim.schedule(function()
      finish(parent_err, nil)
    end)
    return
  end

  local function read_lock_meta()
    local fd = fs.fs_open(lock_path, "r", 0)
    if not fd then
      return nil
    end
    local stat = fs.fs_fstat(fd)
    local content = ""
    if stat and type(stat.size) == "number" and stat.size > 0 and stat.size <= 4096 then
      content = fs.fs_read(fd, stat.size, 0) or ""
    end
    pcall(fs.fs_close, fd)
    local ok, data = pcall(vim.json.decode, content)
    if ok and type(data) == "table" then
      return data
    end
    return nil
  end

  local function pid_alive(pid)
    if type(pid) ~= "number" or pid <= 0 then
      return false
    end
    local ok = vim.uv.kill(pid, 0)
    return ok ~= nil
  end

  local function release()
    local meta = read_lock_meta()
    if meta == nil or meta.token == token then
      pcall(fs.fs_unlink, lock_path)
    end
  end

  local function try_acquire()
    if done then
      return
    end
    local fd, open_err, err_name = fs.fs_open(lock_path, "wx", 384)
    if fd then
      local meta = json.encode({
        pid = vim.fn.getpid(),
        token = token,
        created_at = U.iso8601(),
      })
      local wrote, write_err = write_all(fs, fd, meta, 0)
      if not wrote then
        pcall(fs.fs_close, fd)
        pcall(fs.fs_unlink, lock_path)
        return finish(io_error("storage_error", "Failed to write state lock: " .. lock_path, lock_path, write_err), nil)
      end
      local sync_ok, sync_err = fs.fs_fsync(fd)
      if not sync_ok then
        pcall(fs.fs_close, fd)
        pcall(fs.fs_unlink, lock_path)
        return finish(io_error("storage_error", "Failed to fsync state lock: " .. lock_path, lock_path, sync_err), nil)
      end
      local close_ok, close_err = fs.fs_close(fd)
      if close_ok == nil then
        pcall(fs.fs_unlink, lock_path)
        return finish(io_error("storage_error", "Failed to close state lock: " .. lock_path, lock_path, close_err), nil)
      end
      fsync_dir(fs, lock_path)
      local released = false
      local function release_once()
        if released then
          return
        end
        released = true
        release()
      end
      return finish(nil, release_once)
    end

    local reason = tostring(open_err or "")
    local exists = err_name == "EEXIST"
      or reason:find("EEXIST", 1, true) ~= nil
      or reason:lower():find("file exists", 1, true) ~= nil
    if not exists then
      return finish(io_error("storage_error", "Failed to acquire state lock: " .. lock_path .. " (" .. reason .. ")", lock_path, open_err), nil)
    end

    local stat = fs.fs_stat(lock_path)
    if not stat then
      return try_acquire()
    end
    local mtime_sec = type(stat.mtime) == "table" and stat.mtime.sec or (type(stat.mtime) == "number" and stat.mtime or 0)
    local age_ms = math.max(0, (os.time() - mtime_sec) * 1000)
    local meta = read_lock_meta()
    local stale = false
    if meta ~= nil and type(meta.pid) == "number" then
      stale = not pid_alive(meta.pid)
    elseif age_ms >= stale_ms then
      stale = true
    end
    if age_ms >= stale_ms then
      stale = true
    end
    if stale then
      pcall(fs.fs_unlink, lock_path)
      return try_acquire()
    end
    local elapsed_ms = (vim.uv.hrtime() - started_ms) / 1e6
    if elapsed_ms >= timeout_ms then
      return finish(io_error("storage_error", "Could not secure inbox state lock: " .. lock_path, lock_path), nil)
    end
    vim.defer_fn(try_acquire, retry_ms)
  end

  try_acquire()
end

function Storage:load(default)
  local fs = self.fs
  local fd, open_err = fs.fs_open(self.path, "r", 438)
  if not fd then
    local reason = tostring(open_err or "")
    if reason:match("ENOENT") or reason:lower():find("no such file", 1, true) then
      return default_data(default), nil
    end
    return nil, io_error("storage_error", "Failed to open storage file: " .. self.path .. " (" .. reason .. ")", self.path, open_err)
  end
  local stat, stat_err = fs.fs_fstat(fd)
  if not stat then
    pcall(fs.fs_close, fd)
    return nil, io_error("storage_error", "Failed to stat storage file: " .. self.path, self.path, stat_err)
  end
  local content, read_err
  if type(stat.size) == "number" and stat.size > 0 then
    content, read_err = fs.fs_read(fd, stat.size, 0)
  else
    content = ""
  end
  pcall(fs.fs_close, fd)
  if content == nil then
    return nil, io_error("storage_error", "Failed to read storage file: " .. self.path, self.path, read_err)
  end
  if type(content) ~= "string" then
    return nil, io_error("storage_error", "Storage read returned non-string data: " .. self.path, self.path)
  end
  local value, decode_err = json.decode(content)
  if value == nil then
    return nil, io_error("storage_corrupt", "Storage file is not valid JSON: " .. self.path .. " (" .. tostring(decode_err) .. ")", self.path)
  end
  if type(value) ~= "table" then
    return nil, io_error("storage_corrupt", "Storage file must contain a JSON object: " .. self.path, self.path)
  end
  return value, nil
end

function Storage:save(value)
  local fs = self.fs
  local encoded, encode_err = json.encode(value)
  if not encoded then
    return nil, io_error("storage_error", "Failed to encode storage data: " .. tostring(encode_err), self.path)
  end

  local dir = vim.fn.fnamemodify(self.path, ":h")
  if dir ~= "" and dir ~= "." then
    local existed = fs.fs_stat(dir)
    if not existed then
      local ok, mkdir_err = pcall(vim.fn.mkdir, dir, "p")
      if not ok or vim.fn.isdirectory(dir) ~= 1 then
        return nil, io_error("storage_error", "Failed to create storage directory: " .. dir .. " (" .. tostring(mkdir_err or "unknown error") .. ")", self.path)
      end
    elseif existed.type ~= "directory" then
      return nil, io_error("storage_error", "Storage parent path is not a directory: " .. dir, self.path)
    end
  end

  write_counter = write_counter + 1
  local tmp = string.format("%s.tmp.%d.%d.%d", self.path, vim.fn.getpid(), write_counter, math.floor(vim.uv.hrtime()))
  local fd, open_err = fs.fs_open(tmp, "w", 384) -- 0600
  if not fd then
    return nil, io_error("storage_error", "Failed to create temporary storage file: " .. tmp .. " (" .. tostring(open_err) .. ")", self.path, open_err)
  end

  local function cleanup_fd()
    pcall(fs.fs_close, fd)
  end
  local function fail(message, cause)
    cleanup_fd()
    pcall(fs.fs_unlink, tmp)
    return nil, io_error("storage_error", message, self.path, cause)
  end

  local offset = 0
  local total = #encoded
  while offset < total do
    local chunk = encoded:sub(offset + 1)
    local written, write_err = fs.fs_write(fd, chunk, offset)
    if not written or written <= 0 then
      return fail("Failed to write temporary storage file: " .. tmp, write_err)
    end
    offset = offset + written
  end

  local sync_ok, sync_err = fs.fs_fsync(fd)
  if not sync_ok then
    return fail("Failed to fsync temporary storage file: " .. tmp, sync_err)
  end
  local close_ok, close_err = fs.fs_close(fd)
  if close_ok == nil then
    pcall(fs.fs_unlink, tmp)
    return nil, io_error("storage_error", "Failed to close temporary storage file: " .. tmp, self.path, close_err)
  end

  local renamed, rename_err = fs.fs_rename(tmp, self.path)
  if not renamed then
    pcall(fs.fs_unlink, tmp)
    return nil, io_error("storage_error", "Failed to atomically replace storage file: " .. self.path .. " (" .. tostring(rename_err) .. ")", self.path, rename_err)
  end

  -- Best-effort directory fsync so the rename itself is durable.
  if dir ~= "" and dir ~= "." then
    local dfd = fs.fs_open(dir, "r", 0)
    if dfd then
      pcall(fs.fs_fsync, dfd)
      pcall(fs.fs_close, dfd)
    end
  end
  return true, nil
end

return M
