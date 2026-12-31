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
