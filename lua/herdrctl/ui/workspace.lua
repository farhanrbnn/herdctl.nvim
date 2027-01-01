local api = vim.api
local config = require("herdrctl.config")
local backend = require("herdrctl.ui.backend")
local model = require("herdrctl.ui.model")
local explorer = require("herdrctl.ui.explorer")
local tabbar = require("herdrctl.ui.tabbar")
local terminal = require("herdrctl.ui.terminal")
local dialogs = require("herdrctl.ui.dialogs")
local actions = require("herdrctl.ui.actions")

local M = {}

local state = nil
local tab_counter = 0
local open_feature_panel

local function alive(ws)
  return state == ws and ws ~= nil and ws.open and api.nvim_tabpage_is_valid(ws.tabpage)
end

local function close_feature_dialog(ws)
  if not ws or not ws.dialog or ws.dialog.closed then
    return
  end
  if ws.dialog.feature then
    ws.dialog:close()
  end
end

local function empty_inbox_summary(project_id)
  return {
    project_id = project_id,
    messages = {},
    unread_count = 0,
    urgent_count = 0,
    loading = false,
    loaded = false,
    error = nil,
  }
end

local function reset_inbox_summary(ws)
  if not ws then
    return
  end
  ws.inbox = empty_inbox_summary(nil)
  if alive(ws) then
    tabbar.render(ws)
  end
end

local function clipboard_provider_available()
  local ok, available = pcall(vim.fn.has, "clipboard")
  return ok and tonumber(available) == 1
end

local function set_register(register, text)
  local ok, result = pcall(vim.fn.setreg, register, text, "c")
  return ok and result == 0
end

local function copy_to_clipboard(text)
  if clipboard_provider_available() then
    for _, register in ipairs({ "+", "*" }) do
      if set_register(register, text) then
        return "clipboard"
      end
    end
  end
  if set_register('"', text) then
    return "register"
  end
  return "failed"
end

local function next_token(ws, key)
  ws.tokens[key] = (ws.tokens[key] or 0) + 1
  return ws.tokens[key]
end

local function invalidate_tokens(ws, ...)
  for _, key in ipairs({ ... }) do
    ws.tokens[key] = (ws.tokens[key] or 0) + 1
  end
end

local function token_ok(ws, key, token)
  return alive(ws) and ws.tokens[key] == token
end

local function selected_machine(ws)
  return model.find_by_id(ws.machines or {}, ws.selected_machine_id)
end

local function selected_project(ws)
  return model.find_by_id(ws.projects or {}, ws.selected_project_id)
end

function M.update_inbox_summary(ws, project_id, result, already_normalized)
  if not ws or not ws.open then
    return false
  end
  if tostring(ws.selected_project_id or "") ~= tostring(project_id or "") then
    return false
  end
  local summary
  if already_normalized then
    summary = {
      messages = type(result) == "table" and type(result.messages) == "table" and result.messages or {},
      unread_count = math.max(0, tonumber(type(result) == "table" and result.unread_count or 0) or 0),
      urgent_count = math.max(0, tonumber(type(result) == "table" and result.urgent_count or 0) or 0),
    }
  else
    summary = model.inbox_summary(result)
  end
  ws.inbox = ws.inbox or empty_inbox_summary(project_id)
  ws.inbox.project_id = project_id
  ws.inbox.messages = summary.messages
  ws.inbox.unread_count = summary.unread_count
  ws.inbox.urgent_count = summary.urgent_count
  ws.inbox.loading = false
  ws.inbox.loaded = true
  ws.inbox.error = nil
  if alive(ws) then
    tabbar.render(ws)
  end
  return true
end

local function load_inbox_summary(ws, opts)
  opts = opts or {}
  if not alive(ws) then
    return false
  end
  local token = next_token(ws, "inbox_summary")
  local project = selected_project(ws)
  if not project then
    ws.inbox = empty_inbox_summary(nil)
    tabbar.render(ws)
    return false
  end
  local project_id = project.id
  if type(ws.inbox) ~= "table" or tostring(ws.inbox.project_id or "") ~= tostring(project_id) then
    ws.inbox = empty_inbox_summary(project_id)
  end
  ws.inbox.project_id = project_id
  ws.inbox.loading = true
  tabbar.render(ws)
  backend.call("inbox", "list", { project_id = model.input_id(project) }, function(err, result)
    if not token_ok(ws, "inbox_summary", token) then
      return
    end
    local current = selected_project(ws)
    if not current or tostring(current.id) ~= tostring(project_id) then
      return
    end
    ws.inbox = ws.inbox or empty_inbox_summary(project_id)
    ws.inbox.project_id = project_id
    ws.inbox.loading = false
    if err then
      ws.inbox.error = backend.normalize_error(err) or { kind = "error", message = "Unknown error" }
      ws.inbox.loaded = false
    else
      local summary = model.inbox_summary(result)
      ws.inbox.messages = summary.messages
      ws.inbox.unread_count = summary.unread_count
      ws.inbox.urgent_count = summary.urgent_count
      ws.inbox.error = nil
      ws.inbox.loaded = true
    end
    if alive(ws) then
      tabbar.render(ws)
    end
    if type(opts.on_done) == "function" then
      opts.on_done(ws.inbox)
    end
  end)
  return true
end

local function stop_inbox_watcher(ws)
  if not ws then
    return
  end
  local timer = ws.inbox_timer
  ws.inbox_timer = nil
  if timer then
    pcall(timer.stop, timer)
    pcall(timer.close, timer)
  end
end

local function start_inbox_watcher(ws)
  stop_inbox_watcher(ws)
  local interval = tonumber(config.get().inbox_refresh_ms)
  if interval == nil or interval <= 0 then
    return
  end
  local uv = vim.uv or vim.loop
  if not uv or type(uv.new_timer) ~= "function" then
    return
  end
  local timer = uv.new_timer()
  if not timer then
    return
  end
  ws.inbox_timer = timer
  timer:start(interval, interval, vim.schedule_wrap(function()
    if ws.inbox_timer ~= timer then
      return
    end
    if not alive(ws) then
      stop_inbox_watcher(ws)
      return
    end
    if api.nvim_get_current_tabpage() ~= ws.tabpage then
      return
    end
    if not selected_project(ws) then
      return
    end
    if type(ws.inbox) == "table" and ws.inbox.loading then
      return
    end
    load_inbox_summary(ws, { watcher = true })
  end))
end

local function explicit_project_ids(source)
  local ids = {}
  local function add(value)
    if type(value) == "string" and value ~= "" then
      table.insert(ids, value)
    end
  end
  if type(source) ~= "table" then
    return ids
  end
  add(source.project_id)
  add(source.projectId)
  local labels = type(source.labels) == "table" and source.labels or {}
  add(labels["herdr.project"])
  if type(source.raw) == "table" then
    local raw = source.raw
    add(raw.project_id)
    add(raw.projectId)
    local raw_labels = type(raw.labels) == "table" and raw.labels or {}
    add(raw_labels["herdr.project"])
  end
  return ids
end

local function project_record_state(record, project_id)
  local ids = explicit_project_ids(record)
  if #ids == 0 then
    return nil
  end
  for _, id in ipairs(ids) do
    if tostring(id) ~= tostring(project_id) then
      return false
    end
  end
  return true
end

local function session_matches_selected_project(session, project_id)
  local labels = session.labels or {}
  local match = tostring(session.project_id or "") == tostring(project_id)
    or tostring(labels["herdr.project"] or "") == tostring(project_id)
  return match
end

local function enrich_agent_from_sessions(ws, agent)
  for _, session in ipairs(ws.sessions or {}) do
    if tostring(session.id) == tostring(agent.session_id or agent.id) then
      if (agent.machine_id == nil or agent.machine_id == "") and session.machine_id ~= nil then
        agent.machine_id = session.machine_id
      end
      if (agent.model == nil or agent.model == "") and session.model and session.model ~= "" then
        agent.model = session.model
      end
      if (agent.status == nil or agent.status == "" or agent.status == "unknown")
          and session.status and session.status ~= "unknown" then
        agent.status = session.status
        agent.status_raw = session.status_raw
      end
      break
    end
  end
end

local function copy_agent(agent)
  local copy = {}
  for key, value in pairs(agent) do
    copy[key] = value
  end
  return copy
end

local function rebuild_agents(ws)
  local project = selected_project(ws)
  local agents = {}
  local seen = {}
  local function push(agent)
    if project_record_state(agent, project.id) == false then
      return
    end
    local key = tostring(agent.role or "") .. "|" .. tostring(agent.session_id or agent.id)
    if not seen[key] then
      seen[key] = true
      table.insert(agents, agent)
    end
  end
  if not project then
    ws.agents = agents
    return
  end

  local manager_added = false
  local authoritative_manager = ws.workers_manager
  if authoritative_manager ~= nil then
    if project_record_state(authoritative_manager, project.id) == false then
      authoritative_manager = nil
    else
      local manager = copy_agent(authoritative_manager)
      manager.role = "manager"
      manager.is_manager = true
      manager.project_id = manager.project_id or project.id
      if manager.session_id == nil or manager.session_id == "" then
        manager.session_id = manager.raw and (manager.raw.address or manager.raw.session_id) or nil
      end
      enrich_agent_from_sessions(ws, manager)
      push(manager)
      manager_added = true
    end
  end

  local hint = ws.manager_hint
  if not manager_added and hint and tostring(hint.project_id) == tostring(project.id)
      and type(hint.raw) == "table" then
    if project_record_state({ raw = hint.raw, project_id = hint.project_id }, project.id) ~= false then
      local raw = {}
      for key, value in pairs(hint.raw) do
        raw[key] = value
      end
      raw.kind = raw.kind or raw.agent_kind
      raw.role = "manager"
      raw.project_id = project.id
      if not raw.title or raw.title == "" then
        raw.title = (type(hint.raw.name) == "string" and hint.raw.name) or nil
      end
      local hint_agent = model.agent(raw)
      hint_agent.role = "manager"
      hint_agent.is_manager = true
      hint_agent.project_id = project.id
      if hint_agent.session_id == nil or hint_agent.session_id == "" then
        hint_agent.session_id = hint.raw.address or hint.raw.session_id or hint.raw.terminal_id
      end
      enrich_agent_from_sessions(ws, hint_agent)
      push(hint_agent)
      if seen[tostring(hint_agent.role) .. "|" .. tostring(hint_agent.session_id or hint_agent.id)] then
        manager_added = true
      end
    end
  end

  if not manager_added then
    for _, session in ipairs(ws.sessions or {}) do
      if session.role == "manager" and session_matches_selected_project(session, project.id)
          and project_record_state(session, project.id) ~= false then
        local raw = {}
        if type(session.raw) == "table" then
          for key, value in pairs(session.raw) do
            raw[key] = value
          end
        end
        raw.kind = raw.kind or session.kind
        raw.role = "manager"
        raw.project_id = project.id
        if (not raw.title or raw.title == "") and session.title then
          raw.title = session.title
        end
        if (not raw.name or raw.name == "") and session.title then
          raw.name = session.title
        end
        local agent = model.agent(raw)
        agent.role = "manager"
        agent.is_manager = true
        agent.session_id = session.raw_id or session.id
        agent.project_id = project.id
        if agent.machine_id == nil and session.machine_id ~= nil then
          agent.machine_id = session.machine_id
        end
        enrich_agent_from_sessions(ws, agent)
        push(agent)
      end
    end
  end

  for _, worker in ipairs(ws.workers or {}) do
    local agent = copy_agent(worker)
    if agent.role == nil or agent.role == "" then
      agent.role = "worker"
    end
    if agent.role == "manager" then
      if not manager_added then
        agent.is_manager = true
        enrich_agent_from_sessions(ws, agent)
        push(agent)
        manager_added = true
      end
    else
      enrich_agent_from_sessions(ws, agent)
      push(agent)
    end
  end
  ws.agents = agents
end

local function single_line_text(value)
  local text = tostring(value or "")
  text = text:gsub("\r\n", " "):gsub("[\r\n]+", " ")
  return text
end

local function effective_transient(ws)
  if ws.last_error and ws.status and ws.status.kind == "error" then
    local err = ws.last_error
    return "error", string.format(
      "Error [%s]: %s",
      tostring(err.kind or "error"),
      single_line_text(err.message or "")
    )
  end
  local loading = {}
  for _, name in ipairs({ "machines", "projects", "workers", "sessions", "agents" }) do
    if ws.loading and ws.loading[name] then
      table.insert(loading, name)
    end
  end
  if #loading > 0 then
    return "info", "Loading " .. table.concat(loading, ", ") .. "..."
  end
  local status = ws.status or {}
  local kind = status.kind or "info"
  local message = single_line_text(status.message or "Ready")
  if kind == "error" then
    return "error", "Error: " .. message
  elseif kind == "warn" then
    return "warn", "Warning: " .. message
  end
  return kind, message
end

local function close_transient_window(ws, clear)
  if not ws then
    return
  end
  if ws.transient_win and api.nvim_win_is_valid(ws.transient_win) then
    pcall(api.nvim_win_close, ws.transient_win, true)
  end
  if ws.transient_buf and api.nvim_buf_is_valid(ws.transient_buf) then
    pcall(api.nvim_buf_delete, ws.transient_buf, { force = true })
  end
  ws.transient_win = nil
  ws.transient_buf = nil
  if clear then
    ws.transient = nil
  end
end

local function transient_group(kind)
  if kind == "error" then
    return "DiagnosticError"
  elseif kind == "warn" then
    return "DiagnosticWarn"
  elseif kind == "success" then
    return "DiagnosticOk"
  end
  return "DiagnosticInfo"
end

local function transient_layout(ws, message)
  local area_width = api.nvim_win_get_width(ws.area_win)
  local area_height = api.nvim_win_get_height(ws.area_win)
  local max_content = math.max(3, area_width - 4)
  local content_width = math.min(max_content, math.max(6, model.display_width(message) + 2))
  local outer_width = content_width + 2
  local outer_height = 3
  return {
    content_width = content_width,
    row = math.max(0, area_height - outer_height),
    col = math.max(0, area_width - outer_width),
  }
end

local function layout_transient_window(ws)
  local transient = ws.transient
  if not transient or not ws.transient_win or not api.nvim_win_is_valid(ws.transient_win) then
    return
  end
  if not ws.area_win or not api.nvim_win_is_valid(ws.area_win) then
    return
  end
  local layout = transient_layout(ws, transient.message)
  local clipped = model.clip_text(transient.message, layout.content_width)
  if ws.transient_buf and api.nvim_buf_is_valid(ws.transient_buf) then
    pcall(api.nvim_buf_set_option, ws.transient_buf, "modifiable", true)
    api.nvim_buf_set_lines(ws.transient_buf, 0, -1, false, { clipped })
    pcall(api.nvim_buf_set_option, ws.transient_buf, "modifiable", false)
    local ns = api.nvim_get_namespaces()["herdrctl-transient"]
    if not ns then
      ns = api.nvim_create_namespace("herdrctl-transient")
    end
    api.nvim_buf_clear_namespace(ws.transient_buf, ns, 0, -1)
    pcall(api.nvim_buf_set_extmark, ws.transient_buf, ns, 0, 0, {
      end_col = #clipped,
      hl_group = transient_group(transient.kind),
    })
  end
  pcall(api.nvim_win_set_config, ws.transient_win, {
    relative = "win",
    win = ws.area_win,
    row = layout.row,
    col = layout.col,
    width = layout.content_width,
    height = 1,
  })
end

local function show_transient(ws, kind, message)
  close_transient_window(ws, false)
  ws.transient = { kind = kind or "info", message = single_line_text(message or "") }
  if not ws.area_win or not api.nvim_win_is_valid(ws.area_win) then
    return
  end
  local buf = api.nvim_create_buf(false, true)
  vim.bo[buf].bufhidden = "wipe"
  vim.bo[buf].swapfile = false
  vim.bo[buf].buflisted = false
  vim.bo[buf].filetype = "herdrctl-transient"
  vim.bo[buf].modifiable = false
  ws.transient_buf = buf
  local layout = transient_layout(ws, ws.transient.message)
  local ok, win = pcall(api.nvim_open_win, buf, false, {
    relative = "win",
    win = ws.area_win,
    row = layout.row,
    col = layout.col,
    width = layout.content_width,
    height = 1,
    style = "minimal",
    border = "rounded",
    focusable = false,
    zindex = 40,
    noautocmd = true,
  })
  if not ok then
    pcall(api.nvim_buf_delete, buf, { force = true })
    ws.transient_buf = nil
    ws.transient = nil
    return
  end
  ws.transient_win = win
  vim.wo[win].wrap = false
  vim.wo[win].winhl = "Normal:NormalFloat,FloatBorder:FloatBorder"
  layout_transient_window(ws)
end

local function sync_transient(ws)
  local kind, message = effective_transient(ws)
  message = single_line_text(message)
  if type(message) ~= "string" or message == "" then
    return
  end
  local key = tostring(kind) .. "\0" .. message
  if ws._transient_key == key then
    return
  end
  ws._transient_key = key
  show_transient(ws, kind, message)
  ws.transient_token = (ws.transient_token or 0) + 1
  local token = ws.transient_token
  local timeout = tonumber(config.get().transient_timeout_ms)
  if timeout == nil then
    timeout = 4000
  end
  if timeout > 0 then
    vim.defer_fn(function()
      if alive(ws) and ws.transient_token == token then
        close_transient_window(ws, true)
      end
    end, timeout)
  end
end

local function render(ws)
  if not alive(ws) then
    return
  end
  explorer.render(ws)
  tabbar.render(ws)
  sync_transient(ws)
end

local function set_status_state(ws, kind, message, opts)
  ws.status = { kind = kind or "info", message = tostring(message or "") }
  if (kind or "info") ~= "error" and not (opts and opts.keep_error) then
    ws.last_error = nil
  end
  ws._transient_key = nil
end

local function set_status(ws, kind, message)
  if not alive(ws) then
    return
  end
  set_status_state(ws, kind, message)
  render(ws)
end

function M.set_status_message(ws, kind, message)
  if alive(ws) then
    set_status(ws, kind, message)
  end
end

function M.clear_error(ws, context, message)
  if not alive(ws) then
    return false
  end
  if ws.last_error and (context == nil or ws.last_error.context == context) then
    ws.last_error = nil
    if ws.status and ws.status.kind == "error" then
      ws.status = { kind = "info", message = message or "Ready" }
    end
    render(ws)
    return true
  end
  return false
end

function M.report_error(ws, err, context)
  if not alive(ws) then
    return
  end
  local normalized = backend.normalize_error(err) or { kind = "error", message = "Unknown error" }
  normalized.context = context
  ws.last_error = normalized
  set_status_state(ws, "error", tostring(normalized.kind) .. ": " .. tostring(normalized.message), { keep_error = true })
  render(ws)
  if config.get().notify_errors ~= false then
    local prefix = context and ("Herdr " .. tostring(context) .. ": ") or "Herdr: "
    local text = prefix .. "[" .. tostring(normalized.kind) .. "] " .. tostring(normalized.message)
    if type(normalized.hint) == "string" and normalized.hint ~= "" then
      text = text .. "\nHint: " .. normalized.hint
    end
    local interactive_command = normalized.interactive_command
    if not interactive_command and type(normalized.interactive) == "table" then
      interactive_command = normalized.interactive.command
    end
    if type(interactive_command) == "string" and interactive_command ~= "" then
      text = text .. "\nRun: " .. interactive_command
    end
    vim.notify(text, vim.log.levels.ERROR)
  end
end

local function render_placeholder(ws)
  local buf = ws.placeholder_buf
  if not buf or not api.nvim_buf_is_valid(buf) then
    return
  end
  local lines = {
    "herdrctl workspace",
    "",
    "No terminal tab open.",
    "t  new shell tab    p  Actions",
    "Select an agent row to attach its terminal.",
    "",
    ":HerdrClose restores the editor; persistent sessions stay alive.",
  }
  pcall(api.nvim_buf_set_option, buf, "modifiable", true)
  api.nvim_buf_set_lines(buf, 0, -1, false, lines)
  pcall(api.nvim_buf_set_option, buf, "modifiable", false)
end

local function make_scratch_buf(filetype)
  local buf = api.nvim_create_buf(false, true)
  vim.bo[buf].bufhidden = "wipe"
  vim.bo[buf].swapfile = false
  vim.bo[buf].buflisted = false
  vim.bo[buf].modifiable = false
  vim.bo[buf].filetype = filetype
  return buf
end

local function focus_explorer(ws)
  if ws and api.nvim_win_is_valid(ws.explorer_win) then
    api.nvim_set_current_win(ws.explorer_win)
  end
end

local function focus_terminal(ws)
  if not ws or not api.nvim_win_is_valid(ws.area_win) then
    return
  end
  api.nvim_set_current_win(ws.area_win)
  local active = nil
  for _, tab in ipairs(ws.terminals or {}) do
    if tab.id == ws.active_terminal_id then
      active = tab
      break
    end
  end
  if active and active.buf and api.nvim_buf_is_valid(active.buf)
      and config.get().auto_insert_terminal ~= false then
    vim.cmd("startinsert")
  end
end

local function notify_detach(tab)
  if not tab or not tab.session_id then
    return
  end
  local service = backend.load_service("sessions")
  if not service or type(service.detach) ~= "function" then
    return
  end
  local raw_id = tab.session and tab.session.raw_id or tab.session_id
  backend.call("sessions", "detach", {
    id = raw_id,
    machine_id = tab.machine_id,
  }, function()
    -- Detach is best effort; closing an attachment never kills a persistent session.
  end)
end

local function close_dialog_instance(ws, opts)
  opts = opts or {}
  if ws and ws.actions_menu then
    actions.close(ws, { restore = opts.restore ~= false })
  end
  if ws and ws.dialog and not ws.dialog.closed then
    ws.dialog:close()
  end
  if ws then
    ws.dialog = nil
  end
end

local function load_machines(ws, opts)
  opts = opts or {}
  local token = next_token(ws, "machines")
  ws.loading.machines = true
  render(ws)
  backend.call("machines", "list", {}, function(err, result)
    if not token_ok(ws, "machines", token) then
      return
    end
    ws.loading.machines = false
    if err then
      M.report_error(ws, err, "machines.list")
      render(ws)
      if opts.on_done then
        opts.on_done(err)
      end
      return
    end
    local normalized = {}
    for index, raw in ipairs(backend.list(result, { "machines" })) do
      table.insert(normalized, model.machine(raw, index))
    end
    ws.machines = normalized
    if opts.select_id ~= nil and model.find_by_id(normalized, opts.select_id) then
      ws.selected_machine_id = model.find_by_id(normalized, opts.select_id).id
    elseif not model.find_by_id(normalized, ws.selected_machine_id) then
      local chosen = nil
      for _, machine in ipairs(normalized) do
        if machine.kind == "local" then
          chosen = machine
          break
        end
      end
      chosen = chosen or normalized[1]
      ws.selected_machine_id = chosen and chosen.id or nil
    end
    if opts.on_done then
      opts.on_done(nil)
    end
    if token_ok(ws, "machines", token) then
      render(ws)
    end
  end)
end

local function load_projects(ws, opts)
  opts = opts or {}
  local token = next_token(ws, "projects")
  ws.loading.projects = true
  render(ws)
  local input = {}
  if opts.machine_id ~= nil then
    input.machine_id = opts.machine_id
  end
  backend.call("projects", "list", input, function(err, result)
    if not token_ok(ws, "projects", token) then
      return
    end
    ws.loading.projects = false
    if err then
      M.report_error(ws, err, "projects.list")
      render(ws)
      if opts.on_done then
        opts.on_done(err)
      end
      return
    end
    local normalized = {}
    for index, raw in ipairs(backend.list(result, { "projects" })) do
      table.insert(normalized, model.project(raw, index))
    end
    ws.projects = normalized
    if opts.on_done then
      opts.on_done(nil)
    end
    if token_ok(ws, "projects", token) then
      render(ws)
    end
  end)
end

local function session_machine_matches(session, wanted_machine, selected)
  if session.machine_id == nil or session.machine_id == "" then
    return true
  end
  local value = tostring(session.machine_id)
  if wanted_machine ~= nil and value == tostring(wanted_machine) then
    return true
  end
  if selected then
    return value == tostring(selected.id) or value == tostring(selected.raw_id)
      or value == tostring(selected.label)
  end
  return false
end

local function load_sessions(ws, opts)
  opts = opts or {}
  local token = next_token(ws, "sessions")
  ws.loading.sessions = true
  render(ws)
  local input = {}
  if opts.machine_id ~= nil then
    input.machine_id = opts.machine_id
  end
  local requested_machine = opts.machine_id
  backend.call("sessions", "list", input, function(err, result)
    if not token_ok(ws, "sessions", token) then
      return
    end
    local current_machine = selected_machine(ws)
    if requested_machine ~= nil and ws.selected_machine_id ~= nil and current_machine ~= nil then
      local current_input = model.input_id(current_machine)
      if tostring(requested_machine) ~= tostring(current_input)
          and tostring(requested_machine) ~= tostring(current_machine.id) then
        return
      end
    end
    ws.loading.sessions = false
    if err then
      M.report_error(ws, err, "sessions.list")
      render(ws)
      if opts.on_done then
        opts.on_done(err)
      end
      return
    end
    local normalized = {}
    for index, raw in ipairs(backend.list(result, { "sessions" })) do
      local session = model.session(raw, index)
      if not session_machine_matches(session, opts.machine_id, current_machine) then
        session = nil
      end
      if session then
        if session.machine_id == nil or session.machine_id == "" then
          if opts.machine_id ~= nil then
            session.machine_id = tostring(opts.machine_id)
          elseif current_machine ~= nil then
            session.machine_id = tostring(current_machine.id)
          end
        end
        table.insert(normalized, session)
      end
    end
    ws.sessions = normalized
    rebuild_agents(ws)
    render(ws)
    if opts.on_done then
      opts.on_done(nil)
    end
  end)
end

local function load_workers(ws, opts)
  opts = opts or {}
  local project = selected_project(ws)
  local token = next_token(ws, "workers")
  if not project then
    ws.workers = {}
    ws.workers_manager = nil
    ws.loading.workers = false
    rebuild_agents(ws)
    render(ws)
    if opts.on_done then
      opts.on_done(nil)
    end
    return
  end
  local project_id = project.id
  local project_input = model.input_id(project)
  ws.loading.workers = true
  render(ws)
  backend.call("projects", "workers", { project_id = project_input }, function(err, result)
    if not token_ok(ws, "workers", token) then
      return
    end
    local current = selected_project(ws)
    if not current or tostring(current.id) ~= tostring(project_id) then
      return
    end
    ws.loading.workers = false
    if err then
      ws.workers = {}
      ws.workers_manager = nil
      rebuild_agents(ws)
      M.report_error(ws, err, "projects.workers")
      render(ws)
      if opts.on_done then
        opts.on_done(err)
      end
      return
    end
    local workers = {}
    local seen = {}
    local authoritative_manager = nil
    local function push_worker(raw)
      if type(raw) ~= "table" then
        return
      end
      local agent = model.agent(raw)
      if agent.role == nil or agent.role == "" then
        agent.role = "worker"
      end
      if project_record_state(agent, project_id) == false then
        return
      end
      if agent.role == "manager" then
        if not authoritative_manager then
          agent.is_manager = true
          authoritative_manager = agent
        end
        return
      end
      agent.role = "worker"
      agent.is_manager = false
      local key = tostring(agent.role) .. "|" .. tostring(agent.session_id or agent.id) .. "|" .. tostring(agent.name)
      if not seen[key] then
        seen[key] = true
        table.insert(workers, agent)
      end
    end
    if type(result) == "table" and type(result.manager) == "table" then
      local manager = model.agent(result.manager)
      if project_record_state(manager, project_id) ~= false then
        manager.role = "manager"
        manager.is_manager = true
        manager.project_id = manager.project_id or project_id
        if manager.session_id == nil or manager.session_id == "" then
          manager.session_id = result.manager.address or result.manager.session_id
            or result.manager.terminal_id
        end
        authoritative_manager = manager
      end
    end
    for _, raw in ipairs(backend.list(result, { "workers", "agents" })) do
      push_worker(raw)
    end
    ws.workers = workers
    ws.workers_manager = authoritative_manager
    rebuild_agents(ws)
    render(ws)
    if opts.on_done then
      opts.on_done(nil)
    end
  end)
end

local function load_detected_agents(ws, callback)
  local token = next_token(ws, "agents")
  ws.loading.agents = true
  render(ws)
  local machine = selected_machine(ws)
  local input = {}
  if machine then
    input.machine_id = model.input_id(machine)
  end
  backend.call("agents", "detect", input, function(err, result)
    if not token_ok(ws, "agents", token) then
      return
    end
    ws.loading.agents = false
    if err then
      render(ws)
      if callback then
        callback(err)
      end
      return
    end
    local agents = {}
    for index, raw in ipairs(backend.list(result, { "agents" })) do
      table.insert(agents, model.detected_agent(raw, index))
    end
    ws.detected_agents = agents
    render(ws)
    if callback then
      callback(nil, agents)
    end
  end)
end

local function apply_project_selection(ws, project)
  local previous = ws.selected_project_id
  local next_id = project and project.id or nil
  if tostring(previous or "") ~= tostring(next_id or "") then
    close_feature_dialog(ws)
    ws.selected_project_id = next_id
    ws.workers = {}
    ws.workers_manager = nil
    ws.loading.workers = false
    invalidate_tokens(ws, "workers", "models", "workflow", "inbox_summary")
    ws.inbox = empty_inbox_summary(nil)
    if next_id == nil then
      ws.manager_hint = nil
    elseif ws.manager_hint and tostring(ws.manager_hint.project_id) ~= tostring(next_id) then
      ws.manager_hint = nil
    end
  end
  if project then
    ws.unregistered_path = nil
  end
  rebuild_agents(ws)
end

local function resolve_project(ws, opts)
  opts = opts or {}
  local machine = selected_machine(ws)
  if opts.apply_requested_path and ws.requested_path and ws.requested_path ~= "" then
    local best = nil
    local best_score = 0
    for _, project in ipairs(ws.projects) do
      local score = model.path_matches(ws.requested_path, project.path)
      if score > 0 then
        if not machine or model.project_belongs_to_machine(project, machine) then
          score = score + 2
        end
        if score > best_score then
          best_score = score
          best = project
        end
      end
    end
    if best then
      ws.unregistered_path = nil
      local machine_changed = false
      if best.machine_id then
        if not machine or not model.project_belongs_to_machine(best, machine) then
          local owner = model.find_by_id(ws.machines, best.machine_id)
          if owner and owner.id ~= ws.selected_machine_id then
            ws.selected_machine_id = owner.id
            machine_changed = true
          end
        end
      end
      if machine_changed then
        ws.sessions = {}
        ws.projects = { best }
        load_sessions(ws, { machine_id = model.input_id(best.machine_id and model.find_by_id(ws.machines, best.machine_id) or best) })
      end
      apply_project_selection(ws, best)
      return best, true
    end
    ws.unregistered_path = ws.requested_path
    apply_project_selection(ws, nil)
    return nil, false
  end
  local existing = selected_project(ws)
  if existing and (not machine or model.project_belongs_to_machine(existing, machine)) then
    ws.unregistered_path = nil
    apply_project_selection(ws, existing)
    return existing, false
  end
  local chosen = nil
  for _, project in ipairs(ws.projects) do
    if not machine or model.project_belongs_to_machine(project, machine) then
      chosen = project
      break
    end
  end
  if chosen then
    ws.unregistered_path = nil
  end
  apply_project_selection(ws, chosen)
  return chosen, false
end

local function reload_machine_data(ws, opts)
  opts = opts or {}
  local machine = selected_machine(ws)
  local machine_input = machine and model.input_id(machine) or nil
  load_sessions(ws, { machine_id = machine_input })
  load_projects(ws, {
    machine_id = machine_input,
    on_done = function(err)
      if not alive(ws) then
        return
      end
      if err then
        ws.workers = {}
        ws.workers_manager = nil
        rebuild_agents(ws)
        reset_inbox_summary(ws)
        render(ws)
        return
      end
      local project = resolve_project(ws, { apply_requested_path = opts.apply_requested_path == true })
      if opts.status and not ws.last_error then
        set_status_state(ws, opts.status_kind or "info", opts.status)
      end
      rebuild_agents(ws)
      render(ws)
      if project then
        load_workers(ws)
        load_inbox_summary(ws)
      else
        ws.workers = {}
        ws.workers_manager = nil
        rebuild_agents(ws)
        reset_inbox_summary(ws)
      end
    end,
  })
end

local function initial_load(ws)
  load_machines(ws, {
    on_done = function(machine_err)
      if not alive(ws) then
        return
      end
      local machine = selected_machine(ws)
      local machine_input = machine and model.input_id(machine) or nil
      load_sessions(ws, { machine_id = machine_input })
      load_projects(ws, {
        machine_id = machine_input,
        on_done = function(projects_err)
          if not alive(ws) then
            return
          end
          if projects_err then
            ws.workers = {}
            ws.workers_manager = nil
            rebuild_agents(ws)
            reset_inbox_summary(ws)
            render(ws)
            if ws.pending_panel then
              local pending = ws.pending_panel
              ws.pending_panel = nil
              if open_feature_panel then
                open_feature_panel(pending)
              end
            end
            return
          end
          local project = resolve_project(ws, { apply_requested_path = true })
          if not ws.last_error and not machine_err then
            if project then
              set_status_state(ws, "info", "Project: " .. project.name)
            elseif ws.unregistered_path then
              set_status_state(ws, "warn", "Project not registered: " .. ws.unregistered_path .. " (press a to add)")
            else
              set_status_state(ws, "info", "No projects registered")
            end
          end
          rebuild_agents(ws)
          render(ws)
          if project then
            load_workers(ws)
            load_inbox_summary(ws)
          else
            ws.workers = {}
            ws.workers_manager = nil
            rebuild_agents(ws)
            reset_inbox_summary(ws)
          end
          if ws.pending_panel then
            local pending = ws.pending_panel
            ws.pending_panel = nil
            if open_feature_panel then
              open_feature_panel(pending)
            end
          end
        end,
      })
    end,
  })
end

local function bind_explorer_maps(ws)
  local keys = config.get().keys.explorer or {}
  local buf = ws.explorer_buf
  local function map(lhs, rhs, desc)
    if not lhs or lhs == "" then
      return
    end
    vim.keymap.set("n", lhs, rhs, {
      buffer = buf,
      silent = true,
      nowait = true,
      desc = desc,
    })
  end
  map(keys.activate, function()
    M.activate_current_row()
  end, "Herdr: activate item")
  map(keys.actions, function()
    M.open_actions_menu()
  end, "Herdr: actions menu")
  map(keys.add_project, function()
    M.open_project_dialog()
  end, "Herdr: register project")
  map(keys.add_machine, function()
    M.open_machine_dialog()
  end, "Herdr: add machine")
  map(keys.manager_setup, function()
    M.open_manager_dialog()
  end, "Herdr: manager setup")
  map(keys.new_shell, function()
    M.new_shell_tab()
  end, "Herdr: new shell tab")
  map(keys.close_terminal, function()
    M.close_active_terminal()
  end, "Herdr: close active terminal tab")
  map(keys.next_terminal, function()
    M.select_relative_terminal(1)
  end, "Herdr: next terminal tab")
  map(keys.prev_terminal, function()
    M.select_relative_terminal(-1)
  end, "Herdr: previous terminal tab")
  map(keys.focus_terminal, function()
    M.focus_terminal()
  end, "Herdr: focus terminal")
  map(keys.refresh, function()
    M.refresh()
  end, "Herdr: refresh")
  map(keys.close, function()
    M.close()
  end, "Herdr: close workspace")
  map(keys.help, function()
    M.open_help_dialog()
  end, "Herdr: help")
end

local function bind_tabbar_maps(ws)
  local keys = config.get().keys.tabbar or {}
  local buf = ws.tabbar_buf
  local function map(mode, lhs, rhs, desc)
    if not lhs or lhs == "" then
      return
    end
    vim.keymap.set(mode, lhs, rhs, {
      buffer = buf,
      silent = true,
      nowait = true,
      desc = desc,
    })
  end
  local function activate_span(span)
    if not span then
      return
    end
    if span.type == "terminal" then
      M.select_terminal_tab(span.id, { focus = true, insert = true })
    elseif span.type == "new_shell" then
      M.new_shell_tab()
    elseif span.type == "actions" then
      M.open_actions_menu()
    elseif span.type == "inbox" then
      M.open_inbox()
    elseif span.type == "dashboard" then
      M.open_dashboard()
    elseif span.type == "pulls" then
      M.open_pulls()
    end
  end
  map("n", keys.activate, function()
    activate_span(tabbar.span_at_cursor(ws))
  end, "Herdr: open tab")
  map("n", "<LeftMouse>", function()
    local mouse = vim.fn.getmousepos()
    if type(mouse) ~= "table" then
      return
    end
    if mouse.winid ~= nil and mouse.winid ~= 0 and mouse.winid ~= ws.tabbar_win then
      return
    end
    local line = tonumber(mouse.line) or 1
    if line ~= 1 then
      return
    end
    local col = math.max(0, (tonumber(mouse.column) or 1) - 1)
    if ws.tabbar_win and api.nvim_win_is_valid(ws.tabbar_win) then
      pcall(api.nvim_win_set_cursor, ws.tabbar_win, {
        1,
        math.min(col, math.max(0, #(ws.tabbar_line or "") - 1)),
      })
    end
    activate_span(tabbar.span_at_cursor(ws))
  end, "Herdr: click tab")
  map("n", keys.actions, function()
    M.open_actions_menu()
  end, "Herdr: actions menu")
  map("n", keys.next_terminal, function()
    M.select_relative_terminal(1)
  end, "Herdr: next terminal tab")
  map("n", keys.prev_terminal, function()
    M.select_relative_terminal(-1)
  end, "Herdr: previous terminal tab")
  map("n", keys.focus_explorer, function()
    M.focus_explorer()
  end, "Herdr: focus explorer")
  map("n", keys.focus_terminal, function()
    M.focus_terminal()
  end, "Herdr: focus terminal")
  map("n", keys.new_shell, function()
    M.new_shell_tab()
  end, "Herdr: new shell tab")
  map("n", keys.close_terminal, function()
    M.close_active_terminal()
  end, "Herdr: close active terminal tab")
  map("n", keys.close, function()
    M.close()
  end, "Herdr: close workspace")
end

local function apply_explorer_width(ws)
  if not ws or not ws.explorer_win or not api.nvim_win_is_valid(ws.explorer_win) then
    return nil
  end
  local configured = tonumber(config.get().explorer_width) or 40
  local max_width = math.max(24, vim.o.columns - 24)
  local width = math.min(math.max(24, configured), max_width)
  pcall(api.nvim_win_set_width, ws.explorer_win, width)
  return width
end

function M.handle_resize(ws, opts)
  ws = ws or state
  if not alive(ws) then
    return false
  end
  opts = opts or {}
  if opts.reapply_width ~= false then
    apply_explorer_width(ws)
  end
  render(ws)
  actions.refresh(ws)
  layout_transient_window(ws)
  if ws.dialog and not ws.dialog.closed and type(ws.dialog.reflow) == "function" then
    pcall(ws.dialog.reflow, ws.dialog)
  end
  return true
end

local function setup_lifecycle(ws)
  local group = api.nvim_create_augroup("HerdrctlWorkspaceLifecycle", { clear = true })
  ws.lifecycle_group = group
  api.nvim_create_autocmd("TabClosed", {
    group = group,
    callback = function()
      vim.schedule(function()
        if state == ws and ws.open and not api.nvim_tabpage_is_valid(ws.tabpage) then
          stop_inbox_watcher(ws)
          close_dialog_instance(ws, { restore = false })
          close_transient_window(ws, true)
          for _, tab in ipairs(ws.terminals or {}) do
            notify_detach(tab)
          end
          terminal.close_all(ws)
          ws.open = false
          if state == ws then
            state = nil
          end
          pcall(api.nvim_del_augroup_by_id, group)
          for _, buf in ipairs({ ws.explorer_buf, ws.tabbar_buf, ws.placeholder_buf }) do
            if buf and api.nvim_buf_is_valid(buf) then
              pcall(api.nvim_buf_delete, buf, { force = true })
            end
          end
        end
      end)
    end,
  })
  api.nvim_create_autocmd("TabLeave", {
    group = group,
    callback = function()
      if not ws.open then
        return
      end
      if ws.inbox_timer ~= nil and api.nvim_get_current_tabpage() == ws.tabpage then
        stop_inbox_watcher(ws)
      end
    end,
  })
  api.nvim_create_autocmd("TabEnter", {
    group = group,
    callback = function()
      vim.schedule(function()
        if not alive(ws) then
          return
        end
        if api.nvim_get_current_tabpage() ~= ws.tabpage then
          return
        end
        if ws.inbox_timer == nil then
          start_inbox_watcher(ws)
        end
      end)
    end,
  })
  api.nvim_create_autocmd("VimResized", {
    group = group,
    callback = function()
      vim.schedule(function()
        if alive(ws) then
          M.handle_resize(ws, { reapply_width = true })
        end
      end)
    end,
  })
  api.nvim_create_autocmd("WinResized", {
    group = group,
    callback = function()
      vim.schedule(function()
        if alive(ws) then
          M.handle_resize(ws, { reapply_width = false })
        end
      end)
    end,
  })
end

local function build_view(ws, opts)
  local original_tab = api.nvim_get_current_tabpage()
  vim.cmd("tabnew")
  tab_counter = tab_counter + 1
  local area_win = api.nvim_get_current_win()
  local placeholder_buf = api.nvim_get_current_buf()
  vim.bo[placeholder_buf].bufhidden = "hide"
  vim.bo[placeholder_buf].swapfile = false
  vim.bo[placeholder_buf].buflisted = false
  vim.bo[placeholder_buf].buftype = "nofile"
  vim.bo[placeholder_buf].filetype = "herdrctl"
  vim.bo[placeholder_buf].modifiable = false

  local explorer_buf = make_scratch_buf("herdrctl-explorer")
  local tabbar_buf = make_scratch_buf("herdrctl-tabbar")

  vim.cmd("topleft vertical split")
  local explorer_win = api.nvim_get_current_win()
  api.nvim_win_set_buf(explorer_win, explorer_buf)
  vim.wo[explorer_win].winfixwidth = true
  vim.wo[explorer_win].number = false
  vim.wo[explorer_win].relativenumber = false
  vim.wo[explorer_win].signcolumn = "no"
  vim.wo[explorer_win].foldcolumn = "0"
  vim.wo[explorer_win].foldenable = false
  vim.wo[explorer_win].wrap = false
  vim.wo[explorer_win].linebreak = false
  vim.wo[explorer_win].cursorline = true
  vim.wo[explorer_win].list = false

  api.nvim_set_current_win(area_win)
  vim.cmd("aboveleft split")
  local tabbar_win = api.nvim_get_current_win()
  api.nvim_win_set_buf(tabbar_win, tabbar_buf)
  vim.wo[tabbar_win].winfixheight = true
  vim.wo[tabbar_win].number = false
  vim.wo[tabbar_win].relativenumber = false
  vim.wo[tabbar_win].signcolumn = "no"
  vim.wo[tabbar_win].foldcolumn = "0"
  vim.wo[tabbar_win].foldenable = false
  vim.wo[tabbar_win].wrap = false
  vim.wo[tabbar_win].cursorline = false
  vim.wo[tabbar_win].list = false
  vim.wo[tabbar_win].winbar = ""
  pcall(api.nvim_win_set_height, tabbar_win, 1)

  vim.wo[area_win].number = false
  vim.wo[area_win].relativenumber = false
  vim.wo[area_win].signcolumn = "no"
  vim.wo[area_win].foldcolumn = "0"

  ws.tabpage = api.nvim_get_current_tabpage()
  ws.original_tabpage = original_tab
  ws.area_win = area_win
  ws.placeholder_buf = placeholder_buf
  ws.explorer_win = explorer_win
  ws.explorer_buf = explorer_buf
  ws.tabbar_win = tabbar_win
  ws.tabbar_buf = tabbar_buf
  ws.build_id = tab_counter
  apply_explorer_width(ws)
  pcall(api.nvim_win_set_buf, area_win, placeholder_buf)

  render_placeholder(ws)
  bind_explorer_maps(ws)
  bind_tabbar_maps(ws)
  setup_lifecycle(ws)
  render(ws)
  api.nvim_set_current_win(explorer_win)
end

local function cleanup_buffers(ws)
  for _, buf in ipairs({ ws.explorer_buf, ws.tabbar_buf, ws.placeholder_buf }) do
    if buf and api.nvim_buf_is_valid(buf) then
      pcall(api.nvim_buf_delete, buf, { force = true })
    end
  end
end

function M.open(opts)
  opts = opts or {}
  local requested = nil
  if type(opts.path) == "string" and opts.path ~= "" then
    requested = model.normalize_path(opts.path)
  end
  if state and state.open and api.nvim_tabpage_is_valid(state.tabpage) then
    api.nvim_set_current_tabpage(state.tabpage)
    focus_explorer(state)
    if state.inbox_timer == nil then
      start_inbox_watcher(state)
    end
    if requested and state.requested_path ~= requested then
      state.requested_path = requested
      if not state.loading.projects then
        local project = resolve_project(state, { apply_requested_path = true })
        if project then
          set_status(state, "info", "Project: " .. project.name)
          load_workers(state)
          load_inbox_summary(state)
        else
          set_status(state, "warn", "Project not registered: " .. requested .. " (press a to add)")
          reset_inbox_summary(state)
        end
      else
        render(state)
      end
    end
    return state
  end
  if state and not state.open then
    state = nil
  end
  local ws = {
    open = true,
    original_tabpage = api.nvim_get_current_tabpage(),
    requested_path = requested,
    unregistered_path = nil,
    machines = {},
    projects = {},
    workers = {},
    workers_manager = nil,
    agents = {},
    sessions = {},
    detected_agents = {},
    terminals = {},
    selected_machine_id = nil,
    selected_project_id = nil,
    active_terminal_id = nil,
    manager_hint = nil,
    inbox = empty_inbox_summary(nil),
    pending_panel = opts.panel,
    inbox_timer = nil,
    loading = {},
    status = { kind = "info", message = "Opening workspace..." },
    last_error = nil,
    tokens = {},
    dialog = nil,
    actions_menu = nil,
    transient = nil,
    transient_win = nil,
    transient_buf = nil,
    _transient_key = nil,
    transient_token = 0,
    explorer_rows = {},
    explorer_lines = {},
    tabbar_spans = {},
  }
  state = ws
  build_view(ws, opts)
  initial_load(ws)
  start_inbox_watcher(ws)
  return ws
end

local function detach_all(ws)
  for _, tab in ipairs(ws.terminals or {}) do
    notify_detach(tab)
  end
end

function M.close()
  local ws = state
  if not ws or not ws.open then
    return false
  end
  ws.open = false
  stop_inbox_watcher(ws)
  state = nil
  ws.transient_token = (ws.transient_token or 0) + 1
  close_dialog_instance(ws, { restore = false })
  close_transient_window(ws, true)
  detach_all(ws)
  terminal.close_all(ws)
  local tab = ws.tabpage
  local was_current = api.nvim_tabpage_is_valid(tab) and api.nvim_get_current_tabpage() == tab
  local target_tab = ws.original_tabpage
  if not api.nvim_tabpage_is_valid(target_tab) then
    target_tab = nil
  end
  if api.nvim_tabpage_is_valid(tab) then
    if not was_current then
      pcall(api.nvim_set_current_tabpage, tab)
    end
    vim.cmd("tabclose!")
  end
  if target_tab and api.nvim_tabpage_is_valid(target_tab) then
    pcall(api.nvim_set_current_tabpage, target_tab)
  end
  if ws.lifecycle_group then
    pcall(api.nvim_del_augroup_by_id, ws.lifecycle_group)
  end
  cleanup_buffers(ws)
  return true
end

function M.is_open()
  return state ~= nil and state.open and api.nvim_tabpage_is_valid(state.tabpage)
end

function M.get_state()
  return state
end

function M.refresh()
  local ws = state
  if not alive(ws) then
    return false
  end
  ws.last_error = nil
  ws.workers = {}
  ws.workers_manager = nil
  ws.loading.workers = false
  ws.manager_hint = nil
  invalidate_tokens(ws, "workers", "models", "workflow", "inbox_summary")
  set_status_state(ws, "info", "Refreshing...")
  render(ws)
  load_machines(ws, {
    on_done = function(err)
      if not alive(ws) then
        return
      end
      local machine = selected_machine(ws)
      local machine_input = machine and model.input_id(machine) or nil
      load_sessions(ws, { machine_id = machine_input })
      load_projects(ws, {
        machine_id = machine_input,
        on_done = function(project_err)
          if not alive(ws) then
            return
          end
          if project_err then
            ws.workers = {}
            ws.workers_manager = nil
            rebuild_agents(ws)
            reset_inbox_summary(ws)
            render(ws)
            return
          end
          local project = resolve_project(ws, { apply_requested_path = false })
          if not err and not project_err and not ws.last_error then
            set_status_state(ws, "success", "Workspace refreshed")
          end
          rebuild_agents(ws)
          render(ws)
          if project then
            load_workers(ws)
            load_inbox_summary(ws)
          else
            ws.workers = {}
            ws.workers_manager = nil
            rebuild_agents(ws)
            reset_inbox_summary(ws)
          end
        end,
      })
    end,
  })
  return true
end

function M.select_machine(machine_id)
  local ws = state
  if not alive(ws) then
    return false
  end
  local machine = model.find_by_id(ws.machines, machine_id)
  if not machine then
    return false
  end
  if ws.selected_machine_id == machine.id then
    return true
  end
  close_feature_dialog(ws)
  invalidate_tokens(ws, "projects", "sessions", "workers", "agents", "models", "workflow", "inbox_summary")
  ws.selected_machine_id = machine.id
  ws.selected_project_id = nil
  ws.projects = {}
  ws.workers = {}
  ws.workers_manager = nil
  ws.loading.workers = false
  ws.manager_hint = nil
  ws.agents = {}
  ws.sessions = {}
  ws.unregistered_path = nil
  ws.selection_user_set = true
  ws.inbox = empty_inbox_summary(nil)
  set_status_state(ws, "info", "Machine: " .. model.machine_label(machine, machine.id))
  render(ws)
  reload_machine_data(ws, {
    apply_requested_path = false,
    status = "Machine: " .. model.machine_label(machine, machine.id),
  })
  return true
end

function M.select_project(project_id)
  local ws = state
  if not alive(ws) then
    return false
  end
  if project_id == nil or project_id == "" then
    close_feature_dialog(ws)
    invalidate_tokens(ws, "workers", "models", "workflow", "inbox_summary")
    ws.loading.workers = false
    apply_project_selection(ws, nil)
    reset_inbox_summary(ws)
    ws.unregistered_path = nil
    set_status(ws, "info", "No project selected")
    return true
  end
  local project = model.find_by_id(ws.projects, project_id)
  if not project then
    return false
  end
  local changed = tostring(ws.selected_project_id or "") ~= tostring(project.id)
  close_feature_dialog(ws)
  invalidate_tokens(ws, "workers", "models", "workflow", "inbox_summary")
  if changed then
    ws.inbox = empty_inbox_summary(nil)
  end
  ws.selected_project_id = project.id
  ws.unregistered_path = nil
  ws.selection_user_set = true
  ws.workers = {}
  ws.workers_manager = nil
  if ws.manager_hint and tostring(ws.manager_hint.project_id) ~= tostring(project.id) then
    ws.manager_hint = nil
  end
  local machine = selected_machine(ws)
  if project.machine_id and (not machine or not model.project_belongs_to_machine(project, machine)) then
    local owner = model.find_by_id(ws.machines, project.machine_id)
    if owner and owner.id ~= ws.selected_machine_id then
      ws.selected_machine_id = owner.id
      ws.sessions = {}
      ws.agents = {}
      invalidate_tokens(ws, "sessions")
      load_sessions(ws, { machine_id = model.input_id(owner) })
    end
  end
  rebuild_agents(ws)
  set_status(ws, "info", "Project: " .. project.name)
  load_workers(ws)
  load_inbox_summary(ws)
  return true
end

function M.select_terminal_tab(tab_id, opts)
  local ws = state
  if not alive(ws) then
    return false
  end
  local ok = terminal.select(ws, tab_id, opts or {})
  if ok then
    render(ws)
  end
  return ok
end

function M.select_relative_terminal(delta, opts)
  local ws = state
  if not alive(ws) or #ws.terminals == 0 then
    return false
  end
  delta = delta or 1
  local active_index = 0
  for index, tab in ipairs(ws.terminals) do
    if tab.id == ws.active_terminal_id then
      active_index = index
      break
    end
  end
  if active_index == 0 then
    active_index = delta >= 0 and 1 or #ws.terminals
  else
    active_index = ((active_index - 1 + delta) % #ws.terminals) + 1
  end
  local target = ws.terminals[active_index]
  local select_opts = opts or {}
  if select_opts.focus == nil then
    select_opts.focus = false
  end
  local ok = terminal.select(ws, target.id, select_opts)
  if ok then
    render(ws)
  end
  return ok
end

function M.focus_terminal()
  local ws = state
  if not alive(ws) then
    return false
  end
  if not api.nvim_win_is_valid(ws.area_win) then
    return false
  end
  focus_terminal(ws)
  return true
end

function M.focus_explorer()
  local ws = state
  if not alive(ws) then
    return false
  end
  if not api.nvim_win_is_valid(ws.explorer_win) then
    return false
  end
  focus_explorer(ws)
  return true
end

function M.activate_row(ws, row)
  if not alive(ws) or not row then
    return false
  end
  if row.type == "machine" then
    return M.select_machine(row.machine.id)
  elseif row.type == "project" then
    return M.select_project(row.project.id)
  elseif row.type == "add_machine" then
    return M.open_machine_dialog() ~= nil
  elseif row.type == "add_project" then
    return M.open_project_dialog() ~= nil
  elseif row.type == "manager_setup" then
    return M.open_manager_dialog() ~= nil
  elseif row.type == "terminal" then
    return M.select_terminal_tab(row.terminal.id, { focus = true, insert = true })
  elseif row.type == "new_shell" then
    M.new_shell_tab()
    return true
  elseif row.type == "session" then
    M.open_session_tab(row.session, { focus = true, insert = true })
    return true
  elseif row.type == "agent" then
    M.open_agent_terminal(row.agent, { focus = true, insert = true })
    return true
  end
  return false
end

function M.activate_current_row()
  local ws = state
  if not alive(ws) then
    return false
  end
  local row = explorer.row_at_cursor(ws)
  return M.activate_row(ws, row)
end

local function resolve_and_open_session(ws, session, opts, callback)
  callback = callback or function() end
  local existing = terminal.find_by_session(ws, session.id, session.machine_id)
  if existing and api.nvim_buf_is_valid(existing.buf) then
    terminal.select(ws, existing.id, opts or {})
    render(ws)
    callback(nil, existing, true)
    return
  end
  local function open_resolved(resolved)
    if not alive(ws) then
      return
    end
    local found = terminal.find_by_session(ws, resolved.id, resolved.machine_id)
    if found and api.nvim_buf_is_valid(found.buf) then
      terminal.select(ws, found.id, opts or {})
      render(ws)
      callback(nil, found, true)
      return
    end
    local tab, open_err = terminal.open(ws, resolved, opts or {})
    if not tab then
      callback(open_err or { kind = "terminal_failed", message = "Failed to open terminal tab" })
      return
    end
    render(ws)
    callback(nil, tab, false)
  end
  if model.has_usable_command(session) then
    open_resolved(session)
    return
  end
  if session.id and session.id ~= "" then
    local base_raw = session.raw or {}
    local original_project_id = session.project_id or base_raw.project_id
    local original_project_name = session.project_name or base_raw.project_name
    local original_machine_id = session.machine_id or base_raw.machine_id
    local input = { id = session.raw_id ~= nil and session.raw_id or session.id }
    if session.machine_id then
      input.machine_id = session.machine_id
    end
    backend.call("sessions", "attach_info", input, function(err, result)
      if not alive(ws) then
        return
      end
      if err then
        callback(err)
        return
      end
      local merged = model.merge_attach_info(session, result)
      if merged.id == nil or merged.id == "" then
        merged.id = session.id
      end
      if (not merged.cwd or merged.cwd == "") and session.cwd ~= "" then
        merged.cwd = session.cwd
      end
      if not merged.machine_id then
        merged.machine_id = original_machine_id
      end
      if not merged.project_id and original_project_id ~= nil then
        merged.project_id = original_project_id
      end
      if (not merged.project_name or merged.project_name == "") and original_project_name then
        merged.project_name = original_project_name
      end
      open_resolved(merged)
    end)
    return
  end
  open_resolved(session)
end

function M.new_shell_tab()
  local ws = state
  if not alive(ws) then
    return false
  end
  local machine = selected_machine(ws)
  local project = selected_project(ws)
  local input = {
    title = "shell",
    cwd = project and project.path or ws.requested_path or vim.fn.getcwd(),
  }
  if machine then
    input.machine_id = model.input_id(machine)
  end
  set_status(ws, "info", "Creating shell tab...")
  backend.call("sessions", "create", input, function(err, result)
    if not alive(ws) then
      return
    end
    if err then
      M.report_error(ws, err, "sessions.create")
      return
    end
    local raw = backend.unwrap(result, "session")
    if type(raw) ~= "table" then
      raw = type(result) == "table" and result or {}
    end
    local session = model.session(raw)
    if type(result) == "table" and result.session ~= nil then
      session = model.merge_attach_info(session, result)
    end
    if session.cwd == "" and input.cwd then
      session.cwd = input.cwd
    end
    if session.machine_id == nil and input.machine_id ~= nil then
      session.machine_id = tostring(input.machine_id)
    end
    if project then
      session.project_id = project.id
      session.project_name = project.name
      session.raw.project_id = project.id
      session.raw.project_name = project.name
    end
    resolve_and_open_session(ws, session, { focus = true, insert = true }, function(open_err, tab, reused)
      if not alive(ws) then
        return
      end
      if open_err then
        M.report_error(ws, open_err, "sessions.attach_info")
        return
      end
      local prefix = reused and "Focused terminal tab: " or "Opened terminal tab: "
      set_status(ws, "success", prefix .. tostring(tab.title or tab.id))
    end)
  end)
  return true
end

function M.open_session_tab(session, opts)
  local ws = state
  if not alive(ws) or not session then
    return false
  end
  local machine = selected_machine(ws)
  if session.machine_id == nil and machine then
    session.machine_id = tostring(model.input_id(machine))
  end
  if session.project_id ~= nil and (session.project_name == nil or session.project_name == "") then
    local project = model.find_by_id(ws.projects or {}, session.project_id)
    if project then
      session.project_name = project.name
      if type(session.raw) == "table" then
        session.raw.project_name = project.name
      end
    end
  end
  resolve_and_open_session(ws, session, opts or { focus = true, insert = true }, function(err, tab, reused)
    if not alive(ws) then
      return
    end
    if err then
      M.report_error(ws, err, "sessions.attach_info")
      return
    end
    local prefix = reused and "Focused terminal tab: " or "Opened terminal tab: "
    set_status(ws, "success", prefix .. tostring(tab.title or tab.id))
  end)
  return true
end

function M.open_agent_terminal(agent, opts)
  local ws = state
  if not alive(ws) or not agent then
    return false
  end
  local raw = {}
  if type(agent.raw) == "table" then
    for key, value in pairs(agent.raw) do
      raw[key] = value
    end
  end
  raw.id = agent.session_id or raw.session_id or raw.terminal_id or raw.address or raw.id
  raw.session_id = agent.session_id or raw.session_id
  raw.attach = raw.attach or raw.attach_command or agent.attach
  raw.title = raw.title or raw.name or agent.name
  raw.kind = raw.kind or agent.kind
  raw.role = raw.role or agent.role
  raw.model = raw.model or agent.model
  raw.status = raw.status or agent.status
  raw.machine_id = raw.machine_id or agent.machine_id or ws.selected_machine_id
  local project = selected_project(ws)
  raw.project_id = raw.project_id or agent.project_id or (project and project.id)
  if not raw.project_name or raw.project_name == "" then
    raw.project_name = project and project.name or ""
  end
  raw.cwd = raw.cwd or (project and project.path or nil)
  local session = model.session(raw)
  local has_session_identifier = agent.session_id ~= nil or raw.session_id ~= nil or raw.terminal_id ~= nil
    or raw.address ~= nil or agent.attach ~= nil or model.has_usable_command(session) or raw.id ~= nil
  if not has_session_identifier then
    M.report_error(ws, {
      kind = "no_session",
      message = "No terminal session is attached to agent " .. tostring(agent.name),
    }, "agent")
    return false
  end
  resolve_and_open_session(ws, session, opts or { focus = true, insert = true }, function(err, tab, reused)
    if not alive(ws) then
      return
    end
    if err then
      M.report_error(ws, err, "sessions.attach_info")
      return
    end
    local prefix = reused and "Focused terminal tab: " or "Opened terminal tab: "
    set_status(ws, "success", prefix .. tostring(tab.title or tab.id))
  end)
  return true
end

function M.close_terminal_tab(tab_id)
  local ws = state
  if not alive(ws) then
    return false
  end
  local target = nil
  for _, tab in ipairs(ws.terminals) do
    if tab.id == tab_id then
      target = tab
      break
    end
  end
  if not target then
    return false
  end
  notify_detach(target)
  local ok = terminal.close(ws, tab_id)
  if ok then
    render(ws)
  end
  return ok
end

function M.close_active_terminal()
  local ws = state
  if not alive(ws) or not ws.active_terminal_id then
    return false
  end
  return M.close_terminal_tab(ws.active_terminal_id)
end

function M.on_terminal_exit(ws, buf, job_id, exit_code)
  if not alive(ws) then
    return
  end
  for _, tab in ipairs(ws.terminals) do
    if tab.buf == buf then
      if exit_code == 0 then
        tab.status = "exited"
      else
        tab.status = "exit " .. tostring(exit_code)
      end
      render(ws)
      return
    end
  end
end

local function report_dialog_error(ws)
  return function(err, context)
    M.report_error(ws, err, context)
  end
end

function M.open_machine_dialog()
  local ws = state
  if not alive(ws) then
    return nil
  end
  close_dialog_instance(ws)
  local dialog
  dialog = dialogs.open_add_machine(ws, {
    report_error = report_dialog_error(ws),
    on_close = function()
      if ws.dialog == dialog then
        ws.dialog = nil
      end
    end,
    on_success = function(machine)
      if not alive(ws) then
        return
      end
      load_machines(ws, {
        select_id = machine.id,
        on_done = function(err)
          if not alive(ws) or err then
            return
          end
          local selected = selected_machine(ws)
          if selected then
            invalidate_tokens(ws, "projects", "sessions", "workers", "agents", "models", "workflow")
            ws.selected_project_id = nil
            ws.projects = {}
            ws.workers = {}
            ws.workers_manager = nil
            ws.manager_hint = nil
            ws.agents = {}
            ws.sessions = {}
            ws.unregistered_path = nil
            ws.last_error = nil
            set_status_state(ws, "success", "Machine added: " .. model.machine_label(selected, selected.id))
            render(ws)
            reload_machine_data(ws, {
              apply_requested_path = false,
              status = "Machine added: " .. model.machine_label(selected, selected.id),
              status_kind = "success",
            })
          else
            set_status(ws, "success", "Machine added: " .. tostring(machine.label))
          end
        end,
      })
    end,
  })
  ws.dialog = dialog
  return dialog
end

function M.open_project_dialog(ctx)
  local ws = state
  if not alive(ws) then
    return nil
  end
  close_dialog_instance(ws)
  ctx = ctx or {}
  local path = ctx.path or ws.unregistered_path or ws.requested_path or ""
  if path == "" then
    path = vim.fn.getcwd()
  end
  local name = ctx.name or model.basename(path)
  local machine = selected_machine(ws)
  local machine_id = ctx.machine_id or (machine and model.input_id(machine)) or nil
  local dialog
  dialog = dialogs.open_add_project(ws, {
    path = path,
    name = name,
    machine_id = machine_id,
    report_error = report_dialog_error(ws),
    on_close = function()
      if ws.dialog == dialog then
        ws.dialog = nil
      end
    end,
    on_success = function(project)
      if not alive(ws) then
        return
      end
      close_feature_dialog(ws)
      local owner = nil
      if project.machine_id then
        owner = model.find_by_id(ws.machines, project.machine_id)
      end
      owner = owner or selected_machine(ws)
      local machine_changed = false
      if owner then
        machine_changed = ws.selected_machine_id ~= nil and ws.selected_machine_id ~= owner.id
        ws.selected_machine_id = owner.id
      end
      ws.unregistered_path = nil
      ws.last_error = nil
      ws.selection_user_set = true
      ws.selected_project_id = nil
      ws.workers = {}
      ws.workers_manager = nil
      ws.manager_hint = nil
      invalidate_tokens(ws, "workers", "models", "workflow", "inbox_summary")
      ws.inbox = empty_inbox_summary(nil)
      if machine_changed then
        ws.sessions = {}
        ws.agents = {}
        invalidate_tokens(ws, "sessions")
        load_sessions(ws, { machine_id = owner and model.input_id(owner) or nil })
      end
      rebuild_agents(ws)
      set_status(ws, "success", "Project registered: " .. project.name)
      load_projects(ws, {
        machine_id = owner and model.input_id(owner) or nil,
        on_done = function(err)
          if not alive(ws) or err then
            return
          end
          local found = model.find_by_id(ws.projects, project.id)
          if not found then
            for _, item in ipairs(ws.projects) do
              if item.name == project.name and (item.path == project.path or item.id == project.id) then
                found = item
                break
              end
            end
          end
          if not found then
            found = project
            table.insert(ws.projects, project)
          end
          apply_project_selection(ws, found)
          ws.unregistered_path = nil
          ws.workers = {}
          ws.workers_manager = nil
          invalidate_tokens(ws, "workers", "models", "workflow", "inbox_summary")
          rebuild_agents(ws)
          render(ws)
          load_workers(ws)
          load_inbox_summary(ws)
        end,
      })
    end,
  })
  ws.dialog = dialog
  return dialog
end

local function open_manager_session_from_result(ws, project, manager, result)
  local candidate = nil
  if type(result) == "table" then
    if type(result.session) == "table" then
      candidate = result.session
    elseif type(result.manager) == "table" then
      candidate = result.manager
    end
  end
  if not candidate then
    return false
  end
  local has_session_info = candidate.session_id ~= nil or candidate.terminal_id ~= nil
    or candidate.address ~= nil or candidate.attach ~= nil or candidate.attach_command ~= nil
    or candidate.command ~= nil or candidate.cmd ~= nil or candidate.argv ~= nil
    or (candidate.session ~= nil)
  if not has_session_info then
    return false
  end
  local copy = vim.deepcopy(candidate)
  copy.id = copy.session_id or copy.terminal_id or copy.address or copy.id
  copy.title = copy.title or copy.name or manager.name or "manager"
  copy.kind = copy.kind or manager.kind or "agent"
  copy.role = copy.role or "manager"
  copy.model = copy.model or manager.model
  copy.machine_id = copy.machine_id or ws.selected_machine_id
  copy.project_id = copy.project_id or project.id
  copy.project_name = copy.project_name or project.name
  copy.cwd = copy.cwd or project.path
  local session = model.session(copy)
  if not session.id and not model.has_usable_command(session) then
    return false
  end
  resolve_and_open_session(ws, session, { focus = true, insert = true }, function(err, tab, reused)
    if not alive(ws) then
      return
    end
    if err then
      M.report_error(ws, err, "sessions.attach_info")
      return
    end
    local prefix = reused and "Focused manager terminal: " or "Opened manager terminal: "
    set_status(ws, "success", prefix .. tostring(tab.title or tab.id))
  end)
  return true
end

function M.open_manager_dialog()
  local ws = state
  if not alive(ws) then
    return nil
  end
  local project = selected_project(ws)
  if not project then
    M.report_error(ws, {
      kind = "no_project",
      message = "Select or register a project before setting up a manager",
    }, "manager_setup")
    return nil
  end
  close_dialog_instance(ws)
  local existing_manager = nil
  for _, agent in ipairs(ws.agents or {}) do
    if agent.is_manager then
      existing_manager = agent
      break
    end
  end
  local installed_count = 0
  for _, agent in ipairs(ws.detected_agents or {}) do
    if agent.installed then
      installed_count = installed_count + 1
    end
  end
  local initial_status
  if #ws.detected_agents > 0 then
    initial_status = tostring(installed_count) .. " installed"
  else
    initial_status = "Detecting..."
  end
  local dialog = nil
  local function current_machine_input()
    local machine = selected_machine(ws)
    return machine and model.input_id(machine) or ws.selected_machine_id
  end
  local function context_matches(request_project_id, request_machine_id)
    if not alive(ws) or not dialog or dialog.closed or ws.dialog ~= dialog then
      return false
    end
    if tostring(ws.selected_project_id or "") ~= tostring(request_project_id or "") then
      return false
    end
    if tostring(current_machine_input() or "") ~= tostring(request_machine_id or "") then
      return false
    end
    return true
  end
  local function request_models(agent_kind)
    if not alive(ws) or not dialog or dialog.closed or ws.dialog ~= dialog then
      return false
    end
    agent_kind = agent_kind or dialog.values.agent
    if type(agent_kind) ~= "string" or agent_kind == "" then
      dialog:set_value("model", "")
      dialog:set_picker("model", {
        state = "unsupported",
        options = {},
        message = "Select an installed agent first",
        retryable = false,
      })
      return false
    end
    dialog:set_value("model", "")
    dialog:set_picker("model", {
      state = "loading",
      options = {},
      retryable = false,
    })
    local request_machine_id = current_machine_input()
    local request_project_id = ws.selected_project_id
    local input = { agent_kind = agent_kind }
    if request_machine_id ~= nil and request_machine_id ~= "" then
      input.machine_id = request_machine_id
    end
    local token = next_token(ws, "models")
    backend.call("agents", "models", input, function(err, result)
      if not token_ok(ws, "models", token) then
        return
      end
      if not context_matches(request_project_id, request_machine_id) then
        return
      end
      if dialog.values.agent ~= agent_kind then
        return
      end
      if err then
        local state_name = model.model_error_state(err)
        dialog:set_picker("model", {
          state = state_name,
          options = {},
          error = err,
          message = state_name == "unsupported" and tostring(err.message or "") or "",
          retryable = true,
        })
        return
      end
      local catalog = model.model_catalog(result)
      local state_name = "ready"
      if catalog.unsupported or catalog.available == false then
        state_name = "unsupported"
      elseif #catalog.models == 0 then
        state_name = "empty"
      end
      dialog:set_picker("model", {
        state = state_name,
        options = catalog.models,
        source = catalog.source,
        fallback = catalog.fallback,
        message = catalog.message,
        retryable = true,
      })
    end)
    return true
  end
  dialog = dialogs.open_manager_setup(ws, {
    project = project,
    manager = existing_manager,
    agents = ws.detected_agents,
    agents_status = initial_status,
    report_error = report_dialog_error(ws),
    on_request_models = function(_, agent_kind)
      request_models(agent_kind)
    end,
    on_close = function()
      if ws.dialog == dialog then
        ws.dialog = nil
      end
      next_token(ws, "models")
    end,
    on_success = function(manager_raw, result)
      if not alive(ws) then
        return
      end
      local raw = {}
      if type(result) == "table" then
        for key, value in pairs(result) do
          raw[key] = value
        end
      end
      if type(manager_raw) == "table" then
        for key, value in pairs(manager_raw) do
          raw[key] = value
        end
      end
      local manager = model.agent(raw)
      if not manager.role or manager.role == "" then
        manager.role = "manager"
      end
      manager.is_manager = true
      ws.manager_hint = { project_id = project.id, raw = vim.deepcopy(raw) }
      ws.workers_manager = nil
      local reconnected = type(result) == "table" and result.reconnected == true
      local launched = type(result) == "table" and result.launched == true
      local message
      if reconnected then
        message = "Manager reconnected: " .. manager.name
      elseif launched then
        message = "Manager launched: " .. manager.name
      else
        message = "Manager ready: " .. manager.name
      end
      ws.last_error = nil
      set_status_state(ws, "success", message)
      rebuild_agents(ws)
      render(ws)
      local machine = selected_machine(ws)
      load_workers(ws)
      load_sessions(ws, { machine_id = machine and model.input_id(machine) or nil })
      open_manager_session_from_result(ws, project, manager, result)
    end,
  })
  ws.dialog = dialog
  load_detected_agents(ws, function(err, agents)
    if not alive(ws) or dialog.closed then
      return
    end
    if err then
      dialog:set_value("agents_status", "Detection failed")
      dialog:set_error(err)
      dialog:set_value("model", "")
      dialog:set_picker("model", {
        state = "error",
        options = {},
        error = err,
        retryable = false,
      })
      M.report_error(ws, err, "agents.detect")
      return
    end
    local options = dialogs.agent_options(agents)
    local count = 0
    for _, agent in ipairs(agents) do
      if agent.installed then
        count = count + 1
      end
    end
    dialog:set_value("agents_status", count > 0 and (tostring(count) .. " installed") or "No installed agents")
    dialog:set_options("agent", options)
    if count == 0 then
      dialog:set_value("model", "")
      dialog:set_picker("model", {
        state = "unsupported",
        options = {},
        message = "No installed agents detected",
        retryable = false,
      })
      dialog:set_error({
        kind = "agents_not_found",
        message = "No installed agents detected on this machine",
      })
      if not ws.last_error then
        set_status_state(ws, "warn", "No installed agents detected")
        render(ws)
      end
    else
      if dialog.error and dialog.error.kind == "agents_not_found" then
        dialog:clear_error()
      end
      local selected_agent = dialog.values.agent
      if selected_agent ~= nil and selected_agent ~= "" then
        request_models(selected_agent)
      else
        dialog:set_value("model", "")
        dialog:set_picker("model", {
          state = "unsupported",
          options = {},
          message = "Select an installed agent first",
          retryable = false,
        })
      end
    end
  end)
  return dialog
end

function M.copy_worker_workflow()
  local ws = state
  if not alive(ws) then
    return false
  end
  local project = selected_project(ws)
  if not project then
    M.report_error(ws, {
      kind = "no_project",
      message = "Select a project before copying the worker workflow",
    }, "projects.worker_workflow")
    return false
  end
  local project_id = project.id
  local token = next_token(ws, "workflow")
  set_status(ws, "info", "Loading worker workflow...")
  backend.call("projects", "worker_workflow", {
    project_id = model.input_id(project),
  }, function(err, result)
    if not token_ok(ws, "workflow", token) then
      return
    end
    local current = selected_project(ws)
    if not current or tostring(current.id) ~= tostring(project_id) then
      return
    end
    if err then
      M.report_error(ws, err, "projects.worker_workflow")
      return
    end
    local text = type(result) == "table" and result.text or nil
    if type(text) ~= "string" or text == "" then
      M.report_error(ws, {
        kind = "empty_workflow",
        message = "Worker workflow text is empty",
      }, "projects.worker_workflow")
      return
    end
    local copied = copy_to_clipboard(text)
    if copied == "failed" then
      M.report_error(ws, {
        kind = "clipboard_failed",
        message = "Could not copy worker workflow to the clipboard or a Vim register",
      }, "projects.worker_workflow")
      return
    end
    if copied == "register" then
      set_status(
        ws,
        "warn",
        "Clipboard unavailable; worker workflow copied to Vim register \". "
          .. "In the manager terminal, press <C-\\><C-n>\"\"pi to paste manually. "
          .. "Nothing was sent automatically."
      )
      return
    end
    set_status(
      ws,
      "success",
      "Worker workflow copied to clipboard; paste it manually into the manager terminal. "
        .. "Nothing was sent automatically."
    )
  end)
  return true
end

open_feature_panel = function(kind)
  local ws = state
  if not alive(ws) then
    M.open({ path = vim.fn.getcwd(), panel = kind })
    return nil
  end
  local project = selected_project(ws)
  if not project then
    local labels = { inbox = "Inbox", dashboard = "Dashboard", pulls = "PRs" }
    M.report_error(ws, {
      kind = "no_project",
      message = "Select a project before opening " .. (labels[kind] or tostring(kind)),
    }, "project_management")
    return nil
  end
  close_dialog_instance(ws)
  local screen
  if kind == "inbox" then
    screen = require("herdrctl.ui.inbox").open(ws, project, { defer_start = true })
  elseif kind == "dashboard" then
    screen = require("herdrctl.ui.dashboard").open(ws, project, { defer_start = true })
  elseif kind == "pulls" then
    screen = require("herdrctl.ui.pulls").open(ws, project, { defer_start = true })
  end
  if screen then
    ws.dialog = screen
    if type(screen.start) == "function" then
      screen.start()
    end
  end
  return screen
end

function M.open_inbox()
  return open_feature_panel("inbox")
end

function M.open_dashboard()
  return open_feature_panel("dashboard")
end

function M.open_pulls()
  return open_feature_panel("pulls")
end

function M.open_help_dialog()
  local ws = state
  if not alive(ws) then
    return nil
  end
  close_dialog_instance(ws)
  local dialog
  dialog = dialogs.open_help({
    on_close = function()
      if ws.dialog == dialog then
        ws.dialog = nil
      end
    end,
  })
  ws.dialog = dialog
  return dialog
end

function M.open_status_details()
  local ws = state
  if not alive(ws) then
    return nil
  end
  close_dialog_instance(ws)
  local dialog
  dialog = dialogs.open_status_details(ws, {
    on_close = function()
      if ws.dialog == dialog then
        ws.dialog = nil
      end
    end,
  })
  ws.dialog = dialog
  return dialog
end

function M.open_actions_menu()
  local ws = state
  if not alive(ws) then
    return nil
  end
  if ws.dialog and not ws.dialog.closed then
    close_dialog_instance(ws)
  end
  return actions.open(ws)
end

function M.close_actions_menu()
  local ws = state
  if not alive(ws) then
    return false
  end
  actions.close(ws)
  return true
end

function M.fetch_sessions(callback)
  callback = callback or function() end
  local ws = state
  if not alive(ws) then
    callback({ kind = "workspace_closed", message = "Workspace is closed" }, {})
    return false
  end
  local machine = selected_machine(ws)
  local machine_input = machine and model.input_id(machine) or ws.selected_machine_id
  load_sessions(ws, {
    machine_id = machine_input,
    on_done = function(err)
      if not alive(ws) then
        callback(err or { kind = "workspace_closed", message = "Workspace is closed" }, {})
        return
      end
      callback(err, ws.sessions or {})
    end,
  })
  return true
end

function M.close_dialog()
  local ws = state
  if not alive(ws) then
    return false
  end
  close_dialog_instance(ws)
  return true
end

return M
