local t = require("tests.backend.support")

local function base_fixtures()
  return t.fixtures({
    machine_ls = {
      machines = {
        {
          name = "prod",
          target = "deploy@prod.example",
          id = "remote-core-1",
          host = "prod-host",
          version = "0.1.23",
          session = "main",
          temporary = false,
          via = false,
          keeps_running_after_logout = true,
          logout_linger_user = "deploy",
          state = "connected",
        },
        {
          name = "box",
          target = "100.64.0.9",
          id = "remote-core-2",
          host = "box-host",
          version = "0.1.22",
          temporary = true,
          via = false,
          state = "unreachable",
          since_ms = 1700000000000,
          why = "cannot reach 100.64.0.9: Host key verification failed.",
        },
      },
    },
  })
end

local function setup(fixtures, overrides)
  local all_fixtures = base_fixtures()
  for k, v in pairs(fixtures or {}) do
    all_fixtures[k] = v
  end
  local fake = t.new_fake(all_fixtures)
  t.configure(fake, overrides)
  return fake, require("herdrctl.services.machines")
end

t.test("machines.list includes local and SSH machines with normalized status", function()
  local _, machines = setup()
  local err, result = t.call(machines.list, {}, { expect_async = true })
  t.assert_nil(err)
  local list = result.machines
  t.assert_eq(#list, 3)

  local local_machine = list[1]
  t.assert_eq(local_machine.id, "local")
  t.assert_eq(local_machine.label, "Local")
  t.assert_eq(local_machine.kind, "local")
  t.assert_eq(local_machine.name, "test-host")
  t.assert_eq(local_machine.host, "test-host")
  t.assert_eq(local_machine.state, "connected")
  t.assert_eq(local_machine.online, true)
  t.assert_eq(local_machine.is_local, true)
  t.assert_eq(local_machine.core_id, "local-core-id")
  t.assert_eq(local_machine.version, "0.1.23")

  local prod = list[2]
  t.assert_eq(prod.id, "prod")
  t.assert_eq(prod.label, "prod")
  t.assert_eq(prod.kind, "ssh")
  t.assert_eq(prod.target, "deploy@prod.example")
  t.assert_eq(prod.host, "prod-host")
  t.assert_eq(prod.state, "connected")
  t.assert_eq(prod.status, "connected")
  t.assert_eq(prod.online, true)
  t.assert_eq(prod.core_id, "remote-core-1")
  t.assert_eq(prod.session, "main")

  local box = list[3]
  t.assert_eq(box.id, "box")
  t.assert_eq(box.state, "unreachable")
  t.assert_eq(box.online, false)
  t.assert_eq(box.temporary, true)
  t.assert_eq(box.since_ms, 1700000000000)
  t.assert_contains(box.why, "Host key verification failed")
  t.assert_eq(box.needs_terminal, true)
  t.assert_contains(box.interactive.command, "machine login box")
  t.assert_contains(box.interactive.login_command, "machine login box")
end)

t.test("machines.list reports malformed CLI data as invalid_output", function()
  local _, machines = setup({ machine_ls = { wrong = true } })
  local err, result = t.call(machines.list, {})
  t.assert_true(result == nil)
  t.assert_error(err, "invalid_output", "malformed")
end)

t.test("machines.list reports missing hc as cli_missing", function()
  local fake = t.new_fake(base_fixtures())
  t.configure(fake, { machines = { hc_path = "/nonexistent/hc" } })
  local machines = require("herdrctl.services.machines")
  local err, result = t.call(machines.list, {})
  t.assert_true(result == nil)
  t.assert_error(err, "cli_missing", "not found")
end)

t.test("machines.status returns local, SSH, and machine_unknown results", function()
  local _, machines = setup()
  local err, local_status = t.call(machines.status, { id = "local" })
  t.assert_nil(err)
  t.assert_eq(local_status.id, "local")
  t.assert_eq(local_status.state, "connected")
  t.assert_true(type(local_status.checked_at) == "string")

  local err2, prod_status = t.call(machines.status, { id = "prod" })
  t.assert_nil(err2)
  t.assert_eq(prod_status.id, "prod")
  t.assert_eq(prod_status.kind, "ssh")
  t.assert_eq(prod_status.online, true)

  local err3, by_core_id = t.call(machines.status, { id = "remote-core-2" })
  t.assert_nil(err3)
  t.assert_eq(by_core_id.id, "box")
  t.assert_eq(by_core_id.state, "unreachable")

  local err4, missing = t.call(machines.status, { id = "ghost" })
  t.assert_true(missing == nil)
  t.assert_error(err4, "machine_unknown", "ghost")
end)

t.test("machines.add local persists custom label across reloads", function()
  local fake, machines = setup()
  local err, machine = t.call(machines.add, { label = "My Mac", kind = "local" })
  t.assert_nil(err)
  t.assert_eq(machine.id, "local")
  t.assert_eq(machine.kind, "local")
  t.assert_eq(machine.label, "My Mac")
  t.assert_eq(machine.state, "connected")

  local meta_raw = t.read_file(fake.data_dir .. "/machines.json")
  t.assert_true(type(meta_raw) == "string")
  local meta = vim.json.decode(meta_raw)
  t.assert_eq(meta["local"].label, "My Mac")

  -- Simulate a fresh plugin instance reading the same data directory.
  t.configure(fake)
  machines = require("herdrctl.services.machines")
  local err2, result = t.call(machines.list, {})
  t.assert_nil(err2)
  t.assert_eq(result.machines[1].label, "My Mac")
end)

t.test("machines.add validates label, kind, and SSH target", function()
  local _, machines = setup()
  local err, result = t.call(machines.add, { label = "  ", kind = "local" })
  t.assert_true(result == nil)
  t.assert_error(err, "invalid_input", "label")

  local err2, result2 = t.call(machines.add, { label = "x", kind = "cloud" })
  t.assert_true(result2 == nil)
  t.assert_error(err2, "invalid_input", "kind")

  local err3, result3 = t.call(machines.add, { label = "prod", kind = "ssh" })
  t.assert_true(result3 == nil)
  t.assert_error(err3, "invalid_input", "target")
end)

t.test("machines.add SSH invokes hc machine add and normalizes the machine", function()
  local fake, machines = setup({
    machine_add = {
      name = "prod",
      target = "deploy@prod.example",
      id = "remote-core-1",
      host = "prod-host",
      version = "0.1.23",
    },
  })
  local err, machine = t.call(machines.add, {
    label = "prod",
    kind = "ssh",
    target = "deploy@prod.example",
  })
  t.assert_nil(err)
  t.assert_eq(machine.id, "prod")
  t.assert_eq(machine.label, "prod")
  t.assert_eq(machine.kind, "ssh")
  t.assert_eq(machine.target, "deploy@prod.example")
  t.assert_eq(machine.host, "prod-host")
  t.assert_eq(machine.core_id, "remote-core-1")
  t.assert_eq(machine.state, "connected")
  t.assert_eq(machine.online, true)

  local calls = fake:calls()
  t.assert_eq(#calls, 1)
  t.assert_eq(calls[1], {
    "machine", "add", "--json", "--name", "prod", "deploy@prod.example",
  })
end)

t.test("machines.add SSH interactive auth returns needs_login with command", function()
  local fake, machines = setup({
    machine_add = {
      err = {
        error = {
          kind = "unreachable",
          message = "cannot reach prod.example: Host key verification failed.",
          hint = "log in once in an interactive terminal",
        },
      },
      code = 1,
    },
  })
  local err, machine = t.call(machines.add, {
    label = "prod",
    kind = "ssh",
    target = "deploy@prod.example",
  })
  t.assert_true(machine == nil, "interactive failure should return an error")
  t.assert_error(err, "needs_login", "interactive SSH login")
  t.assert_eq(err.needs_terminal, true)
  t.assert_eq(err.cause_kind, "unreachable")
  t.assert_contains(err.interactive.command, "machine add --name prod deploy@prod.example")
  t.assert_contains(err.interactive.login_command, "machine login prod")
  t.assert_true(type(err.interactive.description) == "string" and err.interactive.description ~= "")
  t.assert_contains(err.hint, "interactive terminal")
  -- The CLI is still called asynchronously and never left hanging.
  t.assert_eq(#fake:calls(), 1)
end)

t.test("machines.add SSH passes through non-interactive hc errors", function()
  local _, machines = setup({
    machine_add = {
      err = { error = { kind = "name_taken", message = "machine name already exists", hint = "rename it" } },
      code = 1,
    },
  })
  local err, machine = t.call(machines.add, {
    label = "prod",
    kind = "ssh",
    target = "deploy@prod.example",
  })
  t.assert_true(machine == nil)
  t.assert_error(err, "name_taken", "already exists")
  t.assert_eq(err.hint, "rename it")
end)
