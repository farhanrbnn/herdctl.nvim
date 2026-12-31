local backend = require("herdrctl.ui.backend")
local model = require("herdrctl.ui.model")
local dialog = require("herdrctl.ui.dialog")

local M = {}

local function workspace()
  return require("herdrctl.ui.workspace")
end

local function append_error(lines, err)
  err = backend.normalize_error(err) or { kind = "error", message = "Unknown error" }
  table.insert(lines, string.format("Error [%s]: %s", tostring(err.kind or "error"), tostring(err.message or "")))
  if type(err.hint) == "string" and err.hint ~= "" then
    table.insert(lines, "Hint: " .. err.hint)
  end
  local interactive = type(err.interactive) == "table" and err.interactive or {}
  local run = err.interactive_command
  if (type(run) ~= "string" or run == "") and type(interactive.command) == "string" then
    run = interactive.command
  end
  if type(run) == "string" and run ~= "" then
    table.insert(lines, "Run: " .. run)
  end
end

local function agent_address(agent)
  local address = agent and agent.session_id
  if type(address) ~= "string" or address == "" then
    local raw = agent and agent.raw
    if type(raw) == "table" then
      address = raw.address or raw.session_id or raw.terminal_id
    end
  end
  if type(address) ~= "string" then
    return ""
  end
  return address
end

local function agent_row(agent, role_override)
  local parts = { tostring(agent.name or agent.id or "agent") }
  local role = role_override or model.agent_role_label(agent)
  if role ~= "" then
    table.insert(parts, role)
  end
  local kind = agent.agent_kind
  if type(kind) ~= "string" or kind == "" then
    kind = agent.kind
  end
  if type(kind) == "string" and kind ~= "" and kind ~= "agent" and kind ~= "worker"
      and kind ~= "manager" and kind ~= "session" and kind ~= "shell" then
    table.insert(parts, kind)
  end
  if type(agent.model) == "string" and agent.model ~= "" then
    table.insert(parts, agent.model)
  end
  if type(agent.status) == "string" and agent.status ~= "" then
    table.insert(parts, agent.status)
  end
  local address = agent_address(agent)
  if address ~= "" then
    table.insert(parts, address)
  else
    table.insert(parts, "no live address")
  end
  return table.concat(parts, " · ")
end

local function summary_counts(items, empty)
  if #items == 0 then
    return empty
  end
  local parts = {}
  for _, item in ipairs(items) do
    table.insert(parts, tostring(item.name) .. " " .. tostring(item.count))
  end
  return table.concat(parts, " · ")
end

function M.open(ws, project, opts)
  opts = opts or {}
  local state = {
    project_id = model.input_id(project),
    machine_id = ws.selected_machine_id,
    loading = true,
    error = nil,
    data = nil,
    agents = {},
    agent_lines = {},
    selected = 1,
    token = 0,
    notice = nil,
  }
  local screen
  local render_view
  local refresh
  local attach_selected
  local move_selection
  local handle_escape

  local function is_current()
    if screen == nil or screen.closed then
      return false
    end
    local wsmod = workspace()
    local current = wsmod.get_state()
    if current ~= ws or not ws.open or not current.open or current.dialog ~= screen then
      return false
    end
    if tostring(ws.selected_project_id or "") ~= tostring(state.project_id) then
      return false
    end
    if tostring(ws.selected_machine_id or "") ~= tostring(state.machine_id or "") then
      return false
    end
    return true
  end

  refresh = function()
    state.token = state.token + 1
    local token = state.token
    local preferred_id = state.selected_id
    state.loading = true
    state.error = nil
    state.notice = nil
    if not screen.closed then
      screen:render()
    end
    backend.call("dashboard", "get", { project_id = state.project_id }, function(err, result)
      if token ~= state.token or not is_current() then
        return
      end
      state.loading = false
      if err then
        local normalized = backend.normalize_error(err) or { kind = "error", message = "Unknown error" }
        state.error = normalized
        state.data = nil
        state.agents = {}
        workspace().report_error(ws, normalized, "dashboard.get")
        if is_current() then
          screen:render()
        end
        return
      end
      local data = model.dashboard_result(result)
      state.data = data
      local agents = {}
      if data.state == "ready" then
        if data.manager then
          table.insert(agents, data.manager)
        end
        for _, worker in ipairs(data.workers) do
          table.insert(agents, worker)
        end
      end
      state.agents = agents
      local selected = 1
      if preferred_id then
        for index, agent in ipairs(agents) do
          if tostring(agent.session_id or agent.id) == tostring(preferred_id) then
            selected = index
            break
          end
        end
      end
      if selected > #agents then
        selected = math.max(1, #agents)
      end
      state.selected = selected
      local current_agent = agents[selected]
      state.selected_id = current_agent and (current_agent.session_id or current_agent.id) or nil
      local wsmod = workspace()
      if type(wsmod.clear_error) == "function" then
        wsmod.clear_error(ws, "dashboard.get", "Dashboard ready")
      end
      if is_current() then
        screen:render()
      end
    end)
  end

  move_selection = function(delta)
    if state.loading or state.error or #state.agents == 0 then
      return
    end
    state.selected = math.max(1, math.min(#state.agents, state.selected + delta))
    local agent = state.agents[state.selected]
    state.selected_id = agent and (agent.session_id or agent.id) or nil
    state.notice = nil
    screen:render()
  end

  attach_selected = function()
    if state.loading or state.error or not state.data or state.data.state ~= "ready" then
      return false
    end
    local agent = state.agents[state.selected]
    if not agent then
      return false
    end
    local address = agent_address(agent)
    if address == "" then
      state.notice = "Attach unavailable: selected agent has no live terminal address"
      screen:render()
      return false
    end
    screen:close()
    return workspace().open_agent_terminal(agent, { focus = true, insert = true })
  end

  handle_escape = function()
    screen:close()
  end

  render_view = function()
    local width = math.max(20, screen.width or 76)
    local lines = {}
    local highlights = {}
    local cursor_line = 1
    state.agent_lines = {}
    local function add(text)
      table.insert(lines, text)
      return #lines
    end
    local function clip(text)
      return model.clip_text(text, width)
    end
    local machine = model.find_by_id(ws.machines or {}, state.machine_id)
    add(clip("Project: " .. tostring(project.name) .. " · Machine: "
      .. model.machine_label(machine, state.machine_id)))

    if state.loading then
      add("")
      add("Loading dashboard...")
      add("")
      add(clip("Esc/q close"))
    elseif state.error then
      add("")
      append_error(lines, state.error)
      add("")
      add(clip("r retry · Esc/q close"))
    elseif state.data and state.data.state == "unavailable" then
      add("")
      add("Dashboard unavailable")
      if state.data.reason ~= "" then
        add(clip("Reason: " .. state.data.reason))
      end
      add("")
      add(clip("r refresh · Esc/q close"))
    elseif not state.data or state.data.state == "unknown" then
      add("")
      add("Dashboard data unknown")
      add("")
      add(clip("r refresh · Esc/q close"))
    else
      local data = state.data
      add(clip(string.format("Workers: %d total · %d needs approval", data.total, data.needs_approval)))
      add(clip("Roles: " .. summary_counts(data.roles, "(none)")))
      add(clip("Models: " .. summary_counts(data.models, "(none)")))
      local approval_names = {}
      for _, worker in ipairs(data.approval_workers) do
        local role = model.agent_role_label(worker)
        local name = tostring(worker.name or worker.id)
        if role ~= "" and role ~= "worker" and role ~= "manager" then
          name = name .. " (" .. role .. ")"
        end
        table.insert(approval_names, name)
      end
      add(clip("Needs approval: " .. (#approval_names > 0 and table.concat(approval_names, ", ") or "none")))
      if data.manager then
        add(clip("Manager: " .. agent_row(data.manager, "manager")))
      else
        add("Manager: none")
      end
      add("")
      if #state.agents == 0 then
        add("No workers")
        add("")
        add(clip("r refresh · Esc/q close"))
      else
        add("Agents:")
        for index, agent in ipairs(state.agents) do
          local marker = index == state.selected and "▸ " or "  "
          local role = agent.is_manager and "manager" or nil
          local line_number = add(clip(marker .. agent_row(agent, role)))
          state.agent_lines[line_number] = index
          if index == state.selected then
            cursor_line = line_number
            table.insert(highlights, { line = line_number, line_hl_group = "Visual" })
          end
        end
        if #data.workers == 0 then
          add("No workers")
        end
        local selected_agent = state.agents[state.selected]
        local address = agent_address(selected_agent)
        add("")
        if address ~= "" then
          add(clip("Address: " .. address .. " · Enter attach"))
        else
          add(clip("Address: none · attach unavailable"))
        end
        if state.notice then
          add(clip(state.notice))
        end
        add(clip("j/k select · Enter attach · r refresh · Esc/q close"))
      end
    end
    return {
      lines = lines,
      highlights = highlights,
      cursor_line = cursor_line,
    }
  end

  screen = dialog.open_screen({
    title = "Dashboard - " .. tostring(project.name),
    width = 78,
    height = 23,
    filetype = "herdrctl-dashboard",
    render = function()
      return render_view()
    end,
    on_close = function()
      if ws.dialog == screen then
        ws.dialog = nil
      end
      if type(opts.on_close) == "function" then
        opts.on_close(screen)
      end
    end,
  })
  screen.feature = "dashboard"
  screen.dashboard = state
  screen.state = state

  screen:map("n", "j", function()
    move_selection(1)
  end)
  screen:map("n", "k", function()
    move_selection(-1)
  end)
  screen:map("n", "<Down>", function()
    move_selection(1)
  end)
  screen:map("n", "<Up>", function()
    move_selection(-1)
  end)
  screen:map("n", "<CR>", function()
    attach_selected()
  end)
  screen:map("n", "r", function()
    refresh()
  end)
  screen:map("n", "q", handle_escape)
  screen:map("n", "<Esc>", handle_escape)
  screen:on_left_mouse(function(scr, line)
    if state.loading or state.error or not state.data or state.data.state ~= "ready" then
      return
    end
    local index = state.agent_lines[line]
    if index then
      state.selected = index
      local agent = state.agents[index]
      state.selected_id = agent and (agent.session_id or agent.id) or nil
      state.notice = nil
      scr:render()
    end
  end)

  screen.start = function()
    refresh()
  end
  screen.reload = function()
    refresh()
  end

  if opts.defer_start ~= true then
    screen.start()
  end
  return screen
end

return M
