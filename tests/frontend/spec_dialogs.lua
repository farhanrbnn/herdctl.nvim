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
    hint = "Run `hc machine add --name sshbox me@box:2222` in an interactive terminal, then retry.",
    needs_terminal = true,
    interactive = {
      argv = { "hc", "machine", "add", "--name", "sshbox", "me@box:2222" },
      command = "hc machine add --name sshbox me@box:2222",
      description = "Finish login interactively",
    },
    interactive_command = "hc machine add --name sshbox me@box:2222",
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
  h.feed("j")
  h.feed("e2222<Esc>")
  h.assert_equals(dialog.values.port, "2222")
  h.assert_contains(dialog_lines(dialog), "SSH target: me@box")
  h.assert_contains(dialog_lines(dialog), "SSH port: 2222")
  h.feed("s")
  h.wait_for(1000, function()
    return dialog.error ~= nil and dialog.error.kind == "needs_login" and not dialog.submitting
  end, "interactive SSH error arrives")
  h.assert_false(dialog.closed, "dialog stays open after interactive SSH error")
  local lines = dialog_lines(dialog)
  h.assert_contains(lines, "Error [needs_login]: Adding SSH machine 'sshbox' requires an interactive SSH login.")
  h.assert_contains(lines, "Hint: Run `hc machine add --name sshbox me@box:2222` in an interactive terminal, then retry.")
  h.assert_contains(lines, "Run: hc machine add --name sshbox me@box:2222")
  h.assert_contains(lines, "SSH target: me@box")
  h.assert_contains(lines, "SSH port: 2222")
  h.assert_equals(dialog.values.label, "sshbox")
  h.assert_equals(dialog.values.kind, "ssh")
  h.assert_equals(dialog.values.target, "me@box",
    "backend error must retain the raw target field, not the composed value")
  h.assert_equals(dialog.values.port, "2222")
  h.assert_equals(ws.last_error.kind, "needs_login")
  h.assert_equals(ws.status.kind, "error")
  h.assert_contains(h.transient_text(ws), "Error [needs_login]:")
  h.assert_equals(h.explorer_text(ws):find("Error [", 1, true), nil,
    "errors are transient/details, not a permanent sidebar section")
  local add_calls = fixtures.calls_for(calls, "machines", "add")
  h.assert_equals(#add_calls, 1)
  h.assert_equals(add_calls[1].input, { label = "sshbox", kind = "ssh", target = "me@box:2222" })

  state.errors["machines.add"] = nil
  h.feed("s")
  h.wait_for(1500, function()
    local current = workspace.get_state()
    return current ~= nil and current.dialog == nil
      and current.selected_machine_id == "sshbox"
      and not current.loading.machines
  end, "machine add succeeds after error cleared")
  h.assert_equals(workspace.get_state().status.kind, "success")
  add_calls = fixtures.calls_for(calls, "machines", "add")
  h.assert_equals(#add_calls, 2)
  h.assert_equals(add_calls[2].input, { label = "sshbox", kind = "ssh", target = "me@box:2222" },
    "retry must compose the target once without duplicating the port")
end)

test("add machine dialog composes optional SSH ports and preserves blank targets", function()
  local services, state, calls = fixtures.make()
  h.open_workspace(services, "/tmp/herdr-demo")
  local workspace = require("herdrctl.ui.workspace")
  local cases = {
    { label = "case-alias-blank", target = "prod", port = "", expected = "prod" },
    { label = "case-alias-port", target = "prod", port = "2222", expected = "prod:2222" },
    { label = "case-userhost-blank", target = "dev@server", port = "", expected = "dev@server" },
    { label = "case-userhost-port", target = "dev@server", port = "2222", expected = "dev@server:2222" },
    { label = "case-ipv4", target = "dev@192.0.2.10", port = "2222", expected = "dev@192.0.2.10:2222" },
    { label = "case-ipv4-bare", target = "192.0.2.10", port = "2222", expected = "192.0.2.10:2222" },
    { label = "case-inline-blank", target = "dev@server:2200", port = "", expected = "dev@server:2200" },
    { label = "case-alias-inline-blank", target = "prod:2200", port = "", expected = "prod:2200" },
    { label = "case-trim", target = " dev@server ", port = " 2222 ", expected = "dev@server:2222" },
  }
  for _, case in ipairs(cases) do
    local dialog = workspace.open_machine_dialog()
    h.assert_true(dialog ~= nil)
    h.assert_equals(dialog.values.port, "")
    h.assert_true(dialog:set_value("label", case.label))
    h.assert_true(dialog:set_value("kind", "ssh"))
    h.assert_true(dialog:set_value("target", case.target))
    h.assert_true(dialog:set_value("port", case.port))
    dialog:submit()
    h.wait_for(2500, function()
      local current = workspace.get_state()
      return current ~= nil and current.dialog == nil
        and current.selected_machine_id == case.label
        and not current.loading.machines
        and not current.loading.projects
        and not current.loading.workers
        and not current.loading.sessions
    end, "machine " .. case.label .. " added")
  end
  local add_calls = fixtures.calls_for(calls, "machines", "add")
  h.assert_equals(#add_calls, #cases)
  local by_label = {}
  for _, call in ipairs(add_calls) do
    by_label[call.input.label] = call.input
  end
  for _, case in ipairs(cases) do
    h.assert_equals(by_label[case.label], {
      label = case.label,
      kind = "ssh",
      target = case.expected,
    })
  end
  h.assert_equals(#state.machines, 2 + #cases)
end)

test("add machine dialog validates SSH port range, inline conflicts, and unbracketed IPv6", function()
  local services, state, calls = fixtures.make()
  local ws = h.open_workspace(services, "/tmp/herdr-demo")
  local workspace = require("herdrctl.ui.workspace")
  local dialog = workspace.open_machine_dialog()
  h.assert_true(dialog:set_value("label", "invalid-case"))
  h.assert_true(dialog:set_value("kind", "ssh"))

  local function expect_error(target, port, needle)
    h.assert_true(dialog:set_value("target", target))
    h.assert_true(dialog:set_value("port", port))
    local before = fixtures.count_calls(calls, "machines", "add")
    dialog:submit()
    h.assert_false(dialog.closed)
    h.assert_equals(dialog.error.kind, "validation")
    h.assert_contains(dialog.error.message, needle)
    h.assert_equals(fixtures.count_calls(calls, "machines", "add"), before)
    h.assert_equals(dialog.values.label, "invalid-case")
    h.assert_equals(dialog.values.kind, "ssh")
    h.assert_equals(dialog.values.target, target)
    h.assert_equals(dialog.values.port, port)
    local lines = dialog_lines(dialog)
    h.assert_contains(lines, "Error [validation]: " .. dialog.error.message)
    h.assert_contains(lines, "SSH target: " .. target)
    h.assert_contains(lines, "SSH port: " .. port)
  end

  local invalid_port = "decimal number from 1 to 65535"
  expect_error("dev@server", "abc", invalid_port)
  expect_error("dev@server", "22 22", invalid_port)
  expect_error("dev@server", "-1", invalid_port)
  expect_error("dev@server", "0", invalid_port)
  expect_error("dev@server", "65536", invalid_port)
  expect_error("dev@server:2200", "2222", "enter the port once")
  expect_error("dev@server:2222", "2222", "enter the port once")
  expect_error("dev@2001:db8::1", "2222", "Unbracketed IPv6")
  h.assert_contains(dialog.error.message, "SSH config alias")
  h.assert_contains(dialog.error.message, "~/.ssh/config")
  expect_error("2001:db8::1", "2222", "Unbracketed IPv6")
  h.assert_contains(dialog.error.message, "SSH config alias")
  h.assert_equals(fixtures.count_calls(calls, "machines", "add"), 0)

  h.assert_true(dialog:set_value("label", "case-port-1"))
  h.assert_true(dialog:set_value("target", "dev@server"))
  h.assert_true(dialog:set_value("port", "1"))
  dialog:submit()
  h.wait_for(2500, function()
    local current = workspace.get_state()
    return current ~= nil and current.dialog == nil
      and current.selected_machine_id == "case-port-1"
      and not current.loading.machines
  end, "port 1 accepted")

  local max_dialog = workspace.open_machine_dialog()
  h.assert_true(max_dialog:set_value("label", "case-port-65535"))
  h.assert_true(max_dialog:set_value("kind", "ssh"))
  h.assert_true(max_dialog:set_value("target", "dev@server"))
  h.assert_true(max_dialog:set_value("port", "65535"))
  max_dialog:submit()
  h.wait_for(2500, function()
    local current = workspace.get_state()
    return current ~= nil and current.dialog == nil
      and current.selected_machine_id == "case-port-65535"
      and not current.loading.machines
  end, "port 65535 accepted")
  local add_calls = fixtures.calls_for(calls, "machines", "add")
  h.assert_equals(#add_calls, 2)
  h.assert_equals(add_calls[1].input, {
    label = "case-port-1",
    kind = "ssh",
    target = "dev@server:1",
  })
  h.assert_equals(add_calls[2].input, {
    label = "case-port-65535",
    kind = "ssh",
    target = "dev@server:65535",
  })
end)

test("add machine dialog hides SSH fields locally and ignores SSH fields after switching to local", function()
  local services, state, calls = fixtures.make()
  local ws = h.open_workspace(services, "/tmp/herdr-demo")
  local workspace = require("herdrctl.ui.workspace")
  local dialog = workspace.open_machine_dialog()
  h.assert_equals(dialog.values.target, "")
  h.assert_equals(dialog.values.port, "")
  h.assert_equals(#dialog.visible_fields, 2)
  local lines = dialog_lines(dialog)
  h.assert_contains(lines, "Label: ")
  h.assert_contains(lines, "Kind: < local >")
  h.assert_equals(lines:find("SSH target", 1, true), nil)
  h.assert_equals(lines:find("SSH port", 1, true), nil)

  h.feed("j")
  h.feed("<CR>")
  h.assert_equals(dialog.values.kind, "ssh")
  h.assert_equals(#dialog.visible_fields, 4)
  lines = dialog_lines(dialog)
  h.assert_contains(lines, "SSH target: ")
  h.assert_contains(lines, "SSH port: ")
  h.assert_true(dialog:set_value("label", "local-switch"))
  h.assert_true(dialog:set_value("target", "dev@server"))
  h.assert_true(dialog:set_value("port", "2222"))
  h.assert_contains(dialog_lines(dialog), "SSH target: dev@server")
  h.assert_contains(dialog_lines(dialog), "SSH port: 2222")

  h.feed("<CR>")
  h.assert_equals(dialog.values.kind, "local")
  h.assert_equals(#dialog.visible_fields, 2)
  h.assert_equals(dialog.values.target, "dev@server")
  h.assert_equals(dialog.values.port, "2222")
  lines = dialog_lines(dialog)
  h.assert_equals(lines:find("SSH target", 1, true), nil)
  h.assert_equals(lines:find("SSH port", 1, true), nil)
  dialog:submit()
  h.wait_for(2500, function()
    local current = workspace.get_state()
    return current ~= nil and current.dialog == nil
      and current.selected_machine_id == "local"
      and not current.loading.machines
      and state.machines[1].label == "local-switch"
  end, "local machine updated after switching from ssh")
  local add_calls = fixtures.calls_for(calls, "machines", "add")
  h.assert_equals(#add_calls, 1)
  h.assert_equals(add_calls[1].input, { label = "local-switch", kind = "local" })
  h.assert_equals(add_calls[1].input.target, nil)
  h.assert_equals(add_calls[1].input.port, nil)

  local invalid_dialog = workspace.open_machine_dialog()
  h.assert_true(invalid_dialog:set_value("label", "local-ignore-invalid"))
  h.assert_true(invalid_dialog:set_value("kind", "ssh"))
  h.assert_true(invalid_dialog:set_value("target", "dev@2001:db8::1"))
  h.assert_true(invalid_dialog:set_value("port", "not-a-port"))
  h.assert_true(invalid_dialog:set_value("kind", "local"))
  h.assert_equals(invalid_dialog.values.target, "dev@2001:db8::1")
  h.assert_equals(invalid_dialog.values.port, "not-a-port")
  invalid_dialog:submit()
  h.wait_for(2500, function()
    local current = workspace.get_state()
    return current ~= nil and current.dialog == nil
      and state.machines[1].label == "local-ignore-invalid"
  end, "local ignores invalid SSH fields")
  add_calls = fixtures.calls_for(calls, "machines", "add")
  h.assert_equals(#add_calls, 2)
  h.assert_equals(add_calls[2].input, { label = "local-ignore-invalid", kind = "local" })
end)

test("add machine dialog geometry keeps borders and wrapped guidance on screen", function()
  local workspace = require("herdrctl.ui.workspace")
  local function assert_dialog_on_screen(dialog, label)
    local pos = api.nvim_win_get_position(dialog.win)
    local width = api.nvim_win_get_width(dialog.win)
    local height = api.nvim_win_get_height(dialog.win)
    local outer_width = width + 2
    local outer_height = height + 2
    h.assert_true(pos[1] >= 0, label .. ": top border on screen")
    h.assert_true(pos[2] >= 0, label .. ": left border on screen")
    h.assert_true(pos[1] + outer_height - 1 <= vim.o.lines - 1,
      string.format("%s: bottom border on screen (row %d + outer height %d > %d lines)",
        label, pos[1], outer_height, vim.o.lines))
    h.assert_true(pos[2] + outer_width - 1 <= vim.o.columns - 1,
      string.format("%s: right border on screen (col %d + outer width %d > %d columns)",
        label, pos[2], outer_width, vim.o.columns))
    local config = api.nvim_win_get_config(dialog.win)
    h.assert_equals(config.relative, "editor")
    h.assert_true(config.border ~= nil and config.border ~= "none", label .. ": rounded border exists")
    return {
      row = pos[1],
      col = pos[2],
      width = width,
      height = height,
      outer_width = outer_width,
      outer_height = outer_height,
    }
  end

  local function run_case(columns, lines)
    vim.o.columns = columns
    vim.o.lines = lines
    local services = fixtures.make()
    h.open_workspace(services, "/tmp/herdr-demo")
    h.focus_explorer()
    h.feed("A")
    h.wait_for(1000, function()
      return workspace.get_state().dialog ~= nil
    end, string.format("machine dialog opens at %dx%d", columns, lines))
    local dialog = workspace.get_state().dialog
    local label = string.format("%dx%d", columns, lines)
    assert_dialog_on_screen(dialog, label .. " local")

    h.feed("j")
    h.feed("<CR>")
    h.assert_equals(dialog.values.kind, "ssh")
    local ssh_geometry = assert_dialog_on_screen(dialog, label .. " ssh fields")

    h.assert_true(dialog:set_value("label", "n"))
    h.assert_true(dialog:set_value("target", "dev@2001:db8::1"))
    h.assert_true(dialog:set_value("port", "2222"))
    h.feed("s")
    h.assert_false(dialog.closed)
    h.assert_equals(dialog.error.kind, "validation")
    h.assert_contains(dialog.error.message, "SSH config alias")
    h.assert_equals(api.nvim_get_current_win(), dialog.win, label .. ": focus stays in dialog")
    h.assert_equals(dialog.values.label, "n")
    h.assert_equals(dialog.values.kind, "ssh")
    h.assert_equals(dialog.values.target, "dev@2001:db8::1")
    h.assert_equals(dialog.values.port, "2222")

    local lines_buf = api.nvim_buf_get_lines(dialog.buf, 0, -1, false)
    local error_line_number = nil
    local error_line = nil
    for index, line in ipairs(lines_buf) do
      if line:find("Error [validation]:", 1, true) then
        error_line_number = index
        error_line = line
        break
      end
    end
    h.assert_true(error_line ~= nil, label .. ": validation error line visible in dialog")
    h.assert_contains(error_line, "Unbracketed IPv6")
    h.assert_contains(error_line, "SSH config alias")
    local width = api.nvim_win_get_width(dialog.win)
    local error_rows = math.ceil(api.nvim_strwidth(error_line) / width)
    local required_height = (error_line_number - 1) + error_rows
    h.assert_true(api.nvim_win_get_height(dialog.win) >= required_height,
      string.format("%s: dialog height %d fits wrapped guidance %d",
        label, api.nvim_win_get_height(dialog.win), required_height))

    local error_geometry = assert_dialog_on_screen(dialog, label .. " validation error")
    h.assert_true(error_geometry.height > ssh_geometry.height, label .. ": error grows dialog height")
    h.assert_true(error_geometry.row < ssh_geometry.row, label .. ": position recentered after growth")
    workspace.close()
  end

  run_case(40, 16)
  run_case(40, 18)
  run_case(80, 24)
  run_case(120, 30)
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
