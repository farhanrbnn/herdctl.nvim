-- Default and configurable coding-agent catalog shared by detection and launch.

local M = {}

local RAW_DEFAULTS = {
  { id = "codex", kind = "codex", name = "Codex", command = "codex", args = { "--no-daemon" }, model_args = { "--model", "{model}" }, prompt_args = { "{prompt}" } },
  { id = "claude", kind = "claude", name = "Claude Code", command = "claude", args = {}, model_args = { "--model", "{model}" }, prompt_args = { "{prompt}" } },
  -- OpenCode root help lists --prompt but not --model (unverified, not proven
  -- rejection); `opencode mini --help` lists both --model and --prompt and is
  -- the persistent minimal interface.
  { id = "opencode", kind = "opencode", name = "OpenCode", command = "opencode", args = {}, model_args = { "--model", "{model}" }, prompt_args = { "--prompt", "{prompt}" }, model_subcommand = "mini" },
  { id = "gemini", kind = "gemini", name = "Gemini CLI", command = "gemini", args = {}, model_args = { "--model", "{model}" }, prompt_args = { "--prompt-interactive", "{prompt}" } },
  { id = "agy", kind = "agy", name = "Antigravity", command = "agy", args = {}, model_args = { "--model", "{model}" }, prompt_args = { "--prompt-interactive", "{prompt}" } },
  { id = "aider", kind = "aider", name = "Aider", command = "aider", args = {}, model_args = { "--model", "{model}" }, prompt_args = false },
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

local function has_prompt_placeholder(list)
  if type(list) ~= "table" then
    return false
  end
  for _, value in ipairs(list) do
    if tostring(value):find("{prompt}", 1, true) then
      return true
    end
  end
  return false
end

local function matching_default(id, kind, command)
  local basename = type(command) == "string" and (command:match("([^/]+)$") or command) or ""
  local lowered_basename = basename:lower()
  local lowered_id = type(id) == "string" and id:lower() or ""
  local lowered_kind = type(kind) == "string" and kind:lower() or ""
  for _, def in ipairs(RAW_DEFAULTS) do
    if def.command == lowered_basename
      and (lowered_id == def.id or lowered_id == def.kind or lowered_kind == def.id or lowered_kind == def.kind)
    then
      return def
    end
  end
  return nil
end

local function default_prompt_args(id, kind, command)
  local def = matching_default(id, kind, command)
  if def then
    return vim.deepcopy(def.prompt_args)
  end
  return false
end

local function default_model_subcommand(id, kind, command)
  local def = matching_default(id, kind, command)
  if def then
    return def.model_subcommand
  end
  return nil
end

local function normalize_prompt_args(item, id, kind, command)
  local raw = item.prompt_args
  if raw == nil then
    return default_prompt_args(id, kind, command)
  end
  if raw == false then
    return false
  end
  if type(raw) ~= "table" then
    return nil, string.format("agent candidate '%s' prompt_args must be a list or false", tostring(id))
  end
  local list = copy_string_list(raw)
  if not has_prompt_placeholder(list) then
    return nil, string.format("agent candidate '%s' prompt_args must include a {prompt} placeholder", tostring(id))
  end
  return list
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
    local kind = type(item.kind) == "string" and item.kind or id
    local model_args
    if item.model_args == false then
      model_args = false
    elseif type(item.model_args) == "table" then
      model_args = copy_string_list(item.model_args)
    else
      model_args = { "--model", "{model}" }
    end
    local prompt_args, prompt_err = normalize_prompt_args(item, id, kind, command)
    if prompt_err then
      return nil, prompt_err
    end
    local candidate = {
      id = id,
      kind = kind,
      name = type(item.name) == "string" and item.name or id,
      command = command,
      executable = command,
      args = copy_string_list(item.args),
      model_args = model_args,
      prompt_args = prompt_args,
      model_subcommand = default_model_subcommand(id, kind, command),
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

local function replace_literal(text, needle, replacement)
  local out = {}
  local start = 1
  while true do
    local first, last = text:find(needle, start, true)
    if not first then
      out[#out + 1] = text:sub(start)
      break
    end
    out[#out + 1] = text:sub(start, first - 1)
    out[#out + 1] = replacement
    start = last + 1
  end
  return table.concat(out)
end

function M.supports_prompt(candidate)
  return type(candidate) == "table"
    and type(candidate.prompt_args) == "table"
    and #candidate.prompt_args > 0
    and has_prompt_placeholder(candidate.prompt_args)
end

local function list_contains(list, needle)
  for _, value in ipairs(list) do
    if value == needle then
      return true
    end
  end
  return false
end

function M.build_argv(candidate, model, prompt)
  local argv = {}
  if type(candidate) ~= "table" then
    return argv
  end
  argv[#argv + 1] = candidate.command or candidate.executable or candidate.id
  local args = {}
  for _, arg in ipairs(candidate.args or {}) do
    args[#args + 1] = tostring(arg)
  end
  local has_model = type(model) == "string" and model ~= "" and candidate.model_args ~= false
  local subcommand = candidate.model_subcommand
  if has_model and type(subcommand) == "string" and subcommand ~= "" and not list_contains(args, subcommand) then
    table.insert(args, 1, subcommand)
  end
  for _, arg in ipairs(args) do
    argv[#argv + 1] = arg
  end
  if has_model then
    for _, arg in ipairs(candidate.model_args or {}) do
      argv[#argv + 1] = replace_literal(tostring(arg), "{model}", model)
    end
  end
  if type(prompt) == "string" and prompt ~= "" and M.supports_prompt(candidate) then
    for _, arg in ipairs(candidate.prompt_args) do
      argv[#argv + 1] = replace_literal(tostring(arg), "{prompt}", prompt)
    end
  end
  return argv
end

return M
