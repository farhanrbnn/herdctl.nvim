-- Model catalog discovery helpers for coding agents.
-- Pure parsing/normalization; no credential access, network calls or inference.

local E = require("herdrctl.core.errors")
local json = require("herdrctl.core.json")
local U = require("herdrctl.core.util")

local M = {}

M.DEFAULT_MAX_OUTPUT_BYTES = 2 * 1024 * 1024
M.DEFAULT_MAX_MODELS = 5000

local MAX_ID_LENGTH = 256
local MAX_LABEL_LENGTH = 512

local function max_models_from(opts)
  if type(opts) == "table" and type(opts.max_models) == "number" and opts.max_models > 0 then
    return math.floor(opts.max_models)
  end
  return M.DEFAULT_MAX_MODELS
end

function M.source_for(candidate)
  if type(candidate) ~= "table" then
    return nil
  end
  for _, key in ipairs({ candidate.id, candidate.kind }) do
    if type(key) == "string" then
      local lower = key:lower()
      if lower == "opencode" then
        return "opencode"
      elseif lower == "codex" then
        return "codex"
      elseif lower == "agy" or lower == "antigravity" then
        return "agy"
      end
    end
  end
  local command = candidate.command or candidate.executable
  if type(command) == "string" then
    local base = command:match("([^/\\]+)$") or command
    base = base:lower()
    if base == "opencode" then
      return "opencode"
    elseif base == "codex" then
      return "codex"
    elseif base == "agy" or base == "antigravity" then
      return "agy"
    end
  end
  return nil
end

function M.args_for(source)
  if source == "opencode" then
    return { "models" }
  elseif source == "codex" then
    -- --bundled avoids catalog refresh/network/auth access.
    return { "debug", "models", "--bundled" }
  elseif source == "agy" then
    return { "models" }
  end
  return nil
end

local function shape_ok_id(value)
  return type(value) == "string"
    and value ~= ""
    and #value <= MAX_ID_LENGTH
    and value:find("[%c%s]") == nil
    and value:find("%w") ~= nil
end

local function validate_id(value)
  if type(value) ~= "string" then
    return nil, "model id must be a string"
  end
  if value == "" then
    return nil, "model id is empty"
  end
  if #value > MAX_ID_LENGTH then
    return nil, "model id is too long"
  end
  if value:find("[%c%s]") then
    return nil, "model id contains whitespace or control characters"
  end
  if value:find("%w") == nil then
    return nil, "model id must contain letters or digits"
  end
  return value, nil
end

local function normalize_label(label, fallback)
  if label == nil then
    return fallback, nil
  end
  if type(label) ~= "string" then
    return nil, "label must be a string"
  end
  local text = U.trim(label) or ""
  if text == "" then
    return fallback, nil
  end
  if #text > MAX_LABEL_LENGTH then
    return nil, "label is too long"
  end
  if text:find("%c") then
    return nil, "label contains control characters"
  end
  return text, nil
end

local function parse_error(source, message, extra)
  local info = { source = source }
  if type(extra) == "table" then
    for k, v in pairs(extra) do
      info[k] = v
    end
  end
  return nil, E.new("invalid_output", string.format("%s model listing output is malformed: %s", tostring(source), tostring(message)), info)
end

local function append_model(out, seen, id, label, max_models, source)
  if seen[id] then
    return true, nil
  end
  if #out >= max_models then
    return parse_error(source, string.format("too many models (limit %d)", max_models), {
      model_id = id,
    })
  end
  seen[id] = true
  out[#out + 1] = { id = id, label = label or id }
  return true, nil
end

function M.normalize_configured(raw, opts)
  if type(raw) ~= "table" then
    return nil, E.new("invalid_input", "Configured models must be a list.", { field = "models" })
  end
  for key in pairs(raw) do
    if type(key) ~= "number" then
      return nil, E.new("invalid_input", "Configured models must be a list of model entries.", { field = "models" })
    end
  end
  local max_models = max_models_from(opts)
  local out = {}
  local seen = {}
  local index = 0
  for _, item in ipairs(raw) do
    index = index + 1
    local raw_id
    local raw_label
    if type(item) == "string" then
      raw_id = item
      raw_label = item
    elseif type(item) == "table" then
      raw_id = item.id
      if raw_id == nil then
        raw_id = item.model
      end
      if raw_id == nil then
        raw_id = item.slug
      end
      raw_label = item.label
      if raw_label == nil then
        raw_label = item.name
      end
    else
      return nil, E.new("invalid_input", string.format("Configured model entry #%d must be a string or table.", index), {
        field = "models",
        index = index,
      })
    end
    local id, id_err = validate_id(raw_id)
    if not id then
      return nil, E.new("invalid_input", string.format("Configured model entry #%d is malformed: %s", index, id_err), {
        field = "models",
        index = index,
      })
    end
    local label, label_err = normalize_label(raw_label, id)
    if not label then
      return nil, E.new("invalid_input", string.format("Configured model entry #%d is malformed: %s", index, label_err), {
        field = "models",
        index = index,
      })
    end
    if not seen[id] then
      if #out >= max_models then
        return nil, E.new("invalid_input", string.format("Configured models list exceeds the limit of %d entries.", max_models), {
          field = "models",
        })
      end
      seen[id] = true
      out[#out + 1] = { id = id, label = label }
    end
  end
  return out, nil
end

local function strip_ansi(text)
  if type(text) ~= "string" then
    return ""
  end
  local stripped = text:gsub("\27%[[0-9;?]*[ -/]*[@-~]", "")
  stripped = stripped:gsub("\27%][^\7]*\7", "")
  return stripped
end

local function normalize_newlines(text)
  return (text:gsub("\r\n", "\n"):gsub("\r", "\n"))
end

local function is_header_line(line)
  local lower = line:lower()
  if lower == "available models" or lower == "available models:"
    or lower == "models" or lower == "models:"
    or lower == "gemini models" or lower == "gemini models:"
    or lower == "third-party models" or lower == "third-party models:"
    or lower == "third party models" or lower == "third party models:" then
    return true
  end
  if lower:match("^[%-=_%s]+$") then
    return true
  end
  if lower:match("^[%w%-%s]+ models:?$") then
    return true
  end
  return false
end

function M.parse_opencode(stdout, opts)
  local text = normalize_newlines(strip_ansi(type(stdout) == "string" and stdout or ""))
  local max_models = max_models_from(opts)
  local out = {}
  local seen = {}
  local line_number = 0
  for raw_line in text:gmatch("[^\n]+") do
    line_number = line_number + 1
    local line = U.trim(raw_line) or ""
    if line ~= "" and not is_header_line(line) then
      local id, id_err = validate_id(line)
      if not id then
        return parse_error("opencode", string.format("line %d: %s", line_number, id_err), { line = line_number })
      end
      local ok, err = append_model(out, seen, id, id, max_models, "opencode")
      if not ok then
        return ok, err
      end
    end
  end
  return out, nil
end

function M.parse_codex(stdout, opts)
  if type(stdout) ~= "string" or (U.trim(stdout) or "") == "" then
    return parse_error("codex", "empty JSON output")
  end
  local data, decode_err = json.decode(stdout)
  if data == nil then
    return parse_error("codex", "invalid JSON (" .. tostring(decode_err) .. ")")
  end
  if type(data) ~= "table" then
    return parse_error("codex", "expected a JSON object with a models list")
  end
  local list = data.models
  if type(list) ~= "table" then
    return parse_error("codex", "missing 'models' list")
  end
  for key in pairs(list) do
    if type(key) ~= "number" then
      return parse_error("codex", "'models' must be a JSON array")
    end
  end
  local max_models = max_models_from(opts)
  local out = {}
  local seen = {}
  for index, entry in ipairs(list) do
    if type(entry) ~= "table" then
      return parse_error("codex", string.format("models[%d] must be an object", index), { entry = index })
    end
    local id, id_err = validate_id(entry.slug)
    if not id then
      return parse_error("codex", string.format("models[%d].slug: %s", index, id_err), { entry = index })
    end
    local raw_label = entry.display_name
    if raw_label == nil then
      raw_label = entry.name
    end
    local label, label_err = normalize_label(raw_label, id)
    if not label then
      return parse_error("codex", string.format("models[%d].display_name: %s", index, label_err), { entry = index })
    end
    local ok, err = append_model(out, seen, id, label, max_models, "codex")
    if not ok then
      return ok, err
    end
  end
  return out, nil
end

local function parse_agy_json(text, opts)
  local data, decode_err = json.decode(text)
  if data == nil then
    return parse_error("agy", "invalid JSON (" .. tostring(decode_err) .. ")")
  end
  if type(data) ~= "table" then
    return parse_error("agy", "expected a JSON model list or object with models list")
  end
  local list
  if type(data.models) == "table" then
    list = data.models
  elseif type(data.availableModels) == "table" then
    list = data.availableModels
  elseif type(data.available_models) == "table" then
    list = data.available_models
  elseif #data > 0 then
    list = data
  else
    return parse_error("agy", "expected a JSON model list or object with models list")
  end
  for key in pairs(list) do
    if type(key) ~= "number" then
      return parse_error("agy", "models must be a JSON array")
    end
  end
  local max_models = max_models_from(opts)
  local out = {}
  local seen = {}
  for index, entry in ipairs(list) do
    local raw_id
    local raw_label
    if type(entry) == "string" then
      raw_id = entry
    elseif type(entry) == "table" then
      raw_id = entry.id or entry.slug or entry.modelId or entry.model_id
        or entry.model or entry.name
      raw_label = entry.label or entry.display_name or entry.displayName
        or entry.name
    else
      return parse_error("agy", string.format("entry %d must be a string or object", index), { entry = index })
    end
    local id, id_err = validate_id(raw_id)
    if not id then
      return parse_error("agy", string.format("entry %d: %s", index, id_err), { entry = index })
    end
    local label, label_err = normalize_label(raw_label, id)
    if not label then
      return parse_error("agy", string.format("entry %d: %s", index, label_err), { entry = index })
    end
    local ok, err = append_model(out, seen, id, label, max_models, "agy")
    if not ok then
      return ok, err
    end
  end
  return out, nil
end

local function split_tabs(line)
  local fields = {}
  for part in (line .. "\t"):gmatch("(.-)\t") do
    local value = U.trim(part) or ""
    if value ~= "" then
      fields[#fields + 1] = value
    end
  end
  if #fields >= 2 then
    return fields
  end
  return nil
end

local function strong_id_token(token)
  if not shape_ok_id(token) then
    return false
  end
  return token:find("%d") ~= nil or token:find("[%-%._/@:]") ~= nil
end

local function parse_agy_line(line)
  line = line:gsub("^[%-%*]%s+", "")
  if line == "" then
    return nil, "empty model entry"
  end
  local fields
  if line:find("\t", 1, true) then
    fields = split_tabs(line)
  end
  if not fields then
    local spaced = line:gsub("  +", "\t")
    if spaced:find("\t", 1, true) then
      fields = split_tabs(spaced)
    end
  end
  if not fields then
    local left, right = line:match("^(.-)%s+%-%s+(.+)$")
    if left and right then
      fields = { U.trim(left), U.trim(right) }
    end
  end
  if not fields then
    local first, rest = line:match("^(%S+)%s+(.+)$")
    if first and rest then
      if strong_id_token(first) then
        fields = { first, U.trim(rest) }
      else
        return nil, "line does not contain a recognizable model id"
      end
    else
      fields = { line }
    end
  end

  local index
  for i, field in ipairs(fields) do
    if strong_id_token(field) then
      index = i
      break
    end
  end
  if not index then
    for i, field in ipairs(fields) do
      if shape_ok_id(field) then
        index = i
        break
      end
    end
  end
  if not index then
    return nil, "line does not contain a recognizable model id"
  end
  local id, id_err = validate_id(fields[index])
  if not id then
    return nil, id_err
  end
  local label
  if index < #fields then
    label = fields[index + 1]
  elseif index > 1 then
    label = fields[index - 1]
  end
  if label == id or label == nil or label == "" then
    for i, field in ipairs(fields) do
      if i ~= index and field ~= "" then
        label = field
        break
      end
    end
  end
  local label_err
  label, label_err = normalize_label(label, id)
  if not label then
    return nil, label_err
  end
  return { id = id, label = label }, nil
end

function M.parse_agy(stdout, opts)
  local text = strip_ansi(type(stdout) == "string" and stdout or "")
  if text:match("^%s*[%[{]") then
    return parse_agy_json(text, opts)
  end
  local normalized = normalize_newlines(text)
  local max_models = max_models_from(opts)
  local out = {}
  local seen = {}
  local line_number = 0
  for raw_line in normalized:gmatch("[^\n]+") do
    line_number = line_number + 1
    local line = U.trim(raw_line) or ""
    if line ~= "" then
      local lower = line:lower()
      if lower:find("not signed in", 1, true) then
        return nil, E.new("not_authenticated", "agy reports that it is not signed in; model listing is unavailable.", {
          source = "agy",
          hint = "Sign in to agy in a terminal and retry.",
        })
      end
      if not is_header_line(line) then
        local entry, line_err = parse_agy_line(line)
        if not entry then
          return parse_error("agy", string.format("line %d: %s", line_number, line_err), { line = line_number })
        end
        local ok, err = append_model(out, seen, entry.id, entry.label, max_models, "agy")
        if not ok then
          return ok, err
        end
      end
    end
  end
  return out, nil
end

function M.parse_output(source, stdout, opts)
  if source == "opencode" then
    return M.parse_opencode(stdout, opts)
  elseif source == "codex" then
    return M.parse_codex(stdout, opts)
  elseif source == "agy" then
    return M.parse_agy(stdout, opts)
  end
  return nil, E.new("invalid_input", "Unsupported model source: " .. tostring(source), {
    source = source,
  })
end

return M
