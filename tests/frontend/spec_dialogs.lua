local h = require("harness")
local fixtures = require("fixtures")
local api = vim.api
local test = h.test

local function dialog_lines(dialog)
  return table.concat(api.nvim_buf_get_lines(dialog.buf, 0, -1, false), "\n")
end

test("add machine dialog validates fields and registers via machines.add", function()
  local services, state, calls = fixtures.make()
  local ws = h.open_workspace(services, "/tmp/herdr-demo")
  local workspace = require("herdrctl.ui.workspace")
  local dialog = workspace.open_machine_dialog()
  h.assert_true(dialog ~= nil)
  h.assert_equals(dialog.title, "Add machine")
  h.assert_true(api.nvim_win_is_valid(dialog.win))
  h.assert_equals(api.nvim_get_current_win(), dialog.win)
  h.assert_equals(dialog.values.label, "")
  h.assert_equals(dialog.values.kind, "local")
  h.assert_equals(dialog.values.target, "")

  dialog:submit()
  h.assert_equals(dialog.error.kind, "validation")
  h.assert_contains(dialog.error.message, "Label is required")
  h.assert_contains(dialog_lines(dialog), "Error [validation]: Label is required")
  h.assert_false(dialog.closed)
  h.assert_equals(fixtures.count_calls(calls, "machines", "add"), 0)

  dialog:set_value("label", "prod-2")
  dialog:set_value("kind", "ssh")
  dialog:set_value("target", "")
  dialog:submit()
  h.assert_contains(dialog.error.message, "SSH target is required")
  h.assert_equals(fixtures.count_calls(calls, "machines", "add"), 0)

  dialog:set_value("target", "me@prod2")
  dialog:submit()
  h.wait_for(1500, function()
    local current = workspace.get_state()
    return current ~= nil and current.dialog == nil
      and current.selected_machine_id == "prod-2"
      and not current.loading.machines
      and not current.loading.projects
  end, "machine add completes")
  ws = workspace.get_state()
  local add_calls = fixtures.calls_for(calls, "machines", "add")
  h.assert_equals(#add_calls, 1)
  h.assert_equals(add_calls[1].input, { label = "prod-2", kind = "ssh", target = "me@prod2" })
  h.assert_contains(h.explorer_text(ws), "prod-2")
  h.assert_contains(h.explorer_text(ws), "No project selected")
  h.assert_equals(ws.status.kind, "success")
  h.assert_contains(ws.status.message, "Machine added: prod-2")
  h.assert_contains(h.transient_text(ws), "Machine added: prod-2")
  h.assert_true(fixtures.count_calls(calls, "machines", "list") >= 2)
  local found = false
  for _, machine in ipairs(state.machines) do
    if machine.id == "prod-2" then
      found = true
    end
  end
  h.assert_true(found)
end)

test("add machine dialog supports keyboard editing and interactive SSH errors", function()
  local services, state, calls = fixtures.make()
  local interactive_error = {
    kind = "needs_login",
    message = "Adding SSH machine 'sshbox' requires an interactive SSH login.",
    hint = "Run `hc machine add --name sshbox me@box` in an interactive terminal, then retry.",
    needs_terminal = true,
    interactive = {
      argv = { "hc", "machine", "add", "--name", "sshbox", "me@box" },
      command = "hc machine add --name sshbox me@box",
      description = "Finish login interactively",
    },
    interactive_command = "hc machine add --name sshbox me@box",
  }
  state.errors["machines.add"] = interactive_error
  local ws = h.open_workspace(services, "/tmp/herdr-demo")
  local workspace = require("herdrctl.ui.workspace")

  h.focus_explorer()
  h.feed("A")
  h.wait_for(1000, function()
    return workspace.get_state().dialog ~= nil
  end, "machine dialog opens")
  local dialog = workspace.get_state().dialog

  h.feed("esshbox<Esc>")
  h.assert_equals(dialog.values.label, "sshbox")
  h.feed("j")
  h.feed("<CR>")
  h.assert_equals(dialog.values.kind, "ssh")
  h.feed("j")
  h.feed("eme@box<Esc>")
  h.assert_equals(dialog.values.target, "me@box")
  h.feed("s")
  h.wait_for(1000, function()
    return dialog.error ~= nil and dialog.error.kind == "needs_login" and not dialog.submitting
  end, "interactive SSH error arrives")
  h.assert_false(dialog.closed, "dialog stays open after interactive SSH error")
  local lines = dialog_lines(dialog)
  h.assert_contains(lines, "Error [needs_login]: Adding SSH machine 'sshbox' requires an interactive SSH login.")
  h.assert_contains(lines, "Hint: Run `hc machine add --name sshbox me@box` in an interactive terminal, then retry.")
  h.assert_contains(lines, "Run: hc machine add --name sshbox me@box")
  h.assert_equals(ws.last_error.kind, "needs_login")
  h.assert_equals(ws.status.kind, "error")
  h.assert_contains(h.transient_text(ws), "Error [needs_login]:")
  h.assert_equals(h.explorer_text(ws):find("Error [", 1, true), nil,
    "errors are transient/details, not a permanent sidebar section")
  local add_calls = fixtures.calls_for(calls, "machines", "add")
  h.assert_equals(#add_calls, 1)
  h.assert_equals(add_calls[1].input, { label = "sshbox", kind = "ssh", target = "me@box" })

  state.errors["machines.add"] = nil
  h.feed("s")
  h.wait_for(1500, function()
    local current = workspace.get_state()
    return current ~= nil and current.dialog == nil
      and current.selected_machine_id == "sshbox"
      and not current.loading.machines
  end, "machine add succeeds after error cleared")
  h.assert_equals(workspace.get_state().status.kind, "success")
end)

test("add project dialog preserves input on duplicate error and selects new project", function()
  local services, state, calls = fixtures.make()
  state.errors["projects.add"] = {
    kind = "duplicate_name",
    message = "A project named 'taken' already exists.",
    hint = "Choose a different project name.",
    field = "name",
  }
  local ws = h.open_workspace(services, "/tmp/new-project")
  local workspace = require("herdrctl.ui.workspace")
  local dialog = workspace.open_project_dialog()
  h.assert_equals(dialog.title, "Register project")
  h.assert_equals(dialog.values.name, "new-project")
  h.assert_equals(dialog.values.path, "/tmp/new-project")
  h.assert_equals(dialog.values.machine, "local")
  dialog:set_value("name", "taken")
  dialog:submit()
  h.wait_for(1000, function()
    return dialog.error ~= nil and dialog.error.kind == "duplicate_name" and not dialog.submitting
  end, "duplicate error arrives")
  h.assert_false(dialog.closed)
  h.assert_equals(dialog.values.name, "taken")
  local lines = dialog_lines(dialog)
  h.assert_contains(lines, "Error [duplicate_name]: A project named 'taken' already exists.")
  h.assert_contains(lines, "Hint: Choose a different project name.")
  h.assert_equals(ws.last_error.kind, "duplicate_name")
  h.assert_equals(ws.status.kind, "error")
  h.assert_contains(h.transient_text(ws), "Error [duplicate_name]:")
  local add_calls = fixtures.calls_for(calls, "projects", "add")
  h.assert_equals(#add_calls, 1)
  h.assert_equals(add_calls[1].input, {
    name = "taken",
    path = "/tmp/new-project",
    machine_id = "local",
  })

  state.errors["projects.add"] = nil
  dialog:set_value("name", "fresh")
  dialog:submit()
  h.wait_for(1500, function()
    local current = workspace.get_state()
    return current ~= nil and current.dialog == nil
      and current.selected_project_id ~= nil
      and current.selected_project_id:match("^p%-new")
      and not current.loading.projects
      and not current.loading.workers
  end, "project registration succeeds")
  ws = workspace.get_state()
  h.assert_equals(ws.status.kind, "success")
  h.assert_contains(ws.status.message, "Project registered: fresh")
  h.assert_contains(h.explorer_text(ws), "fresh")
  h.assert_equals(h.explorer_text(ws):find("/tmp/new-project", 1, true), nil)
  h.assert_equals(ws.last_error, nil)
  add_calls = fixtures.calls_for(calls, "projects", "add")
  h.assert_equals(#add_calls, 2)
  h.assert_equals(add_calls[2].input.name, "fresh")
end)

test("manager setup detects agents, launches manager, and opens its terminal tab", function()
  local services, state, calls = fixtures.make()
  local ws = h.open_workspace(services, "/tmp/herdr-other")
  local workspace = require("herdrctl.ui.workspace")
  h.assert_equals(ws.selected_project_id, "p-other")
  h.assert_equals(#ws.agents, 1)

  h.focus_explorer()
  h.feed("m")
  h.wait_for(1500, function()
    local current = workspace.get_state()
    return current ~= nil and current.dialog ~= nil
      and current.dialog.values.agents_status == "2 installed"
      and not current.loading.agents
  end, "manager dialog detects agents")
  local dialog = workspace.get_state().dialog
  h.assert_equals(dialog.title, "Manager setup")
  h.assert_contains(dialog.values.project, "other")
  h.assert_equals(dialog.values.agent, "codex")
  h.assert_equals(dialog.values.model, "gpt-5-codex")
  local detect_calls = fixtures.calls_for(calls, "agents", "detect")
  h.assert_equals(#detect_calls, 1)
  h.assert_equals(detect_calls[1].input.machine_id, "local")

  h.assert_true(dialog:set_value("agent", "opencode"))
  h.assert_true(dialog:set_value("model", "deepseek-v4.1-flash"))
  dialog:submit()
  h.wait_for(2000, function()
    local current = workspace.get_state()
    return current ~= nil and current.dialog == nil
      and #current.terminals == 1
      and not current.loading.workers
      and not current.loading.sessions
  end, "manager launches and terminal opens")
  ws = workspace.get_state()
  local launch_calls = fixtures.calls_for(calls, "projects", "launch_manager")
  h.assert_equals(#launch_calls, 1)
  h.assert_equals(launch_calls[1].input, {
    project_id = "p-other",
    agent_kind = "opencode",
    model = "deepseek-v4.1-flash",
  })
  local attach_calls = fixtures.calls_for(calls, "sessions", "attach_info")
  h.assert_true(#attach_calls >= 1)
  h.assert_equals(attach_calls[#attach_calls].input.id, "t-manager-1")
  local tab = ws.terminals[1]
  h.assert_equals(tab.session_id, "t-manager-1")
  h.assert_equals(tab.title, "other manager")
  h.assert_equals(api.nvim_win_get_buf(ws.area_win), tab.buf)
  h.assert_equals(vim.bo[tab.buf].buftype, "terminal")
  h.assert_equals(ws.status.kind, "success")
  h.assert_contains(ws.status.message, "other manager")
  local text = h.explorer_text(ws)
  h.assert_contains(text, "▸ other manager")
  h.assert_contains(text, "working · opencode · deepseek-v4.1-fl")
  h.assert_contains(text, "worker-3")
  h.assert_contains(text, "complete · agy · gemini")
  h.assert_true(#ws.agents == 2)
end)

test("manager setup reconnects an existing manager without duplicating it", function()
  local services, state, calls = fixtures.make()
  local ws = h.open_workspace(services, "/tmp/herdr-demo")
  local workspace = require("herdrctl.ui.workspace")
  h.assert_true(#ws.agents == 3)
  local sessions_before = #state.sessions

  local dialog = workspace.open_manager_dialog()
  h.wait_for(1000, function()
    return dialog.values.agents_status == "2 installed" and not ws.loading.agents
  end, "agents detected")
  local manager_info = nil
  for _, field in ipairs(dialog.fields) do
    if field.name == "manager" then
      manager_info = field.value
    end
  end
  h.assert_true(manager_info ~= nil and manager_info:find("demo manager", 1, true) ~= nil)
  dialog:submit()
  h.wait_for(2000, function()
    local current = workspace.get_state()
    return current ~= nil and current.dialog == nil
      and #current.terminals == 1
      and not current.loading.workers
      and not current.loading.sessions
  end, "manager reconnects and terminal opens")
  ws = workspace.get_state()
  local launch_calls = fixtures.calls_for(calls, "projects", "launch_manager")
  h.assert_equals(#launch_calls, 1)
  h.assert_equals(launch_calls[1].input.project_id, "p-demo")
  h.assert_equals(launch_calls[1].input.agent_kind, "codex")
  h.assert_equals(#state.sessions, sessions_before, "reconnect must not create a new session")
  h.assert_equals(ws.terminals[1].session_id, "t-manager")
  h.assert_equals(ws.terminals[1].title, "demo manager")
  local text = h.explorer_text(ws)
  h.assert_contains(text, "▸ demo manager")
  h.assert_contains(text, "working · codex · gpt-5")
  local _, manager_count = text:gsub("demo manager", "")
  h.assert_true(manager_count >= 1)
  h.assert_equals(ws.status.kind, "success")
  h.assert_contains(ws.status.message, "demo manager")
end)

test("manager setup displays agent detection errors and empty agent lists", function()
  local services, state, calls = fixtures.make()
  state.errors["agents.detect"] = {
    kind = "hc_failed",
    message = "Could not detect coding agents",
    hint = "Make sure hc is installed and reachable.",
  }
  local ws = h.open_workspace(services, "/tmp/herdr-demo")
  local workspace = require("herdrctl.ui.workspace")
  local dialog = workspace.open_manager_dialog()
  h.wait_for(1000, function()
    return dialog.error ~= nil and dialog.error.kind == "hc_failed" and not ws.loading.agents
  end, "detection error shown")
  h.assert_equals(dialog.values.agents_status, "Detection failed")
  h.assert_false(dialog.closed)
  local lines = dialog_lines(dialog)
  h.assert_contains(lines, "Error [hc_failed]: Could not detect coding agents")
  h.assert_contains(lines, "Hint: Make sure hc is installed and reachable.")
  h.assert_equals(ws.last_error.kind, "hc_failed")
  h.assert_contains(h.transient_text(ws), "Error [hc_failed]:")
  dialog:submit()
  h.assert_equals(dialog.error.kind, "validation")
  h.assert_equals(fixtures.count_calls(calls, "projects", "launch_manager"), 0)
  dialog:close()
  h.assert_equals(workspace.get_state().dialog, nil)

  state.errors["agents.detect"] = nil
  state.detected_agents = {}
  local dialog2 = workspace.open_manager_dialog()
  h.wait_for(1000, function()
    return dialog2.values.agents_status == "No installed agents" and not ws.loading.agents
  end, "empty agent list shown")
  h.assert_equals(dialog2.error.kind, "agents_not_found")
  h.assert_contains(dialog_lines(dialog2), "No installed agents detected")
  dialog2:submit()
  h.assert_equals(dialog2.error.kind, "validation")
  h.assert_contains(dialog2.error.message, "No installed agent selected")
  h.assert_equals(fixtures.count_calls(calls, "projects", "launch_manager"), 0)
  dialog2:cancel()
  h.assert_equals(workspace.get_state().dialog, nil)
end)

test("help dialog opens with keyboard shortcut and closes", function()
  local services = fixtures.make()
  local ws = h.open_workspace(services, "/tmp/herdr-demo")
  local workspace = require("herdrctl.ui.workspace")
  h.focus_explorer()
  h.feed("?")
  h.wait_for(500, function()
    return workspace.get_state().dialog ~= nil
  end, "help dialog opens")
  local dialog = workspace.get_state().dialog
  h.assert_equals(dialog.title, "Herdr workspace keys")
  local lines = dialog_lines(dialog)
  h.assert_contains(lines, "Explorer:")
  h.assert_contains(lines, "Tab/S-Tab")
  h.assert_contains(lines, "persistent Herdr sessions")
  h.feed("s")
  h.wait_for(500, function()
    return workspace.get_state().dialog == nil
  end, "help dialog closes with save key")
  h.focus_explorer()
  h.feed("?")
  h.wait_for(500, function()
    return workspace.get_state().dialog ~= nil
  end, "help dialog reopens")
  h.feed("<Esc>")
  h.wait_for(500, function()
    return workspace.get_state().dialog == nil
  end, "help dialog closes with escape")
end)
