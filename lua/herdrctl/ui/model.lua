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
  for _, value in ipairs({ ... }) do
    if type(value) == "string" and value ~= "" then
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
  local role = as_string(raw.role or raw.agent_role or labels["herdr.role"], "")
  if role == "" and (raw.is_manager == true or raw.manager == true) then
    role = "manager"
  end
  local worker_role = as_string(raw.worker_role, "")
  if worker_role == "" then
    worker_role = as_string(raw.workerRole, "")
  end
  if worker_role == "" then
    worker_role = as_string(labels["herdr.worker-role"], "")
  end
  if worker_role == "" then
    worker_role = as_string(raw["herdr.worker-role"], "")
  end
  local name = as_string(raw.name or raw.agent_name or raw.label or raw.agent_id or id, id)
  if role == "manager" and type(raw.title) == "string" and raw.title ~= "" then
    name = raw.title
  end
  local kind = "agent"
  for _, candidate in ipairs({
    raw.agent_kind,
    raw.agent,
    raw.kind,
    raw.type,
    raw.agent_type,
    labels["herdr.agent"],
    labels["agent"],
  }) do
    if type(candidate) == "string" and candidate ~= "" then
      kind = candidate
      break
    end
  end
  local agent_kind = ""
  for _, candidate in ipairs({
    raw.agent_kind,
    raw.agent,
    labels["herdr.agent"],
    labels["agent"],
  }) do
    if type(candidate) == "string" and candidate ~= ""
        and candidate ~= "agent" and candidate ~= "worker" and candidate ~= "manager" then
      agent_kind = candidate
      break
    end
  end
  if agent_kind == "" and kind ~= "agent" and kind ~= "worker"
      and kind ~= "manager" and kind ~= "session" and kind ~= "shell" then
    agent_kind = kind
  end
  local model_name = as_string(raw.model or raw.model_name or raw.model_id or raw.agent_model, "")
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
  local agent_kind = agent.agent_kind
  if type(agent_kind) ~= "string" or agent_kind == "" then
    agent_kind = agent.kind
  end
  if type(agent_kind) == "string" and agent_kind ~= ""
      and agent_kind ~= "agent" and agent_kind ~= "worker"
      and agent_kind ~= "manager" and agent_kind ~= "session" and agent_kind ~= "shell" then
    table.insert(parts, agent_kind)
  end
  if type(agent.model) == "string" and agent.model ~= "" then
    table.insert(parts, agent.model)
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

return M
