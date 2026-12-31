local api = vim.api
local model = require("herdrctl.ui.model")

local M = {}

local ns = api.nvim_create_namespace("herdrctl-explorer")

local function setup_highlights()
  local groups = {
    HerdrTitle = { link = "Title" },
    HerdrSection = { link = "Directory" },
    HerdrMuted = { link = "Comment" },
    HerdrSelected = { link = "Visual" },
    HerdrSelectedLine = { link = "Visual" },
    HerdrAction = { link = "Function" },
    HerdrOk = { link = "DiagnosticOk" },
    HerdrWarn = { link = "DiagnosticWarn" },
    HerdrError = { link = "DiagnosticError" },
    HerdrInfo = { link = "DiagnosticInfo" },
    HerdrKindCodex = { link = "Function" },
    HerdrKindOpenCode = { link = "String" },
    HerdrKindAgy = { link = "Special" },
    HerdrKindClaude = { link = "Statement" },
    HerdrKindAgent = { link = "Identifier" },
  }
  for name, spec in pairs(groups) do
    api.nvim_set_hl(0, name, { link = spec.link, default = true })
  end
end
setup_highlights()

local function status_group(status)
  if status == "working" then
    return "HerdrInfo"
  elseif status == "complete" then
    return "HerdrOk"
  elseif status == "needs approval" then
    return "HerdrWarn"
  elseif status == "exited" then
    return "HerdrError"
  end
  return "HerdrMuted"
end

local function kind_group(kind)
  local lower = tostring(kind or ""):lower()
  if lower == "codex" then
    return "HerdrKindCodex"
  elseif lower == "opencode" then
    return "HerdrKindOpenCode"
  elseif lower == "agy" or lower == "antigravity" then
    return "HerdrKindAgy"
  elseif lower == "claude" or lower == "claude-code" then
    return "HerdrKindClaude"
  end
  return "HerdrKindAgent"
end

local function status_message(ws)
  local loading = {}
  for _, name in ipairs({ "machines", "projects", "workers", "sessions", "agents" }) do
    if ws.loading and ws.loading[name] then
      table.insert(loading, name)
    end
  end
  if #loading > 0 then
    return "Loading " .. table.concat(loading, ", ") .. "...", "HerdrInfo"
  end
  if ws.status and ws.status.message then
    local kind = ws.status.kind or "info"
    if kind == "error" then
      return ws.status.message, "HerdrError"
    elseif kind == "success" then
      return ws.status.message, "HerdrOk"
    elseif kind == "warn" then
      return ws.status.message, "HerdrWarn"
    end
    return ws.status.message, "HerdrInfo"
  end
  return "Ready", "HerdrMuted"
end

function M.render(ws)
  local buf = ws.explorer_buf
  if not buf or not api.nvim_buf_is_valid(buf) then
    return
  end
  local lines = {}
  local rows = {}
  local marks = {}
  local line_hl = {}

  local function add(text, row, group, line_group)
    table.insert(lines, text)
    local line_number = #lines
    rows[line_number] = row
    if group and #text > 0 then
      table.insert(marks, { line = line_number, start_col = 0, finish_col = #text, group = group })
    end
    if line_group then
      line_hl[line_number] = line_group
    end
    return line_number
  end

  local machine = model.find_by_id(ws.machines, ws.selected_machine_id)
  local project = model.find_by_id(ws.projects, ws.selected_project_id)

  add("herdrctl workspace", nil, "HerdrTitle")
  local context = "Machine: " .. (machine and machine.label or "none") .. " | Project: " .. (project and project.name or "none")
  add(context, nil, "HerdrMuted")
  if ws.requested_path and ws.requested_path ~= "" then
    add("Path: " .. ws.requested_path, nil, "HerdrMuted")
  end
  add("")

  add("Machines", nil, "HerdrSection")
  if #ws.machines == 0 then
    add("  (no machines)", nil, "HerdrMuted")
  end
  for _, item in ipairs(ws.machines) do
    local selected = item.id == ws.selected_machine_id
    local marker = selected and ">" or " "
    local text = marker .. " " .. item.label .. "  (" .. item.kind .. ")"
    if item.target ~= "" and item.kind ~= "local" then
      text = text .. " " .. item.target
    end
    if item.status and item.status ~= "unknown" then
      text = text .. " [" .. item.status .. "]"
    end
    if not item.enabled then
      text = text .. " (disabled)"
    end
    add(text, { type = "machine", machine = item }, selected and "HerdrSelected" or nil,
      selected and "HerdrSelectedLine" or nil)
  end
  add("[+] Add machine... (A)", { type = "add_machine" }, "HerdrAction")
  add("")

  add("Projects", nil, "HerdrSection")
  local visible_projects = {}
  for _, item in ipairs(ws.projects) do
    if not machine or model.project_belongs_to_machine(item, machine) then
      table.insert(visible_projects, item)
    end
  end
  if #visible_projects == 0 then
    add("  (no projects registered)", nil, "HerdrMuted")
  end
  for _, item in ipairs(visible_projects) do
    local selected = item.id == ws.selected_project_id
    local marker = selected and ">" or " "
    local text = marker .. " " .. item.name
    if item.path ~= "" then
      text = text .. "  " .. item.path
    end
    add(text, { type = "project", project = item }, selected and "HerdrSelected" or nil,
      selected and "HerdrSelectedLine" or nil)
  end
  if ws.unregistered_path and ws.unregistered_path ~= "" then
    add("  unregistered: " .. ws.unregistered_path, nil, "HerdrWarn")
  end
  add("[+] Register project... (a)", { type = "add_project" }, "HerdrAction")
  add("")

  local agents_heading = "Agents"
  if project then
    agents_heading = "Agents (" .. project.name .. ")"
  end
  add(agents_heading, nil, "HerdrSection")
  if not project then
    add("  (select a project)", nil, "HerdrMuted")
  elseif #ws.agents == 0 then
    add("  (no manager or workers discovered)", nil, "HerdrMuted")
  end
  for _, agent in ipairs(ws.agents) do
    local text = "  " .. model.agent_display(agent)
    local line = add(text, { type = "agent", agent = agent })
    local badge = "[" .. tostring(agent.kind) .. "]"
    local badge_start = text:find(badge, 1, true)
    if badge_start then
      table.insert(marks, {
        line = line,
        start_col = badge_start - 1,
        finish_col = badge_start - 1 + #badge,
        group = kind_group(agent.kind),
      })
    end
    local status_token = "(" .. tostring(agent.status) .. ")"
    local status_start = text:find(status_token, 1, true)
    if status_start then
      table.insert(marks, {
        line = line,
        start_col = status_start - 1,
        finish_col = status_start - 1 + #status_token,
        group = status_group(agent.status),
      })
    end
  end
  add("[m] Manager setup...", { type = "manager_setup" }, "HerdrAction")
  add("")

  add("Terminals", nil, "HerdrSection")
  if #ws.terminals == 0 then
    add("  (no open terminals)", nil, "HerdrMuted")
  end
  for index, terminal in ipairs(ws.terminals) do
    local active = terminal.id == ws.active_terminal_id
    local marker = active and "*" or " "
    local text = "  " .. marker .. " " .. tostring(index) .. " " .. tostring(terminal.title or terminal.id)
    if terminal.status and terminal.status ~= "running" and terminal.status ~= "" then
      text = text .. " [" .. tostring(terminal.status) .. "]"
    end
    add(text, { type = "terminal", terminal = terminal }, active and "HerdrSelected" or nil,
      active and "HerdrSelectedLine" or nil)
  end
  add("[+] New shell tab (t)", { type = "new_shell" }, "HerdrAction")
  add("")

  add("Sessions", nil, "HerdrSection")
  local visible_sessions = {}
  for _, session in ipairs(ws.sessions or {}) do
    if not machine or not session.machine_id or session.machine_id == machine.id
        or session.machine_id == tostring(machine.raw_id) then
      table.insert(visible_sessions, session)
    end
  end
  if #visible_sessions == 0 then
    add("  (no sessions discovered)", nil, "HerdrMuted")
  end
  for _, session in ipairs(visible_sessions) do
    local attached = false
    for _, terminal in ipairs(ws.terminals) do
      if terminal.session_id and tostring(terminal.session_id) == tostring(session.id) then
        attached = true
        break
      end
    end
    local text = "  " .. (attached and "*" or " ") .. " " .. model.session_display(session)
    add(text, { type = "session", session = session }, attached and "HerdrSelected" or nil)
  end
  add("")

  add("Status", nil, "HerdrSection")
  local message, status_hl = status_message(ws)
  add("Status: " .. message, nil, status_hl)
  if ws.last_error then
    local kind = ws.last_error.kind or "error"
    local message_text = ws.last_error.message or ""
    add("Error [" .. tostring(kind) .. "]: " .. tostring(message_text), nil, "HerdrError")
    if type(ws.last_error.hint) == "string" and ws.last_error.hint ~= "" then
      add("Hint: " .. ws.last_error.hint, nil, "HerdrWarn")
    end
    local interactive_command = ws.last_error.interactive_command
    if not interactive_command and type(ws.last_error.interactive) == "table" then
      interactive_command = ws.last_error.interactive.command
    end
    if type(interactive_command) == "string" and interactive_command ~= "" then
      add("Run: " .. interactive_command, nil, "HerdrWarn")
    end
  end

  local cursor = api.nvim_win_is_valid(ws.explorer_win)
    and api.nvim_win_get_cursor(ws.explorer_win) or { 1, 0 }
  local current_cursor_line = cursor[1]
  pcall(api.nvim_buf_set_option, buf, "modifiable", true)
  api.nvim_buf_set_lines(buf, 0, -1, false, lines)
  pcall(api.nvim_buf_set_option, buf, "modifiable", false)
  api.nvim_buf_clear_namespace(buf, ns, 0, -1)
  for _, mark in ipairs(marks) do
    if mark.finish_col > mark.start_col then
      pcall(api.nvim_buf_set_extmark, buf, ns, mark.line - 1, mark.start_col, {
        end_col = mark.finish_col,
        hl_group = mark.group,
      })
    end
  end
  for line_number, group in pairs(line_hl) do
    pcall(api.nvim_buf_set_extmark, buf, ns, line_number - 1, 0, {
      line_hl_group = group,
    })
  end
  if api.nvim_win_is_valid(ws.explorer_win) then
    local line_count = math.max(1, #lines)
    local line = math.min(math.max(1, current_cursor_line), line_count)
    pcall(api.nvim_win_set_cursor, ws.explorer_win, { line, 0 })
  end
  ws.explorer_rows = rows
  ws.explorer_lines = lines
end

function M.row_at_cursor(ws)
  if not ws.explorer_win or not api.nvim_win_is_valid(ws.explorer_win) then
    return nil
  end
  local cursor = api.nvim_win_get_cursor(ws.explorer_win)
  return (ws.explorer_rows or {})[cursor[1]]
end

function M.find_line(ws, needle)
  for index, line in ipairs(ws.explorer_lines or {}) do
    if line:find(needle, 1, true) then
      return index
    end
  end
  return nil
end

return M
