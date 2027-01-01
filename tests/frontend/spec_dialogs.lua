local h = require("harness")
local fixtures = require("fixtures")
local api = vim.api
local test = h.test

local function dialog_lines(dialog)
  return table.concat(api.nvim_buf_get_lines(dialog.buf, 0, -1, false), "\n")
end

local function flatten(text)
  local value = tostring(text or ""):gsub("%s+", " ")
  return (value:gsub("^%s+", ""):gsub("%s+$", ""))
end

local function field_named(dialog, name)
  for _, field in ipairs(dialog.fields or {}) do
    if field.name == name then
      return field
    end
  end
  return nil
end

local function wait_model_state(dialog, state, timeout)
  h.wait_for(timeout or 2000, function()
    local field = field_named(dialog, "model")
    return field ~= nil and field.picker_state == state
  end, "model picker state " .. state)
  return field_named(dialog, "model")
end

local function wait_manager_agents(workspace, timeout)
  h.wait_for(timeout or 2000, function()
    local current = workspace.get_state()
    return current ~= nil and current.dialog ~= nil
      and current.dialog.values.agents_status == "2 installed"
      and not current.loading.agents
  end, "manager setup detects agents")
  return workspace.get_state().dialog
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
  local dialog = wait_manager_agents(workspace)
  local model_field = wait_model_state(dialog, "ready")
  h.assert_equals(dialog.title, "Manager setup")
  h.assert_contains(dialog.values.project, "other")
  h.assert_equals(dialog.values.agent, "codex")
  h.assert_equals(dialog.values.model, "")
  h.assert_equals(model_field.type, "picker")
  h.assert_equals(model_field.picker_source, "codex")
  h.assert_equals(#model_field.options, 3)
  h.assert_true(field_named(dialog, "reconnect") == nil,
    "new manager setup has no reconnect-only guidance")
  h.assert_contains(dialog_lines(dialog), "Model: < Agent default >")
  h.assert_contains(dialog_lines(dialog), "Models: 3 listed · Source: codex")
  local detect_calls = fixtures.calls_for(calls, "agents", "detect")
  h.assert_equals(#detect_calls, 1)
  h.assert_equals(detect_calls[1].input.machine_id, "local")
  local model_calls = fixtures.calls_for(calls, "agents", "models")
  h.assert_equals(#model_calls, 1)
  h.assert_equals(model_calls[1].input, { agent_kind = "codex", machine_id = "local" })

  h.assert_true(dialog:set_value("agent", "opencode"))
  h.assert_equals(dialog.values.model, "", "switching agent clears the previous model")
  model_field = wait_model_state(dialog, "ready")
  h.assert_equals(model_field.picker_source, "opencode")
  h.assert_equals(#model_field.options, 3)
  model_calls = fixtures.calls_for(calls, "agents", "models")
  h.assert_equals(#model_calls, 2)
  h.assert_equals(model_calls[2].input, { agent_kind = "opencode", machine_id = "local" })
  h.assert_true(dialog:set_value("model", "openai/gpt-5"))
  h.assert_equals(dialog.values.model, "openai/gpt-5")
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
    model = "openai/gpt-5",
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
  h.assert_contains(text, "working · manager · opencode · openai")
  h.assert_contains(text, "worker-3")
  h.assert_contains(text, "complete · qa · agy · gemini")
  h.assert_true(#ws.agents == 2)
end)

test("manager setup reconnects an existing manager without duplicating it", function()
  local services, state, calls = fixtures.make()
  local ws = h.open_workspace(services, "/tmp/herdr-demo")
  local workspace = require("herdrctl.ui.workspace")
  h.assert_true(#ws.agents == 3)
  local sessions_before = #state.sessions

  local dialog = workspace.open_manager_dialog()
  wait_manager_agents(workspace)
  wait_model_state(dialog, "ready")
  h.assert_equals(api.nvim_get_current_win(), dialog.win, "manager setup keeps dialog focus")
  local manager_info = nil
  for _, field in ipairs(dialog.fields) do
    if field.name == "manager" then
      manager_info = field.value
    end
  end
  h.assert_true(manager_info ~= nil and manager_info:find("demo manager", 1, true) ~= nil)
  local reconnect = field_named(dialog, "reconnect")
  h.assert_true(reconnect ~= nil, "existing manager dialog shows reconnect guidance")
  local dialog_text = dialog_lines(dialog)
  local flat_dialog = flatten(dialog_text)
  h.assert_contains(flat_dialog,
    "Reconnect preserves this session and its existing instructions without restarting it; no workflow is auto-sent.")
  h.assert_contains(dialog_text, "Actions → Copy worker workflow",
    "reconnect guidance keeps the Actions path together")
  h.assert_contains(flat_dialog, "Close this dialog, then use: Actions → Copy worker workflow to paste manually.")
  h.assert_equals(dialog.values.model, "")
  h.assert_equals(fixtures.count_calls(calls, "projects", "launch_manager"), 0,
    "opening manager setup must not launch or reconnect a manager")
  h.assert_equals(fixtures.count_calls(calls, "projects", "worker_workflow"), 0,
    "opening manager setup must not fetch workflow automatically")
  h.assert_equals(fixtures.count_calls(calls, "inbox", "respond"), 0,
    "opening manager setup must not send any message")
  h.assert_equals(fixtures.count_calls(calls, "sessions", "create"), 0)
  h.assert_equals(#h.clipboard_reads(), 0)
  h.assert_equals(#h.clipboard_copies(), 0)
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
  h.assert_equals(launch_calls[1].input, {
    project_id = "p-demo",
    agent_kind = "codex",
  }, "Agent default omits the model argument")
  h.assert_equals(#state.sessions, sessions_before, "reconnect must not create a new session")
  h.assert_equals(ws.terminals[1].session_id, "t-manager")
  h.assert_equals(ws.terminals[1].title, "demo manager")
  h.assert_equals(ws.terminals[1].session.model, "gpt-5", "reconnect preserves the reported model")
  local text = h.explorer_text(ws)
  h.assert_contains(text, "▸ demo manager")
  h.assert_contains(text, "working · manager · codex · gpt-5")
  local _, manager_count = text:gsub("demo manager", "")
  h.assert_true(manager_count >= 1)
  h.assert_equals(ws.status.kind, "success")
  h.assert_contains(ws.status.message, "demo manager")
  h.assert_equals(api.nvim_get_current_win(), ws.area_win,
    "reconnect focuses the existing manager terminal")
  h.assert_equals(fixtures.count_calls(calls, "inbox", "respond"), 0,
    "reconnect must not auto-send workflow or any message")
  h.assert_equals(fixtures.count_calls(calls, "projects", "worker_workflow"), 0,
    "reconnect must not auto-fetch or paste workflow text")
  h.assert_equals(fixtures.count_calls(calls, "sessions", "create"), 0,
    "reconnect must not restart or create a manager session")
  h.assert_equals(fixtures.count_calls(calls, "sessions", "close"), 0,
    "reconnect must not kill or close the existing manager")
  h.assert_equals(#h.clipboard_reads(), 0)
  h.assert_equals(#h.clipboard_copies(), 0)
end)

test("manager setup reconnect guidance fits narrow layouts without side effects", function()
  local workspace = require("herdrctl.ui.workspace")
  local model = require("herdrctl.ui.model")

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
    return width, height
  end

  local function run_case(columns, lines)
    vim.o.columns = columns
    vim.o.lines = lines
    local services, state, calls = fixtures.make()
    local ws = h.open_workspace(services, "/tmp/herdr-demo")
    local sessions_before = #state.sessions
    local dialog = workspace.open_manager_dialog()
    wait_manager_agents(workspace)
    wait_model_state(dialog, "ready")
    local label = string.format("%dx%d", columns, lines)
    h.assert_equals(api.nvim_get_current_win(), dialog.win, label .. ": dialog focus")
    local width = assert_dialog_on_screen(dialog, label)
    local buf_lines = api.nvim_buf_get_lines(dialog.buf, 0, -1, false)
    for _, line in ipairs(buf_lines) do
      h.assert_true(model.display_width(line) <= width,
        string.format("%s: line %q exceeds dialog width %d", label, line, width))
    end
    local text = table.concat(buf_lines, "\n")
    local flat = flatten(text)
    h.assert_contains(flat,
      "Reconnect preserves this session and its existing instructions without restarting it; no workflow is auto-sent.")
    h.assert_contains(text, "Actions → Copy worker workflow")
    h.assert_contains(flat, "Close this dialog, then use: Actions → Copy worker workflow to paste manually.")
    h.assert_contains(flat, "manager")
    h.assert_contains(flat, "demo manager")

    dialog:move(3)
    h.assert_equals(dialog.active, 4, label .. ": reconnect field selected")
    h.assert_equals(dialog.fields[dialog.active].name, "reconnect")
    local reconnect_line = dialog._field_line_numbers.reconnect
    h.assert_true(reconnect_line ~= nil, label .. ": reconnect field line mapped")
    h.assert_equals(api.nvim_win_get_cursor(dialog.win)[1], reconnect_line,
      label .. ": reconnect guidance selected")
    local visible_top = api.nvim_win_call(dialog.win, function()
      return vim.fn.line("w0")
    end)
    local visible_bottom = api.nvim_win_call(dialog.win, function()
      return vim.fn.line("w$")
    end)
    h.assert_true(reconnect_line >= visible_top and reconnect_line <= visible_bottom,
      label .. ": reconnect guidance visible in window")

    h.feed("<Esc>")
    h.wait_for(500, function()
      return workspace.get_state().dialog == nil
    end, label .. ": manager dialog closes with escape")
    h.assert_equals(api.nvim_get_current_win(), ws.explorer_win, label .. ": close restores focus")
    h.assert_equals(ws.status.kind, "info")
    h.assert_equals(fixtures.count_calls(calls, "projects", "launch_manager"), 0)
    h.assert_equals(fixtures.count_calls(calls, "projects", "worker_workflow"), 0)
    h.assert_equals(fixtures.count_calls(calls, "inbox", "respond"), 0)
    h.assert_equals(fixtures.count_calls(calls, "sessions", "create"), 0)
    h.assert_equals(#h.clipboard_reads(), 0)
    h.assert_equals(#h.clipboard_copies(), 0)
    h.assert_equals(#state.sessions, sessions_before)
    workspace.close()
  end

  run_case(40, 20)
  run_case(40, 16)
  run_case(80, 24)
  run_case(120, 30)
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
  wait_model_state(dialog, "error")
  h.assert_equals(dialog.values.agents_status, "Detection failed")
  h.assert_false(dialog.closed)
  local lines = dialog_lines(dialog)
  h.assert_contains(lines, "Error [hc_failed]: Could not detect coding agents")
  h.assert_contains(lines, "Hint: Make sure hc is installed and reachable.")
  h.assert_contains(lines, "Model: < Agent default >")
  h.assert_equals(#fixtures.calls_for(calls, "agents", "models"), 0)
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
  wait_model_state(dialog2, "unsupported")
  h.assert_equals(dialog2.error.kind, "agents_not_found")
  local empty_lines = dialog_lines(dialog2)
  h.assert_contains(empty_lines, "No installed agents detected")
  h.assert_contains(empty_lines, "Model: < Agent default >")
  h.assert_contains(empty_lines, "Models: unsupported")
  dialog2:submit()
  h.assert_equals(dialog2.error.kind, "validation")
  h.assert_contains(dialog2.error.message, "No installed agent selected")
  h.assert_equals(fixtures.count_calls(calls, "projects", "launch_manager"), 0)
  h.assert_equals(#fixtures.calls_for(calls, "agents", "models"), 0)
  dialog2:cancel()
  h.assert_equals(workspace.get_state().dialog, nil)
end)

test("selecting a running worker still attaches and preserves its reported model", function()
  local services, state, calls = fixtures.make()
  local ws = h.open_workspace(services, "/tmp/herdr-demo")
  local workspace = require("herdrctl.ui.workspace")
  h.assert_contains(h.explorer_text(ws), "working · backend · codex · gpt-5")
  h.activate_explorer_line(ws, "worker-1")
  h.wait_for(2000, function()
    local current = workspace.get_state()
    return current ~= nil and #current.terminals == 1
  end, "running worker attaches")
  ws = workspace.get_state()
  local tab = ws.terminals[1]
  h.assert_equals(tab.title, "worker-1")
  h.assert_equals(tab.session_id, "t-worker-1")
  h.assert_equals(tab.session.model, "gpt-5")
  h.assert_contains(h.explorer_text(ws), "▸ worker-1")
  h.assert_contains(h.explorer_text(ws), "working · backend · codex · gpt-5")
  h.assert_equals(fixtures.count_calls(calls, "projects", "launch_manager"), 0)
end)

test("manager setup model picker supports keyboard selection, filtering, and cancellation", function()
  local services, state, calls = fixtures.make()
  local ws = h.open_workspace(services, "/tmp/herdr-other")
  local workspace = require("herdrctl.ui.workspace")
  h.focus_explorer()
  h.feed("m")
  local dialog = wait_manager_agents(workspace)
  local field = wait_model_state(dialog, "ready")
  h.assert_equals(api.nvim_get_current_win(), dialog.win)

  h.feed("j")
  h.feed("j")
  h.feed("j")
  h.feed("<CR>")
  h.assert_true(field.picker_open)
  h.assert_equals(api.nvim_get_current_win(), dialog.win, "opening picker preserves focus")
  local lines = dialog_lines(dialog)
  h.assert_contains(lines, "Filter: (all)")
  h.assert_contains(lines, "Agent default — omit model argument")
  h.assert_contains(lines, "gpt-5-codex — GPT-5 Codex")
  h.assert_contains(lines, "openai/gpt-5.1-codex — OpenAI GPT-5.1 Codex")
  h.assert_contains(lines, "Source: codex")
  h.assert_contains(lines, "Catalog only; access is not verified.")
  h.assert_equals(field.picker_highlight, 1)
  h.feed("j")
  h.assert_equals(field.picker_highlight, 2)
  h.feed("j")
  h.assert_equals(field.picker_highlight, 3)
  h.feed("k")
  h.assert_equals(field.picker_highlight, 2)
  h.feed("<CR>")
  h.assert_false(field.picker_open)
  h.assert_equals(dialog.values.model, "gpt-5-codex")
  h.assert_contains(dialog_lines(dialog), "Model: < gpt-5-codex — GPT-5 Codex >")

  h.feed("<CR>")
  h.assert_true(field.picker_open)
  h.feed("/mini<CR>")
  h.assert_equals(field.picker_filter, "mini")
  h.assert_true(field.picker_open, "committing a filter returns to the picker list")
  lines = dialog_lines(dialog)
  h.assert_contains(lines, "Filter: mini")
  h.assert_contains(lines, "gpt-5-codex-mini — GPT-5 Codex Mini")
  h.assert_equals(lines:find("openai/gpt-5.1-codex —", 1, true), nil)
  h.assert_equals(#field.picker_entries, 2)
  h.assert_equals(field.picker_entries[2].value, "gpt-5-codex-mini")
  h.feed("<CR>")
  h.assert_equals(dialog.values.model, "gpt-5-codex-mini",
    "filter selects a listed model, not the filter text")

  h.feed("<CR>")
  h.feed("/not-a-model<Esc>")
  h.assert_equals(field.picker_filter, "not-a-model")
  h.assert_contains(dialog_lines(dialog), 'No models match "not-a-model"')
  h.feed("<CR>")
  h.assert_equals(dialog.values.model, "", "no-match filter falls back to Agent default only")

  h.feed("<CR>")
  h.feed("j")
  h.feed("<Esc>")
  h.assert_false(field.picker_open)
  h.assert_false(dialog.closed)
  h.assert_equals(dialog.values.model, "")
  h.assert_equals(api.nvim_get_current_win(), dialog.win, "closing picker preserves focus")
  h.feed("<Esc>")
  h.assert_true(dialog.closed)
  h.assert_equals(workspace.get_state().dialog, nil)
  h.assert_equals(api.nvim_get_current_win(), ws.explorer_win, "dialog close restores focus")
end)

test("manager setup model loading allows Agent default launch and ignores late results after close", function()
  local services, state, calls = fixtures.make()
  local pending = {}
  services.agents.models = function(input, cb)
    table.insert(pending, { input = input, cb = cb })
  end
  local ws = h.open_workspace(services, "/tmp/herdr-other")
  local workspace = require("herdrctl.ui.workspace")
  local dialog = workspace.open_manager_dialog()
  h.wait_for(1500, function()
    return #pending == 1 and dialog.values.agents_status == "2 installed"
      and not ws.loading.agents
  end, "models request pending")
  h.assert_equals(pending[1].input, { agent_kind = "codex", machine_id = "local" })
  local field = field_named(dialog, "model")
  h.assert_equals(field.picker_state, "loading")
  h.assert_equals(dialog.values.model, "")
  h.assert_contains(dialog_lines(dialog), "Model: < Agent default >")
  h.assert_contains(dialog_lines(dialog), "Models: Loading...")

  h.focus_win(dialog.win)
  h.feed("j")
  h.feed("j")
  h.feed("j")
  h.feed("<CR>")
  h.assert_true(field.picker_open)
  local lines = dialog_lines(dialog)
  h.assert_contains(lines, "Agent default — omit model argument")
  h.assert_contains(lines, "Models: Loading...")
  h.assert_equals(lines:find("Retry model discovery", 1, true), nil)
  h.feed("s")
  h.assert_false(dialog.closed, "submit key is ignored while picker is open")
  h.assert_equals(fixtures.count_calls(calls, "projects", "launch_manager"), 0)
  h.feed("<CR>")
  h.assert_false(field.picker_open)
  h.assert_equals(dialog.values.model, "")
  h.feed("s")
  h.wait_for(2000, function()
    local current = workspace.get_state()
    return current ~= nil and current.dialog == nil and #current.terminals == 1
  end, "manager launches with Agent default while catalog loading")
  local launch = fixtures.calls_for(calls, "projects", "launch_manager")
  h.assert_equals(#launch, 1)
  h.assert_equals(launch[1].input, { project_id = "p-other", agent_kind = "codex" },
    "Agent default omits the model argument")

  pending[1].cb(nil, {
    models = { { id = "late-model", label = "Late Model" } },
    source = "codex",
  })
  h.wait_pending(40)
  h.assert_equals(workspace.get_state().dialog, nil)
  h.assert_equals(fixtures.count_calls(calls, "projects", "launch_manager"), 1)
end)

test("manager setup model picker handles empty catalog and keyboard retry", function()
  local services, state, calls = fixtures.make()
  state.models.codex = { models = {}, source = "configured", available = true, fallback = true }
  local ws = h.open_workspace(services, "/tmp/herdr-other")
  local workspace = require("herdrctl.ui.workspace")
  local dialog = workspace.open_manager_dialog()
  local field = wait_model_state(dialog, "empty")
  h.assert_equals(field.picker_source, "configured")
  h.assert_true(field.picker_fallback)
  h.assert_equals(#field.options, 0)
  local lines = dialog_lines(dialog)
  h.assert_contains(lines, "Model: < Agent default >")
  h.assert_contains(lines, "Models: none listed · Source: configured (fallback)")

  h.focus_win(dialog.win)
  h.feed("j")
  h.feed("j")
  h.feed("j")
  h.feed("<CR>")
  h.assert_true(field.picker_open)
  lines = dialog_lines(dialog)
  h.assert_contains(lines, "Agent default — omit model argument")
  h.assert_contains(lines, "Retry model discovery")
  h.assert_contains(lines, "Source: configured (fallback)")
  h.assert_equals(field.picker_highlight, 1)

  state.models.codex = {
    models = { { id = "fresh-model", label = "Fresh Model" } },
    source = "configured",
    available = true,
  }
  h.feed("j")
  h.assert_equals(field.picker_highlight, 2)
  h.feed("<CR>")
  h.assert_equals(field.picker_state, "loading")
  h.assert_true(field.picker_open, "retry keeps the picker open while loading")
  h.assert_equals(fixtures.count_calls(calls, "agents", "models"), 2)
  wait_model_state(dialog, "ready")
  h.assert_equals(field.picker_source, "configured")
  h.assert_equals(#field.options, 1)
  h.assert_equals(field.options[1].value, "fresh-model")
  h.assert_true(field.picker_open)
  h.assert_contains(dialog_lines(dialog), "fresh-model — Fresh Model")
  h.feed("j")
  h.feed("<CR>")
  h.assert_false(field.picker_open)
  h.assert_equals(dialog.values.model, "fresh-model")
  h.feed("s")
  h.wait_for(2000, function()
    local current = workspace.get_state()
    return current ~= nil and current.dialog == nil and #current.terminals == 1
  end, "launch after catalog retry")
  local launch = fixtures.calls_for(calls, "projects", "launch_manager")
  h.assert_equals(#launch, 1)
  h.assert_equals(launch[1].input, {
    project_id = "p-other",
    agent_kind = "codex",
    model = "fresh-model",
  })
end)

test("manager setup model picker handles unavailable sources with reason", function()
  local services, state, calls = fixtures.make()
  state.models.codex = {
    models = {},
    source = "unavailable",
    available = false,
    reason = "Model discovery is not configured for codex",
    agent_kind = "codex",
    machine_id = "local",
  }
  local ws = h.open_workspace(services, "/tmp/herdr-other")
  local workspace = require("herdrctl.ui.workspace")
  local dialog = workspace.open_manager_dialog()
  local field = wait_model_state(dialog, "unsupported")
  h.assert_equals(#field.options, 0)
  h.assert_equals(dialog.values.model, "")
  local lines = dialog_lines(dialog)
  h.assert_contains(lines, "Model: < Agent default >")
  h.assert_contains(lines, "Models: unsupported")
  h.assert_contains(lines, "Model discovery is not configured for codex")
  h.assert_contains(lines, "Source: unavailable")

  h.focus_win(dialog.win)
  h.feed("j")
  h.feed("j")
  h.feed("j")
  h.feed("<CR>")
  h.assert_true(field.picker_open)
  lines = dialog_lines(dialog)
  h.assert_contains(lines, "Agent default — omit model argument")
  h.assert_contains(lines, "Retry model discovery")
  h.feed("<Esc>")
  h.assert_false(field.picker_open)

  state.models.opencode = {
    models = {},
    source = "unavailable",
    available = false,
    reason = "No model source for opencode",
    agent_kind = "opencode",
    machine_id = "local",
  }
  h.feed("k")
  h.feed("<CR>")
  h.assert_equals(dialog.values.agent, "opencode")
  h.assert_equals(dialog.values.model, "", "agent switch clears selection")
  field = wait_model_state(dialog, "unsupported")
  lines = dialog_lines(dialog)
  h.assert_contains(lines, "No model source for opencode")
  h.assert_contains(lines, "Source: unavailable")
  h.assert_contains(lines, "Model: < Agent default >")
  h.feed("s")
  h.wait_for(2000, function()
    local current = workspace.get_state()
    return current ~= nil and current.dialog == nil and #current.terminals == 1
  end, "launch with Agent default after unavailable source")
  local launch = fixtures.calls_for(calls, "projects", "launch_manager")
  h.assert_equals(#launch, 1)
  h.assert_equals(launch[1].input, { project_id = "p-other", agent_kind = "opencode" })
end)

test("manager setup model picker shows failure state, blocks submit while picking, and retries", function()
  local services, state, calls = fixtures.make()
  state.errors["agents.models"] = {
    kind = "timeout",
    message = "model listing timed out",
    hint = "Retry or configure models",
    interactive_command = "hc agent models codex",
  }
  local ws = h.open_workspace(services, "/tmp/herdr-other")
  local workspace = require("herdrctl.ui.workspace")
  local dialog = workspace.open_manager_dialog()
  local field = wait_model_state(dialog, "error")
  h.assert_equals(#field.options, 0)
  h.assert_equals(dialog.values.model, "")
  h.assert_true(field.picker_retryable)
  local lines = dialog_lines(dialog)
  h.assert_contains(lines, "Models: error [timeout]: model listing timed out")
  h.assert_contains(lines, "Hint: Retry or configure models")
  h.assert_contains(lines, "Run: hc agent models codex")
  h.assert_contains(lines, "Model: < Agent default >")

  h.focus_win(dialog.win)
  h.feed("j")
  h.feed("j")
  h.feed("j")
  h.feed("<CR>")
  h.assert_true(field.picker_open)
  lines = dialog_lines(dialog)
  h.assert_contains(lines, "Agent default — omit model argument")
  h.assert_contains(lines, "Retry model discovery")
  h.feed("s")
  h.assert_false(dialog.closed, "submit key cannot bypass open picker")
  h.assert_equals(fixtures.count_calls(calls, "projects", "launch_manager"), 0)

  state.errors["agents.models"] = nil
  h.feed("r")
  h.assert_equals(field.picker_state, "loading")
  h.assert_equals(fixtures.count_calls(calls, "agents", "models"), 2)
  wait_model_state(dialog, "ready")
  h.assert_equals(field.picker_source, "codex")
  h.assert_equals(#field.options, 3)
  h.assert_true(field.picker_open)
  h.feed("j")
  h.feed("<CR>")
  h.assert_equals(dialog.values.model, "gpt-5-codex")
  h.assert_false(field.picker_open)
  h.feed("s")
  h.wait_for(2000, function()
    local current = workspace.get_state()
    return current ~= nil and current.dialog == nil and #current.terminals == 1
  end, "launch after retrying failed catalog")
  local launch = fixtures.calls_for(calls, "projects", "launch_manager")
  h.assert_equals(#launch, 1)
  h.assert_equals(launch[1].input, {
    project_id = "p-other",
    agent_kind = "codex",
    model = "gpt-5-codex",
  })
end)

test("manager setup model picker distinguishes normalized model failure kinds and login errors", function()
  local services, state, calls = fixtures.make()
  state.errors["agents.models"] = {
    kind = "output_too_large",
    message = "model catalog output exceeded limit",
  }
  local ws = h.open_workspace(services, "/tmp/herdr-other")
  local workspace = require("herdrctl.ui.workspace")
  local dialog = workspace.open_manager_dialog()
  local field = wait_model_state(dialog, "error")
  local function assert_failure(case)
    local lines = dialog_lines(dialog)
    h.assert_contains(lines, "Models: error [" .. case.kind .. "]: " .. case.message)
    if case.hint then
      h.assert_contains(lines, "Hint: " .. case.hint)
    end
    local run = case.run or (case.interactive and case.interactive.command)
    if run then
      h.assert_contains(lines, "Run: " .. run)
    end
    h.assert_contains(lines, "Model: < Agent default >")
    h.assert_equals(#field.options, 0)
    h.assert_equals(dialog.values.model, "")
    h.assert_true(field.picker_retryable)
  end
  assert_failure({ kind = "output_too_large", message = "model catalog output exceeded limit" })

  h.focus_win(dialog.win)
  h.feed("j")
  h.feed("j")
  h.feed("j")
  h.feed("<CR>")
  h.assert_true(field.picker_open)
  local cases = {
    { kind = "invalid_output", message = "could not parse model listing" },
    { kind = "agent_models_failed", message = "agent models command failed" },
    { kind = "agent_not_installed", message = "agent codex is not installed" },
    {
      kind = "needs_login",
      message = "SSH login required for prod",
      hint = "Login in an interactive terminal",
      interactive = { command = "hc machine login prod" },
    },
    { kind = "timeout", message = "model listing timed out" },
  }
  for _, case in ipairs(cases) do
    state.errors["agents.models"] = case
    h.feed("r")
    h.assert_equals(field.picker_state, "loading")
    wait_model_state(dialog, "error")
    assert_failure(case)
    h.assert_true(field.picker_open, "failure keeps picker open with Agent default")
    h.assert_contains(dialog_lines(dialog), "Agent default — omit model argument")
  end
  h.assert_equals(fixtures.count_calls(calls, "agents", "models"), 1 + #cases)

  state.errors["agents.models"] = nil
  h.feed("r")
  wait_model_state(dialog, "ready")
  h.assert_equals(field.picker_source, "codex")
  h.assert_true(field.picker_open)
end)

test("manager setup model picker handles missing agents.models service with Agent default", function()
  local services, state, calls = fixtures.make()
  services.agents.models = nil
  local ws = h.open_workspace(services, "/tmp/herdr-other")
  local workspace = require("herdrctl.ui.workspace")
  local dialog = workspace.open_manager_dialog()
  local field = wait_model_state(dialog, "error")
  h.assert_equals(#field.options, 0)
  h.assert_equals(dialog.values.model, "")
  h.assert_true(field.picker_retryable)
  local lines = dialog_lines(dialog)
  h.assert_contains(lines, "Models: error [backend_unavailable]:")
  h.assert_contains(lines, "does not implement 'models()'")
  h.assert_contains(lines, "Model: < Agent default >")
  h.assert_false(dialog:set_value("model", "free-text-model"))
  h.assert_equals(dialog.values.model, "")

  h.focus_win(dialog.win)
  h.feed("j")
  h.feed("j")
  h.feed("j")
  h.feed("<CR>")
  lines = dialog_lines(dialog)
  h.assert_contains(lines, "Agent default — omit model argument")
  h.assert_contains(lines, "Retry model discovery")
  h.feed("<CR>")
  h.assert_false(field.picker_open)
  h.assert_equals(dialog.values.model, "")
  h.feed("s")
  h.wait_for(2000, function()
    local current = workspace.get_state()
    return current ~= nil and current.dialog == nil and #current.terminals == 1
  end, "launch with Agent default when models service is missing")
  local launch = fixtures.calls_for(calls, "projects", "launch_manager")
  h.assert_equals(#launch, 1)
  h.assert_equals(launch[1].input, { project_id = "p-other", agent_kind = "codex" })
end)

test("manager setup validates selected model IDs against current options and rejects free text", function()
  local services, state, calls = fixtures.make()
  local ws = h.open_workspace(services, "/tmp/herdr-other")
  local workspace = require("herdrctl.ui.workspace")
  local dialog = workspace.open_manager_dialog()
  local field = wait_model_state(dialog, "ready")
  h.assert_true(dialog:set_value("model", "gpt-5-codex"))
  h.assert_false(dialog:set_value("model", "free text"))
  h.assert_false(dialog:set_value("model", "gpt-5"))
  h.assert_equals(dialog.values.model, "gpt-5-codex")

  dialog:set_picker("model", {
    state = "ready",
    options = { { id = "gpt-5-codex-mini", label = "GPT-5 Codex Mini" } },
    source = "codex",
    retryable = true,
  })
  h.assert_equals(dialog.values.model, "gpt-5-codex",
    "stale selection remains until validation rejects it")
  dialog:submit()
  h.assert_false(dialog.closed)
  h.assert_equals(dialog.error.kind, "validation")
  h.assert_contains(dialog.error.message, "Selected model is not available")
  h.assert_equals(fixtures.count_calls(calls, "projects", "launch_manager"), 0)

  dialog.values.model = "free text"
  dialog:submit()
  h.assert_false(dialog.closed)
  h.assert_equals(dialog.error.kind, "validation")
  h.assert_equals(fixtures.count_calls(calls, "projects", "launch_manager"), 0)

  h.assert_true(dialog:set_value("model", "gpt-5-codex-mini"))
  dialog:submit()
  h.wait_for(2000, function()
    local current = workspace.get_state()
    return current ~= nil and current.dialog == nil and #current.terminals == 1
  end, "launch after choosing listed model")
  local launch = fixtures.calls_for(calls, "projects", "launch_manager")
  h.assert_equals(#launch, 1)
  h.assert_equals(launch[1].input, {
    project_id = "p-other",
    agent_kind = "codex",
    model = "gpt-5-codex-mini",
  })
end)

test("manager setup clears model on agent switch and ignores stale model results", function()
  local services, state, calls = fixtures.make()
  local pending = {}
  services.agents.models = function(input, cb)
    table.insert(pending, { input = input, cb = cb })
  end
  local ws = h.open_workspace(services, "/tmp/herdr-other")
  local workspace = require("herdrctl.ui.workspace")
  local dialog = workspace.open_manager_dialog()
  h.wait_for(2000, function()
    return #pending == 1 and dialog.values.agents_status == "2 installed"
      and not ws.loading.agents
  end, "initial models request")
  h.assert_equals(pending[1].input, { agent_kind = "codex", machine_id = "local" })
  local field = field_named(dialog, "model")
  pending[1].cb(nil, {
    models = {
      { id = "codex-one", label = "Codex One" },
      { id = "codex-two", label = "Codex Two" },
    },
    source = "codex",
  })
  wait_model_state(dialog, "ready")
  h.assert_true(dialog:set_value("model", "codex-one"))
  h.assert_equals(dialog.values.model, "codex-one")

  h.assert_true(dialog:set_value("agent", "opencode"))
  h.assert_equals(dialog.values.agent, "opencode")
  h.assert_equals(dialog.values.model, "", "agent switch immediately clears prior choice")
  h.assert_equals(field.picker_state, "loading")
  h.assert_equals(#pending, 2)
  h.assert_equals(pending[2].input, { agent_kind = "opencode", machine_id = "local" })

  h.assert_true(dialog:set_value("agent", "codex"))
  h.assert_equals(dialog.values.model, "")
  h.assert_equals(#pending, 3)
  h.assert_equals(pending[3].input.agent_kind, "codex")

  pending[2].cb(nil, {
    models = { { id = "stale-opencode", label = "Stale OpenCode" } },
    source = "opencode",
  })
  h.wait_pending(40)
  field = field_named(dialog, "model")
  h.assert_equals(field.picker_state, "loading")
  h.assert_equals(#field.options, 0)
  h.assert_equals(field.picker_source, "")
  h.assert_equals(dialog.values.model, "")

  pending[3].cb(nil, {
    models = { { id = "codex-current", label = "Codex Current" } },
    source = "codex",
  })
  wait_model_state(dialog, "ready")
  field = field_named(dialog, "model")
  h.assert_equals(#field.options, 1)
  h.assert_equals(field.options[1].value, "codex-current")
  h.assert_equals(dialog.values.model, "")
end)

test("manager setup ignores stale model results after project, machine, and dialog changes", function()
  local services, state, calls = fixtures.make()
  local pending = {}
  services.agents.models = function(input, cb)
    table.insert(pending, { input = input, cb = cb })
  end
  local ws = h.open_workspace(services, "/tmp/herdr-demo")
  local workspace = require("herdrctl.ui.workspace")
  local dialog = workspace.open_manager_dialog()
  h.wait_for(2000, function()
    return #pending == 1 and dialog.values.agents_status == "2 installed"
      and not ws.loading.agents
  end, "initial project models request")
  h.assert_equals(pending[1].input, { agent_kind = "codex", machine_id = "local" })

  workspace.select_project("p-other")
  h.assert_equals(workspace.get_state().selected_project_id, "p-other")
  pending[1].cb(nil, {
    models = { { id = "stale-project", label = "Stale Project" } },
    source = "codex",
  })
  h.wait_pending(40)
  local field = field_named(dialog, "model")
  h.assert_equals(field.picker_state, "loading")
  h.assert_equals(#field.options, 0)
  h.assert_equals(dialog.values.model, "")
  dialog:close()
  h.assert_equals(workspace.get_state().dialog, nil)

  local dialog2 = workspace.open_manager_dialog()
  h.wait_for(2000, function()
    return #pending == 2 and dialog2.values.agents_status == "2 installed"
      and not ws.loading.agents
  end, "second models request")
  dialog2:close()
  pending[2].cb(nil, {
    models = { { id = "stale-closed", label = "Stale Closed" } },
    source = "codex",
  })
  h.wait_pending(40)
  field = field_named(dialog2, "model")
  h.assert_equals(field.picker_state, "loading")
  h.assert_equals(#field.options, 0)

  local dialog3 = workspace.open_manager_dialog()
  h.wait_for(2000, function()
    return #pending == 3 and dialog3.values.agents_status == "2 installed"
      and not ws.loading.agents
  end, "third models request")
  workspace.select_machine("prod")
  pending[3].cb(nil, {
    models = { { id = "stale-machine", label = "Stale Machine" } },
    source = "codex",
  })
  h.wait_pending(40)
  field = field_named(dialog3, "model")
  h.assert_equals(field.picker_state, "loading")
  h.assert_equals(#field.options, 0)
  dialog3:close()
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
