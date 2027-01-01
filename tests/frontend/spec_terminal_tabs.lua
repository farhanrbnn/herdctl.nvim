local h = require("harness")
local fixtures = require("fixtures")
local api = vim.api
local test = h.test

local function wait_output(buf, needle, timeout_ms)
  h.wait_for(timeout_ms or 2500, function()
    if not api.nvim_buf_is_valid(buf) then
      return false
    end
    local lines = api.nvim_buf_get_lines(buf, 0, -1, false)
    return table.concat(lines, "\n"):find(needle, 1, true) ~= nil
  end, "terminal output " .. needle)
end

local function activate_agent_meta(ws, needle)
  local line = h.move_explorer_cursor(ws, needle)
  h.assert_true(ws.explorer_rows[line] ~= nil and ws.explorer_rows[line].type == "agent",
    "first agent line must map to the agent row")
  h.assert_true(ws.explorer_rows[line + 1] ~= nil and ws.explorer_rows[line + 1].type == "agent",
    "second agent line must map to the same agent row")
  api.nvim_win_set_cursor(ws.explorer_win, { line + 1, 0 })
  h.feed("<CR>")
end

test("multiple shell tabs start terminals, switch tabs, and detach on close", function()
  local services, state, calls = fixtures.make()
  local ws = h.open_workspace(services, "/tmp/herdr-demo")
  local workspace = require("herdrctl.ui.workspace")

  h.focus_explorer()
  h.feed("t")
  h.wait_for(2000, function()
    local current = workspace.get_state()
    return current ~= nil and #current.terminals == 1 and not current.loading.sessions
  end, "first shell tab opens")
  ws = workspace.get_state()
  local first = ws.terminals[1]
  h.assert_equals(first.session_id, "t-shell-1")
  h.assert_equals(first.title, "shell")
  h.assert_equals(vim.bo[first.buf].buftype, "terminal")
  h.assert_equals(api.nvim_win_get_buf(ws.area_win), first.buf)
  h.assert_contains(ws.tabbar_line, "[1] shell*")
  h.assert_contains(ws.tabbar_line, "[+]")
  h.assert_contains(ws.tabbar_line, "Actions")
  h.assert_equals(h.explorer_text(ws):find("shell", 1, true), nil,
    "sidebar only lists selected project agents, not terminal tabs")
  wait_output(first.buf, "herdr-ready")

  h.focus_explorer()
  h.feed("t")
  h.wait_for(2000, function()
    local current = workspace.get_state()
    return current ~= nil and #current.terminals == 2 and not current.loading.sessions
  end, "second shell tab opens")
  ws = workspace.get_state()
  local second = ws.terminals[2]
  h.assert_equals(second.session_id, "t-shell-2")
  h.assert_equals(ws.active_terminal_id, second.id)
  h.assert_equals(api.nvim_win_get_buf(ws.area_win), second.buf)
  h.assert_contains(ws.tabbar_line, "[1] shell  [2] shell*")
  h.assert_contains(ws.tabbar_line, "[+]")
  h.assert_contains(ws.tabbar_line, "Actions")

  local create_calls = fixtures.calls_for(calls, "sessions", "create")
  h.assert_equals(#create_calls, 2)
  h.assert_equals(create_calls[1].input, {
    title = "shell",
    cwd = "/tmp/herdr-demo",
    machine_id = "local",
  })
  h.assert_equals(create_calls[2].input.cwd, "/tmp/herdr-demo")

  h.focus_win(ws.area_win)
  vim.cmd("stopinsert")
  h.feed("<Tab>")
  h.wait_for(500, function()
    return workspace.get_state().active_terminal_id == first.id
  end, "Tab switches to first terminal tab")
  ws = workspace.get_state()
  h.assert_equals(api.nvim_win_get_buf(ws.area_win), first.buf)
  h.assert_contains(ws.tabbar_line, "[1] shell*  [2] shell")
  h.feed("<S-Tab>")
  h.wait_for(500, function()
    return workspace.get_state().active_terminal_id == second.id
  end, "Shift-Tab switches back to second terminal tab")

  h.focus_explorer()
  h.feed("x")
  h.wait_for(1000, function()
    local current = workspace.get_state()
    return current ~= nil and #current.terminals == 1
  end, "active terminal tab closes")
  ws = workspace.get_state()
  h.assert_equals(ws.active_terminal_id, first.id)
  h.assert_equals(api.nvim_win_get_buf(ws.area_win), first.buf)
  h.assert_false(api.nvim_buf_is_valid(second.buf))
  local detach_calls = fixtures.calls_for(calls, "sessions", "detach")
  h.assert_equals(#detach_calls, 1)
  h.assert_equals(detach_calls[1].input.id, "t-shell-2")
  h.assert_equals(fixtures.count_calls(calls, "sessions", "close"), 0)

  h.focus_explorer()
  h.feed("x")
  h.wait_for(1000, function()
    local current = workspace.get_state()
    return current ~= nil and #current.terminals == 0
  end, "last terminal tab closes")
  ws = workspace.get_state()
  h.assert_equals(ws.active_terminal_id, nil)
  h.assert_equals(api.nvim_win_get_buf(ws.area_win), ws.placeholder_buf)
  h.assert_equals(ws.tabbar_line, "Inbox 0/0  Dashboard  PRs  [+]  Actions")
  h.assert_contains(table.concat(api.nvim_buf_get_lines(ws.placeholder_buf, 0, -1, false), "\n"), "new shell tab")
  detach_calls = fixtures.calls_for(calls, "sessions", "detach")
  h.assert_equals(#detach_calls, 2)
  h.assert_equals(detach_calls[2].input.id, "t-shell-1")
  h.assert_equals(fixtures.count_calls(calls, "sessions", "close"), 0)
  local persisted = 0
  for _, session in ipairs(state.sessions) do
    if session.id == "t-shell-1" or session.id == "t-shell-2" then
      persisted = persisted + 1
    end
  end
  h.assert_equals(persisted, 2, "detaching must not remove persistent backend sessions")
end)

test("selecting agents and sessions attaches terminals without duplicates", function()
  local services, state, calls = fixtures.make()
  local ws = h.open_workspace(services, "/tmp/herdr-demo")
  local workspace = require("herdrctl.ui.workspace")

  activate_agent_meta(ws, "worker-1")
  h.wait_for(2000, function()
    local current = workspace.get_state()
    return current ~= nil and #current.terminals == 1 and not current.loading.sessions
  end, "worker terminal attaches")
  ws = workspace.get_state()
  local worker_tab = ws.terminals[1]
  h.assert_equals(worker_tab.session_id, "t-worker-1")
  h.assert_equals(worker_tab.title, "worker-1")
  h.assert_equals(vim.bo[worker_tab.buf].buftype, "terminal")
  local attach_calls = fixtures.calls_for(calls, "sessions", "attach_info")
  local worker_attaches = 0
  for _, call in ipairs(attach_calls) do
    if call.input.id == "t-worker-1" then
      worker_attaches = worker_attaches + 1
    end
  end
  h.assert_equals(worker_attaches, 1)

  h.activate_explorer_line(ws, "worker-1")
  h.wait_pending(120)
  h.assert_equals(#workspace.get_state().terminals, 1, "same agent must not open a duplicate tab")
  attach_calls = fixtures.calls_for(calls, "sessions", "attach_info")
  worker_attaches = 0
  for _, call in ipairs(attach_calls) do
    if call.input.id == "t-worker-1" then
      worker_attaches = worker_attaches + 1
    end
  end
  h.assert_equals(worker_attaches, 1, "existing terminal should be focused without re-attaching")
  h.assert_contains(h.explorer_text(ws), "▸ worker-1")

  h.activate_explorer_line(ws, "demo manager")
  h.wait_for(2000, function()
    local current = workspace.get_state()
    return current ~= nil and #current.terminals == 2
  end, "manager session attaches")
  ws = workspace.get_state()
  local manager_tab = ws.terminals[2]
  h.assert_equals(manager_tab.session_id, "t-manager")
  h.assert_equals(manager_tab.title, "demo manager")
  h.assert_equals(ws.active_terminal_id, manager_tab.id)
  h.assert_contains(h.explorer_text(ws), "▸ demo manager")
  local manager_attach = false
  for _, call in ipairs(fixtures.calls_for(calls, "sessions", "attach_info")) do
    if call.input.id == "t-manager" then
      manager_attach = true
    end
  end
  h.assert_true(manager_attach)

  h.focus_explorer()
  h.feed("p")
  h.wait_menu(ws)
  h.assert_contains(h.menu_text(ws), "Attach session")
  for _ = 1, 5 do
    h.feed("j")
  end
  h.feed("<CR>")
  h.wait_for(1500, function()
    return ws.actions_menu ~= nil and ws.actions_menu.view == "session"
      and ws.actions_menu.session_loading == false
  end, "attach session list loads")
  local menu_text = h.menu_text(ws)
  h.assert_contains(menu_text, "old shell · shell · idle")
  h.assert_contains(menu_text, "demo manager · manager · working (attached)")
  h.assert_contains(menu_text, "worker-1 · worker · working (attached)")
  h.feed("j")
  h.feed("j")
  h.feed("<CR>")
  h.wait_for(2000, function()
    local current = workspace.get_state()
    return current ~= nil and #current.terminals == 3 and current.actions_menu == nil
  end, "shell session attaches from the actions menu")
  ws = workspace.get_state()
  h.assert_equals(ws.terminals[3].session_id, "t-old-shell")
  h.assert_equals(ws.terminals[3].title, "old shell")
  h.assert_contains(ws.tabbar_line, "[3]")
  h.assert_contains(ws.tabbar_line, "@?")
  h.assert_contains(ws.tabbar_line, "Actions")
  local tabbar = require("herdrctl.ui.tabbar")
  local active_span = nil
  for _, span in ipairs(ws.tabbar_spans) do
    if span.type == "terminal" and span.id == ws.active_terminal_id then
      active_span = span
      break
    end
  end
  h.assert_true(active_span ~= nil, "active terminal tab must remain visible in the tab bar")
  h.assert_true(tabbar.actions_span(ws) ~= nil, "Actions entry must remain visible")
end)

test("closing the workspace detaches attachments and preserves persistent sessions", function()
  local services, state, calls = fixtures.make()
  local original_tab = api.nvim_get_current_tabpage()
  local ws = h.open_workspace(services, "/tmp/herdr-demo")
  local workspace = require("herdrctl.ui.workspace")

  h.focus_explorer()
  h.feed("t")
  h.wait_for(2000, function()
    local current = workspace.get_state()
    return current ~= nil and #current.terminals == 1
  end, "shell tab opens")
  ws = workspace.get_state()
  h.activate_explorer_line(ws, "demo manager")
  h.wait_for(2000, function()
    local current = workspace.get_state()
    return current ~= nil and #current.terminals == 2
  end, "manager tab opens")
  ws = workspace.get_state()
  local terminal_buffers = { ws.terminals[1].buf, ws.terminals[2].buf }
  local sessions_before = vim.deepcopy(state.sessions)

  vim.cmd("HerdrClose")
  h.assert_false(workspace.is_open())
  h.assert_equals(api.nvim_get_current_tabpage(), original_tab)
  h.assert_equals(#api.nvim_list_tabpages(), 1)
  for _, buf in ipairs(terminal_buffers) do
    h.assert_false(api.nvim_buf_is_valid(buf), "workspace terminal buffers must be detached")
  end
  h.assert_equals(fixtures.count_calls(calls, "sessions", "close"), 0)
  local detach_calls = fixtures.calls_for(calls, "sessions", "detach")
  h.assert_equals(#detach_calls, 2)
  local detached_ids = {}
  for _, call in ipairs(detach_calls) do
    detached_ids[call.input.id] = true
  end
  h.assert_true(detached_ids["t-shell-1"])
  h.assert_true(detached_ids["t-manager"])
  h.assert_true(vim.deep_equal(state.sessions, sessions_before), "persistent sessions must survive close")

  vim.cmd("Herdr /tmp/herdr-demo")
  h.wait_for(1500, function()
    return workspace.get_state() ~= nil
  end, "workspace reopens")
  ws = workspace.get_state()
  h.wait_loaded(ws)
  local sidebar = h.explorer_text(ws)
  h.assert_contains(sidebar, "demo manager")
  h.assert_contains(sidebar, "worker-1")
  h.assert_contains(sidebar, "worker-2")
  h.assert_equals(sidebar:find("old shell", 1, true), nil,
    "unrelated shell session must not be attributed to the selected project")
  h.assert_true(#ws.sessions >= 4)
  local old_shell = nil
  for _, session in ipairs(ws.sessions) do
    if session.id == "t-old-shell" then
      old_shell = session
      break
    end
  end
  h.assert_true(old_shell ~= nil)
  workspace.open_session_tab(old_shell, { focus = true, insert = true })
  h.wait_for(2000, function()
    local current = workspace.get_state()
    return current ~= nil and #current.terminals == 1
  end, "persistent session can be reattached after reopen")
  ws = workspace.get_state()
  h.assert_equals(ws.terminals[1].session_id, "t-old-shell")
  h.assert_equals(fixtures.count_calls(calls, "sessions", "close"), 0)
  h.assert_true(vim.deep_equal(state.sessions, sessions_before))
end)

test("terminal process exit updates tab status and keeps tab closable", function()
  local services, state, calls = fixtures.make()
  local original_attach = services.sessions.attach_info
  services.sessions.attach_info = function(input, cb)
    original_attach(input, function(err, result)
      if err then
        cb(err)
        return
      end
      result.attach.argv = { "sh", "-c", "exit 0" }
      result.attach.command = "sh -c 'exit 0'"
      cb(nil, result)
    end)
  end
  local ws = h.open_workspace(services, "/tmp/herdr-demo")
  local workspace = require("herdrctl.ui.workspace")
  h.focus_explorer()
  h.feed("t")
  h.wait_for(2500, function()
    local current = workspace.get_state()
    return current ~= nil and #current.terminals == 1 and current.terminals[1].status == "exited"
  end, "terminal process exits")
  ws = workspace.get_state()
  local tab = ws.terminals[1]
  h.assert_equals(tab.status, "exited")
  h.assert_equals(tab.session_id, "t-shell-1")
  h.assert_contains(ws.tabbar_line, "[1] shell*")
  h.assert_contains(ws.tabbar_line, "Actions")
  local details = workspace.open_status_details()
  local detail_text = table.concat(api.nvim_buf_get_lines(details.buf, 0, -1, false), "\n")
  h.assert_contains(detail_text, "Active session: shell (shell, exited)")
  details:close()
  h.focus_explorer()
  h.feed("x")
  h.wait_for(1000, function()
    return #workspace.get_state().terminals == 0
  end, "exited tab closes")
  h.assert_equals(fixtures.count_calls(calls, "sessions", "close"), 0)
  local detach_calls = fixtures.calls_for(calls, "sessions", "detach")
  h.assert_equals(#detach_calls, 1)
  h.assert_equals(detach_calls[1].input.id, "t-shell-1")
  h.assert_equals(#state.sessions > 0, true)
end)
