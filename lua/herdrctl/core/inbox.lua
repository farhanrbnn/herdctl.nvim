-- Inbox message parsing, revision tokens, marker-safe action wire format and
-- bounded filesystem/snapshot helpers.

local E = require("herdrctl.core.errors")
local U = require("herdrctl.core.util")

local M = {}

M.DEFAULT_MAX_MESSAGE_BYTES = 256 * 1024
M.DEFAULT_MAX_MESSAGES = 1000
M.DEFAULT_MAX_TOTAL_BYTES = 4 * 1024 * 1024
M.DEFAULT_MAX_NOTE_LENGTH = 4000

local URGENT_PRIORITIES = {
  urgent = true,
  critical = true,
  high = true,
}

local PLAN_ACTIONS = {
  approve = true,
  revise = true,
  reject = true,
}

local MESSAGE_ACTIONS = {
  reply = true,
}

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

function M.revision_token(content)
  return U.file_sha256(type(content) == "string" and content or "")
end

function M.is_urgent_priority(priority)
  if type(priority) ~= "string" then
    return false
  end
  return URGENT_PRIORITIES[priority:lower()] == true
end

function M.validate_id(value)
  if type(value) ~= "string" or value == "" then
    return nil, "message id must be a non-empty string"
  end
  if #value > 256 then
    return nil, "message id is too long"
  end
  if value == "." or value == ".." then
    return nil, "message id contains a path traversal segment"
  end
  if value:find("/", 1, true) or value:find("\\", 1, true) then
    return nil, "message id contains a path separator"
  end
  if value:find("%z") or value:find("[%c]") then
    return nil, "message id contains control characters"
  end
  return value, nil
end

function M.validate_wire_field(value, field, max_len)
  if type(value) ~= "string" or (U.trim(value) or "") == "" then
    return nil, field .. " must be a non-empty string"
  end
  if #value > (max_len or 256) then
    return nil, field .. " is too long"
  end
  if value:find("%z") or value:find("[%c]") then
    return nil, field .. " contains control characters"
  end
  return value, nil
end

function M.validate_manager_terminal(value)
  local valid, err = M.validate_wire_field(value, "managerTerminal", 256)
  if not valid then
    return nil, err
  end
  if value:find("[%s]") then
    return nil, "managerTerminal must not contain whitespace"
  end
  if value:sub(1, 1) == "-" then
    return nil, "managerTerminal must not start with '-'"
  end
  return value, nil
end

local function header_string(header, key, fallback)
  local value = header[key]
  if value == nil then
    return fallback, nil
  end
  if type(value) ~= "string" then
    return nil, string.format("HERDR_INBOX header field '%s' must be a string", key)
  end
  return value, nil
end

function M.parse_message(filename, content)
  content = type(content) == "string" and content or ""
  local first_line = content:match("^([^\r\n]*)") or ""
  first_line = first_line:gsub("^\239\187\191", "")
  if not first_line:find("HERDR_INBOX", 1, true) then
    return nil, nil
  end
  local json_text = first_line:match("^%s*<!%-%-%s*HERDR_INBOX%s+(.-)%s*%-%->%s*$")
  if not json_text then
    return nil, E.new("invalid_message", "Malformed HERDR_INBOX header in message file: " .. tostring(filename), {
      file = filename,
    })
  end
  local ok, header = pcall(vim.json.decode, json_text)
  if not ok or type(header) ~= "table" or header == vim.NIL then
    return nil, E.new("invalid_message", "Malformed HERDR_INBOX JSON header in message file: " .. tostring(filename), {
      file = filename,
    })
  end

  local id = header.id
  if id == nil then
    id = tostring(filename or ""):gsub("%.md$", "")
  end
  local valid_id, id_err = M.validate_id(id)
  if not valid_id then
    return nil, E.new("invalid_message", string.format("Invalid message id in %s: %s", tostring(filename), tostring(id_err)), {
      file = filename,
    })
  end

  local plan_id, plan_err = header_string(header, "planId", "")
  if not plan_id then
    return nil, E.new("invalid_message", tostring(plan_err) .. " (" .. tostring(filename) .. ")", { file = filename })
  end
  if plan_id:find("%z") or plan_id:find("[%c]") then
    return nil, E.new("invalid_message", "HERDR_INBOX planId contains control characters in " .. tostring(filename), {
      file = filename,
    })
  end

  local kind, kind_err = header_string(header, "kind", "message")
  if not kind then
    return nil, E.new("invalid_message", tostring(kind_err) .. " (" .. tostring(filename) .. ")", { file = filename })
  end
  kind = U.trim(kind) or ""
  if kind == "" then
    kind = "message"
  end

  local title, title_err = header_string(header, "title", id)
  if not title then
    return nil, E.new("invalid_message", tostring(title_err) .. " (" .. tostring(filename) .. ")", { file = filename })
  end
  if U.trim(title) == "" then
    title = id
  end

  local priority, priority_err = header_string(header, "priority", "normal")
  if not priority then
    return nil, E.new("invalid_message", tostring(priority_err) .. " (" .. tostring(filename) .. ")", { file = filename })
  end
  if U.trim(priority) == "" then
    priority = "normal"
  end

  local created_at, created_err = header_string(header, "createdAt", "")
  if not created_at then
    return nil, E.new("invalid_message", tostring(created_err) .. " (" .. tostring(filename) .. ")", { file = filename })
  end

  local manager_terminal, manager_err = header_string(header, "managerTerminal", "")
  if not manager_terminal then
    return nil, E.new("invalid_message", tostring(manager_err) .. " (" .. tostring(filename) .. ")", { file = filename })
  end
  if manager_terminal:find("%z") or manager_terminal:find("[%c]") then
    return nil, E.new("invalid_message", "HERDR_INBOX managerTerminal contains control characters in " .. tostring(filename), {
      file = filename,
    })
  end

  local revision_hint
  if type(header.revision) == "number" and header.revision > 0 then
    revision_hint = math.floor(header.revision)
  elseif type(header.revision) == "string" and header.revision:match("^%d+$") then
    revision_hint = tonumber(header.revision)
  end
  local supersedes
  if type(header.supersedes) == "string" and header.supersedes ~= "" then
    supersedes = header.supersedes
  end

  local newline = content:find("\n", 1, true)
  local rest = newline and content:sub(newline + 1) or ""
  rest = rest:gsub("\r\n", "\n"):gsub("\r", "\n")
  local body = U.trim(rest) or ""

  return {
    id = valid_id,
    planId = plan_id,
    kind = kind,
    title = title,
    priority = priority,
    createdAt = created_at,
    managerTerminal = manager_terminal,
    body = body,
    revision_token = M.revision_token(content),
    _filename = filename,
    _revision = revision_hint,
    _supersedes = supersedes,
  }, nil
end

function M.parse_messages(files)
  local messages = {}
  local by_id = {}
  for _, file in ipairs(type(files) == "table" and files or {}) do
    local message, err = M.parse_message(file.name, file.content)
    if err then
      return nil, nil, err
    end
    if message then
      if by_id[message.id] then
        return nil, nil, E.new("duplicate_message", "Duplicate inbox message id: " .. tostring(message.id), {
          id = message.id,
          file = file.name,
        })
      end
      by_id[message.id] = message
      messages[#messages + 1] = message
    end
  end
  return messages, by_id, nil
end

local function revision_number(message)
  if type(message._revision) == "number" then
    return message._revision
  end
  for _, value in ipairs({ tostring(message.id or ""), tostring(message._filename or ""):gsub("%.md$", "") }) do
    local number = value:match("[%-_]r(%d+)$") or value:match("[%-_]rev(%d+)$")
    if number then
      return tonumber(number)
    end
  end
  return nil
end

local function plan_is_newer(candidate, current)
  if candidate._supersedes == current.id then
    return true
  end
  if current._supersedes == candidate.id then
    return false
  end
  local cand_created = tostring(candidate.createdAt or "")
  local curr_created = tostring(current.createdAt or "")
  if cand_created ~= curr_created then
    if cand_created ~= "" and curr_created ~= "" then
      return cand_created > curr_created
    end
    return cand_created ~= ""
  end
  local cand_rev = revision_number(candidate)
  local curr_rev = revision_number(current)
  if cand_rev ~= nil and curr_rev ~= nil and cand_rev ~= curr_rev then
    return cand_rev > curr_rev
  end
  if cand_rev ~= nil and curr_rev == nil then
    return true
  end
  if cand_rev == nil and curr_rev ~= nil then
    return false
  end
  return tostring(candidate.id or "") > tostring(current.id or "")
end

function M.annotate_revisions(messages)
  local latest_plan = {}
  local explicit_superseded = {}
  for _, message in ipairs(messages or {}) do
    local is_plan = tostring(message.kind or ""):lower() == "plan"
    if is_plan and type(message.planId) == "string" and message.planId ~= "" then
      local current = latest_plan[message.planId]
      if not current or plan_is_newer(message, current) then
        latest_plan[message.planId] = message
      end
      if type(message._supersedes) == "string" and message._supersedes ~= "" then
        explicit_superseded[message._supersedes] = true
      end
    end
  end
  for _, message in ipairs(messages or {}) do
    local is_plan = tostring(message.kind or ""):lower() == "plan"
    if is_plan and type(message.planId) == "string" and message.planId ~= "" then
      message.superseded = latest_plan[message.planId] ~= message
        or explicit_superseded[message.id] == true
    else
      message.superseded = false
    end
  end
  return messages
end

function M.validate_action(kind, action, note)
  if type(action) ~= "string" or action == "" then
    return nil, nil, E.new("invalid_input", "action is required.", { field = "action" })
  end
  local is_plan = tostring(kind or ""):lower() == "plan"
  local allowed = is_plan and PLAN_ACTIONS or MESSAGE_ACTIONS
  if not allowed[action] then
    local names = is_plan and { "approve", "revise", "reject" } or { "reply" }
    return nil, nil, E.new("invalid_input", string.format("Action '%s' is not allowed for %s messages.", action, is_plan and "plan" or "non-plan"), {
      field = "action",
      action = action,
      allowed = names,
    })
  end
  if note ~= nil and type(note) ~= "string" then
    return nil, nil, E.new("invalid_input", "note must be a string.", { field = "note" })
  end
  local text = type(note) == "string" and note or ""
  if #text > M.DEFAULT_MAX_NOTE_LENGTH then
    return nil, nil, E.new("invalid_input", string.format("note is too long (maximum %d characters).", M.DEFAULT_MAX_NOTE_LENGTH), {
      field = "note",
    })
  end
  if text:find("%z") then
    return nil, nil, E.new("invalid_input", "note contains an invalid character.", { field = "note" })
  end
  local trimmed = U.trim(text) or ""
  if not is_plan and trimmed == "" then
    return nil, nil, E.new("invalid_input", "A non-empty note is required for reply actions.", { field = "note" })
  end
  return action, trimmed, nil
end

function M.build_wire(message, action, note)
  local wire = string.format("[HERDR INBOX ACTION] message=%s plan=%s action=%s",
    tostring(message.id or ""), tostring(message.planId or ""), tostring(action or ""))
  local trimmed = type(note) == "string" and (U.trim(note) or "") or ""
  if trimmed ~= "" then
    wire = wire .. "\nTech Lead note: " .. trimmed
  end
  return wire
end

function M.remote_snapshot_script()
  return [[
set -u
path=$1
max_messages=$2
max_message_bytes=$3
max_total_bytes=$4
emit_error() {
  detail=$(printf '%s' "$2" | base64 | tr -d '\r\n')
  printf 'ERROR\t%s\t%s\n' "$1" "$detail"
  exit 0
}
[ -d "$path" ] || emit_error "not_directory" "$path"
common=$(cd "$path" 2>/dev/null && git rev-parse --git-common-dir 2>/dev/null) || emit_error "not_git_repo" "$path"
case "$common" in
  /*) ;;
  *) common="$path/$common" ;;
esac
common=$(cd "$common" 2>/dev/null && pwd -P) || emit_error "not_git_repo" "$path"
printf 'REPO\t%s\n' "$(printf '%s' "$common" | base64 | tr -d '\r\n')"
inbox="$common/herdr-inbox"
if [ -L "$inbox" ]; then emit_error "symlink" "herdr-inbox"; fi
if [ ! -e "$inbox" ]; then exit 0; fi
if [ ! -d "$inbox" ]; then emit_error "not_directory" "$inbox"; fi
count=0
total=0
for f in "$inbox"/*.md; do
  [ -e "$f" ] || [ -L "$f" ] || continue
  if [ -L "$f" ]; then emit_error "symlink" "${f##*/}"; fi
  if [ ! -f "$f" ]; then emit_error "not_regular" "${f##*/}"; fi
  size=$(wc -c < "$f" | tr -d ' ')
  if [ "$size" -gt "$max_message_bytes" ]; then emit_error "too_large" "${f##*/}"; fi
  count=$((count + 1))
  if [ "$count" -gt "$max_messages" ]; then emit_error "too_large" "message count"; fi
  total=$((total + size))
  if [ "$total" -gt "$max_total_bytes" ]; then emit_error "too_large" "total bytes"; fi
  name=$(printf '%s' "${f##*/}" | base64 | tr -d '\r\n')
  content=$(base64 < "$f" | tr -d '\r\n')
  printf 'MSG\t%s\t%s\n' "$name" "$content"
done
exit 0
]]
end

local function remote_error(error_type, detail)
  if error_type == "symlink" then
    return E.new("unsafe_path", "Inbox rejects symlinks: " .. tostring(detail), {
      reason = "symlink",
      path = detail,
    })
  elseif error_type == "too_large" then
    return E.new("output_too_large", "Inbox exceeds configured read limits: " .. tostring(detail), {
      reason = "too_large",
      detail = detail,
    })
  elseif error_type == "not_git_repo" then
    return E.new("not_git_repo", "Project path is not a Git repository: " .. tostring(detail), {
      path = detail,
    })
  elseif error_type == "not_directory" or error_type == "not_regular" then
    return E.new("invalid_inbox", "Inbox path is not a readable directory or regular file: " .. tostring(detail), {
      reason = error_type,
      path = detail,
    })
  end
  return E.new("invalid_output", "Remote inbox scan failed: " .. tostring(error_type) .. " " .. tostring(detail), {
    reason = error_type,
    detail = detail,
  })
end

function M.parse_snapshot_output(stdout)
  local common_dir
  local files = {}
  for raw_line in tostring(stdout or ""):gmatch("[^\n]+") do
    local line = raw_line:gsub("\r$", "")
    if line:sub(1, 5) == "REPO\t" then
      common_dir = decode_b64(line:sub(6))
    elseif line:sub(1, 4) == "MSG\t" then
      local encoded_name, encoded_content = line:sub(5):match("^([^\t]*)\t?(.*)$")
      if not encoded_name then
        return nil, E.new("invalid_output", "Remote inbox snapshot contains a malformed message line.")
      end
      files[#files + 1] = {
        name = decode_b64(encoded_name),
        content = decode_b64(encoded_content or ""),
      }
    elseif line:sub(1, 6) == "ERROR\t" then
      local error_type, encoded_detail = line:sub(7):match("^([^\t]*)\t?(.*)$")
      return nil, remote_error(error_type, decode_b64(encoded_detail or ""))
    elseif U.trim(line) ~= "" then
      return nil, E.new("invalid_output", "Remote inbox snapshot contains an unexpected line.")
    end
  end
  if type(common_dir) ~= "string" or common_dir == "" then
    return nil, E.new("invalid_output", "Remote inbox snapshot is missing the Git common directory.")
  end
  return {
    common_dir = common_dir,
    files = files,
  }, nil
end

local function limits(opts)
  opts = type(opts) == "table" and opts or {}
  local max_messages = type(opts.max_messages) == "number" and opts.max_messages > 0
    and math.floor(opts.max_messages) or M.DEFAULT_MAX_MESSAGES
  local max_message_bytes = type(opts.max_message_bytes) == "number" and opts.max_message_bytes > 0
    and math.floor(opts.max_message_bytes) or M.DEFAULT_MAX_MESSAGE_BYTES
  local max_total_bytes = type(opts.max_total_bytes) == "number" and opts.max_total_bytes > 0
    and math.floor(opts.max_total_bytes) or M.DEFAULT_MAX_TOTAL_BYTES
  return max_messages, max_message_bytes, max_total_bytes
end

function M.snapshot_limits(opts)
  return limits(opts)
end

local function fs_error(message, path, cause)
  return E.new("storage_error", message, {
    path = path,
    cause = cause and tostring(cause) or nil,
  })
end

local function is_enoent(err)
  local text = tostring(err or ""):lower()
  return text:find("enoent", 1, true) ~= nil or text:find("no such file", 1, true) ~= nil
end

function M.read_local_inbox(common_dir, opts)
  local max_messages, max_message_bytes, max_total_bytes = limits(opts)
  local inbox_dir = tostring(common_dir or "") .. "/herdr-inbox"
  local dir_stat, stat_err = vim.uv.fs_lstat(inbox_dir)
  if not dir_stat then
    if is_enoent(stat_err) then
      return {}, nil
    end
    return nil, fs_error("Failed to inspect inbox directory: " .. inbox_dir, inbox_dir, stat_err)
  end
  if dir_stat.type == "link" then
    return nil, E.new("unsafe_path", "Inbox directory must not be a symlink: " .. inbox_dir, {
      path = inbox_dir,
      reason = "symlink",
    })
  end
  if dir_stat.type ~= "directory" then
    return nil, E.new("invalid_inbox", "Inbox path is not a directory: " .. inbox_dir, {
      path = inbox_dir,
    })
  end

  local handle, scan_err = vim.uv.fs_scandir(inbox_dir)
  if not handle then
    return nil, fs_error("Failed to read inbox directory: " .. inbox_dir, inbox_dir, scan_err)
  end
  local names = {}
  local entry_count = 0
  local max_entries = math.max(1000, max_messages * 4)
  while true do
    local name = vim.uv.fs_scandir_next(handle)
    if not name then
      break
    end
    entry_count = entry_count + 1
    if entry_count > max_entries then
      return nil, E.new("output_too_large", "Inbox directory contains too many entries.", {
        max_entries = max_entries,
        path = inbox_dir,
      })
    end
    names[#names + 1] = name
  end
  table.sort(names)

  local files = {}
  local total_bytes = 0
  for _, name in ipairs(names) do
    local path = inbox_dir .. "/" .. name
    local stat, lstat_err = vim.uv.fs_lstat(path)
    if not stat then
      return nil, fs_error("Failed to inspect inbox entry: " .. path, path, lstat_err)
    end
    if stat.type == "link" then
      return nil, E.new("unsafe_path", "Inbox rejects symlinks: " .. name, {
        path = path,
        file = name,
        reason = "symlink",
      })
    end
    if name:sub(-3) == ".md" then
      if stat.type ~= "file" then
        return nil, E.new("invalid_inbox", "Inbox message is not a regular file: " .. name, {
          path = path,
          file = name,
        })
      end
      local size = type(stat.size) == "number" and stat.size or 0
      if size > max_message_bytes then
        return nil, E.new("output_too_large", string.format("Inbox message '%s' exceeds the %d byte read limit.", name, max_message_bytes), {
          file = name,
          max_message_bytes = max_message_bytes,
        })
      end
      if #files + 1 > max_messages then
        return nil, E.new("output_too_large", string.format("Inbox message count exceeds the limit of %d.", max_messages), {
          max_messages = max_messages,
        })
      end
      total_bytes = total_bytes + size
      if total_bytes > max_total_bytes then
        return nil, E.new("output_too_large", string.format("Inbox total size exceeds the %d byte read limit.", max_total_bytes), {
          max_total_bytes = max_total_bytes,
        })
      end
      local fd, open_err = vim.uv.fs_open(path, "r", 0)
      if not fd then
        return nil, fs_error("Failed to open inbox message: " .. path, path, open_err)
      end
      local fstat, fstat_err = vim.uv.fs_fstat(fd)
      if not fstat then
        pcall(vim.uv.fs_close, fd)
        return nil, fs_error("Failed to stat inbox message: " .. path, path, fstat_err)
      end
      if fstat.type ~= "file" then
        pcall(vim.uv.fs_close, fd)
        return nil, E.new("invalid_inbox", "Inbox message is not a regular file: " .. name, {
          path = path,
          file = name,
        })
      end
      local content, read_err
      if size > 0 then
        content, read_err = vim.uv.fs_read(fd, size, 0)
      else
        content = ""
      end
      pcall(vim.uv.fs_close, fd)
      if content == nil then
        return nil, fs_error("Failed to read inbox message: " .. path, path, read_err)
      end
      if type(content) ~= "string" then
        return nil, fs_error("Inbox read returned non-string data: " .. path, path)
      end
      if #content > max_message_bytes then
        return nil, E.new("output_too_large", string.format("Inbox message '%s' exceeds the %d byte read limit.", name, max_message_bytes), {
          file = name,
          max_message_bytes = max_message_bytes,
        })
      end
      files[#files + 1] = { name = name, content = content }
    end
  end
  return files, nil
end

return M
