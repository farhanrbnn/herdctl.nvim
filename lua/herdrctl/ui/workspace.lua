local api = vim.api
local config = require("herdrctl.config")
local backend = require("herdrctl.ui.backend")
local model = require("herdrctl.ui.model")
local explorer = require("herdrctl.ui.explorer")
local tabbar = require("herdrctl.ui.tabbar")
local terminal = require("herdrctl.ui.terminal")
local dialogs = require("herdrctl.ui.dialogs")

local M = {}

local state = nil
local tab_counter = 0

local function alive(ws)
  return state == ws and ws ~= nil and ws.open and api.nvim_tabpage_is_valid(ws.tabpage)
end

local function next_token(ws, key)
  ws.tokens[key] = (ws.tokens[key] or 0) + 1
  return ws.tokens[key]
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

local function rebuild_agents(ws)
  local project = selected_project(ws)
  local agents = {}
  local seen = {}
  local function push(agent)
    local key = tostring(agent.role or "") .. "|" .. tostring(agent.session_id or agent.id)
    if not seen[key] then
      seen[key] = true
      table.insert(agents, agent)
    end
  end
  if project then
    for _, session in ipairs(ws.sessions or {}) do
      local labels = session.labels or {}
      local project_match = session.project_id == project.id
        or (session.project_id == nil and labels["herdr.project"] == project.id)
      if session.role == "manager" and project_match then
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
        if agent.model == "" and session.model and session.model ~= "" then
          agent.model = session.model
        end
        if session.status and session.status ~= "unknown" and agent.status == "unknown" then
          agent.status = session.status
          agent.status_raw = session.status_raw
        end
        push(agent)
      end
    end
    local hint = ws.manager_hint
    if hint and hint.project_id == project.id and type(hint.raw) == "table" then
      local hint_agent = model.agent(hint.raw)
      hint_agent.role = "manager"
      hint_agent.is_manager = true
      hint_agent.project_id = project.id
      if hint_agent.session_id == nil then
        hint_agent.session_id = hint.raw.address or hint.raw.session_id or hint.raw.terminal_id
      end
      push(hint_agent)
    end
    for _, worker in ipairs(ws.workers or {}) do
      local agent = worker
      for _, session in ipairs(ws.sessions or {}) do
        if tostring(session.id) == tostring(agent.session_id or agent.id) then
          if session.status and session.status ~= "unknown" then
            agent.status = session.status
            agent.status_raw = session.status_raw
          end
          if agent.model == "" and session.model and session.model ~= "" then
            agent.model = session.model
          end
          break
        end
      end
      push(agent)
    end
  end
  ws.agents = agents
end

local function render(ws)
  if not alive(ws) then
    return
  end
  explorer.render(ws)
  tabbar.render(ws)
end

local function set_status(ws, kind, message)
  if not alive(ws) then
    return
  end
  ws.status = { kind = kind or "info", message = tostring(message or "") }
  if kind ~= "error" then
    ws.last_error = nil
  end
  render(ws)
end

function M.report_error(ws, err, context)
  if not alive(ws) then
    return
  end
  local normalized = backend.normalize_error(err) or { kind = "error", message = "Unknown error" }
  normalized.context = context
  ws.last_error = normalized
  ws.status = {
    kind = "error",
    message = tostring(normalized.kind) .. ": " .. tostring(normalized.message),
  }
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
    "Press t in the explorer to open a shell tab.",
    "Select an agent or session to attach to its terminal.",
    "",
    ":HerdrClose restores the editor; persistent Herdr sessions stay alive.",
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

local function close_dialog_instance(ws)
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

local function load_sessions(ws, opts)
  opts = opts or {}
  local token = next_token(ws, "sessions")
  ws.loading.sessions = true
  render(ws)
  local input = {}
  if opts.machine_id ~= nil then
    input.machine_id = opts.machine_id
  end
  backend.call("sessions", "list", input, function(err, result)
    if not token_ok(ws, "sessions", token) then
      return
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
      if session.machine_id == nil and opts.machine_id ~= nil then
        session.machine_id = tostring(opts.machine_id)
      end
      table.insert(normalized, session)
    end
    ws.sessions = normalized
    rebuild_agents(ws)
    if opts.on_done then
      opts.on_done(nil)
    end
    if token_ok(ws, "sessions", token) then
      render(ws)
    end
  end)
end

local function load_workers(ws, opts)
  opts = opts or {}
  local project = selected_project(ws)
  local token = next_token(ws, "workers")
  if not project then
    ws.workers = {}
    ws.agents = {}
    ws.loading.workers = false
    render(ws)
    if opts.on_done then
      opts.on_done(nil)
    end
    return
  end
  ws.loading.workers = true
  render(ws)
  backend.call("projects", "workers", { project_id = model.input_id(project) }, function(err, result)
    if not token_ok(ws, "workers", token) then
      return
    end
    ws.loading.workers = false
    if err then
      ws.workers = {}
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
    local function push(raw, fallback_role)
      if type(raw) ~= "table" then
        return
      end
      local agent = model.agent(raw)
      if (not agent.role or agent.role == "") and fallback_role then
        agent.role = fallback_role
        agent.is_manager = fallback_role == "manager" or agent.is_manager
      end
      local key = tostring(agent.role or "") .. "|" .. tostring(agent.session_id or agent.id) .. "|" .. tostring(agent.name)
      if not seen[key] then
        seen[key] = true
        table.insert(workers, agent)
      end
    end
    if type(result) == "table" and result.manager ~= nil then
      push(result.manager, "manager")
    end
    for _, raw in ipairs(backend.list(result, { "workers", "agents" })) do
      push(raw, type(raw) == "table" and raw.role or nil)
    end
    ws.workers = workers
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
      ws.selected_project_id = best.id
      if best.machine_id then
        if not machine or not model.project_belongs_to_machine(best, machine) then
          local owner = model.find_by_id(ws.machines, best.machine_id)
          if owner then
            ws.selected_machine_id = owner.id
          end
        end
      end
      return best, true
    end
    ws.unregistered_path = ws.requested_path
    ws.selected_project_id = nil
    return nil, false
  end
  local existing = selected_project(ws)
  if existing and (not machine or model.project_belongs_to_machine(existing, machine)) then
    ws.unregistered_path = nil
    return existing, false
  end
  local chosen = nil
  for _, project in ipairs(ws.projects) do
    if not machine or model.project_belongs_to_machine(project, machine) then
      chosen = project
      break
    end
  end
  ws.selected_project_id = chosen and chosen.id or nil
  if chosen then
    ws.unregistered_path = nil
  end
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
        rebuild_agents(ws)
        render(ws)
        return
      end
      local project = resolve_project(ws, { apply_requested_path = opts.apply_requested_path == true })
      if opts.status and not ws.last_error then
        ws.status = {
          kind = opts.status_kind or "info",
          message = opts.status,
        }
      end
      rebuild_agents(ws)
      render(ws)
      if project then
        load_workers(ws)
      else
        ws.workers = {}
        rebuild_agents(ws)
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
            rebuild_agents(ws)
            render(ws)
            return
          end
          local project = resolve_project(ws, { apply_requested_path = true })
          if not ws.last_error and not machine_err then
            if project then
              ws.status = { kind = "info", message = "Project: " .. project.name }
            elseif ws.unregistered_path then
              ws.status = {
                kind = "warn",
                message = "Project not registered: " .. ws.unregistered_path .. " (press a to add)",
              }
            else
              ws.status = { kind = "info", message = "No projects registered" }
            end
          end
          rebuild_agents(ws)
          render(ws)
          if project then
            load_workers(ws)
          else
            ws.workers = {}
            rebuild_agents(ws)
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
  map("n", keys.activate, function()
    local span = tabbar.span_at_cursor(ws)
    if not span then
      return
    end
    if span.type == "terminal" then
      M.select_terminal_tab(span.id, { focus = true, insert = true })
    elseif span.type == "new_shell" then
      M.new_shell_tab()
    end
  end, "Herdr: open tab")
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

local function setup_lifecycle(ws)
  local group = api.nvim_create_augroup("HerdrctlWorkspaceLifecycle", { clear = true })
  ws.lifecycle_group = group
  api.nvim_create_autocmd("TabClosed", {
    group = group,
    callback = function()
      vim.schedule(function()
        if state == ws and ws.open and not api.nvim_tabpage_is_valid(ws.tabpage) then
          local dialogs_to_close = ws.dialog
          ws.dialog = nil
          if dialogs_to_close and not dialogs_to_close.closed then
            pcall(function()
              dialogs_to_close:close()
            end)
          end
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
  vim.wo[explorer_win].wrap = true
  vim.wo[explorer_win].linebreak = true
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

  local width = tonumber(config.get().explorer_width) or 40
  local max_width = math.max(24, vim.o.columns - 24)
  width = math.min(math.max(24, width), max_width)
  pcall(api.nvim_win_set_width, explorer_win, width)
  pcall(api.nvim_win_set_buf, area_win, placeholder_buf)

  ws.tabpage = api.nvim_get_current_tabpage()
  ws.original_tabpage = original_tab
  ws.area_win = area_win
  ws.placeholder_buf = placeholder_buf
  ws.explorer_win = explorer_win
  ws.explorer_buf = explorer_buf
  ws.tabbar_win = tabbar_win
  ws.tabbar_buf = tabbar_buf
  ws.build_id = tab_counter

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
    if requested and state.requested_path ~= requested then
      state.requested_path = requested
      if #state.projects > 0 and not state.loading.projects then
        local project = resolve_project(state, { apply_requested_path = true })
        if project then
          set_status(state, "info", "Project: " .. project.name)
          load_workers(state)
        else
          set_status(state, "warn", "Project not registered: " .. requested .. " (press a to add)")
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
    agents = {},
    sessions = {},
    detected_agents = {},
    terminals = {},
    selected_machine_id = nil,
    selected_project_id = nil,
    active_terminal_id = nil,
    manager_hint = nil,
    loading = {},
    status = { kind = "info", message = "Opening workspace..." },
    last_error = nil,
    tokens = {},
    dialog = nil,
    explorer_rows = {},
    explorer_lines = {},
    tabbar_spans = {},
  }
  state = ws
  build_view(ws, opts)
  initial_load(ws)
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
  state = nil
  close_dialog_instance(ws)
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
  ws.manager_hint = nil
  ws.status = { kind = "info", message = "Refreshing..." }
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
            rebuild_agents(ws)
            render(ws)
            return
          end
          local project = resolve_project(ws, { apply_requested_path = false })
          if not err and not project_err and not ws.last_error then
            ws.status = { kind = "success", message = "Workspace refreshed" }
          end
          rebuild_agents(ws)
          render(ws)
          if project then
            load_workers(ws)
          else
            ws.workers = {}
            rebuild_agents(ws)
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
  ws.selected_machine_id = machine.id
  ws.selected_project_id = nil
  ws.workers = {}
  ws.manager_hint = nil
  ws.agents = {}
  ws.sessions = {}
  ws.unregistered_path = nil
  ws.selection_user_set = true
  ws.status = { kind = "info", message = "Machine: " .. machine.label }
  render(ws)
  reload_machine_data(ws, { apply_requested_path = false, status = "Machine: " .. machine.label })
  return true
end

function M.select_project(project_id)
  local ws = state
  if not alive(ws) then
    return false
  end
  local project = model.find_by_id(ws.projects, project_id)
  if not project then
    return false
  end
  ws.selected_project_id = project.id
  ws.unregistered_path = nil
  ws.selection_user_set = true
  ws.workers = {}
  if ws.manager_hint and ws.manager_hint.project_id ~= project.id then
    ws.manager_hint = nil
  end
  local machine = selected_machine(ws)
  if project.machine_id and (not machine or not model.project_belongs_to_machine(project, machine)) then
    local owner = model.find_by_id(ws.machines, project.machine_id)
    if owner then
      ws.selected_machine_id = owner.id
      load_sessions(ws, { machine_id = model.input_id(owner) })
    end
  end
  rebuild_agents(ws)
  set_status(ws, "info", "Project: " .. project.name)
  load_workers(ws)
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
  local existing = terminal.find_by_session(ws, session.id)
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
    local found = terminal.find_by_session(ws, resolved.id)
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
        merged.machine_id = session.machine_id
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
  raw.machine_id = raw.machine_id or agent.machine_id or (selected_machine(ws) and ws.selected_machine_id)
  local project = selected_project(ws)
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
            ws.selected_project_id = nil
            ws.workers = {}
            ws.agents = {}
            ws.sessions = {}
            ws.unregistered_path = nil
            ws.last_error = nil
            ws.status = { kind = "success", message = "Machine added: " .. selected.label }
            render(ws)
            reload_machine_data(ws, {
              apply_requested_path = false,
              status = "Machine added: " .. selected.label,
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
      local owner = nil
      if project.machine_id then
        owner = model.find_by_id(ws.machines, project.machine_id)
      end
      owner = owner or selected_machine(ws)
      if owner then
        ws.selected_machine_id = owner.id
      end
      ws.unregistered_path = nil
      ws.last_error = nil
      ws.status = { kind = "success", message = "Project registered: " .. project.name }
      ws.selection_user_set = true
      render(ws)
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
          ws.selected_project_id = found.id
          ws.unregistered_path = nil
          ws.workers = {}
          rebuild_agents(ws)
          render(ws)
          load_workers(ws)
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
    ws.status = { kind = "success", message = prefix .. tostring(tab.title or tab.id) }
    render(ws)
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
  local dialog
  dialog = dialogs.open_manager_setup(ws, {
    project = project,
    manager = existing_manager,
    agents = ws.detected_agents,
    agents_status = initial_status,
    report_error = report_dialog_error(ws),
    on_close = function()
      if ws.dialog == dialog then
        ws.dialog = nil
      end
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
      ws.status = { kind = "success", message = message }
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
    if count > 0 and (dialog.values.model == nil or dialog.values.model == "") then
      local selected_kind = dialog.values.agent
      for _, agent in ipairs(agents) do
        if agent.installed and agent.kind == selected_kind and agent.default_model and agent.default_model ~= "" then
          dialog:set_value("model", agent.default_model)
          break
        end
      end
    end
    if count == 0 then
      dialog:set_error({
        kind = "agents_not_found",
        message = "No installed agents detected on this machine",
      })
      if not ws.last_error then
        ws.status = { kind = "warn", message = "No installed agents detected" }
        render(ws)
      end
    elseif dialog.error and dialog.error.kind == "agents_not_found" then
      dialog:clear_error()
    end
  end)
  return dialog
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

function M.close_dialog()
  local ws = state
  if not alive(ws) then
    return false
  end
  close_dialog_instance(ws)
  return true
end

return M
