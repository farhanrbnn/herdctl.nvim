local api = vim.api
local config = require("herdrctl.config")
local model = require("herdrctl.ui.model")

local M = {}

local next_anonymous_id = 0

local function bind_terminal_maps(buf)
  local keys = config.get().keys.terminal or {}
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
  map(keys.next_terminal, function()
    require("herdrctl.ui.workspace").select_relative_terminal(1)
  end, "Herdr: next terminal tab")
  map(keys.prev_terminal, function()
    require("herdrctl.ui.workspace").select_relative_terminal(-1)
  end, "Herdr: previous terminal tab")
  map(keys.focus_explorer, function()
    require("herdrctl.ui.workspace").focus_explorer()
  end, "Herdr: focus explorer")
  map(keys.actions, function()
    require("herdrctl.ui.workspace").open_actions_menu()
  end, "Herdr: actions menu")
end

local function resolve_command(session)
  if model.has_usable_command(session) then
    return session.command or model.command(session.raw)
  end
  local raw = session.raw or {}
  if session.kind == "shell" or raw["local"] == true then
    local shell = vim.o.shell
    if shell == nil or shell == "" then
      shell = "sh"
    end
    return { shell }
  end
  if session.id and session.id ~= "" then
    return { "hc", "attach", tostring(session.id) }
  end
  return { vim.o.shell ~= "" and vim.o.shell or "sh" }
end

local function resolve_cwd(ws, session)
  local candidate = session.cwd
  if (not candidate or candidate == "") and ws then
    local project = model.find_by_id(ws.projects, ws.selected_project_id)
    if project and project.path ~= "" then
      candidate = project.path
    else
      candidate = ws.requested_path
    end
  end
  if candidate and candidate ~= "" and vim.fn.isdirectory(candidate) == 1 then
    return candidate
  end
  return nil
end

function M.find_by_session(ws, session_id, machine_id)
  if not session_id then
    return nil
  end
  local wanted = tostring(session_id)
  for _, tab in ipairs(ws.terminals or {}) do
    if tab.session_id and tostring(tab.session_id) == wanted then
      if machine_id == nil or tab.machine_id == nil
          or tostring(tab.machine_id) == tostring(machine_id) then
        return tab
      end
    end
  end
  return nil
end

function M.open(ws, session, opts)
  opts = opts or {}
  if not ws or not ws.area_win or not api.nvim_win_is_valid(ws.area_win) then
    return nil, { kind = "workspace_closed", message = "Workspace window is not available" }
  end
  local existing = M.find_by_session(ws, session.id, session.machine_id)
  if existing and api.nvim_buf_is_valid(existing.buf) then
    return existing, nil, true
  end

  local command = resolve_command(session)
  if type(command) == "table" and #command == 0 then
    return nil, { kind = "terminal_failed", message = "No command available for terminal session" }
  end

  local area_win = ws.area_win
  local previous_win = api.nvim_get_current_win()
  local buf = api.nvim_create_buf(false, true)
  vim.bo[buf].swapfile = false
  vim.bo[buf].bufhidden = "hide"
  vim.bo[buf].buflisted = false

  api.nvim_set_current_win(area_win)
  api.nvim_win_set_buf(area_win, buf)
  local term_opts = {
    on_exit = function(job_id, exit_code)
      vim.schedule(function()
        require("herdrctl.ui.workspace").on_terminal_exit(ws, buf, job_id, exit_code)
      end)
    end,
  }
  local cwd = resolve_cwd(ws, session)
  if cwd then
    term_opts.cwd = cwd
  end
  local ok, result = pcall(vim.fn.termopen, command, term_opts)
  if not ok or type(result) ~= "number" or result <= 0 then
    local placeholder = ws.placeholder_buf
    if placeholder and api.nvim_buf_is_valid(placeholder) then
      pcall(api.nvim_win_set_buf, area_win, placeholder)
    end
    if api.nvim_win_is_valid(previous_win) then
      pcall(api.nvim_set_current_win, previous_win)
    end
    pcall(api.nvim_buf_delete, buf, { force = true })
    return nil, {
      kind = "terminal_failed",
      message = "Failed to start terminal: " .. tostring(result),
    }
  end
  local job_id = result

  bind_terminal_maps(buf)

  next_anonymous_id = next_anonymous_id + 1
  local machine_key = session.machine_id and (tostring(session.machine_id) .. ":") or ""
  local tab_id
  if session.id and session.id ~= "" then
    tab_id = machine_key .. tostring(session.id)
  else
    tab_id = machine_key .. "tab-" .. tostring(next_anonymous_id)
  end
  -- Keep tab ids unique even if a backend returns the same id twice.
  local used = false
  for _, tab in ipairs(ws.terminals) do
    if tab.id == tab_id then
      used = true
      break
    end
  end
  if used then
    tab_id = tab_id .. "-" .. tostring(next_anonymous_id)
  end

  local tab = {
    id = tab_id,
    session_id = session.id,
    title = model.terminal_title(session),
    kind = session.kind,
    role = session.role,
    model = session.model,
    status = "running",
    buf = buf,
    job_id = job_id,
    cwd = cwd,
    command = command,
    machine_id = session.machine_id,
    project_id = session.project_id,
    project_name = session.project_name,
    session = session,
  }
  table.insert(ws.terminals, tab)
  ws.active_terminal_id = tab.id

  if opts.focus == false then
    if api.nvim_win_is_valid(previous_win) then
      pcall(api.nvim_set_current_win, previous_win)
    end
  elseif config.get().auto_insert_terminal ~= false and opts.insert ~= false then
    vim.cmd("startinsert")
  end
  return tab, nil, false
end

function M.select(ws, tab_id, opts)
  opts = opts or {}
  local found = nil
  for _, tab in ipairs(ws.terminals) do
    if tab.id == tab_id then
      found = tab
      break
    end
  end
  if not found or not api.nvim_buf_is_valid(found.buf) then
    return false
  end
  ws.active_terminal_id = found.id
  if api.nvim_win_is_valid(ws.area_win) then
    api.nvim_win_set_buf(ws.area_win, found.buf)
    if opts.focus ~= false then
      api.nvim_set_current_win(ws.area_win)
      if config.get().auto_insert_terminal ~= false and opts.insert ~= false then
        vim.cmd("startinsert")
      end
    end
  end
  return true
end

function M.close(ws, tab_id)
  local index = nil
  local target = nil
  for i, tab in ipairs(ws.terminals) do
    if tab.id == tab_id then
      index = i
      target = tab
      break
    end
  end
  if not target then
    return false
  end
  table.remove(ws.terminals, index)
  local next_tab = ws.terminals[index] or ws.terminals[index - 1] or nil
  if ws.active_terminal_id == target.id then
    ws.active_terminal_id = next_tab and next_tab.id or nil
  end
  if api.nvim_win_is_valid(ws.area_win) then
    local active = nil
    for _, tab in ipairs(ws.terminals) do
      if tab.id == ws.active_terminal_id then
        active = tab
        break
      end
    end
    if active and api.nvim_buf_is_valid(active.buf) then
      pcall(api.nvim_win_set_buf, ws.area_win, active.buf)
    elseif ws.placeholder_buf and api.nvim_buf_is_valid(ws.placeholder_buf) then
      pcall(api.nvim_win_set_buf, ws.area_win, ws.placeholder_buf)
    end
  end
  if target.buf and api.nvim_buf_is_valid(target.buf) then
    pcall(api.nvim_buf_delete, target.buf, { force = true })
  end
  return true
end

function M.close_all(ws)
  for _, tab in ipairs(ws.terminals or {}) do
    if tab.buf and api.nvim_buf_is_valid(tab.buf) then
      pcall(api.nvim_buf_delete, tab.buf, { force = true })
    end
  end
  ws.terminals = {}
  ws.active_terminal_id = nil
end

return M
