-- Default and configurable coding-agent catalog shared by detection and launch.

local M = {}

local RAW_DEFAULTS = {
  { id = "codex", kind = "codex", name = "Codex", command = "codex", args = { "--no-daemon" }, model_args = { "--model", "{model}" } },
  { id = "claude", kind = "claude", name = "Claude Code", command = "claude", args = {}, model_args = { "--model", "{model}" } },
  { id = "opencode", kind = "opencode", name = "OpenCode", command = "opencode", args = {}, model_args = { "--model", "{model}" } },
  { id = "gemini", kind = "gemini", name = "Gemini CLI", command = "gemini", args = {}, model_args = { "--model", "{model}" } },
  { id = "agy", kind = "agy", name = "Antigravity", command = "agy", args = {}, model_args = { "--model", "{model}" } },
  { id = "aider", kind = "aider", name = "Aider", command = "aider", args = {}, model_args = { "--model", "{model}" } },
}

local function copy_string_list(list)
  local out = {}
  if type(list) == "table" then
    for i, value in ipairs(list) do
      out[i] = tostring(value)
    end
  end
  return out
end

function M.normalize_candidates(list)
  if type(list) ~= "table" then
    return nil, "agent candidates must be a list"
  end
  local out = {}
  for index, item in ipairs(list) do
    if type(item) == "string" then
      item = { id = item, command = item }
    end
    if type(item) ~= "table" then
      return nil, string.format("agent candidate #%d must be a table or string", index)
    end
    local command = item.command or item.executable or item.id
    local id = item.id or item.kind
    if type(id) ~= "string" or id:match("^%s*$") then
      return nil, string.format("agent candidate #%d is missing an id", index)
    end
    if type(command) ~= "string" or command:match("^%s*$") then
      return nil, string.format("agent candidate '%s' is missing a command", tostring(id))
    end
    local model_args
    if item.model_args == false then
      model_args = false
    elseif type(item.model_args) == "table" then
      model_args = copy_string_list(item.model_args)
    else
      model_args = { "--model", "{model}" }
    end
    local candidate = {
      id = id,
      kind = type(item.kind) == "string" and item.kind or id,
      name = type(item.name) == "string" and item.name or id,
      command = command,
      executable = command,
      args = copy_string_list(item.args),
      model_args = model_args,
    }
    if type(item.models) == "table" then
      candidate.models = vim.deepcopy(item.models)
    end
    out[#out + 1] = candidate
  end
  return out
end

M.defaults = assert(M.normalize_candidates(RAW_DEFAULTS))

function M.copy_defaults()
  return vim.deepcopy(M.defaults)
end

function M.normalize(list)
  return M.normalize_candidates(list)
end

function M.find(candidates, key)
  if type(candidates) ~= "table" or type(key) ~= "string" then
    return nil
  end
  local lowered = key:lower()
  for _, candidate in ipairs(candidates) do
    if candidate.id == key or candidate.kind == key then
      return candidate
    end
  end
  for _, candidate in ipairs(candidates) do
    if type(candidate.id) == "string" and candidate.id:lower() == lowered then
      return candidate
    end
    if type(candidate.kind) == "string" and candidate.kind:lower() == lowered then
      return candidate
    end
    if type(candidate.command) == "string" and candidate.command:lower() == lowered then
      return candidate
    end
  end
  return nil
end

function M.build_argv(candidate, model)
  local argv = {}
  if type(candidate) ~= "table" then
    return argv
  end
  argv[#argv + 1] = candidate.command or candidate.executable or candidate.id
  for _, arg in ipairs(candidate.args or {}) do
    argv[#argv + 1] = tostring(arg)
  end
  if type(model) == "string" and model ~= "" and candidate.model_args ~= false then
    for _, arg in ipairs(candidate.model_args or {}) do
      argv[#argv + 1] = tostring(arg):gsub("{model}", model)
    end
  end
  return argv
end

return M
