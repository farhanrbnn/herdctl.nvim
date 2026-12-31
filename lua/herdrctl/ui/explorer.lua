local api = vim.api
local model = require("herdrctl.ui.model")

local M = {}

local ns = api.nvim_create_namespace("herdrctl-explorer")

local function status_group(status)
  if status == "working" then
    return "DiagnosticInfo"
  elseif status == "complete" then
    return "DiagnosticOk"
  elseif status == "needs approval" then
    return "DiagnosticWarn"
  elseif status == "exited" then
    return "DiagnosticError"
  end
  return "Comment"
end

function M.render(ws)
  local buf = ws.explorer_buf
  if not buf or not api.nvim_buf_is_valid(buf) then
    return
  end
  local width = 40
  if ws.explorer_win and api.nvim_win_is_valid(ws.explorer_win) then
    width = api.nvim_win_get_width(ws.explorer_win)
  end
  width = math.max(1, width)

  local lines = {}
  local rows = {}
  local marks = {}
  local line_hl = {}

  local function add(text, row, group, line_group)
    local clipped = model.clip_text(text, width)
    table.insert(lines, clipped)
    local line_number = #lines
    if row ~= nil then
      rows[line_number] = row
    end
    if group and #clipped > 0 then
      table.insert(marks, {
        line = line_number,
        start_col = 0,
        finish_col = #clipped,
        group = group,
      })
    end
    if line_group then
      line_hl[line_number] = line_group
    end
    return line_number, clipped
  end

  local function mark(line_number, start_col, finish_col, group)
    if group and finish_col > start_col then
      table.insert(marks, {
        line = line_number,
        start_col = start_col,
        finish_col = finish_col,
        group = group,
      })
    end
  end

  local machine = model.find_by_id(ws.machines or {}, ws.selected_machine_id)
  local project = model.find_by_id(ws.projects or {}, ws.selected_project_id)
  local loading_projects = ws.loading and (ws.loading.projects or ws.loading.machines)

  local project_name = model.project_context_name(project, ws.unregistered_path)
  if not project_name then
    if loading_projects then
      project_name = "Loading..."
    else
      project_name = "No project selected"
    end
  end
  local machine_name = model.machine_label(machine, ws.selected_machine_id)

  add(project_name, nil, "Title")
  add(machine_name, nil, "Comment")
  add("")

  local unregistered = (not project) and type(ws.unregistered_path) == "string" and ws.unregistered_path ~= ""
  if unregistered then
    add("Not registered", nil, "DiagnosticWarn")
    add("Press a to register", nil, "Comment")
  elseif not project then
    if loading_projects then
      add("Loading...", nil, "Comment")
    else
      add("Press p for Actions", nil, "Comment")
    end
  elseif ws.loading and ws.loading.workers and #(ws.agents or {}) == 0 then
    add("Loading agents...", nil, "Comment")
  elseif #(ws.agents or {}) == 0 then
    add("No agents yet", nil, "Comment")
    add("Press m for manager", nil, "Comment")
  else
    for _, agent in ipairs(ws.agents or {}) do
      local focused = model.agent_focused(ws, agent)
      local marker = focused and "▸ " or "  "
      local name_text = tostring(agent.name or agent.id or "agent")
      local row = { type = "agent", agent = agent }
      local line_number, clipped = add(
        marker .. name_text,
        row,
        nil,
        focused and "Visual" or nil
      )
      mark(line_number, 0, math.min(#marker, #clipped), focused and "Special" or nil)
      local name_start = #marker
      mark(line_number, name_start, #clipped, focused and "Title" or "Identifier")

      local parts = { tostring(agent.status or "unknown") }
      if agent.kind and agent.kind ~= "" then
        table.insert(parts, tostring(agent.kind))
      end
      if agent.model and agent.model ~= "" then
        table.insert(parts, tostring(agent.model))
      end
      local meta_line, meta_clipped = add("  " .. table.concat(parts, " · "), row, nil, nil)
      local status_text = tostring(agent.status or "unknown")
      local status_start, status_end = meta_clipped:find(status_text, 1, true)
      if status_start then
        mark(meta_line, status_start - 1, status_end, status_group(status_text))
        local rest_start = status_end
        if rest_start < #meta_clipped then
          mark(meta_line, rest_start, #meta_clipped, "Comment")
        end
      end
    end
  end

  local cursor = api.nvim_win_is_valid(ws.explorer_win)
    and api.nvim_win_get_cursor(ws.explorer_win) or { 1, 0 }
  local current_cursor_line = cursor[1]
  pcall(api.nvim_buf_set_option, buf, "modifiable", true)
  api.nvim_buf_set_lines(buf, 0, -1, false, lines)
  pcall(api.nvim_buf_set_option, buf, "modifiable", false)
  api.nvim_buf_clear_namespace(buf, ns, 0, -1)
  for _, item in ipairs(marks) do
    if item.finish_col > item.start_col then
      pcall(api.nvim_buf_set_extmark, buf, ns, item.line - 1, item.start_col, {
        end_col = item.finish_col,
        hl_group = item.group,
      })
    end
  end
  for line_number, group in pairs(line_hl) do
    pcall(api.nvim_buf_set_extmark, buf, ns, line_number - 1, 0, {
      line_hl_group = group,
    })
  end
  if api.nvim_win_is_valid(ws.explorer_win) then
    local line = math.min(math.max(1, current_cursor_line), math.max(1, #lines))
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
