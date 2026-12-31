local t = require("tests.backend.support")

local function setup(fixtures, overrides)
  local fake = t.new_fake(t.fixtures(fixtures or {}))
  t.configure(fake, overrides)
  return fake, require("herdrctl.services.sessions")
end

local function count_calls(fake, first)
  local count = 0
  for _, call in ipairs(fake:calls()) do
    if call[1] == first then
      count = count + 1
    end
  end
  return count
end

local function has_arg_pair(call, key, value)
  for i = 1, #call - 1 do
    if call[i] == key and call[i + 1] == value then
      return true
    end
  end
  return false
end

local function has_arg(call, value)
  for _, arg in ipairs(call) do
    if arg == value then
      return true
    end
  end
  return false
end

t.test("sessions.list normalizes compact and full terminals and filters by machine", function()
  local fake, sessions = setup({
    ls = {
      hidden_finished = 2,
      machines = {},
      terminals = {
        {
          address = "t1",
          agent = "opencode",
          cwd = "/work/local",
          name = "local-agent",
          parent = "t0",
          state = "live",
          status = "working",
          turn = 4,
          where = "workspace · 1",
        },
        {
          address = "prod/t7",
          name = "remote-manager",
          cwd = "/srv/app",
          state = "live",
          status = { app = "codex", state = "idle" },
          turn = 9,
          labels = {
            ["herdr.project"] = "project-abc",
            ["herdr.role"] = "manager",
            ["herdr.kind"] = "manager",
            ["herdr.agent"] = "codex",
            ["herdr.model"] = "gpt-5",
            where = "prod · workspace",
          },
        },
        {
          address = "t3",
          state = "finished",
          status = "done",
        },
      },
    },
  })

  local err, result = t.call(sessions.list, {}, { expect_async = true })
  t.assert_nil(err)
  t.assert_eq(#result.sessions, 2)

  local local_session = result.sessions[1]
  t.assert_eq(local_session.id, "t1")
  t.assert_eq(local_session.address, "t1")
  t.assert_eq(local_session.machine_id, "local")
  t.assert_eq(local_session.name, "local-agent")
  t.assert_eq(local_session.title, "local-agent")
  t.assert_eq(local_session.agent, "opencode")
  t.assert_eq(local_session.cwd, "/work/local")
  t.assert_eq(local_session.state, "live")
  t.assert_eq(local_session.status, "working")
  t.assert_eq(local_session.turn, 4)
  t.assert_eq(local_session.where, "workspace · 1")
  t.assert_eq(local_session.parent, "t0")
  t.assert_eq(local_session.persistent, true)
  t.assert_eq(type(local_session.labels), "table")

  local remote = result.sessions[2]
  t.assert_eq(remote.address, "prod/t7")
  t.assert_eq(remote.machine_id, "prod")
  t.assert_eq(remote.agent, "codex")
  t.assert_eq(remote.agent_kind, "codex")
  t.assert_eq(remote.status, "idle")
  t.assert_eq(remote.status_detail.app, "codex")
  t.assert_eq(remote.status_detail.state, "idle")
  t.assert_eq(remote.project_id, "project-abc")
  t.assert_eq(remote.role, "manager")
  t.assert_eq(remote.kind, "manager")
  t.assert_eq(remote.model, "gpt-5")
  t.assert_eq(remote.where, "prod · workspace")
  t.assert_eq(remote.labels["herdr.project"], "project-abc")
  t.assert_eq(remote.turn, 9)

  local err2, local_only = t.call(sessions.list, { machine_id = "local" })
  t.assert_nil(err2)
  t.assert_eq(#local_only.sessions, 1)
  t.assert_eq(local_only.sessions[1].address, "t1")

  local err3, prod_only = t.call(sessions.list, { machine_id = "prod" })
  t.assert_nil(err3)
  t.assert_eq(#prod_only.sessions, 1)
  t.assert_eq(prod_only.sessions[1].address, "prod/t7")
  t.assert_eq(count_calls(fake, "kill"), 0)
  t.assert_eq(count_calls(fake, "rm"), 0)
end)

t.test("sessions.list reports malformed CLI data", function()
  local _, sessions = setup({ ls = { not_terminals = true } })
  local err, result = t.call(sessions.list, {})
  t.assert_true(result == nil)
  t.assert_error(err, "invalid_output", "malformed")
end)

t.test("sessions.create launches a persistent shell with labels and title", function()
  local fake, sessions = setup({
    run = {
      address = "t77",
      name = "herdr-my-shell-abc123",
      cwd = "/tmp/my project",
      state = "live",
      status = "idle",
      turn = 0,
    },
  })
  local err, session = t.call(sessions.create, {
    machine_id = "local",
    cwd = "/tmp/my project",
    title = "My Shell",
  }, { expect_async = true })
  t.assert_nil(err)
  t.assert_eq(session.address, "t77")
  t.assert_eq(session.id, "t77")
  t.assert_eq(session.machine_id, "local")
  t.assert_eq(session.kind, "shell")
  t.assert_eq(session.role, "shell")
  t.assert_eq(session.title, "My Shell")
  t.assert_eq(session.persistent, true)
  t.assert_eq(session.labels["herdr.kind"], "shell")
  t.assert_eq(session.labels["herdr.title"], "My Shell")

  local calls = fake:calls()
  t.assert_eq(#calls, 1)
  local call = calls[1]
  t.assert_eq(call[1], "run")
  t.assert_true(has_arg(call, "--bg"))
  t.assert_true(has_arg(call, "--json"))
  t.assert_true(has_arg(call, "--no-parent"))
  t.assert_true(has_arg(call, "--outlive-parent"))
  local cwd_idx
  local name_idx
  for i = 1, #call do
    if call[i] == "--cwd" then
      cwd_idx = i
    end
    if call[i] == "--name" then
      name_idx = i
    end
  end
  t.assert_true(cwd_idx ~= nil)
  t.assert_eq(call[cwd_idx + 1], "/tmp/my project")
  t.assert_true(name_idx ~= nil)
  local name = call[name_idx + 1]
  t.assert_true(#name >= 1 and #name <= 32, "generated name length must fit hc limits")
  t.assert_true(name:match("^[a-z0-9_-]+$") ~= nil, "generated name uses hc-safe characters")
  t.assert_true(name:find("herdr-my-shell", 1, true) == 1, "name should derive from title")
  t.assert_true(has_arg_pair(call, "--label", "herdr.kind=shell"))
  t.assert_true(has_arg_pair(call, "--label", "herdr.title=My Shell"))
  for _, arg in ipairs(call) do
    t.assert_true(arg ~= "--on", "local session should not use --on")
  end
  t.assert_eq(count_calls(fake, "kill"), 0)
  t.assert_eq(count_calls(fake, "rm"), 0)
end)

t.test("sessions.create supports remote machines with --on", function()
  local fake, sessions = setup({
    run = {
      address = "prod/t12",
      state = "live",
      status = "idle",
      cwd = "/srv/app",
    },
  })
  local err, session = t.call(sessions.create, {
    machine_id = "prod",
    cwd = "/srv/app",
    title = "Remote Shell",
  })
  t.assert_nil(err)
  t.assert_eq(session.address, "prod/t12")
  t.assert_eq(session.machine_id, "prod")
  t.assert_eq(session.kind, "shell")
  local call = fake:calls()[1]
  t.assert_true(has_arg_pair(call, "--on", "prod"))
  t.assert_true(has_arg_pair(call, "--cwd", "/srv/app"))
end)

t.test("sessions.create validates input types", function()
  local _, sessions = setup()
  local e1, r1 = t.call(sessions.create, { title = 42 })
  t.assert_true(r1 == nil)
  t.assert_error(e1, "invalid_input", "title")
  local e2, r2 = t.call(sessions.create, { cwd = {} })
  t.assert_true(r2 == nil)
  t.assert_error(e2, "invalid_input", "cwd")
  local e3, r3 = t.call(sessions.create, { machine_id = 7 })
  t.assert_true(r3 == nil)
  t.assert_error(e3, "invalid_input", "machine_id")
end)

t.test("sessions.attach_info returns normalized session and attach metadata", function()
  local fake, sessions = setup({
    get = {
      address = "t42",
      name = "manager",
      title = "Alpha manager",
      cwd = "/work/alpha",
      state = "live",
      status = { app = "codex", state = "idle", title = "Ready" },
      turn = 4,
      parent = "t1",
      labels = {
        ["herdr.project"] = "project-1",
        ["herdr.role"] = "manager",
        ["herdr.kind"] = "manager",
        ["herdr.agent"] = "codex",
        ["herdr.model"] = "gpt-5",
        where = "workspace · 2",
      },
      foreground = { name = "codex", cwd = "/work/alpha", pid = 999 },
    },
  })
  local err, result = t.call(sessions.attach_info, { id = "t42" }, { expect_async = true })
  t.assert_nil(err)
  local session = result.session
  t.assert_eq(session.address, "t42")
  t.assert_eq(session.machine_id, "local")
  t.assert_eq(session.name, "manager")
  t.assert_eq(session.title, "Alpha manager")
  t.assert_eq(session.status, "idle")
  t.assert_eq(session.status_detail.app, "codex")
  t.assert_eq(session.agent, "codex")
  t.assert_eq(session.agent_kind, "codex")
  t.assert_eq(session.model, "gpt-5")
  t.assert_eq(session.role, "manager")
  t.assert_eq(session.project_id, "project-1")
  t.assert_eq(session.cwd, "/work/alpha")
  t.assert_eq(session.where, "workspace · 2")

  local attach = result.attach
  t.assert_eq(attach.argv[1], fake.hc_path)
  t.assert_eq(attach.argv[2], "attach")
  t.assert_eq(attach.argv[3], "t42")
  t.assert_contains(attach.command, "attach")
  t.assert_contains(attach.command, "t42")
  t.assert_eq(attach.detach_key, "ctrl+\\")
  t.assert_eq(attach.persistent, true)
  t.assert_eq(attach.id, "t42")

  local calls = fake:calls()
  t.assert_eq(#calls, 1)
  t.assert_eq(calls[1], { "get", "t42", "--json" })
  t.assert_eq(count_calls(fake, "kill"), 0)
  t.assert_eq(count_calls(fake, "rm"), 0)
end)

t.test("sessions.attach_info propagates not_found and validates id", function()
  local _, sessions = setup({
    get = {
      err = { error = { kind = "not_found", message = "terminal not found" } },
      code = 3,
    },
  })
  local err, result = t.call(sessions.attach_info, { id = "t999" })
  t.assert_true(result == nil)
  t.assert_error(err, "not_found", "terminal not found")

  local err2, result2 = t.call(sessions.attach_info, { id = "  " })
  t.assert_true(result2 == nil)
  t.assert_error(err2, "invalid_input", "id")
end)

t.test("sessions.close and detach never invoke hc kill or rm", function()
  local fake, sessions = setup()
  local err, closed = t.call(sessions.close, { id = "t42" }, { expect_async = true })
  t.assert_nil(err)
  t.assert_eq(closed.id, "t42")
  t.assert_eq(closed.closed, true)
  t.assert_eq(closed.detached, true)
  t.assert_eq(closed.killed, false)
  t.assert_eq(closed.persistent, true)

  local err2, detached = t.call(sessions.detach, { id = "prod/t7" })
  t.assert_nil(err2)
  t.assert_eq(detached.id, "prod/t7")
  t.assert_eq(detached.detached, true)
  t.assert_eq(detached.killed, false)
  t.assert_eq(detached.persistent, true)

  local err3, missing = t.call(sessions.detach, { id = "" })
  t.assert_true(missing == nil)
  t.assert_error(err3, "invalid_input", "id")

  -- Not even a status/list call should be needed to close local UI state.
  t.assert_eq(#fake:calls(), 0)
end)

t.test("sessions.close and detach succeed without hc installed", function()
  local fake = t.new_fake(t.default_fixtures())
  t.configure(fake, { sessions = { hc_path = "/nonexistent/hc" } })
  local sessions = require("herdrctl.services.sessions")
  local err, closed = t.call(sessions.close, { id = "t42" })
  t.assert_nil(err)
  t.assert_eq(closed.killed, false)
  t.assert_eq(closed.persistent, true)
  local err2, detached = t.call(sessions.detach, { id = "t42" })
  t.assert_nil(err2)
  t.assert_eq(detached.killed, false)
end)
