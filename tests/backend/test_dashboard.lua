local t = require("tests.backend.support")

local function make_project_dir(fake, name)
  local dir = fake.base .. "/" .. name
  vim.fn.mkdir(dir, "p")
  return dir
end

local function setup(fixtures, overrides)
  local fake = t.new_fake(t.fixtures(fixtures or {}))
  t.configure(fake, overrides)
  return fake, require("herdrctl.services.projects"), require("herdrctl.services.dashboard")
end

local function add_local_project(projects, fake, name)
  local dir = make_project_dir(fake, name)
  local err, project = t.call(projects.add, {
    name = name,
    path = dir,
    machine_id = "local",
  })
  t.assert_nil(err)
  return project
end

local function add_remote_project(projects, fake, name, path, machine)
  local fake_exec = t.exec_result("")
  fake:fixture("exec", fake_exec)
  local err, project = t.call(projects.add, {
    name = name,
    path = path or "/srv/app",
    machine_id = machine or "prod",
  })
  t.assert_nil(err)
  return project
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

local function terminal(pid, address, labels, extra)
  local value = {
    address = address,
    state = "live",
    labels = vim.tbl_extend("force", {
      ["herdr.project"] = pid,
    }, labels or {}),
  }
  for k, v in pairs(extra or {}) do
    value[k] = v
  end
  return value
end

t.test("dashboard.get returns manager, workers, normalized approval statuses and machine scope", function()
  local fake, projects, dashboard = setup()
  local project = add_local_project(projects, fake, "alpha")
  local pid = project.id
  fake:fixture("ls_manager", {
    hidden_finished = 0,
    machines = {},
    terminals = {
      terminal(pid, "t10", {
        ["herdr.role"] = "manager",
        ["herdr.agent"] = "codex",
        ["herdr.model"] = "gpt-5",
      }, { status = "idle", agent = "codex", model = "gpt-5" }),
      terminal(pid, "prod/t90", {
        ["herdr.role"] = "manager",
      }, { status = "idle" }),
    },
  })
  fake:fixture("ls_worker", {
    hidden_finished = 0,
    machines = {},
    terminals = {
      terminal(pid, "t20", {
        ["herdr.role"] = "worker",
        ["herdr.worker-role"] = "backend",
        ["herdr.agent"] = "codex",
        ["herdr.model"] = "gpt-5",
        ["herdr.assignment"] = "a1",
        ["herdr.assignment-status"] = "working",
      }, { agent = "codex", model = "gpt-5", status = "working" }),
      terminal(pid, "t21", {
        ["herdr.role"] = "worker",
        ["herdr.worker-role"] = "frontend",
        ["herdr.agent"] = "claude",
      }, { agent = "claude", status = "blocked" }),
      terminal(pid, "t22", {
        ["herdr.role"] = "worker",
        ["herdr.worker-role"] = "qa",
        ["herdr.agent"] = "opencode",
      }, { agent = "opencode", status = { state = "needs_approval", app = "opencode" } }),
      terminal(pid, "t23", {
        ["herdr.role"] = "worker",
        ["herdr.worker-role"] = "backend",
        ["herdr.agent"] = "codex",
      }, { agent = "codex", status = "waiting for approval" }),
      terminal(pid, "t24", {
        ["herdr.role"] = "worker",
        ["herdr.worker-role"] = "backend",
        ["herdr.assignment-status"] = "blocked",
      }, { status = "idle" }),
      terminal(pid, "t25", {
        ["herdr.role"] = "worker",
        ["herdr.worker-role"] = "qa",
        ["herdr.assignment-status"] = "waiting_for_approval",
      }, { status = "idle" }),
      terminal(pid, "prod/t99", {
        ["herdr.role"] = "worker",
        ["herdr.worker-role"] = "backend",
      }, { status = "working" }),
      terminal(pid, "t26", {
        ["herdr.role"] = "manager",
      }, { status = "idle" }),
      {
        address = "t27",
      },
    },
  })
  fake:clear_log()

  local err, result = t.call(dashboard.get, { project_id = pid }, { expect_async = true })
  t.assert_nil(err)
  t.assert_eq(result.available, true)
  t.assert_eq(result.counts.total, 7)
  t.assert_eq(result.counts.needs_approval, 5)
  t.assert_true(result.manager ~= nil)
  t.assert_eq(result.manager.address, "t10")
  t.assert_eq(result.manager.role, "manager")
  t.assert_eq(result.manager.kind, "codex")
  t.assert_eq(result.manager.machine_id, "local")
  t.assert_eq(#result.workers, 7)

  local by_address = {}
  for _, worker in ipairs(result.workers) do
    by_address[worker.address] = worker
  end
  t.assert_true(by_address["prod/t99"] == nil, "cross-machine workers must be excluded")
  t.assert_eq(by_address["t20"].worker_role, "backend")
  t.assert_eq(by_address["t20"].model, "gpt-5")
  t.assert_eq(by_address["t20"].assignment, "a1")
  t.assert_eq(by_address["t20"].needs_approval, false)
  t.assert_eq(by_address["t21"].status, "blocked")
  t.assert_eq(by_address["t21"].status_label, "needs approval")
  t.assert_eq(by_address["t21"].needs_approval, true)
  t.assert_eq(by_address["t22"].needs_approval, true)
  t.assert_eq(by_address["t23"].needs_approval, true)
  t.assert_eq(by_address["t24"].needs_approval, true)
  t.assert_eq(by_address["t25"].needs_approval, true)
  t.assert_eq(by_address["t27"].agent, nil)
  t.assert_eq(by_address["t27"].model, nil)
  t.assert_eq(by_address["t27"].status_label, "unknown")
  t.assert_eq(by_address["t27"].needs_approval, false)

  local calls = fake:calls()
  t.assert_eq(#calls, 2)
  local saw_worker_ls, saw_manager_ls = false, false
  for _, call in ipairs(calls) do
    t.assert_eq(call[1], "ls")
    local has_project, has_worker, has_manager = false, false, false
    for i = 1, #call - 1 do
      if call[i] == "--label" and call[i + 1] == "herdr.project=" .. pid then
        has_project = true
      end
      if call[i] == "--label" and call[i + 1] == "herdr.role=worker" then
        has_worker = true
      end
      if call[i] == "--label" and call[i + 1] == "herdr.role=manager" then
        has_manager = true
      end
    end
    t.assert_true(has_project)
    saw_worker_ls = saw_worker_ls or has_worker
    saw_manager_ls = saw_manager_ls or has_manager
  end
  t.assert_true(saw_worker_ls and saw_manager_ls)
  t.assert_eq(count_calls(fake, "get"), 0)
  t.assert_eq(count_calls(fake, "kill"), 0)
end)

t.test("dashboard.get reports a confirmed zero-worker project distinctly from unknown metadata", function()
  local fake, projects, dashboard = setup()
  local project = add_local_project(projects, fake, "empty")
  fake:fixture("ls_manager", { hidden_finished = 0, machines = {}, terminals = {} })
  fake:fixture("ls_worker", { hidden_finished = 0, machines = {}, terminals = {} })
  local err, result = t.call(dashboard.get, { project_id = project.id })
  t.assert_nil(err)
  t.assert_eq(result.available, true)
  t.assert_eq(result.manager, nil)
  t.assert_eq(result.workers, {})
  t.assert_eq(result.counts.total, 0)
  t.assert_eq(result.counts.needs_approval, 0)

  -- A worker with missing metadata is known and counted, with unknown fields
  -- left nil instead of fabricated defaults.
  fake:fixture("ls_worker", {
    hidden_finished = 0,
    machines = {},
    terminals = {
      {
        address = "t30",
        labels = {
          ["herdr.project"] = project.id,
          ["herdr.role"] = "worker",
        },
      },
    },
  })
  local err2, result2 = t.call(dashboard.get, { project_id = project.id })
  t.assert_nil(err2)
  t.assert_eq(result2.available, true)
  t.assert_eq(result2.counts.total, 1)
  t.assert_eq(result2.counts.needs_approval, 0)
  t.assert_eq(result2.workers[1].agent, nil)
  t.assert_eq(result2.workers[1].model, nil)
  t.assert_eq(result2.workers[1].status, nil)
  t.assert_eq(result2.workers[1].status_label, "unknown")
end)

t.test("dashboard.get distinguishes connected and offline remote machines", function()
  local fake, projects, dashboard = setup()
  local project = add_remote_project(projects, fake, "remote", "/srv/app", "prod")
  local connected = {
    { name = "prod", target = "user@prod", id = "core-1", host = "prod", version = "0.1.23", state = "connected" },
  }
  fake:fixture("ls_manager", {
    hidden_finished = 0,
    machines = connected,
    terminals = {
      terminal(project.id, "prod/t10", {
        ["herdr.role"] = "manager",
        ["herdr.agent"] = "codex",
      }, { status = "idle" }),
      terminal(project.id, "t10", { ["herdr.role"] = "manager" }, { status = "idle" }),
    },
  })
  fake:fixture("ls_worker", {
    hidden_finished = 0,
    machines = connected,
    terminals = {
      terminal(project.id, "prod/t20", {
        ["herdr.role"] = "worker",
        ["herdr.worker-role"] = "backend",
        ["herdr.agent"] = "codex",
      }, { status = "blocked" }),
      terminal(project.id, "t20", {
        ["herdr.role"] = "worker",
        ["herdr.worker-role"] = "backend",
      }, { status = "blocked" }),
    },
  })
  local err, result = t.call(dashboard.get, { project_id = project.id })
  t.assert_nil(err)
  t.assert_eq(result.available, true)
  t.assert_eq(result.counts.total, 1)
  t.assert_eq(result.counts.needs_approval, 1)
  t.assert_eq(result.manager.address, "prod/t10")
  t.assert_eq(result.workers[1].address, "prod/t20")

  fake:fixture("ls_manager", {
    hidden_finished = 0,
    machines = {
      { name = "prod", target = "user@prod", id = "core-1", host = "prod", version = "0.1.23", state = "unreachable" },
    },
    terminals = {},
  })
  fake:fixture("ls_worker", {
    hidden_finished = 0,
    machines = {
      { name = "prod", target = "user@prod", id = "core-1", host = "prod", version = "0.1.23", state = "unreachable" },
    },
    terminals = {},
  })
  local err2, result2 = t.call(dashboard.get, { project_id = project.id })
  t.assert_nil(err2)
  t.assert_eq(result2.available, false)
  t.assert_eq(result2.manager, nil)
  t.assert_eq(result2.workers, {})
  t.assert_eq(result2.counts.total, 0)
  t.assert_eq(result2.counts.needs_approval, 0)
  t.assert_eq(result2.machine_state, "unreachable")
  t.assert_contains(result2.reason, "prod")
  t.assert_contains(result2.reason, "unreachable")

  fake:fixture("ls_manager", {
    hidden_finished = 0,
    machines = {},
    terminals = {},
  })
  fake:fixture("ls_worker", {
    hidden_finished = 0,
    machines = {},
    terminals = {},
  })
  local err3, result3 = t.call(dashboard.get, { project_id = project.id })
  t.assert_nil(err3)
  t.assert_eq(result3.available, false)
  t.assert_eq(result3.machine_state, "unknown")
  t.assert_contains(result3.reason, "prod")
end)

t.test("dashboard.get validates input and propagates hc failures", function()
  local fake, projects, dashboard = setup()
  local project = add_local_project(projects, fake, "errors")

  local e1, r1 = t.call(dashboard.get, "not-a-table", { expect_async = true })
  t.assert_true(r1 == nil)
  t.assert_error(e1, "invalid_input", "table")

  local e2, r2 = t.call(dashboard.get, {}, { expect_async = true })
  t.assert_true(r2 == nil)
  t.assert_error(e2, "invalid_input", "project_id")

  local e3, r3 = t.call(dashboard.get, { project_id = "project-missing" })
  t.assert_true(r3 == nil)
  t.assert_error(e3, "not_found", "Project not found")

  fake:fixture("ls_worker", {
    err = { error = { kind = "needs_login", message = "machine needs login" } },
    code = 1,
  })
  local e4, r4 = t.call(dashboard.get, { project_id = project.id })
  t.assert_true(r4 == nil)
  t.assert_error(e4, "needs_login", "machine needs login")
end)
