-- Small shared helpers for async services and JSON-like data.

local E = require("herdrctl.core.errors")

local M = {}

function M.trim(value)
  if type(value) ~= "string" then
    return nil
  end
  return (value:match("^%s*(.-)%s*$"))
end

function M.is_nonempty_string(value)
  return type(value) == "string" and value:match("^%s*$") == nil
end

function M.normalize_args(input, cb)
  if type(input) == "function" then
    return {}, input
  end
  if input == nil then
    return {}, cb
  end
  return input, cb
end

function M.deliver(cb, err, result)
  vim.schedule(function()
    if type(cb) == "function" then
      cb(err, result)
    end
  end)
end

function M.once(cb)
  local called = false
  return function(err, result)
    if called then
      return
    end
    called = true
    M.deliver(cb, err, result)
  end
end

-- Run fn on the main loop asynchronously. Unexpected Lua errors become a
-- normalized internal_error instead of escaping into the event loop.
function M.spawn(fn, on_error)
  vim.schedule(function()
    local ok, err = xpcall(fn, debug.traceback)
    if not ok and type(on_error) == "function" then
      on_error(E.new("internal_error", tostring(err)))
    end
  end)
end

function M.iso8601(epoch)
  return os.date("!%Y-%m-%dT%H:%M:%SZ", epoch or os.time())
end

function M.sanitize_name(text, max_len, fallback)
  local value = type(text) == "string" and text or ""
  value = value:lower():gsub("[^a-z0-9_-]+", "-")
  value = value:gsub("-+", "-"):gsub("^[%-_]+", ""):gsub("[%-_]+$", "")
  if value == "" then
    value = fallback or "herdr"
  end
  max_len = max_len or 32
  if #value > max_len then
    value = value:sub(1, max_len):gsub("[%-_]+$", "")
    if value == "" then
      value = (fallback or "herdr"):sub(1, max_len)
    end
  end
  return value
end

local token_counter = 0
function M.short_token(length)
  token_counter = token_counter + 1
  local seed = string.format("%s:%d:%d", tostring(vim.uv.hrtime()), vim.fn.getpid(), token_counter)
  local ok, digest = pcall(vim.fn.sha256, seed)
  if not ok or type(digest) ~= "string" then
    digest = string.format("%016x", math.floor(vim.uv.hrtime()) % 0xffffffffffffffff)
  end
  length = length or 6
  return digest:sub(1, length)
end

function M.shlex_join(argv)
  local escaped = {}
  for i, arg in ipairs(argv) do
    local text = tostring(arg)
    if text:match("^[%w%._/:=@+%-]+$") then
      escaped[i] = text
    else
      escaped[i] = vim.fn.shellescape(text)
    end
  end
  return table.concat(escaped, " ")
end

function M.command_string(argv)
  if type(argv) ~= "table" or #argv == 0 then
    return ""
  end
  return M.shlex_join(argv)
end

function M.file_sha256(text)
  local ok, digest = pcall(vim.fn.sha256, text)
  if ok and type(digest) == "string" then
    return digest
  end
  return string.format("%016x%016x", math.floor(vim.uv.hrtime()), os.time())
end

function M.normalize_labels(labels)
  local out = {}
  if type(labels) == "table" then
    for k, v in pairs(labels) do
      if type(k) == "string" and v ~= nil then
        out[k] = tostring(v)
      end
    end
  end
  return out
end

return M
