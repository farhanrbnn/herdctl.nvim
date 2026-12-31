local t = require("tests.backend.support")

local function make_bin(fake, names)
  local dir = fake.base .. "/bin"
  vim.fn.mkdir(dir, "p")
  for _, name in ipairs(names) do
    local path = dir .. "/" .. name
    t.write_file(path, "#!/bin/sh\nexit 0\n")
    vim.uv.fs_chmod(path, 493)
  end
  return dir
end

local function setup(fixtures, overrides)
  local fake = t.new_fake(t.fixtures(fixtures or {}))
  t.configure(fake, overrides)
  return fake, require("herdrctl.services.agents")
end

t.test("agents.detect finds installed default agents on a configurable PATH", function()
  local fake = t.new_fake(t.fixtures({}))
  local bin = make_bin(fake, { "opencode", "codex" })
  t.configure(fake, { agents = { path = bin } })
  local agents = require("herdrctl.services.agents")
  local err, result = t.call(agents.detect, { machine_id = "local" }, { expect_async = true })
  t.assert_nil(err)
  local found = result.agents
  t.assert_eq(#found, 2)
  -- Catalog order is codex, claude, opencode, ...
  t.assert_eq(found[1].id, "codex")
  t.assert_eq(found[1].kind, "codex")
  t.assert_eq(found[1].name, "Codex")
  t.assert_eq(found[1].command, "codex")
  t.assert_eq(found[1].executable, "codex")
  t.assert_eq(found[1].path, bin .. "/codex")
  t.assert_eq(found[1].installed, true)
  t.assert_eq(found[1].machine_id, "local")
  t.assert_eq(found[2].id, "opencode")
  t.assert_eq(found[2].path, bin .. "/opencode")
end)

t.test("agents.detect is configurable with custom candidates", function()
  local fake = t.new_fake(t.default_fixtures())
  local bin = make_bin(fake, { "custom-agent", "other" })
  t.configure(fake, {
    agents = {
      path = bin,
      candidates = {
        { id = "custom", kind = "custom", name = "Custom Agent", command = "custom-agent", models = { "m1", "m2" } },
        { id = "missing", name = "Missing", command = "not-there" },
      },
    },
  })
  local agents = require("herdrctl.services.agents")
  local err, result = t.call(agents.detect, {})
  t.assert_nil(err)
  t.assert_eq(#result.agents, 1)
  local agent = result.agents[1]
  t.assert_eq(agent.id, "custom")
  t.assert_eq(agent.kind, "custom")
  t.assert_eq(agent.name, "Custom Agent")
  t.assert_eq(agent.command, "custom-agent")
  t.assert_eq(agent.path, bin .. "/custom-agent")
  t.assert_eq(agent.models, { "m1", "m2" })
end)

t.test("agents.detect can override candidates and path per call", function()
  local fake = t.new_fake(t.default_fixtures())
  local bin = make_bin(fake, { "opencode" })
  t.configure(fake, { agents = { path = fake.base .. "/empty" } })
  local agents = require("herdrctl.services.agents")
  local err, result = t.call(agents.detect, {
    path = bin,
    candidates = { { id = "opencode", command = "opencode" } },
  })
  t.assert_nil(err)
  t.assert_eq(#result.agents, 1)
  t.assert_eq(result.agents[1].id, "opencode")
end)

t.test("agents.detect returns an empty list when nothing is installed", function()
  local fake = t.new_fake(t.default_fixtures())
  local empty = fake.base .. "/empty-bin"
  vim.fn.mkdir(empty, "p")
  t.configure(fake, { agents = { path = empty } })
  local agents = require("herdrctl.services.agents")
  local err, result = t.call(agents.detect, {})
  t.assert_nil(err)
  t.assert_eq(#result.agents, 0)
end)

t.test("agents.detect rejects malformed candidate configuration", function()
  local fake = t.new_fake(t.default_fixtures())
  t.configure(fake, { agents = { candidates = { { id = "broken", command = 123 } } } })
  local agents = require("herdrctl.services.agents")
  local err, result = t.call(agents.detect, {})
  t.assert_true(result == nil)
  t.assert_error(err, "invalid_input", "command")
end)

t.test("agents.detect supports remote machines through hc exec", function()
  local stdout = t.b64("codex\t/opt/bin/codex\nopencode\t/usr/local/bin/opencode\n")
  local fake, agents = setup({
    exec = {
      code = 0,
      stdout = stdout,
      stderr = t.b64(""),
      ms = 10,
      signal = vim.NIL,
      timed_out = false,
      truncated = false,
    },
  })
  local err, result = t.call(agents.detect, { machine_id = "prod" })
  t.assert_nil(err)
  t.assert_eq(#result.agents, 2)
  t.assert_eq(result.agents[1].id, "codex")
  t.assert_eq(result.agents[1].path, "/opt/bin/codex")
  t.assert_eq(result.agents[1].machine_id, "prod")
  t.assert_eq(result.agents[2].id, "opencode")
  t.assert_eq(result.agents[2].path, "/usr/local/bin/opencode")

  local calls = fake:calls()
  t.assert_eq(#calls, 1)
  t.assert_eq(calls[1][1], "exec")
  t.assert_eq(calls[1][2], "--on")
  t.assert_eq(calls[1][3], "prod")
  t.assert_eq(calls[1][4], "--json")
end)

t.test("agents.detect propagates remote hc errors", function()
  local fake = t.new_fake(t.fixtures({
    exec = {
      err = { error = { kind = "machine_unknown", message = "no such machine" } },
      code = 1,
    },
  }))
  t.configure(fake)
  local agents = require("herdrctl.services.agents")
  local err, result = t.call(agents.detect, { machine_id = "ghost" })
  t.assert_true(result == nil)
  t.assert_error(err, "machine_unknown", "no such machine")
end)

t.test("agents.detect converts remote auth failures into needs_login", function()
  local fake = t.new_fake(t.fixtures({
    exec = {
      err = { error = { kind = "needs_login", message = "machine needs login" } },
      code = 1,
    },
  }))
  t.configure(fake)
  local agents = require("herdrctl.services.agents")
  local err, result = t.call(agents.detect, { machine_id = "prod" })
  t.assert_true(result == nil)
  t.assert_error(err, "needs_login", "interactive SSH login")
  t.assert_contains(err.interactive.command, "machine login prod")
  t.assert_eq(err.needs_terminal, true)
end)
