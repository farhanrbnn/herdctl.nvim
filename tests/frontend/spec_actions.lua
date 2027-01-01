local h = require("harness")
local fixtures = require("fixtures")
local api = vim.api
local test = h.test

local function press_j(count)
  for _ = 1, count or 1 do
    h.feed("j")
  end
end

local function open_root(ws)
  h.focus_explorer()
  h.feed("p")
  h.wait_menu(ws)
  return ws.actions_menu
end

local function wait_menu_closed(ws, message)
  h.wait_for(1000, function()
    return ws.actions_menu == nil
  end, message or "actions menu closes")
end

local function wait_dialog(ws, title)
  local workspace = require("herdrctl.ui.workspace")
  h.wait_for(1500, function()
    local current = workspace.get_state()
    return current ~= nil and current.dialog ~= nil and current.dialog.title == title
  end, "dialog " .. title)
  return workspace.get_state().dialog
end

test("Actions key is configurable per surface and defaults are preserved", function()
  local config = require("herdrctl.config")
  config.reset()
  h.assert_equals(config.get().transient_timeout_ms, 4000)
  h.assert_equals(config.get().explorer_width, 40)
  h.assert_equals(config.get().keys.explorer.actions, "p")
  h.assert_equals(config.get().keys.tabbar.actions, "p")
  h.assert_equals(config.get().keys.terminal.actions, "p")
  h.assert_equals(config.get().keys.explorer.activate, "<CR>")
  h.assert_equals(config.get().keys.explorer.new_shell, "t")
  h.assert_equals(config.get().keys.tabbar.focus_terminal, "<C-l>")
  h.assert_equals(config.get().keys.terminal.focus_explorer, "<C-h>")

  local services, _, calls = fixtures.make()
  local ws = h.open_workspace(services, "/tmp/herdr-demo", {
    keys = {
      explorer = { actions = "X" },
      tabbar = { actions = "Y" },
      terminal = { actions = "Z" },
    },
  })
  local workspace = require("herdrctl.ui.workspace")
  h.assert_equals(config.get().keys.explorer.actions, "X")
  h.assert_equals(config.get().keys.tabbar.actions, "Y")
  h.assert_equals(config.get().keys.terminal.actions, "Z")
  h.assert_true(h.has_buffer_map(ws.explorer_buf, "n", "X"))
  h.assert_false(h.has_buffer_map(ws.explorer_buf, "n", "p"))
  h.assert_true(h.has_buffer_map(ws.tabbar_buf, "n", "Y"))
  h.assert_false(h.has_buffer_map(ws.tabbar_buf, "n", "p"))

  h.focus_explorer()
  h.feed("X")
  h.wait_menu(ws)
  h.feed("<Esc>")
  wait_menu_closed(ws)

  h.focus_win(ws.tabbar_win)
  h.feed("Y")
  h.wait_menu(ws)
  h.feed("q")
  wait_menu_closed(ws)
  h.assert_equals(api.nvim_get_current_win(), ws.tabbar_win)

  workspace.new_shell_tab()
  h.wait_for(2000, function()
    return #workspace.get_state().terminals == 1
  end, "shell opens")
  ws = workspace.get_state()
  local tab = ws.terminals[1]
  h.assert_true(h.has_buffer_map(tab.buf, "n", "Z"))
  h.assert_false(h.has_buffer_map(tab.buf, "n", "p"))
  h.assert_false(h.has_buffer_map(tab.buf, "t", "p"))
  h.assert_false(h.has_buffer_map(tab.buf, "i", "p"))
  h.focus_win(ws.area_win)
  vim.cmd("stopinsert")
  h.feed("Z")
  h.wait_menu(ws)
  h.assert_equals(ws.actions_menu.prev_win, ws.area_win)
  h.feed("<Esc>")
  wait_menu_closed(ws)
  h.assert_equals(api.nvim_get_current_win(), ws.area_win)
  h.assert_true(#fixtures.calls_for(calls, "sessions", "create") == 1)
end)

test("Actions menu supports keyboard navigation and restores focus on every surface", function()
  local services = fixtures.make()
  local ws = h.open_workspace(services, "/tmp/herdr-demo")
  local workspace = require("herdrctl.ui.workspace")
  local tabbar = require("herdrctl.ui.tabbar")

  local menu = open_root(ws)
  h.assert_equals(menu.view, "root")
  h.assert_equals(menu.title, "Actions - demo on Local")
  local config = api.nvim_win_get_config(menu.win)
  h.assert_equals(config.relative, "editor")
  h.assert_equals(api.nvim_get_current_win(), menu.win)
  local menu_text = h.menu_text(ws)
  for _, entry in ipairs({
    "Switch project...",
    "Switch machine...",
    "Register project...",
    "Add machine...",
    "Manager setup...",
    "Attach session...",
    "Open shell",
    "Status details",
    "Help",
  }) do
    h.assert_contains(menu_text, entry)
  end
  h.assert_equals(menu.active, 1)
  h.assert_equals(api.nvim_win_get_cursor(menu.win)[1], 1)
  h.assert_true(h.menu_lines(ws)[1]:sub(1, #"▸ Switch project") == "▸ Switch project")

  h.feed("j")
  h.assert_equals(ws.actions_menu.active, 2)
  h.feed("k")
  h.assert_equals(ws.actions_menu.active, 1)
  h.feed("<Down>")
  h.assert_equals(ws.actions_menu.active, 2)
  h.feed("<Up>")
  h.assert_equals(ws.actions_menu.active, 1)
  h.feed("k")
  h.assert_equals(ws.actions_menu.active, 1, "navigation clamps at the first item")
  h.feed("j")
  h.feed("j")
  h.assert_equals(ws.actions_menu.active, 3)
  h.feed("k")
  menu = ws.actions_menu
  local menu_win = menu.win
  local menu_buf = menu.buf
  h.feed("<Esc>")
  wait_menu_closed(ws)
  h.assert_true(menu.closed)
  h.assert_false(api.nvim_win_is_valid(menu_win))
  h.assert_false(api.nvim_buf_is_valid(menu_buf))
  h.assert_equals(api.nvim_get_current_win(), ws.explorer_win)

  h.focus_explorer()
  h.feed("p")
  h.wait_menu(ws)
  h.feed("q")
  wait_menu_closed(ws)
  h.assert_equals(api.nvim_get_current_win(), ws.explorer_win)

  h.focus_win(ws.tabbar_win)
  h.feed("p")
  h.wait_menu(ws)
  h.assert_equals(ws.actions_menu.prev_win, ws.tabbar_win)
  h.feed("q")
  wait_menu_closed(ws)
  h.assert_equals(api.nvim_get_current_win(), ws.tabbar_win)

  local actions_span = tabbar.actions_span(ws)
  h.assert_true(actions_span ~= nil)
  api.nvim_win_set_cursor(ws.tabbar_win, { 1, actions_span.start_col })
  h.feed("<CR>")
  h.wait_menu(ws)
  h.assert_equals(ws.actions_menu.prev_win, ws.tabbar_win)
  h.feed("<Esc>")
  wait_menu_closed(ws)
  h.assert_equals(api.nvim_get_current_win(), ws.tabbar_win)

  workspace.new_shell_tab()
  h.wait_for(2000, function()
    return #workspace.get_state().terminals == 1
  end, "shell opens")
  ws = workspace.get_state()
  local tab = ws.terminals[1]
  h.assert_true(h.has_buffer_map(tab.buf, "n", "p"))
  h.assert_false(h.has_buffer_map(tab.buf, "t", "p"), "terminal input mode must stay untouched")
  h.assert_false(h.has_buffer_map(tab.buf, "i", "p"))
  h.focus_win(ws.area_win)
  vim.cmd("stopinsert")
  h.feed("p")
  h.wait_menu(ws)
  h.assert_equals(ws.actions_menu.prev_win, ws.area_win)
  h.assert_equals(api.nvim_get_current_win(), ws.actions_menu.win)
  h.feed("<Esc>")
  wait_menu_closed(ws)
  h.assert_equals(api.nvim_get_current_win(), ws.area_win)
end)

test("Actions root entries open dialogs, shell, status details, and help", function()
  local services = fixtures.make()
  local ws = h.open_workspace(services, "/tmp/herdr-demo")
  local workspace = require("herdrctl.ui.workspace")

  open_root(ws)
  press_j(2)
  h.feed("<CR>")
  local dialog = wait_dialog(ws, "Register project")
  h.assert_equals(ws.actions_menu, nil)
  h.assert_equals(dialog.prev_win, ws.explorer_win)
  dialog:cancel()
  h.wait_for(500, function() return ws.dialog == nil end, "project dialog closes")
  h.assert_equals(api.nvim_get_current_win(), ws.explorer_win)

  open_root(ws)
  press_j(3)
  h.feed("<CR>")
  dialog = wait_dialog(ws, "Add machine")
  dialog:cancel()
  h.wait_for(500, function() return ws.dialog == nil end, "machine dialog closes")
  h.assert_equals(api.nvim_get_current_win(), ws.explorer_win)

  open_root(ws)
  press_j(4)
  h.feed("<CR>")
  dialog = wait_dialog(ws, "Manager setup")
  h.wait_for(1000, function()
    return dialog.values.agents_status == "2 installed"
  end, "manager setup detects agents")
  dialog:cancel()
  h.wait_for(500, function() return ws.dialog == nil end, "manager dialog closes")
  h.assert_equals(api.nvim_get_current_win(), ws.explorer_win)

  open_root(ws)
  press_j(6)
  h.feed("<CR>")
  h.wait_for(2000, function()
    local current = workspace.get_state()
    return current ~= nil and #current.terminals == 1
  end, "Open shell action starts terminal")
  h.assert_equals(ws.actions_menu, nil)
  h.assert_equals(ws.terminals[1].title, "shell")
  h.focus_explorer()

  open_root(ws)
  press_j(7)
  h.feed("<CR>")
  dialog = wait_dialog(ws, "Status details")
  local details = table.concat(api.nvim_buf_get_lines(dialog.buf, 0, -1, false), "\n")
  h.assert_contains(details, "Selected project: demo (/tmp/herdr-demo)")
  h.assert_contains(details, "Selected machine: Local (local, connected)")
  h.assert_contains(details, "Active session: shell (shell, running)")
  h.assert_contains(details, "[ Close ]")
  h.feed("<Esc>")
  h.wait_for(500, function() return ws.dialog == nil end, "status details closes with escape")
  h.assert_equals(api.nvim_get_current_win(), ws.explorer_win)

  open_root(ws)
  press_j(8)
  h.feed("<CR>")
  dialog = wait_dialog(ws, "Herdr workspace keys")
  local help = table.concat(api.nvim_buf_get_lines(dialog.buf, 0, -1, false), "\n")
  h.assert_contains(help, "Actions:")
  h.assert_contains(help, "p opens menu")
  h.assert_contains(help, "Status details")
  dialog:close()
  h.wait_for(500, function() return ws.dialog == nil end, "help closes")
  h.assert_equals(api.nvim_get_current_win(), ws.explorer_win)
end)

test("Project management entries fall back to Actions at narrow widths and disable without a project", function()
  local services = fixtures.make()
  local ws = h.open_workspace(services, "/tmp/herdr-demo")
  local workspace = require("herdrctl.ui.workspace")
  local tabbar = require("herdrctl.ui.tabbar")
  h.wait_for(1000, function()
    return ws.inbox ~= nil and ws.inbox.loaded == true
  end, "inbox summary loads")
  h.assert_true(tabbar.entry_span(ws, "inbox") ~= nil)
  h.assert_true(tabbar.entry_span(ws, "dashboard") ~= nil)
  h.assert_true(tabbar.entry_span(ws, "pulls") ~= nil)

  vim.o.columns = 60
  vim.cmd("wincmd =")
  api.nvim_exec_autocmds("VimResized", {})
  h.wait_for(1000, function()
    return tabbar.entry_span(ws, "inbox") == nil
  end, "top entries hide at narrow width")
  h.assert_true(tabbar.entry_span(ws, "dashboard") == nil)
  h.assert_true(tabbar.entry_span(ws, "pulls") == nil)
  h.assert_contains(ws.tabbar_line, "Actions")
  local actions_span = tabbar.actions_span(ws)
  h.assert_true(actions_span ~= nil)
  h.assert_equals(actions_span.finish_col, #ws.tabbar_line)

  local menu = open_root(ws)
  local labels = {}
  for _, item in ipairs(menu.items) do
    labels[item.label] = item
  end
  h.assert_true(labels["Inbox 0/0"] ~= nil and labels["Inbox 0/0"].disabled ~= true)
  h.assert_true(labels["Dashboard"] ~= nil and labels["Dashboard"].disabled ~= true)
  h.assert_true(labels["PRs"] ~= nil and labels["PRs"].disabled ~= true)
  h.feed("<Esc>")
  wait_menu_closed(ws)

  workspace.select_project(nil)
  h.wait_pending(60)
  menu = open_root(ws)
  labels = {}
  for _, item in ipairs(menu.items) do
    labels[item.label] = item
  end
  h.assert_true(labels["Inbox"] ~= nil and labels["Inbox"].disabled == true)
  h.assert_true(labels["Dashboard"] ~= nil and labels["Dashboard"].disabled == true)
  h.assert_true(labels["PRs"] ~= nil and labels["PRs"].disabled == true)
  h.feed("<Esc>")
  wait_menu_closed(ws)

  vim.o.columns = 120
  vim.cmd("wincmd =")
  api.nvim_exec_autocmds("VimResized", {})
  workspace.select_project("p-demo")
  h.wait_for(1200, function()
    return ws.selected_project_id == "p-demo" and not ws.loading.workers
      and ws.inbox ~= nil and ws.inbox.loaded == true
  end, "demo selected for Actions fallback")
  menu = open_root(ws)
  local inbox_index = nil
  for index, item in ipairs(menu.items) do
    if item.label:find("Inbox", 1, true) then
      inbox_index = index
      break
    end
  end
  h.assert_true(inbox_index ~= nil)
  menu.active = inbox_index
  h.feed("<CR>")
  h.wait_for(1500, function()
    return ws.dialog ~= nil and ws.dialog.feature == "inbox"
  end, "Actions fallback opens Inbox")
  h.assert_equals(ws.actions_menu, nil)
  ws.dialog:close()
  h.wait_for(500, function() return ws.dialog == nil end, "inbox dialog closes")
end)

test("Actions copies worker workflow explicitly for manual submission to existing managers", function()
  local services, state, calls = fixtures.make()
  local workflow = "Worker workflow line 1\nline 2: manual paste into an existing manager"
  state.worker_workflow = workflow
  local ws = h.open_workspace(services, "/tmp/herdr-demo")
  local workspace = require("herdrctl.ui.workspace")
  local sessions_before = #state.sessions
  h.assert_contains(h.explorer_text(ws), "demo manager")
  vim.fn.setreg('"', "sentinel-quote", "c")

  local menu = open_root(ws)
  h.assert_contains(h.menu_text(ws), "Copy worker workflow")
  press_j(9)
  h.assert_equals(menu.items[menu.active].label, "Copy worker workflow")
  h.feed("<CR>")
  h.wait_for(1500, function()
    local current = workspace.get_state()
    return current ~= nil
      and fixtures.count_calls(calls, "projects", "worker_workflow") == 1
      and current.status.kind == "success"
  end, "worker workflow copies")
  h.assert_equals(ws.actions_menu, nil)
  h.assert_equals(api.nvim_get_current_win(), ws.explorer_win, "focus restored after workflow copy")
  local wf_calls = fixtures.calls_for(calls, "projects", "worker_workflow")
  h.assert_equals(#wf_calls, 1)
  h.assert_equals(wf_calls[1].input, { project_id = "p-demo" })
  local copies = h.clipboard_copies()
  h.assert_equals(#copies, 1)
  h.assert_equals(copies[1].register, "+")
  h.assert_equals(copies[1].value, workflow)
  h.assert_equals(copies[1].options, "c")
  h.assert_equals(vim.fn.getreg('"'), "sentinel-quote",
    "clipboard copy must preserve the unnamed register")
  h.assert_equals(#h.clipboard_reads(), 0, "workflow copy must not read clipboard contents")
  local copy_status = workspace.get_state().status.message
  h.assert_contains(copy_status, "Worker workflow copied to clipboard")
  h.assert_contains(copy_status, "paste it manually into the manager terminal")
  h.assert_contains(copy_status, "Nothing was sent automatically")
  h.assert_contains(h.transient_text(workspace.get_state()), "Worker workflow copied")
  h.assert_equals(fixtures.count_calls(calls, "projects", "launch_manager"), 0,
    "workflow copy must not restart or reconnect a manager")
  h.assert_equals(fixtures.count_calls(calls, "sessions", "create"), 0)
  h.assert_equals(fixtures.count_calls(calls, "sessions", "close"), 0)
  h.assert_equals(fixtures.count_calls(calls, "sessions", "attach_info"), 0)
  h.assert_equals(fixtures.count_calls(calls, "inbox", "respond"), 0,
    "workflow copy must not auto-send workflow or any message to a manager")
  h.assert_equals(#state.sessions, sessions_before, "existing manager session stays untouched")
  h.assert_contains(h.explorer_text(workspace.get_state()), "demo manager")
  h.assert_equals(#workspace.get_state().terminals, 0,
    "workflow copy must not open or paste into a terminal automatically")

  vim.fn.setreg('"', "keep-quote", "c")
  local copies_before_error = #h.clipboard_copies()
  local clipboard_calls_before_error = #h.clipboard_calls()
  state.errors["projects.worker_workflow"] = {
    kind = "unsupported_client",
    message = "This manager cannot accept workflow text automatically",
  }
  open_root(ws)
  press_j(9)
  h.feed("<CR>")
  h.wait_for(1200, function()
    local current = workspace.get_state()
    return current ~= nil and current.last_error ~= nil
      and current.last_error.kind == "unsupported_client"
  end, "workflow error shown")
  h.assert_equals(api.nvim_get_current_win(), ws.explorer_win, "focus restored after workflow error")
  h.assert_equals(vim.fn.getreg('"'), "keep-quote")
  h.assert_equals(#h.clipboard_copies(), copies_before_error)
  h.assert_equals(#h.clipboard_calls(), clipboard_calls_before_error)
  h.assert_equals(#h.clipboard_reads(), 0)
  h.assert_contains(h.transient_text(workspace.get_state()), "Error [unsupported_client]:")

  state.errors["projects.worker_workflow"] = nil
  workspace.select_project(nil)
  h.wait_pending(60)
  local calls_before = fixtures.count_calls(calls, "projects", "worker_workflow")
  local copies_before_disabled = #h.clipboard_copies()
  local clipboard_calls_before_disabled = #h.clipboard_calls()
  open_root(ws)
  local workflow_item = nil
  for _, item in ipairs(ws.actions_menu.items) do
    if item.label == "Copy worker workflow" then
      workflow_item = item
    end
  end
  h.assert_true(workflow_item ~= nil)
  h.assert_true(workflow_item.disabled == true, "workflow copy is disabled without a selected project")
  h.feed("<Esc>")
  wait_menu_closed(ws)
  h.assert_equals(workspace.copy_worker_workflow(), false)
  h.wait_for(600, function()
    local current = workspace.get_state()
    return current ~= nil and current.last_error ~= nil and current.last_error.kind == "no_project"
  end, "no-project workflow error")
  h.assert_equals(fixtures.count_calls(calls, "projects", "worker_workflow"), calls_before)
  h.assert_equals(#h.clipboard_copies(), copies_before_disabled)
  h.assert_equals(#h.clipboard_calls(), clipboard_calls_before_disabled)
  h.assert_equals(#h.clipboard_reads(), 0)

  workspace.select_project("p-demo")
  h.wait_for(1200, function()
    local current = workspace.get_state()
    return current ~= nil and current.selected_project_id == "p-demo" and not current.loading.workers
  end, "demo selected again")
  local copies_before_missing = #h.clipboard_copies()
  local clipboard_calls_before_missing = #h.clipboard_calls()
  services.projects.worker_workflow = nil
  h.assert_true(workspace.copy_worker_workflow())
  h.wait_for(1000, function()
    local current = workspace.get_state()
    return current ~= nil and current.last_error ~= nil
      and current.last_error.kind == "backend_unavailable"
  end, "missing worker_workflow service error")
  h.assert_contains(workspace.get_state().last_error.message, "worker_workflow")
  h.assert_contains(workspace.get_state().last_error.message, "does not implement")
  h.assert_equals(#h.clipboard_copies(), copies_before_missing)
  h.assert_equals(#h.clipboard_calls(), clipboard_calls_before_missing)
  h.assert_equals(#h.clipboard_reads(), 0)
end)

test("worker workflow clipboard fallback and failure modes are reported accurately", function()
  local services, state, calls = fixtures.make()
  local workflow = "Worker workflow fallback line 1\nline 2: explicit paste"
  state.worker_workflow = workflow
  local ws = h.open_workspace(services, "/tmp/herdr-demo")
  local workspace = require("herdrctl.ui.workspace")
  local expected_calls = 0

  local function register_calls()
    local entries = {}
    for _, call in ipairs(h.clipboard_calls()) do
      if call.value == workflow then
        table.insert(entries, call.register .. "=" .. tostring(call.result))
      end
    end
    return entries
  end

  local function wait_status(kind, label)
    h.wait_for(1500, function()
      local current = workspace.get_state()
      return current ~= nil
        and fixtures.count_calls(calls, "projects", "worker_workflow") == expected_calls
        and current.status.kind == kind
    end, label)
    return workspace.get_state()
  end

  -- Nonzero setreg returns fall back to the unnamed Vim register via keyboard flow.
  h.clipboard_fail_registers({ ["+"] = 1, ["*"] = 1 })
  vim.fn.setreg('"', "quote-a", "c")
  local menu = open_root(ws)
  press_j(9)
  h.assert_equals(menu.items[menu.active].label, "Copy worker workflow")
  expected_calls = expected_calls + 1
  h.feed("<CR>")
  local current = wait_status("warn", "nonzero clipboard copy falls back to Vim register")
  h.assert_equals(ws.actions_menu, nil)
  h.assert_equals(api.nvim_get_current_win(), ws.explorer_win,
    "focus restored after Vim-register fallback")
  h.assert_equals(vim.fn.getreg('"'), workflow)
  h.assert_contains(current.status.message, "Clipboard unavailable")
  h.assert_contains(current.status.message, "Vim register")
  h.assert_contains(current.status.message, '<C-\\><C-n>""pi')
  h.assert_contains(current.status.message, "paste manually")
  h.assert_contains(current.status.message, "Nothing was sent automatically")
  h.assert_contains(h.transient_text(current), "Warning: Clipboard unavailable")
  h.assert_equals(register_calls(), { "+=1", "*=1", '"=0' })
  h.assert_equals(#h.clipboard_copies(), 0)
  h.assert_equals(#h.clipboard_reads(), 0)

  -- A thrown setreg error is handled and the next clipboard register can succeed.
  h.clipboard_reset()
  h.clipboard_fail_registers({ ["+"] = "error" })
  vim.fn.setreg('"', "quote-b", "c")
  expected_calls = expected_calls + 1
  h.assert_true(workspace.copy_worker_workflow())
  current = wait_status("success", "secondary clipboard register succeeds")
  h.assert_equals(vim.fn.getreg('"'), "quote-b",
    "clipboard copy via * must preserve the unnamed register")
  h.assert_contains(current.status.message, "Worker workflow copied to clipboard")
  h.assert_equals(register_calls(), { "+=error", "*=0" })
  local copies = h.clipboard_copies()
  h.assert_equals(#copies, 1)
  h.assert_equals(copies[1].register, "*")
  h.assert_equals(copies[1].value, workflow)
  h.assert_equals(copies[1].options, "c")
  h.assert_equals(#h.clipboard_reads(), 0)

  -- Missing provider skips system clipboard registers and falls back to Vim register.
  h.clipboard_reset()
  h.clipboard_set_provider(false)
  vim.fn.setreg('"', "quote-c", "c")
  expected_calls = expected_calls + 1
  h.assert_true(workspace.copy_worker_workflow())
  current = wait_status("warn", "missing provider falls back to Vim register")
  h.assert_equals(vim.fn.getreg('"'), workflow)
  h.assert_contains(current.status.message, "Clipboard unavailable")
  h.assert_contains(current.status.message, "Vim register")
  h.assert_contains(current.status.message, '<C-\\><C-n>""pi')
  h.assert_equals(register_calls(), { '"=0' })
  h.assert_equals(#h.clipboard_copies(), 0)
  h.assert_equals(#h.clipboard_reads(), 0)

  -- Total failure reports clipboard_failed without mutating the unnamed register.
  h.clipboard_reset()
  vim.fn.setreg('"', "quote-d", "c")
  h.clipboard_fail_registers({ ["+"] = 1, ["*"] = 1, ['"'] = 1 })
  expected_calls = expected_calls + 1
  h.assert_true(workspace.copy_worker_workflow())
  current = wait_status("error", "total clipboard failure reports clipboard_failed")
  h.assert_equals(vim.fn.getreg('"'), "quote-d")
  h.assert_contains(current.status.message, "clipboard_failed")
  h.assert_equals(current.last_error.kind, "clipboard_failed")
  h.assert_equals(current.last_error.context, "projects.worker_workflow")
  h.assert_contains(h.transient_text(current), "Error [clipboard_failed]:")
  h.assert_equals(register_calls(), { "+=1", "*=1", '"=1' })
  h.assert_equals(#h.clipboard_copies(), 0)
  h.assert_equals(#h.clipboard_reads(), 0)

  -- Missing provider and failed Vim-register fallback also reports clipboard_failed.
  h.clipboard_reset()
  h.clipboard_set_provider(false)
  vim.fn.setreg('"', "quote-e", "c")
  h.clipboard_fail_registers({ ['"'] = 1 })
  expected_calls = expected_calls + 1
  h.assert_true(workspace.copy_worker_workflow())
  current = wait_status("error", "missing provider and Vim-register failure")
  h.assert_equals(vim.fn.getreg('"'), "quote-e")
  h.assert_equals(current.last_error.kind, "clipboard_failed")
  h.assert_equals(register_calls(), { '"=1' })
  h.assert_equals(#h.clipboard_copies(), 0)
  h.assert_equals(#h.clipboard_reads(), 0)
  h.assert_equals(#workspace.get_state().terminals, 0)
  h.assert_equals(fixtures.count_calls(calls, "projects", "launch_manager"), 0)
  h.assert_equals(fixtures.count_calls(calls, "sessions", "create"), 0)
  h.assert_equals(fixtures.count_calls(calls, "sessions", "attach_info"), 0)
  h.assert_equals(fixtures.count_calls(calls, "inbox", "respond"), 0)
end)

test("stale worker workflow responses are ignored across project switches", function()
  local services, state, calls = fixtures.make()
  local ws = h.open_workspace(services, "/tmp/herdr-demo")
  local workspace = require("herdrctl.ui.workspace")
  local pending
  services.projects.worker_workflow = function(input, cb)
    pending = { input = input, cb = cb }
  end
  vim.fn.setreg('"', "stale-quote", "c")
  h.assert_true(workspace.copy_worker_workflow())
  h.assert_true(pending ~= nil)
  h.assert_equals(pending.input, { project_id = "p-demo" })
  local clipboard_calls_before = #h.clipboard_calls()
  workspace.select_project("p-other")
  h.wait_for(1500, function()
    local current = workspace.get_state()
    return current ~= nil and current.selected_project_id == "p-other"
      and not current.loading.workers
  end, "switch project while workflow pending")
  pending.cb(nil, { text = "stale workflow text" })
  h.wait_pending(60)
  local current = workspace.get_state()
  h.assert_equals(current.selected_project_id, "p-other")
  h.assert_equals(#h.clipboard_copies(), 0, "stale workflow must not copy")
  h.assert_equals(#h.clipboard_calls(), clipboard_calls_before,
    "stale workflow must not write registers")
  h.assert_equals(#h.clipboard_reads(), 0)
  h.assert_equals(vim.fn.getreg('"'), "stale-quote")
  h.assert_equals(current.last_error, nil)
  h.assert_equals(tostring(current.status.message):find("stale", 1, true), nil)
end)

test("Switch project and Switch machine submenus scope entries and select", function()
  local services, state = fixtures.make()
  local ws = h.open_workspace(services, "/tmp/herdr-demo")
  local workspace = require("herdrctl.ui.workspace")

  local menu = open_root(ws)
  h.feed("<CR>")
  h.wait_for(500, function()
    return ws.actions_menu ~= nil and ws.actions_menu.view == "project"
  end, "project submenu opens")
  menu = ws.actions_menu
  h.assert_equals(menu.title, "Switch project - Local")
  h.assert_contains(h.menu_text(ws), "demo (current)")
  h.assert_contains(h.menu_text(ws), "other")
  h.assert_equals(h.menu_text(ws):find("remote", 1, true), nil,
    "projects from other machines must not appear")
  h.assert_equals(menu.active, 1, "current project is initially selected")
  h.assert_true(h.menu_lines(ws)[1]:find("▸ demo (current)", 1, true) ~= nil)
  h.feed("j")
  h.feed("<CR>")
  wait_menu_closed(ws)
  h.wait_for(1500, function()
    local current = workspace.get_state()
    return current ~= nil and current.selected_project_id == "p-other"
      and not current.loading.workers
  end, "project switch completes")
  ws = workspace.get_state()
  h.assert_equals(api.nvim_get_current_win(), ws.explorer_win)
  h.assert_contains(h.explorer_text(ws), "other")
  h.assert_contains(h.explorer_text(ws), "worker-3")
  h.assert_equals(h.explorer_text(ws):find("demo manager", 1, true), nil)
  h.assert_contains(h.transient_text(ws), "Project: other")

  open_root(ws)
  h.feed("<CR>")
  h.wait_for(500, function()
    return ws.actions_menu ~= nil and ws.actions_menu.view == "project"
  end, "project submenu reopens")
  h.assert_equals(ws.actions_menu.active, 2)
  h.feed("<Esc>")
  wait_menu_closed(ws)

  open_root(ws)
  h.feed("j")
  h.feed("<CR>")
  h.wait_for(500, function()
    return ws.actions_menu ~= nil and ws.actions_menu.view == "machine"
  end, "machine submenu opens")
  menu = ws.actions_menu
  h.assert_equals(menu.title, "Switch machine")
  local text = h.menu_text(ws)
  h.assert_contains(text, "Local · local · connected (current)")
  h.assert_contains(text, "prod · ssh · offline")
  h.assert_equals(menu.active, 1, "current machine is initially selected")
  h.feed("j")
  h.feed("<CR>")
  wait_menu_closed(ws)
  h.wait_for(2000, function()
    local current = workspace.get_state()
    return current ~= nil and current.selected_machine_id == "prod"
      and current.selected_project_id == "p-remote"
      and not current.loading.projects
      and not current.loading.workers
      and not current.loading.sessions
  end, "machine switch completes")
  ws = workspace.get_state()
  h.assert_equals(api.nvim_get_current_win(), ws.explorer_win)
  h.assert_contains(h.explorer_text(ws), "remote")
  h.assert_contains(h.explorer_text(ws), "prod")
  h.assert_contains(h.transient_text(ws), "Machine: prod")
  h.assert_true(#state.machines == 2)
end)

test("Attach session loads fresh machine-scoped sessions including unrelated roles", function()
  local services, state, calls = fixtures.make()
  local ws = h.open_workspace(services, "/tmp/herdr-demo")
  local workspace = require("herdrctl.ui.workspace")

  open_root(ws)
  press_j(5)
  h.feed("<CR>")
  h.wait_for(1500, function()
    return ws.actions_menu ~= nil and ws.actions_menu.view == "session"
      and ws.actions_menu.session_loading == false
  end, "session list loads")
  local menu = ws.actions_menu
  h.assert_equals(menu.title, "Attach session - Local")
  local text = h.menu_text(ws)
  h.assert_contains(text, "demo manager · manager · working")
  h.assert_contains(text, "worker-1 · worker · working")
  h.assert_contains(text, "old shell · shell · idle")
  local session_calls = fixtures.calls_for(calls, "sessions", "list")
  h.assert_equals(session_calls[#session_calls].input, { machine_id = "local" })
  local first_count = #session_calls
  h.feed("<Esc>")
  wait_menu_closed(ws)

  table.insert(state.sessions, {
    id = "t-review",
    address = "t-review",
    name = "review bot",
    title = "review bot",
    kind = "reviewer",
    role = "reviewer",
    status = "idle",
    machine_id = "local",
    persistent = true,
    labels = { ["herdr.kind"] = "reviewer" },
  })
  open_root(ws)
  press_j(5)
  h.feed("<CR>")
  h.wait_for(1500, function()
    return ws.actions_menu ~= nil and ws.actions_menu.view == "session"
      and ws.actions_menu.session_loading == false
  end, "fresh session list loads")
  session_calls = fixtures.calls_for(calls, "sessions", "list")
  h.assert_equals(#session_calls, first_count + 1, "opening Attach session must call sessions.list again")
  h.assert_equals(session_calls[#session_calls].input, { machine_id = "local" })
  text = h.menu_text(ws)
  h.assert_contains(text, "review bot · reviewer · idle")
  h.assert_contains(text, "old shell · shell · idle")
  h.feed("j")
  h.feed("j")
  h.feed("<CR>")
  h.wait_for(2000, function()
    local current = workspace.get_state()
    return current ~= nil and #current.terminals == 1 and current.actions_menu == nil
  end, "session attaches from menu")
  ws = workspace.get_state()
  h.assert_equals(ws.terminals[1].session_id, "t-old-shell")
  h.assert_equals(api.nvim_get_current_win(), ws.area_win)

  h.focus_explorer()
  open_root(ws)
  press_j(5)
  h.feed("<CR>")
  h.wait_for(1500, function()
    return ws.actions_menu ~= nil and ws.actions_menu.view == "session"
      and ws.actions_menu.session_loading == false
  end, "session list reopens with attached marker")
  text = h.menu_text(ws)
  h.assert_contains(text, "old shell · shell · idle (attached)")
  h.assert_contains(text, "demo manager · manager · working")
  session_calls = fixtures.calls_for(calls, "sessions", "list")
  h.assert_equals(session_calls[#session_calls].input, { machine_id = "local" })
  h.feed("<Esc>")
  wait_menu_closed(ws)
  h.assert_equals(#ws.terminals, 1, "attaching from the menu must not duplicate tabs")
end)

test("Attach session warns about offline and login-required machines with no sessions", function()
  local services, state, calls = fixtures.make()
  state.machines[2].state = "offline"
  state.machines[2].status = "offline"
  state.machines[2].why = "SSH connection refused"
  local ws = h.open_workspace(services, "/tmp/herdr-demo")
  local workspace = require("herdrctl.ui.workspace")
  workspace.select_machine("prod")
  h.wait_for(2000, function()
    local current = workspace.get_state()
    return current ~= nil and current.selected_machine_id == "prod"
      and current.selected_project_id == "p-remote"
      and not current.loading.projects
      and not current.loading.workers
      and not current.loading.sessions
  end, "offline machine selected")
  ws = workspace.get_state()

  open_root(ws)
  press_j(5)
  h.feed("<CR>")
  h.wait_for(1500, function()
    return ws.actions_menu ~= nil and ws.actions_menu.view == "session"
      and ws.actions_menu.session_loading == false
  end, "offline session list loads")
  h.assert_equals(ws.actions_menu.title, "Attach session - prod")
  local text = h.menu_text(ws)
  h.assert_contains(text, "(no sessions on prod - prod offline: SSH connection refused)")
  local session_calls = fixtures.calls_for(calls, "sessions", "list")
  h.assert_equals(session_calls[#session_calls].input, { machine_id = "prod" })
  h.feed("j")
  h.feed("<CR>")
  h.assert_true(ws.actions_menu ~= nil, "disabled warning item must not activate or close the menu")
  h.feed("<Esc>")
  wait_menu_closed(ws)

  local prod = nil
  for _, machine in ipairs(ws.machines) do
    if machine.id == "prod" then
      prod = machine
      break
    end
  end
  h.assert_true(prod ~= nil)
  prod.raw.state = "needs_login"
  prod.raw.status = "needs_login"
  prod.raw.why = nil
  prod.raw.interactive = { description = "Run hc machine login prod" }
  open_root(ws)
  press_j(5)
  h.feed("<CR>")
  h.wait_for(1500, function()
    return ws.actions_menu ~= nil and ws.actions_menu.view == "session"
      and ws.actions_menu.session_loading == false
  end, "login-required session list loads")
  text = h.menu_text(ws)
  h.assert_contains(text, "(no sessions on prod - prod needs_login: Run hc machine login prod)")
end)
