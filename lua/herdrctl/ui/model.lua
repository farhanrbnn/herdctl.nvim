local M = {}

local function as_string(value, fallback)
  if value == nil then
    return fallback
  end
  if type(value) == "string" then
    return value
  end
  if type(value) == "number" or type(value) == "boolean" then
    return tostring(value)
  end
  return fallback
end

local function labels_of(raw)
  if type(raw.labels) == "table" then
    return raw.labels
  end
  if type(raw.meta) == "table" and type(raw.meta.labels) == "table" then
    return raw.meta.labels
  end
  return {}
end

local function status_of(raw)
  local status = raw.status
  if status == nil then
    status = raw.state
  end
  if status == nil then
    status = raw.lifecycle
  end
  if type(status) == "table" then
    status = status.status or status.state or status.label or status.name
  end
  return as_string(status, "unknown")
end

local function machine_status_of(raw)
  local status = status_of(raw)
  if status == "unknown" then
    status = as_string(raw.connection or raw.connection_status, "unknown")
    if type(raw.connection) == "table" then
      status = as_string(raw.connection.state or raw.connection.status, "unknown")
    end
  end
  return status
end

function M.status_label(raw_status)
  local normalized = tostring(raw_status or "unknown"):lower():gsub("[_%-]+", " "):gsub("%s+", " ")
  if normalized == "done" or normalized == "complete" or normalized == "completed" then
    return "complete"
  end
  if normalized == "blocked" or normalized == "needs approval" or normalized == "needs approval needed"
      or normalized == "approval" or normalized == "waiting approval" or normalized == "waiting for approval" then
    return "needs approval"
  end
  if normalized == "working" or normalized == "running" or normalized == "busy" or normalized == "in progress" then
    return "working"
  end
  if normalized == "idle" or normalized == "ready" or normalized == "waiting" or normalized == "available"
      or normalized == "live" then
    return "idle"
  end
  if normalized == "exited" or normalized == "stopped" or normalized == "dead" or normalized == "offline" then
    return "exited"
  end
  if normalized == "" then
    return "unknown"
  end
  return normalized
end

local function first_nonempty(...)
  for index = 1, select("#", ...) do
    local value = select(index, ...)
    if type(value) == "string" and value ~= "" then
      return value
    end
  end
  return nil
end

local function is_agent_kind_placeholder(value)
  return value == "agent" or value == "worker" or value == "manager"
    or value == "session" or value == "shell"
end

local function first_agent_kind(...)
  for index = 1, select("#", ...) do
    local value = select(index, ...)
    if type(value) == "string" and value ~= "" and not is_agent_kind_placeholder(value) then
      return value
    end
  end
  return nil
end

function M.machine(raw, index)
  if type(raw) ~= "table" then
    raw = { label = as_string(raw, "machine-" .. tostring(index or 1)) }
  end
  local raw_id = raw.id or raw.machine_id or raw.machineId or raw.label or raw.name
  local id = as_string(raw_id, "machine-" .. tostring(index or 1))
  local label = as_string(first_nonempty(raw.label, raw.name, raw.host, id), id)
  local kind = as_string(raw.kind or raw.type or raw.mode, raw.target and "ssh" or "local")
  local target = as_string(raw.target or raw.host or raw.ssh or raw.address or raw.remote or "", "")
  return {
    raw = raw,
    raw_id = raw_id ~= nil and raw_id or id,
    id = id,
    label = label,
    kind = kind,
    target = target,
    enabled = raw.enabled ~= false,
    status = machine_status_of(raw),
  }
end

function M.project(raw, index)
  if type(raw) ~= "table" then
    raw = { path = as_string(raw, ""), name = as_string(raw, "project-" .. tostring(index or 1)) }
  end
  local raw_id = raw.id or raw.project_id or raw.projectId or raw.name or raw.path
  local id = as_string(raw_id, "project-" .. tostring(index or 1))
  local path = as_string(raw.path or raw.root or raw.cwd or raw.dir, "")
  local name = as_string(raw.name or raw.label or (path ~= "" and vim.fn.fnamemodify(path, ":t") or nil), id)
  local machine_id = raw.machine_id or raw.machineId or raw.machine
  if type(machine_id) == "table" then
    machine_id = machine_id.id or machine_id.machine_id or machine_id.label
  end
  return {
    raw = raw,
    raw_id = raw_id ~= nil and raw_id or id,
    id = id,
    name = name,
    path = path,
    machine_id = machine_id ~= nil and as_string(machine_id, nil) or nil,
    labels = labels_of(raw),
  }
end

function M.agent(raw, index)
  if type(raw) ~= "table" then
    raw = { name = as_string(raw, "agent-" .. tostring(index or 1)) }
  end
  local labels = labels_of(raw)
  local raw_id = raw.id or raw.agent_id or raw.worker_id or raw.address or raw.name or raw.agent_name
  local id = as_string(raw_id, "agent-" .. tostring(index or 1))
  local role = as_string(first_nonempty(raw.role, raw.agent_role, labels["herdr.role"]), "")
  if role == "" and (raw.is_manager == true or raw.manager == true) then
    role = "manager"
  end
  local worker_role = as_string(first_nonempty(
    raw.worker_role,
    raw.workerRole,
    labels["herdr.worker-role"],
    raw["herdr.worker-role"]
  ), "")
  local name = as_string(raw.name or raw.agent_name or raw.label or raw.agent_id or id, id)
  if role == "manager" and type(raw.title) == "string" and raw.title ~= "" then
    name = raw.title
  end
  local kind = first_nonempty(
    raw.agent_kind,
    raw.agent,
    raw.kind,
    raw.type,
    raw.agent_type,
    labels["herdr.agent"],
    labels["agent"]
  ) or "agent"
  local agent_kind = first_agent_kind(
    raw.agent_kind,
    raw.agent,
    labels["herdr.agent"],
    labels["agent"]
  ) or ""
  if agent_kind == "" and not is_agent_kind_placeholder(kind) then
    agent_kind = kind
  end
  local model_name = as_string(first_nonempty(
    raw.model,
    raw.model_name,
    raw.model_id,
    raw.agent_model,
    labels["herdr.model"],
    raw["herdr.model"]
  ), "")
  local status_raw = status_of(raw)
  local session_id = raw.address
  if type(session_id) ~= "string" or session_id == "" then
    session_id = raw.session_id or raw.terminal_id or raw.session or raw.terminal
      or raw.hc_terminal_id
  end
  if type(session_id) == "table" then
    session_id = session_id.id or session_id.session_id
  end
  local attach = M.command(raw)
  return {
    raw = raw,
    raw_id = raw_id ~= nil and raw_id or id,
    id = id,
    name = name,
    kind = kind,
    agent_kind = agent_kind,
    model = model_name,
    role = role,
    worker_role = worker_role,
    status = M.status_label(status_raw),
    status_raw = status_raw,
    session_id = session_id ~= nil and as_string(session_id, nil) or nil,
    attach = attach,
    project_id = raw.project_id ~= nil and as_string(raw.project_id, nil) or nil,
    machine_id = raw.machine_id ~= nil and as_string(raw.machine_id, nil) or nil,
    labels = labels,
    is_manager = role == "manager" or raw.is_manager == true or raw.manager == true,
  }
end

function M.agent_role_label(agent)
  if type(agent) ~= "table" then
    return ""
  end
  local role = agent.worker_role
  if type(role) ~= "string" or role == "" then
    role = agent.role
  end
  if type(role) ~= "string" then
    return ""
  end
  return role
end

function M.agent_meta_parts(agent)
  local parts = { tostring(agent and agent.status or "unknown") }
  if type(agent) ~= "table" then
    return parts
  end
  local role = M.agent_role_label(agent)
  if role ~= "" then
    table.insert(parts, role)
  end
  local agent_kind = first_agent_kind(agent.agent_kind, agent.kind)
  if agent_kind ~= nil and agent_kind ~= role then
    table.insert(parts, agent_kind)
  end
  local labels = type(agent.labels) == "table" and agent.labels or {}
  local model_name = first_nonempty(agent.model, labels["herdr.model"], agent["herdr.model"])
  if model_name ~= nil then
    table.insert(parts, model_name)
  end
  return parts
end

function M.detected_agent(raw, index)
  if type(raw) ~= "table" then
    raw = { kind = as_string(raw, "agent-" .. tostring(index or 1)) }
  end
  local kind = as_string(raw.kind or raw.id or raw.name or raw.agent or raw.label, "agent-" .. tostring(index or 1))
  local name = as_string(raw.name or raw.label or kind, kind)
  local installed
  if raw.installed ~= nil then
    installed = raw.installed and true or false
  elseif raw.available ~= nil then
    installed = raw.available and true or false
  elseif raw.found ~= nil then
    installed = raw.found and true or false
  elseif raw.exists ~= nil then
    installed = raw.exists and true or false
  else
    installed = true
  end
  local models = raw.models or raw.model_options
  if type(models) ~= "table" then
    models = {}
  end
  local model_names = {}
  for _, model in ipairs(models) do
    if type(model) == "table" then
      table.insert(model_names, as_string(model.id or model.name or model.model, tostring(model)))
    else
      table.insert(model_names, as_string(model, ""))
    end
  end
  return {
    raw = raw,
    kind = kind,
    name = name,
    installed = installed,
    path = as_string(raw.path or raw.executable or raw.bin, ""),
    version = as_string(raw.version, ""),
    models = model_names,
    default_model = as_string(raw.default_model or raw.default or model_names[1], ""),
  }
end

function M.command(raw)
  if type(raw) ~= "table" then
    return nil
  end
  local function command_value(value)
    if type(value) == "string" then
      if value == "" then
        return nil
      end
      return value
    end
    if type(value) == "table" then
      if #value > 0 then
        if type(value[1]) == "string" then
          return value
        end
        return nil
      end
      local nested = value.argv or value.command or value.cmd or value.exec
      if nested ~= nil and nested ~= value then
        return command_value(nested)
      end
    end
    return nil
  end
  local value = command_value(raw.attach)
  if value then
    return value
  end
  value = command_value(raw.attach_command)
  if value then
    return value
  end
  value = command_value(raw.command)
  if value then
    return value
  end
  value = command_value(raw.cmd)
  if value then
    return value
  end
  return command_value(raw.argv)
end

function M.session(raw, index)
  if type(raw) ~= "table" then
    raw = { id = as_string(raw, "session-" .. tostring(index or 1)) }
  end
  local labels = labels_of(raw)
  local raw_id = raw.id or raw.session_id or raw.terminal_id or raw.address or raw.name or raw.title
  local id = as_string(raw_id, "session-" .. tostring(index or 1))
  local kind = as_string(
    raw.kind or raw.agent_kind or raw.agent or raw.type or raw.role or labels["herdr.role"] or labels["herdr.agent"],
    "session"
  )
  local role = as_string(raw.role or labels["herdr.role"], "")
  if role == "" and raw.is_manager == true then
    role = "manager"
  end
  local title = as_string(raw.title or raw.name or raw.label or raw.agent_name or raw.session_name, nil)
  if not title or title == "" then
    if role ~= "" and role ~= "shell" then
      title = role
    elseif kind ~= "" and kind ~= "session" then
      title = kind
    else
      title = "session " .. id
    end
  end
  local status_raw = status_of(raw)
  return {
    raw = raw,
    raw_id = raw_id ~= nil and raw_id or id,
    id = id,
    title = title,
    kind = kind,
    role = role,
    model = as_string(raw.model or raw.model_name, ""),
    status = M.status_label(status_raw),
    status_raw = status_raw,
    machine_id = raw.machine_id ~= nil and as_string(raw.machine_id, nil) or nil,
    project_id = raw.project_id ~= nil and as_string(raw.project_id, nil) or nil,
    project_name = as_string(raw.project_name, ""),
    cwd = as_string(raw.cwd or raw.path, ""),
    command = M.command(raw),
    persistent = raw.persistent ~= false,
    labels = labels,
  }
end

function M.merge_attach_info(session_raw, info)
  local merged = {}
  local base = session_raw and session_raw.raw or session_raw
  if type(base) == "table" then
    for key, value in pairs(base) do
      merged[key] = value
    end
  end
  if type(info) == "table" then
    local attached = info.session
    if type(attached) == "table" then
      for key, value in pairs(attached) do
        if merged[key] == nil or merged[key] == "" then
          merged[key] = value
        end
      end
    end
    if info.attach ~= nil then
      merged.attach = info.attach
    end
    if info.command ~= nil and merged.attach == nil and merged.command == nil then
      merged.command = info.command
    end
    if info.session_id ~= nil and merged.session_id == nil then
      merged.session_id = info.session_id
    end
    if info.id ~= nil and merged.id == nil then
      merged.id = info.id
    end
  end
  return M.session(merged)
end

function M.has_usable_command(session)
  local command = session and (session.command or M.command(session.raw))
  if type(command) == "string" then
    return command ~= ""
  end
  return type(command) == "table" and #command > 0
end

function M.normalize_path(path)
  if type(path) ~= "string" or path == "" then
    return ""
  end
  if path:sub(1, 1) == "~" then
    path = vim.fn.expand(path)
  end
  if path:sub(1, 1) ~= "/" then
    path = vim.fn.fnamemodify(path, ":p")
  end
  path = path:gsub("/+$", "")
  if path == "" then
    path = "/"
  end
  local real = vim.uv and vim.uv.fs_realpath and vim.uv.fs_realpath(path) or nil
  if type(real) == "string" and real ~= "" then
    path = real:gsub("/+$", "")
    if path == "" then
      path = "/"
    end
  end
  return path
end

function M.basename(path)
  if type(path) ~= "string" or path == "" then
    return ""
  end
  local normalized = path:gsub("/+$", "")
  if normalized == "" then
    return "/"
  end
  return vim.fn.fnamemodify(normalized, ":t")
end

function M.path_matches(requested, project_path)
  local requested_norm = M.normalize_path(requested)
  local project_norm = M.normalize_path(project_path)
  if requested_norm == "" or project_norm == "" then
    return false
  end
  if requested_norm == project_norm then
    return 2
  end
  if project_norm ~= "/" then
    if requested_norm:sub(1, #project_norm + 1) == project_norm .. "/" then
      return 1
    end
  elseif requested_norm:sub(1, 1) == "/" then
    return 1
  end
  return 0
end

function M.project_belongs_to_machine(project, machine)
  if not machine then
    return false
  end
  if project.machine_id == nil or project.machine_id == "" then
    return machine.kind == "local" or machine.label == "local" or machine.id == "local"
  end
  return project.machine_id == machine.id or project.machine_id == tostring(machine.raw_id)
    or project.machine_id == machine.label
end

function M.find_by_id(items, id)
  if id == nil then
    return nil
  end
  local wanted = tostring(id)
  for _, item in ipairs(items or {}) do
    if tostring(item.id) == wanted or (item.raw_id and tostring(item.raw_id) == wanted)
        or (item.label and tostring(item.label) == wanted) or (item.name and tostring(item.name) == wanted) then
      return item
    end
  end
  return nil
end

function M.find_session(sessions, id)
  return M.find_by_id(sessions, id)
end

function M.input_id(item)
  if type(item) ~= "table" then
    return item
  end
  if item.raw_id ~= nil then
    return item.raw_id
  end
  return item.id
end

function M.agent_display(agent)
  local parts = {}
  table.insert(parts, "[" .. tostring(agent.kind) .. "]")
  table.insert(parts, tostring(agent.name))
  if agent.model and agent.model ~= "" then
    table.insert(parts, tostring(agent.model))
  end
  table.insert(parts, "(" .. tostring(agent.status) .. ")")
  if agent.role and agent.role ~= "" then
    table.insert(parts, tostring(agent.role))
  end
  return table.concat(parts, " ")
end

function M.session_display(session)
  local parts = {}
  if session.kind and session.kind ~= "" and session.kind ~= "session" then
    table.insert(parts, "[" .. tostring(session.kind) .. "]")
  end
  table.insert(parts, tostring(session.title or session.id))
  if session.status and session.status ~= "unknown" then
    table.insert(parts, "(" .. tostring(session.status) .. ")")
  end
  return table.concat(parts, " ")
end

function M.terminal_title(session)
  local title = session.title
  if (not title or title == "") and session.kind and session.kind ~= "session" then
    title = session.kind
  end
  if not title or title == "" then
    title = session.id or "terminal"
  end
  return tostring(title)
end

function M.display_width(text)
  local value = tostring(text or "")
  local ok, width = pcall(vim.fn.strdisplaywidth, value)
  if ok and type(width) == "number" then
    return width
  end
  return #value
end

function M.clip_text(text, width)
  local value = tostring(text or "")
  if width == nil or width <= 0 then
    return ""
  end
  if M.display_width(value) <= width then
    return value
  end
  if width == 1 then
    return "~"
  end
  local target = width - 1
  local chars = vim.fn.strchars(value)
  local parts = {}
  local used = 0
  for index = 1, chars do
    local char = vim.fn.strcharpart(value, index - 1, 1)
    local char_width = M.display_width(char)
    if used + char_width > target then
      break
    end
    table.insert(parts, char)
    used = used + char_width
  end
  return table.concat(parts) .. "~"
end

function M.machine_label(machine, fallback_id)
  if machine and type(machine.label) == "string" and machine.label ~= "" then
    return machine.label
  end
  if machine and machine.id ~= nil and tostring(machine.id) ~= "" then
    return tostring(machine.id)
  end
  if fallback_id ~= nil and tostring(fallback_id) ~= "" then
    return tostring(fallback_id)
  end
  return "no machine"
end

function M.project_context_name(project, unregistered_path)
  if project and type(project.name) == "string" and project.name ~= "" then
    return project.name
  end
  if type(unregistered_path) == "string" and unregistered_path ~= "" then
    local base = M.basename(unregistered_path)
    if base ~= "" then
      return base
    end
  end
  return nil
end

function M.active_terminal(ws)
  if not ws then
    return nil
  end
  for _, tab in ipairs(ws.terminals or {}) do
    if tab.id == ws.active_terminal_id then
      return tab
    end
  end
  return nil
end

function M.agent_focused(ws, agent)
  if not ws or not agent then
    return false
  end
  local tab = M.active_terminal(ws)
  if not tab or not tab.session_id or not agent.session_id then
    return false
  end
  if tostring(tab.session_id) ~= tostring(agent.session_id) then
    return false
  end
  if tab.machine_id and agent.machine_id
      and tostring(tab.machine_id) ~= tostring(agent.machine_id) then
    return false
  end
  return true
end

function M.active_tab_context(ws, tab)
  if not ws or not tab then
    return nil
  end
  local machine = M.find_by_id(ws.machines or {}, tab.machine_id)
  local machine_label = tab.machine_id ~= nil and M.machine_label(machine, tab.machine_id) or nil
  local project_id = tab.project_id
  if project_id == nil and tab.session and tab.session.project_id ~= nil then
    project_id = tab.session.project_id
  end
  local project = project_id ~= nil and M.find_by_id(ws.projects or {}, project_id) or nil
  local project_label = nil
  if project_id ~= nil and tostring(project_id) ~= "" then
    project_label = (project and project.name) or tab.project_name or tostring(project_id)
  end
  local session = tab.session or {}
  local address = session.raw and (session.raw.address or session.raw.id) or nil
  if address == nil or address == "" then
    address = tab.session_id or tab.id
  end
  return {
    machine_id = tab.machine_id,
    machine_label = machine_label or "unknown",
    project_id = project_id,
    project_label = project_label,
    address = address,
    title = tab.title or (session.title) or tab.id,
    selected_machine_match = tab.machine_id == nil
      or tostring(tab.machine_id) == tostring(ws.selected_machine_id),
    selected_project_match = project_id == nil
      or tostring(project_id) == tostring(ws.selected_project_id),
  }
end

function M.active_tab_tag(ws, tab)
  if not ws or not tab then
    return ""
  end
  local context = M.active_tab_context(ws, tab)
  local selected_machine_id = ws.selected_machine_id
  if tab.machine_id ~= nil and selected_machine_id ~= nil
      and tostring(tab.machine_id) ~= tostring(selected_machine_id) then
    return "@" .. tostring(context.machine_label)
  end
  local selected_project_id = ws.selected_project_id
  if context.project_id ~= nil and tostring(context.project_id) ~= "" then
    if selected_project_id == nil or tostring(context.project_id) ~= tostring(selected_project_id) then
      return "@" .. tostring(context.project_label)
    end
    return ""
  end
  if selected_project_id ~= nil then
    return "@?"
  end
  return ""
end

function M.model_catalog(raw)
  local result = {
    models = {},
    source = "",
    fallback = false,
    available = true,
    unsupported = false,
    message = "",
  }
  if type(raw) ~= "table" then
    return result
  end
  local list = raw.models
  if type(list) ~= "table" then
    list = {}
  end
  local seen = {}
  for _, entry in ipairs(list) do
    local id = nil
    local label = nil
    if type(entry) == "string" then
      id = entry
      label = entry
    elseif type(entry) == "table" then
      id = entry.id
      if id == nil then id = entry.value end
      if id == nil then id = entry.model end
      if id == nil then id = entry.name end
      label = entry.label or entry.name or id
    end
    if type(id) == "string" and id ~= "" and not seen[id] then
      seen[id] = true
      if type(label) ~= "string" or label == "" then
        label = id
      end
      table.insert(result.models, { id = id, label = label })
    end
  end
  if type(raw.source) == "string" then
    result.source = raw.source
  end
  result.fallback = raw.fallback == true or raw.is_fallback == true
  result.available = raw.available ~= false
  result.unsupported = raw.unsupported == true or raw.supported == false or not result.available
  local source = result.source:lower()
  if source:find("unsupported", 1, true) or source:find("unavailable", 1, true) then
    result.unsupported = true
  end
  if type(raw.message) == "string" then
    result.message = raw.message
  elseif type(raw.reason) == "string" then
    result.message = raw.reason
  elseif type(raw.detail) == "string" then
    result.message = raw.detail
  end
  return result
end

function M.model_error_state(err)
  if type(err) ~= "table" then
    return "error"
  end
  local kind = tostring(err.kind or "error"):lower()
  if kind == "unsupported" or kind == "not_supported"
      or kind == "models_unsupported" or kind == "models_unavailable"
      or kind == "model_discovery_unsupported" or kind == "agent_models_unsupported" then
    return "unsupported"
  end
  if kind:find("unsupported", 1, true) or kind:find("not_supported", 1, true) then
    return "unsupported"
  end
  return "error"
end

local function text_value(value)
  if value == nil then
    return ""
  end
  if type(value) == "string" then
    return value
  end
  if type(value) == "number" or type(value) == "boolean" then
    return tostring(value)
  end
  return ""
end

local function trimmed(value)
  return (text_value(value):gsub("^%s+", ""):gsub("%s+$", ""))
end

function M.wrap_text(text, width, prefix)
  prefix = prefix or ""
  width = math.max(1, tonumber(width) or 1)
  local available = math.max(1, width - M.display_width(prefix))
  local out = {}
  local function flush(line)
    table.insert(out, prefix .. line)
  end
  local normalized = text_value(text):gsub("\r\n", "\n"):gsub("\r", "\n")
  for _, raw_line in ipairs(vim.split(normalized, "\n", { plain = true })) do
    if raw_line == "" then
      flush("")
    else
      local current = ""
      for word in raw_line:gmatch("%S+") do
        local pieces = { word }
        if M.display_width(word) > available then
          pieces = {}
          local part = ""
          local chars = vim.fn.strchars(word)
          for index = 1, chars do
            local char = vim.fn.strcharpart(word, index - 1, 1)
            if part ~= "" and M.display_width(part .. char) > available then
              table.insert(pieces, part)
              part = char
            else
              part = part .. char
            end
          end
          if part ~= "" then
            table.insert(pieces, part)
          end
        end
        for _, piece in ipairs(pieces) do
          if current == "" then
            current = piece
          elseif M.display_width(current .. " " .. piece) <= available then
            current = current .. " " .. piece
          else
            flush(current)
            current = piece
          end
        end
      end
      flush(current)
    end
  end
  if #out == 0 then
    table.insert(out, prefix)
  end
  return out
end

function M.inbox_message(raw, index)
  if type(raw) ~= "table" then
    raw = {}
  end
  local decision = raw.decision
  if type(decision) ~= "string" or decision == "" then
    decision = nil
  end
  local kind = trimmed(raw.kind or raw.type)
  if kind == "" then
    kind = "message"
  end
  local priority = trimmed(raw.priority or raw.severity or raw.level)
  local priority_lower = priority:lower()
  local revision = raw.revision_token or raw.revisionToken or raw.revision or ""
  return {
    raw = raw,
    index = index,
    id = text_value(raw.id or raw.message_id or raw.messageId),
    planId = text_value(raw.planId or raw.plan_id or raw.plan),
    kind = kind,
    title = text_value(raw.title or raw.name or raw.subject) ~= "" and text_value(raw.title or raw.name or raw.subject) or "(untitled)",
    priority = priority,
    priority_lower = priority_lower,
    createdAt = text_value(raw.createdAt or raw.created_at),
    managerTerminal = text_value(raw.managerTerminal or raw.manager_terminal or raw.manager),
    unread = raw.unread == true,
    stale = raw.stale == true,
    decision = decision,
    revision_token = text_value(revision),
    body = text_value(raw.body or raw.content or raw.text),
    urgent = priority_lower == "urgent" or priority_lower == "critical" or priority_lower == "high",
    is_plan = kind:lower() == "plan",
  }
end

function M.inbox_summary(result)
  local raw = type(result) == "table" and result or {}
  local raw_messages = raw.messages
  if type(raw_messages) ~= "table" then
    raw_messages = {}
  end
  local messages = {}
  for index, entry in ipairs(raw_messages) do
    table.insert(messages, M.inbox_message(entry, index))
  end
  local unread = tonumber(raw.unread_count)
  if unread == nil then
    unread = 0
  end
  local urgent = tonumber(raw.urgent_count)
  if urgent == nil then
    urgent = 0
  end
  return {
    messages = messages,
    unread_count = math.max(0, unread),
    urgent_count = math.max(0, urgent),
  }
end

function M.inbox_actions(message)
  if type(message) ~= "table" then
    return {}
  end
  if message.stale == true or (type(message.decision) == "string" and message.decision ~= "") then
    return {}
  end
  if text_value(message.id) == "" or text_value(message.managerTerminal) == ""
      or text_value(message.revision_token) == "" then
    return {}
  end
  local kind = text_value(message.kind):lower()
  if kind == "plan" then
    return { "approve", "revise", "reject" }
  end
  return { "reply" }
end

function M.inbox_wire_text(message, action, note)
  local text = string.format(
    "[HERDR INBOX ACTION] message=%s plan=%s action=%s",
    text_value(message and message.id),
    text_value(message and message.planId),
    text_value(action)
  )
  local clean_note = trimmed(note)
  if clean_note ~= "" then
    text = text .. "\nTech Lead note: " .. clean_note
  end
  return text
end

function M.inbox_summary_label(summary, project_id)
  if type(summary) ~= "table" then
    return "Inbox ?"
  end
  if tostring(summary.project_id or "") ~= tostring(project_id or "") then
    return "Inbox ?"
  end
  if summary.error then
    return "Inbox ?"
  end
  if summary.loading and not summary.loaded then
    return "Inbox ..."
  end
  if not summary.loaded then
    return "Inbox ?"
  end
  return string.format(
    "Inbox %d/%d",
    math.max(0, tonumber(summary.unread_count) or 0),
    math.max(0, tonumber(summary.urgent_count) or 0)
  )
end

function M.dashboard_result(raw)
  local result = type(raw) == "table" and raw or {}
  local state = "unknown"
  if result.available == false then
    state = "unavailable"
  elseif result.available == true and type(result.workers) == "table" then
    state = "ready"
  end
  local manager = nil
  if type(result.manager) == "table" then
    manager = M.agent(result.manager)
    if manager.role == "" then
      manager.role = "manager"
    end
    manager.is_manager = true
  end
  local workers = {}
  if type(result.workers) == "table" then
    for index, entry in ipairs(result.workers) do
      local worker = M.agent(entry, index)
      if worker.role == "" or worker.is_manager then
        worker.role = "worker"
      end
      worker.is_manager = false
      table.insert(workers, worker)
    end
  end
  local counts = type(result.counts) == "table" and result.counts or {}
  local total = tonumber(counts.total)
  if total == nil then
    total = #workers
  end
  local approval_workers = {}
  for _, worker in ipairs(workers) do
    if worker.status == "needs approval" then
      table.insert(approval_workers, worker)
    end
  end
  local needs_approval = tonumber(counts.needs_approval)
  if needs_approval == nil then
    needs_approval = #approval_workers
  end
  local roles = {}
  local role_counts = {}
  local models = {}
  local model_counts = {}
  for _, worker in ipairs(workers) do
    local role = M.agent_role_label(worker)
    if role == "" then
      role = "worker"
    end
    if role_counts[role] == nil then
      role_counts[role] = 0
      table.insert(roles, { name = role, count = 0 })
    end
    role_counts[role] = role_counts[role] + 1
    for _, item in ipairs(roles) do
      if item.name == role then
        item.count = role_counts[role]
        break
      end
    end
    local model = text_value(worker.model)
    if model ~= "" then
      if model_counts[model] == nil then
        model_counts[model] = 0
        table.insert(models, { name = model, count = 0 })
      end
      model_counts[model] = model_counts[model] + 1
      for _, item in ipairs(models) do
        if item.name == model then
          item.count = model_counts[model]
          break
        end
      end
    end
  end
  local reason = ""
  for _, key in ipairs({ "reason", "message", "why", "offline_reason" }) do
    if type(result[key]) == "string" and result[key] ~= "" then
      reason = result[key]
      break
    end
  end
  return {
    raw = result,
    state = state,
    manager = manager,
    workers = workers,
    roles = roles,
    models = models,
    total = total,
    needs_approval = needs_approval,
    approval_workers = approval_workers,
    reason = reason,
  }
end

local function marker_attrs(attrs)
  local values = {}
  for key, value in tostring(attrs or ""):gmatch("([%w_%-]+)%s*=%s*([^%s]+)") do
    value = value:gsub('^["\']', ""):gsub('["\']$', ""):gsub("[%*`]+$", "")
    values[key:lower()] = value
  end
  return values
end

local function herdr_pr_comment_marker(text)
  local attrs = text:match("<!%-%-%s*[Hh][Ee][Rr][Dd][Rr]%-[Pp][Rr]%s+([^>]-)%s*%-%->")
  if not attrs then
    return nil, nil
  end
  local values = marker_attrs(attrs)
  local worker = values.worker or values["worker-role"] or values.role
  local assignment = values.assignment or values["assignment-id"]
  if worker ~= nil then
    worker = trimmed(worker)
    if worker == "" then
      worker = nil
    end
  end
  if assignment ~= nil then
    assignment = trimmed(assignment)
    if assignment == "" then
      assignment = nil
    end
  end
  local project = values.project
  if project ~= nil then
    project = trimmed(project)
    if project == "" then
      project = nil
    end
  end
  return worker, assignment, project
end

local function herdr_pr_json_marker(text)
  local lower = text:lower()
  local start = lower:find("herdr_pr", 1, true)
  if not start then
    return nil, nil
  end
  local rest = text:sub(start + 8)
  local brace = rest:find("{", 1, true)
  if not brace then
    return nil, nil
  end
  local depth = 0
  local in_string = false
  local escape = false
  local finish = nil
  for index = brace, #rest do
    local char = rest:sub(index, index)
    if in_string then
      if escape then
        escape = false
      elseif char == "\\" then
        escape = true
      elseif char == '"' then
        in_string = false
      end
    elseif char == '"' then
      in_string = true
    elseif char == "{" then
      depth = depth + 1
    elseif char == "}" then
      depth = depth - 1
      if depth == 0 then
        finish = index
        break
      end
    end
  end
  if not finish then
    return nil, nil
  end
  local ok, decoded = pcall(vim.json.decode, rest:sub(brace, finish))
  if not ok or type(decoded) ~= "table" then
    return nil, nil
  end
  local worker = decoded.worker or decoded.worker_role or decoded.workerRole or decoded.role
  if type(worker) == "table" then
    worker = worker.name or worker.id or worker.role
  end
  local assignment = decoded.assignment or decoded.assignment_id or decoded.assignmentId or decoded.id
  if worker ~= nil then
    worker = trimmed(tostring(worker))
    if worker == "" then
      worker = nil
    end
  end
  if assignment ~= nil then
    assignment = trimmed(tostring(assignment))
    if assignment == "" then
      assignment = nil
    end
  end
  local project = decoded.project or decoded.project_id or decoded.projectId
  if project ~= nil then
    project = trimmed(tostring(project))
    if project == "" then
      project = nil
    end
  end
  return worker, assignment, project
end

local function pull_markers(text)
  text = text_value(text)
  if text == "" then
    return nil, nil
  end
  local worker = text:match("[Hh]erdr[%- ]?[Ww]orker%s*[:=]%s*([^%c]+)")
    or text:match("[Hh]erdr[%- ]?[Ww]orker[%- ]?[Rr]ole%s*[:=]%s*([%w_-]+)")
    or text:match("herdr%.worker%-role%s*[=:]%s*([%w_-]+)")
  local assignment = text:match("herdr%.assignment%s*[=:]%s*([^%s,;]+)")
    or text:match("[Hh]erdr[%- ]?[Aa]ssignment%s*[:=]%s*([^%s,;]+)")
  if worker then
    worker = trimmed(worker):gsub("[%*`]+$", "")
  end
  if assignment then
    assignment = trimmed(assignment):gsub("[%*`]+$", "")
  end
  local comment_worker, comment_assignment, comment_project = herdr_pr_comment_marker(text)
  local json_worker, json_assignment, json_project = herdr_pr_json_marker(text)
  if worker == nil then
    worker = comment_worker or json_worker
  end
  if assignment == nil then
    assignment = comment_assignment or json_assignment
  end
  local project = comment_project or json_project
  return worker, assignment, project
end

function M.pull(raw, index, project_id)
  if type(raw) ~= "table" then
    raw = {}
  end
  local body = text_value(raw.body or raw.description)
  local head = text_value(raw.headRefName or raw.head_ref or raw.head)
  local base = text_value(raw.baseRefName or raw.base_ref or raw.base)
  local title = text_value(raw.title or raw.name)
  if title == "" then
    title = "(untitled)"
  end
  local worker = raw.worker
  if type(worker) == "table" then
    worker = text_value(worker.name or worker.id or worker.role)
  end
  if worker == false then
    worker = nil
  elseif worker == true then
    worker = "worker"
  else
    worker = trimmed(worker)
    if worker == "" then
      worker = nil
    end
  end
  local assignment = trimmed(raw.assignment)
  local marker_body_w, marker_body_a, marker_body_p = pull_markers(body)
  local marker_head_w, marker_head_a, marker_head_p = pull_markers(head)
  local marker_title_w, marker_title_a, marker_title_p = pull_markers(title)
  local marker_project = marker_body_p or marker_head_p or marker_title_p
  local marker_mismatch = project_id ~= nil and marker_project ~= nil
    and tostring(marker_project) ~= tostring(project_id)
  if not marker_mismatch then
    if worker == nil then
      worker = marker_body_w or marker_head_w or marker_title_w
    end
    if assignment == "" then
      assignment = marker_body_a or marker_head_a or marker_title_a or ""
    end
  end
  if worker == nil and assignment ~= "" then
    worker = "worker"
  end
  local checks = {}
  if type(raw.checks) == "table" then
    for check_index, check in ipairs(raw.checks) do
      if type(check) == "table" then
        table.insert(checks, {
          name = trimmed(check.name or check.context or check.title or ("check-" .. tostring(check_index))),
          status = trimmed(check.status or check.state),
          conclusion = trimmed(check.conclusion or check.result),
        })
      elseif type(check) == "string" and check ~= "" then
        table.insert(checks, { name = check, status = "", conclusion = "" })
      end
    end
  end
  local number = tonumber(raw.number or raw.id)
  if number == nil then
    number = raw.number or raw.id or index or 0
  end
  local author = raw.author
  if type(author) == "table" then
    author = text_value(author.login or author.name or author.string)
  else
    author = trimmed(author)
  end
  local is_draft = raw.isDraft == true or raw.is_draft == true or raw.draft == true
  local review = trimmed(raw.reviewDecision or raw.review_decision or raw.review)
  local state = trimmed(raw.state or raw.status)
  local url = trimmed(raw.url or raw.html_url)
  return {
    raw = raw,
    number = number,
    number_text = tostring(number),
    title = title,
    url = url,
    state = state,
    isDraft = is_draft,
    author = author,
    baseRefName = base,
    headRefName = head,
    reviewDecision = review,
    worker = worker,
    assignment = assignment,
    is_worker = worker ~= nil or assignment ~= "",
    body = body,
    checks = checks,
    index = index,
  }
end

function M.pulls_list(result, project_id)
  local raw = type(result) == "table" and result or {}
  local list = raw.pulls
  if type(list) ~= "table" then
    list = {}
  end
  local pulls = {}
  for index, entry in ipairs(list) do
    table.insert(pulls, M.pull(entry, index, project_id))
  end
  return pulls
end

return M
