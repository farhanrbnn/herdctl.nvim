-- Normalized errors shared by the Herdr CLI adapter and services.
-- Every error exposed to callers is a plain Lua table with at least
-- `kind` and `message` string fields.

local M = {}

local function copy_extra(target, extra)
  if type(extra) ~= "table" then
    return target
  end
  for k, v in pairs(extra) do
    if k ~= "kind" and k ~= "message" then
      target[k] = v
    end
  end
  return target
end

function M.new(kind, message, extra)
  local err = {
    kind = type(kind) == "string" and kind ~= "" and kind or "error",
    message = type(message) == "string" and message ~= "" and message or tostring(kind or "Unknown error"),
  }
  return copy_extra(err, extra)
end

function M.is_error(value)
  return type(value) == "table"
    and type(value.kind) == "string"
    and type(value.message) == "string"
end

function M.copy(err, extra)
  local out = {}
  if type(err) == "table" then
    for k, v in pairs(err) do
      out[k] = v
    end
  end
  return copy_extra(out, extra)
end

function M.format(err)
  if type(err) ~= "table" then
    return tostring(err)
  end
  local text = tostring(err.message or err.kind or "Unknown error")
  if type(err.hint) == "string" and err.hint ~= "" then
    text = text .. " Hint: " .. err.hint
  end
  return text
end

local function try_hc_payload(text)
  if type(text) ~= "string" then
    return nil
  end
  local trimmed = text:match("^%s*(.-)%s*$")
  if not trimmed or trimmed == "" then
    return nil
  end
  local ok, value = pcall(vim.json.decode, trimmed, { luanil = { object = true, array = true } })
  if not ok or type(value) ~= "table" then
    return nil
  end
  local payload = type(value.error) == "table" and value.error or value
  if type(payload) ~= "table" then
    return nil
  end
  if type(payload.kind) ~= "string" and type(payload.message) ~= "string" then
    return nil
  end
  return {
    kind = type(payload.kind) == "string" and payload.kind or nil,
    message = type(payload.message) == "string" and payload.message or nil,
    hint = type(payload.hint) == "string" and payload.hint or nil,
  }
end

-- Parse the structured error hc writes to stderr (or any line of it).
-- Returns {kind?, message?, hint?} or nil.
function M.parse_hc_error(text)
  if type(text) ~= "string" then
    return nil
  end
  local direct = try_hc_payload(text)
  if direct then
    return direct
  end
  for line in text:gmatch("[^\r\n]+") do
    local parsed = try_hc_payload(line)
    if parsed then
      return parsed
    end
  end
  return nil
end

local AUTH_PATTERNS = {
  "needs_login",
  "needs login",
  "password",
  "passphrase",
  "host key",
  "verification failed",
  "permission denied",
  "authentication",
  "auth failed",
  "needs a terminal",
  "logging in needs a terminal",
  "interactive login",
}

function M.is_interactive_auth_error(err)
  if type(err) ~= "table" then
    return false
  end
  if err.kind == "needs_login" then
    return true
  end
  local parts = {
    type(err.kind) == "string" and err.kind or "",
    type(err.message) == "string" and err.message or "",
    type(err.hint) == "string" and err.hint or "",
  }
  local haystack = table.concat(parts, " "):lower()
  for _, needle in ipairs(AUTH_PATTERNS) do
    if haystack:find(needle, 1, true) then
      return true
    end
  end
  return false
end

-- Convert an authentication/interactive failure into an actionable error
-- that tells the user which command to run in an interactive terminal.
function M.interactive(err, info)
  info = type(info) == "table" and info or {}
  local message = type(info.message) == "string" and info.message
    or "Interactive SSH authentication is required before this machine can be used."
  if type(err) == "table" and type(err.message) == "string" and info.include_original_message then
    message = message .. " " .. err.message
  end
  local out = {
    kind = "needs_login",
    message = message,
    hint = type(info.hint) == "string" and info.hint
      or "Run the interactive command in a terminal, finish SSH login, then retry.",
    needs_terminal = true,
  }
  if type(err) == "table" then
    out.exit_code = err.exit_code
    out.stderr = err.stderr
    out.cause_kind = err.kind
  end
  if type(info.interactive) == "table" then
    out.interactive = info.interactive
    if type(info.interactive.command) == "string" then
      out.interactive_command = info.interactive.command
    end
  end
  return out
end

return M
