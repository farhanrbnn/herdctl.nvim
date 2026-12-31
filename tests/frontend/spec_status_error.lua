local h = require("harness")
local fixtures = require("fixtures")
local api = vim.api
local test = h.test

local function dialog_lines(dialog)
  return table.concat(api.nvim_buf_get_lines(dialog.buf, 0, -1, false), "\n")
end

test("loading state and backend errors show transient messages and full Status details", function()
  local services, state, calls = fixtures.make()
  local original_list = services.machines.list
  local pending_cb = nil
  services.machines.list = function(_, cb)
    pending_cb = cb
  end
  h.setup(services, {
    auto_open = false,
    notify_errors = true,
    auto_insert_terminal = false,
  })
  local captured = h.capture_notify()
  vim.cmd("Herdr /tmp/herdr-demo")
  local workspace = require("herdrctl.ui.workspace")
  h.wait_for(1000, function()
    local ws = workspace.get_state()
    return ws ~= nil and ws.loading.machines == true and pending_cb ~= nil
  end, "machines request pending")
  local ws = workspace.get_state()
  h.assert_contains(h.transient_text(ws), "Loading machines...")
  h.assert_equals(h.explorer_text(ws):find("Status:", 1, true), nil)
  h.assert_true(ws.transient_win ~= nil and api.nvim_win_is_valid(ws.transient_win))
  local transient_config = api.nvim_win_get_config(ws.transient_win)
  h.assert_equals(transient_config.relative, "win")
  h.assert_equals(transient_config.win, ws.area_win)
  h.assert_equals(transient_config.focusable, false)
  local area_pos = api.nvim_win_get_position(ws.area_win)
  local toast_pos = api.nvim_win_get_position(ws.transient_win)
  local toast_outer_width = api.nvim_win_get_width(ws.transient_win) + 2
  local toast_outer_height = api.nvim_win_get_height(ws.transient_win) + 2
  h.assert_equals(toast_pos[1] + toast_outer_height - 1,
    area_pos[1] + api.nvim_win_get_height(ws.area_win) - 1,
    "transient bottom edge sits on the terminal area bottom")
  h.assert_equals(toast_pos[2] + toast_outer_width - 1,
    area_pos[2] + api.nvim_win_get_width(ws.area_win) - 1,
    "transient right edge sits on the terminal area right")
  h.assert_equals(vim.bo[ws.transient_buf].filetype, "herdrctl-transient")
  h.assert_false(vim.bo[ws.transient_buf].modifiable)
  h.assert_contains(vim.wo[ws.transient_win].winhl, "NormalFloat")
  h.assert_equals(api.nvim_get_current_win(), ws.explorer_win, "transient is not focusable")

  pending_cb({
    kind = "hc_missing",
    message = "hc executable not found",
    field = "binary",
    hint = "Install hc and retry",
  }, nil)
  h.wait_for(2500, function()
    local current = workspace.get_state()
    return current ~= nil and not current.loading.machines
      and not current.loading.sessions
      and not current.loading.projects
      and not current.loading.workers
      and current.last_error ~= nil
      and current.last_error.kind == "hc_missing"
  end, "machines error displayed")
  ws = workspace.get_state()
  h.assert_equals(ws.status.kind, "error")
  h.assert_equals(ws.status.message, "hc_missing: hc executable not found")
  h.assert_contains(h.transient_text(ws), "Error [hc_missing]:")
  local sidebar = h.explorer_text(ws)
  h.assert_equals(sidebar:find("Error [", 1, true), nil, "sidebar stays focused on projects and agents")
  h.assert_equals(sidebar:find("hc_missing", 1, true), nil)
  h.assert_equals(#captured, 1)
  h.assert_equals(captured[1].level, vim.log.levels.ERROR)
  h.assert_contains(captured[1].message, "machines.list")
  h.assert_contains(captured[1].message, "[hc_missing] hc executable not found")
  h.assert_contains(captured[1].message, "Hint: Install hc and retry")
  h.assert_true(workspace.is_open(), "workspace stays open and responsive after an error")

  local details = workspace.open_status_details()
  local detail_text = dialog_lines(details)
  h.assert_contains(detail_text, "Selected project: demo (/tmp/herdr-demo)")
  h.assert_contains(detail_text, "Selected machine: no machine")
  h.assert_contains(detail_text, "Agents: 2 agents: worker-1, worker-2")
  h.assert_contains(detail_text, "Status: [error] hc_missing: hc executable not found")
  h.assert_contains(detail_text, "Active session: none")
  h.assert_contains(detail_text, "Error: [hc_missing] hc executable not found")
  h.assert_contains(detail_text, "Context: machines.list")
  h.assert_contains(detail_text, "Field: binary")
  h.assert_contains(detail_text, "Hint: Install hc and retry")
  h.assert_contains(detail_text, "[ Close ]")
  h.assert_equals(detail_text:find("[ Dismiss ]", 1, true), nil)
  h.assert_equals(detail_text:find("[ Cancel ]", 1, true), nil)
  h.assert_equals(#details.action_spans, 1)
  h.assert_equals(details.action_spans[1].action, "submit")
  for _, field in ipairs(details.fields) do
    h.assert_equals(field.type, "info")
    h.assert_true(field.readonly)
  end
  details:close()

  services.machines.list = original_list
  workspace.refresh()
  h.wait_for(2500, function()
    local current = workspace.get_state()
    return current ~= nil and current.last_error == nil
      and current.status.kind == "success"
      and not current.loading.machines
      and not current.loading.projects
      and not current.loading.workers
      and not current.loading.sessions
      and #current.machines == 2
  end, "refresh recovers from error")
  ws = workspace.get_state()
  h.assert_equals(ws.status.message, "Workspace refreshed")
  h.assert_contains(h.transient_text(ws), "Workspace refreshed")
  h.assert_equals(ws.explorer_lines[2], "Local")
  h.assert_equals(#captured, 1)
  local project_calls = fixtures.calls_for(calls, "projects", "list")
  h.assert_true(#project_calls >= 1)
end)

test("missing backend service produces transient backend_unavailable errors without notifications", function()
  local services = {
    machines = false,
    agents = false,
    projects = false,
    sessions = false,
  }
  h.setup(services, { auto_open = false, notify_errors = false })
  local captured = h.capture_notify()
  vim.cmd("Herdr /tmp/herdr-demo")
  local workspace = require("herdrctl.ui.workspace")
  h.wait_for(2500, function()
    local ws = workspace.get_state()
    return ws ~= nil and not ws.loading.machines and not ws.loading.projects
      and not ws.loading.workers and not ws.loading.sessions
      and ws.last_error ~= nil
  end, "backend_unavailable error displayed")
  local ws = workspace.get_state()
  h.assert_equals(ws.last_error.kind, "backend_unavailable")
  h.assert_contains(ws.last_error.message, "Backend service '")
  h.assert_contains(ws.last_error.message, "is not available")
  h.assert_equals(ws.status.kind, "error")
  h.assert_contains(h.transient_text(ws), "Error [backend_unavailable]:")
  h.assert_equals(h.explorer_text(ws):find("Error [", 1, true), nil)
  h.assert_equals(#captured, 0, "notify_errors=false must not call vim.notify")
  local details = workspace.open_status_details()
  local detail_text = dialog_lines(details)
  h.assert_contains(detail_text, "Error: [backend_unavailable]")
  h.assert_contains(detail_text, "Backend service '")
  h.assert_contains(detail_text, "is not available")
  h.assert_contains(detail_text, "Context: ")
  h.assert_contains(detail_text, "[ Close ]")
  details:close()
  h.assert_true(workspace.is_open())
  vim.cmd("HerdrClose")
  h.assert_false(workspace.is_open())
end)

test("status details lists machine login guidance, agents, status, and full error fields", function()
  local services, state = fixtures.make()
  state.machines[2].state = "needs_login"
  state.machines[2].status = "needs_login"
  state.machines[2].online = false
  state.machines[2].why = "SSH login required"
  state.machines[2].interactive_command = "hc machine login prod"
  state.machines[2].interactive = {
    command = "hc machine login prod",
    login_command = "hc machine login prod --interactive",
    description = "Complete SSH login interactively",
  }
  h.setup(services, {
    auto_open = false,
    notify_errors = false,
    auto_insert_terminal = false,
  })
  local captured = h.capture_notify()
  vim.cmd("Herdr /tmp/herdr-demo")
  local workspace = require("herdrctl.ui.workspace")
  h.wait_for(1500, function()
    return workspace.get_state() ~= nil
  end, "workspace opens")
  local ws = workspace.get_state()
  h.wait_loaded(ws)

  workspace.select_machine("prod")
  h.wait_loaded(workspace.get_state())
  ws = workspace.get_state()
  h.assert_equals(ws.selected_project_id, "p-remote")
  h.assert_contains(h.explorer_text(ws), "remote")
  h.assert_contains(h.explorer_text(ws), "No agents yet")
  h.assert_contains(h.explorer_text(ws), "Press m for manager")
  h.assert_contains(h.transient_text(ws), "Machine: prod")

  local details = workspace.open_status_details()
  local detail_text = dialog_lines(details)
  h.assert_contains(detail_text, "Selected project: remote (/srv/remote)")
  h.assert_contains(detail_text, "Selected machine: prod (ssh, needs_login)")
  h.assert_contains(detail_text, "Machine reason: SSH login required")
  h.assert_contains(detail_text, "Machine action: hc machine login prod")
  h.assert_contains(detail_text, "Machine help: Complete SSH login interactively")
  h.assert_contains(detail_text, "Agents: 0 agents")
  h.assert_contains(detail_text, "Status: [info] Machine: prod")
  h.assert_contains(detail_text, "Active session: none")
  h.assert_contains(detail_text, "Error: none")
  details:close()

  state.errors["machines.list"] = {
    kind = "needs_login",
    message = "SSH login required for prod",
    field = "target",
    hint = "Run the login command",
    interactive_command = "hc machine login prod",
    interactive = {
      command = "hc machine login prod",
      login_command = "hc machine login prod --interactive",
      description = "Complete login interactively",
    },
  }
  workspace.refresh()
  h.wait_for(2500, function()
    local current = workspace.get_state()
    return current ~= nil and current.last_error ~= nil
      and current.last_error.kind == "needs_login"
      and not current.loading.machines
      and not current.loading.projects
      and not current.loading.sessions
      and not current.loading.workers
  end, "login error displayed")
  ws = workspace.get_state()
  h.assert_equals(#captured, 0, "notify_errors=false keeps errors in transient/details only")
  h.assert_contains(h.transient_text(ws), "Error [needs_login]:")
  details = workspace.open_status_details()
  detail_text = dialog_lines(details)
  h.assert_contains(detail_text, "Error: [needs_login] SSH login required for prod")
  h.assert_contains(detail_text, "Context: machines.list")
  h.assert_contains(detail_text, "Field: target")
  h.assert_contains(detail_text, "Hint: Run the login command")
  h.assert_contains(detail_text, "Run: hc machine login prod")
  h.assert_contains(detail_text, "Login: hc machine login prod --interactive")
  h.assert_contains(detail_text, "Interactive: Complete login interactively")
  h.assert_contains(detail_text, "Selected project: remote (/srv/remote)")
  h.assert_contains(detail_text, "Selected machine: prod (ssh, needs_login)")
  h.assert_contains(detail_text, "Machine action: hc machine login prod")
  h.assert_contains(detail_text, "Machine help: Complete SSH login interactively")
  details:close()
end)

test("transient messages time out and new messages reappear", function()
  local services, state = fixtures.make()
  local ws = h.open_workspace(services, "/tmp/herdr-demo", {
    transient_timeout_ms = 120,
    notify_errors = false,
  })
  local workspace = require("herdrctl.ui.workspace")
  h.assert_true(ws.transient ~= nil, "initial transient is active")
  h.assert_equals(ws.transient.kind, "info")
  h.assert_equals(ws.transient.message, "Project: demo")
  h.assert_equals(h.transient_text(ws), "Project: demo")
  h.assert_equals(api.nvim_get_current_win(), ws.explorer_win, "transient never takes focus")
  local ns = api.nvim_get_namespaces()["herdrctl-transient"]
  h.assert_true(ns ~= nil, "transient highlight namespace exists")
  local marks = api.nvim_buf_get_extmarks(ws.transient_buf, ns, 0, -1, { details = true })
  h.assert_equals(#marks, 1)
  h.assert_equals(marks[1][4].hl_group, "DiagnosticInfo")

  h.wait_for(1500, function()
    local current = workspace.get_state()
    return current ~= nil and current.transient == nil
      and (current.transient_win == nil or not api.nvim_win_is_valid(current.transient_win))
  end, "transient hides after timeout")
  ws = workspace.get_state()
  h.assert_equals(h.transient_text(ws), "")

  workspace.select_project("p-other")
  h.wait_for(1500, function()
    local current = workspace.get_state()
    return current ~= nil and current.selected_project_id == "p-other"
      and not current.loading.workers
  end, "project switch completes")
  h.wait_for(1000, function()
    local current = workspace.get_state()
    return current ~= nil and current.transient ~= nil
      and current.transient.message == "Project: other"
  end, "new transient appears")
  h.assert_contains(h.transient_text(workspace.get_state()), "Project: other")
  h.wait_for(1500, function()
    return workspace.get_state().transient == nil
  end, "new transient times out")
end)

test("active attachment context is exposed separately from the selected project and machine", function()
  local services, state, calls = fixtures.make()
  for _, session in ipairs(state.sessions) do
    if session.id == "t-old-shell" then
      session.address = "addr-local-old-shell"
    end
  end
  local ws = h.open_workspace(services, "/tmp/herdr-demo")
  local workspace = require("herdrctl.ui.workspace")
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
    return #workspace.get_state().terminals == 1
  end, "unknown session attaches")
  ws = workspace.get_state()
  h.assert_contains(ws.tabbar_line, "@?")
  local details = workspace.open_status_details()
  local detail_text = dialog_lines(details)
  h.assert_contains(detail_text, "Selected project: demo (/tmp/herdr-demo)")
  h.assert_contains(detail_text, "Selected machine: Local (local, connected)")
  h.assert_contains(detail_text, "Active session: old shell (shell, running)")
  h.assert_contains(detail_text, "Active address: addr-local-old-shell")
  h.assert_contains(detail_text, "Active machine: Local [local]")
  h.assert_contains(detail_text, "Active project: unknown")
  h.assert_equals(h.explorer_text(ws):find("old shell", 1, true), nil,
    "unknown session must never be attributed to the selected project")
  details:close()

  workspace.select_project("p-other")
  h.wait_for(1500, function()
    local current = workspace.get_state()
    return current ~= nil and current.selected_project_id == "p-other"
      and not current.loading.workers
  end, "project switched")
  ws = workspace.get_state()
  h.assert_contains(ws.tabbar_line, "@?")
  h.assert_equals(h.explorer_text(ws):find("old shell", 1, true), nil)
  details = workspace.open_status_details()
  detail_text = dialog_lines(details)
  h.assert_contains(detail_text, "Selected project: other (/tmp/herdr-other)")
  h.assert_contains(detail_text, "Active project: unknown")
  details:close()

  workspace.select_project("p-demo")
  h.wait_for(1500, function()
    local current = workspace.get_state()
    return current ~= nil and current.selected_project_id == "p-demo"
      and not current.loading.workers
  end, "project switched back")
  workspace.new_shell_tab()
  h.wait_for(2000, function()
    return #workspace.get_state().terminals == 2
  end, "shell tab opens")
  ws = workspace.get_state()
  local shell_tab = ws.terminals[2]
  h.assert_equals(shell_tab.title, "shell")
  h.assert_equals(shell_tab.project_id, "p-demo")
  h.assert_equals(shell_tab.machine_id, "local")
  h.assert_equals(ws.tabbar_line:find("@", 1, true), nil,
    "active tab in the selected project/machine needs no context tag")

  workspace.select_project("p-other")
  h.wait_for(1500, function()
    local current = workspace.get_state()
    return current ~= nil and current.selected_project_id == "p-other"
      and not current.loading.workers
  end, "project switched with shell active")
  ws = workspace.get_state()
  h.assert_contains(h.explorer_text(ws), "worker-3")
  h.assert_equals(h.explorer_text(ws):find("worker-1", 1, true), nil)
  h.assert_contains(ws.tabbar_line, "@demo")
  details = workspace.open_status_details()
  detail_text = dialog_lines(details)
  h.assert_contains(detail_text, "Selected project: other (/tmp/herdr-other)")
  h.assert_contains(detail_text, "Selected machine: Local (local, connected)")
  h.assert_contains(detail_text, "Active session: shell (shell, running)")
  h.assert_contains(detail_text, "Active address: t-shell-1")
  h.assert_contains(detail_text, "Active machine: Local [local]")
  h.assert_contains(detail_text, "Active project: demo [p-demo]")
  details:close()

  workspace.select_machine("prod")
  h.wait_for(1500, function()
    local current = workspace.get_state()
    return current ~= nil and current.selected_machine_id == "prod"
      and current.selected_project_id == "p-remote"
      and not current.loading.projects
      and not current.loading.workers
      and not current.loading.sessions
  end, "machine switched with shell active")
  ws = workspace.get_state()
  h.assert_contains(h.explorer_text(ws), "remote")
  h.assert_equals(h.explorer_text(ws):find("demo manager", 1, true), nil)
  h.assert_contains(ws.tabbar_line, "@Local")
  h.assert_equals(ws.active_terminal_id, shell_tab.id)
  h.assert_true(api.nvim_buf_is_valid(shell_tab.buf), "attachment stays alive across switches")
  details = workspace.open_status_details()
  detail_text = dialog_lines(details)
  h.assert_contains(detail_text, "Selected project: remote (/srv/remote)")
  h.assert_contains(detail_text, "Selected machine: prod (ssh, offline)")
  h.assert_contains(detail_text, "Active address: t-shell-1")
  h.assert_contains(detail_text, "Active machine: Local [local]")
  h.assert_contains(detail_text, "Active project: demo [p-demo]")
  details:close()
  h.assert_equals(fixtures.count_calls(calls, "sessions", "detach"), 0,
    "switching context never detaches persistent sessions")
end)

test("backend.call normalizes errors, preserves extras, and delivers once", function()
  local backend = require("herdrctl.ui.backend")
  h.assert_equals(backend.normalize_error(nil), nil)
  local from_string = backend.normalize_error("plain failure")
  h.assert_equals(from_string.kind, "error")
  h.assert_equals(from_string.message, "plain failure")
  local from_table = backend.normalize_error({
    kind = "needs_login",
    message = "auth needed",
    hint = "run hc machine login",
    interactive = { command = "hc machine login prod" },
  })
  h.assert_equals(from_table.kind, "needs_login")
  h.assert_equals(from_table.message, "auth needed")
  h.assert_equals(from_table.hint, "run hc machine login")
  h.assert_equals(from_table.interactive.command, "hc machine login prod")
  local from_code = backend.normalize_error({ code = "timeout", msg = "timed out" })
  h.assert_equals(from_code.kind, "timeout")
  h.assert_equals(from_code.message, "timed out")
  local number_error = backend.normalize_error(42)
  h.assert_equals(number_error.kind, "error")
  h.assert_equals(number_error.message, "42")

  local seen = {}
  local input_seen = nil
  require("herdrctl.config").setup({
    auto_open = false,
    services = {
      machines = {
        list = function(input, cb)
          input_seen = input
          cb(nil, { ok = true })
        end,
        status = function(_, cb)
          cb("sync failure", nil)
        end,
        add = function(_, cb)
          cb({ kind = "invalid_input", message = "bad label", field = "label" }, nil)
          cb(nil, { ignored = true })
        end,
      },
      projects = {
        list = function(_, cb)
          cb({ kind = "boom", message = "cannot list", hint = "retry" }, nil)
        end,
        workers = function()
          error("unexpected failure")
        end,
      },
      sessions = {},
      agents = {},
    },
  })

  backend.call("machines", "list", function(err, result)
    table.insert(seen, { name = "sync_success", err = err, result = result })
  end)
  h.wait_for(500, function() return #seen == 1 end, "sync success callback")
  h.assert_equals(seen[1].err, nil)
  h.assert_equals(seen[1].result, { ok = true })
  h.assert_equals(input_seen, {})

  backend.call("machines", "status", {}, function(err, result)
    table.insert(seen, { name = "string_error", err = err, result = result })
  end)
  h.wait_for(500, function() return #seen == 2 end, "string error callback")
  h.assert_equals(seen[2].err.kind, "error")
  h.assert_equals(seen[2].err.message, "sync failure")
  h.assert_equals(seen[2].result, nil)

  backend.call("machines", "add", {}, function(err, result)
    table.insert(seen, { name = "once", err = err, result = result })
  end)
  h.wait_pending(80)
  h.assert_equals(#seen, 3, "callback must fire only once")
  h.assert_equals(seen[3].err.kind, "invalid_input")
  h.assert_equals(seen[3].err.message, "bad label")
  h.assert_equals(seen[3].err.field, "label")

  backend.call("projects", "list", {}, function(err, result)
    table.insert(seen, { name = "table_error", err = err, result = result })
  end)
  h.wait_for(500, function() return #seen == 4 end, "table error callback")
  h.assert_equals(seen[4].err.kind, "boom")
  h.assert_equals(seen[4].err.hint, "retry")

  backend.call("projects", "workers", {}, function(err, result)
    table.insert(seen, { name = "thrown", err = err, result = result })
  end)
  h.wait_for(500, function() return #seen == 5 end, "thrown error callback")
  h.assert_equals(seen[5].err.kind, "backend_error")
  h.assert_contains(seen[5].err.message, "projects.workers")

  backend.call("projects", "missing_method", {}, function(err, result)
    table.insert(seen, { name = "missing_method", err = err, result = result })
  end)
  h.wait_for(500, function() return #seen == 6 end, "missing method callback")
  h.assert_equals(seen[6].err.kind, "backend_unavailable")
  h.assert_contains(seen[6].err.message, "does not implement")

  backend.call("sessions", "list", {}, function(err, result)
    table.insert(seen, { name = "missing_service", err = err, result = result })
  end)
  h.wait_for(500, function() return #seen == 7 end, "missing service callback")
  h.assert_equals(seen[7].err.kind, "backend_unavailable")
  h.assert_contains(seen[7].err.message, "sessions")
end)
