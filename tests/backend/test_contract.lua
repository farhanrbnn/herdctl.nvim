local t = require("tests.backend.support")

local SERVICES = {
  machines = {
    "list", "add", "status",
  },
  agents = {
    "detect",
  },
  projects = {
    "list", "add", "launch_manager", "workers",
  },
  sessions = {
    "list", "create", "attach_info", "close", "detach",
  },
}

local function assert_json_like(value, path, seen)
  path = path or "root"
  local value_type = type(value)
  if value_type == "table" then
    if value == vim.NIL then
      error(path .. " contains vim.NIL instead of a JSON-like value", 2)
    end
    seen = seen or {}
    if seen[value] then
      error(path .. " contains a cyclic table", 2)
    end
    seen[value] = true
    for key, item in pairs(value) do
      local key_type = type(key)
      if key_type ~= "string" and key_type ~= "number" then
        error(path .. " has unsupported key type " .. key_type, 2)
      end
      assert_json_like(item, path .. "." .. tostring(key), seen)
    end
    seen[value] = nil
  elseif value_type ~= "string" and value_type ~= "number" and value_type ~= "boolean" and value_type ~= "nil" then
    error(path .. " has unsupported JSON-like type " .. value_type, 2)
  end
end

t.test("all shared service methods are implemented as functions", function()
  for service_name, methods in pairs(SERVICES) do
    local service = require("herdrctl.services." .. service_name)
    t.assert_true(type(service) == "table")
    for _, method in ipairs(methods) do
      t.assert_true(type(service[method]) == "function", service_name .. "." .. method .. " must be a function")
    end
  end
end)

t.test("shared methods accept a callback without an explicit input table", function()
  local fake = t.new_fake(t.fixtures({}))
  local project_dir = fake.base .. "/project"
  vim.fn.mkdir(project_dir, "p")
  t.configure(fake)
  local projects = require("herdrctl.services.projects")
  local err, project = t.call(projects.add, { name = "NoInput", path = project_dir, machine_id = "local" })
  t.assert_nil(err)
  local list_err, result = t.call_no_input(projects.list, { expect_async = true })
  t.assert_nil(list_err)
  t.assert_eq(#result.projects, 1)
  t.assert_eq(result.projects[1].id, project.id)
  local session_err, session_result = t.call_no_input(require("herdrctl.services.sessions").list)
  t.assert_nil(session_err)
  t.assert_true(type(session_result.sessions) == "table")
  assert_json_like(session_result)
end)

t.test("invalid inputs return normalized async errors instead of throwing", function()
  local fake = t.new_fake(t.fixtures({}))
  t.configure(fake)
  local machines = require("herdrctl.services.machines")
  local agents = require("herdrctl.services.agents")
  local projects = require("herdrctl.services.projects")
  local sessions = require("herdrctl.services.sessions")

  local e1, r1 = t.call(machines.list, "not-a-table", { expect_async = true })
  t.assert_true(r1 == nil)
  t.assert_error(e1, "invalid_input", "table")

  local e2, r2 = t.call(agents.detect, "not-a-table", { expect_async = true })
  t.assert_true(r2 == nil)
  t.assert_error(e2, "invalid_input", "table")

  local e3, r3 = t.call(projects.add, "not-a-table", { expect_async = true })
  t.assert_true(r3 == nil)
  t.assert_error(e3, "invalid_input", "table")

  local e4, r4 = t.call(projects.launch_manager, {}, { expect_async = true })
  t.assert_true(r4 == nil)
  t.assert_error(e4, "invalid_input", "project_id")

  local e5, r5 = t.call(projects.workers, {}, { expect_async = true })
  t.assert_true(r5 == nil)
  t.assert_error(e5, "invalid_input", "project_id")

  local e6, r6 = t.call(sessions.list, "not-a-table", { expect_async = true })
  t.assert_true(r6 == nil)
  t.assert_error(e6, "invalid_input", "table")

  local e7, r7 = t.call(sessions.create, "not-a-table", { expect_async = true })
  t.assert_true(r7 == nil)
  t.assert_error(e7, "invalid_input", "table")

  local e8, r8 = t.call(sessions.attach_info, {}, { expect_async = true })
  t.assert_true(r8 == nil)
  t.assert_error(e8, "invalid_input", "id")

  local e9, r9 = t.call(sessions.close, {}, { expect_async = true })
  t.assert_true(r9 == nil)
  t.assert_error(e9, "invalid_input", "id")
end)

t.test("service data is JSON-like Lua tables", function()
  local fake = t.new_fake(t.fixtures({
    machine_ls = {
      machines = {
        {
          name = "prod",
          target = "user@prod",
          id = "core-1",
          host = "prod-host",
          version = "0.1.23",
          state = "connected",
        },
      },
    },
    ls = {
      hidden_finished = 0,
      machines = {},
      terminals = {
        { address = "t1", agent = "codex", cwd = "/w", state = "live", status = "idle", turn = 1 },
        { address = "prod/t2", state = "live", labels = { ["herdr.role"] = "worker" } },
      },
    },
  }))
  t.configure(fake)
  local machines = require("herdrctl.services.machines")
  local sessions = require("herdrctl.services.sessions")
  local projects = require("herdrctl.services.projects")

  local _, machines_result = t.call(machines.list, {})
  assert_json_like(machines_result)
  t.assert_eq(#machines_result.machines, 2)

  local _, sessions_result = t.call(sessions.list, {})
  assert_json_like(sessions_result)
  t.assert_eq(#sessions_result.sessions, 2)

  local _, projects_result = t.call(projects.list, {})
  assert_json_like(projects_result)

  local encoded = vim.json.encode(machines_result)
  t.assert_true(type(encoded) == "string" and encoded:sub(1, 1) == "{")
end)
