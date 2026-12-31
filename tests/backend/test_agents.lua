local t = require("tests.backend.support")
local Catalog = require("herdrctl.core.agent_catalog")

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

t.test("agent catalog builds verified interactive prompt argv for default agents", function()
  local candidates = Catalog.copy_defaults()
  local cases = {
    { id = "codex", prefix = { "codex", "--no-daemon" }, prompt = { "PROMPT" } },
    { id = "claude", prefix = { "claude" }, prompt = { "PROMPT" } },
    { id = "opencode", prefix = { "opencode" }, prompt = { "--prompt", "PROMPT" } },
    { id = "gemini", prefix = { "gemini" }, prompt = { "--prompt-interactive", "PROMPT" } },
    { id = "agy", prefix = { "agy" }, prompt = { "--prompt-interactive", "PROMPT" } },
  }
  for _, case in ipairs(cases) do
    local candidate = Catalog.find(candidates, case.id)
    t.assert_true(candidate ~= nil, case.id .. " default candidate should exist")
    t.assert_true(Catalog.supports_prompt(candidate), case.id .. " should support startup prompts")
    local expected = {}
    for _, value in ipairs(case.prefix) do
      expected[#expected + 1] = value
    end
    expected[#expected + 1] = "--model"
    expected[#expected + 1] = "model-x"
    for _, value in ipairs(case.prompt) do
      expected[#expected + 1] = value
    end
    t.assert_eq(Catalog.build_argv(candidate, "model-x", "PROMPT"), expected, case.id .. " argv")
  end

  local aider = Catalog.find(candidates, "aider")
  t.assert_true(aider ~= nil)
  t.assert_eq(Catalog.supports_prompt(aider), false)
  t.assert_eq(Catalog.build_argv(aider, "model-x", "PROMPT"), { "aider", "--model", "model-x" })
end)

t.test("agent catalog leaves argv unchanged when no prompt is supplied", function()
  local codex = Catalog.find(Catalog.copy_defaults(), "codex")
  t.assert_eq(Catalog.build_argv(codex), { "codex", "--no-daemon" })
  t.assert_eq(Catalog.build_argv(codex, "gpt-5"), { "codex", "--no-daemon", "--model", "gpt-5" })
  t.assert_eq(Catalog.build_argv(codex, "gpt-5", ""), { "codex", "--no-daemon", "--model", "gpt-5" })
  t.assert_eq(Catalog.build_argv(codex, nil, nil), { "codex", "--no-daemon" })
end)

t.test("agent catalog substitutes model and prompt placeholders literally", function()
  local prompt = "line 1\nline '2' $HOME $(id) 100% %s %1 \"quoted\" \\ end"
  local model = "vendor/model%1%s"
  local codex = Catalog.find(Catalog.copy_defaults(), "codex")
  t.assert_eq(Catalog.build_argv(codex, model, prompt), { "codex", "--no-daemon", "--model", model, prompt })
  local opencode = Catalog.find(Catalog.copy_defaults(), "opencode")
  t.assert_eq(Catalog.build_argv(opencode, model, prompt), {
    "opencode", "--model", model, "--prompt", prompt,
  })
end)

t.test("agent catalog supports configured prompt_args and disables unsupported clients", function()
  local normalized, err = Catalog.normalize_candidates({
    {
      id = "custom",
      command = "custom-cli",
      args = { "--config", "a b" },
      model_args = { "--model={model}" },
      prompt_args = { "--ask", "prefix:{prompt}:suffix" },
    },
    { id = "no-model", command = "nomodel", model_args = false, prompt_args = { "--prompt", "{prompt}" } },
    { id = "codex", command = "codex", args = { "--no-daemon" } },
    { id = "opencode", command = "/opt/agents/opencode" },
    { id = "disabled-codex", command = "codex", prompt_args = false },
    { id = "mystery", command = "mystery-cli", args = { "--interactive" } },
    { id = "wrapped", command = "wrapper-cli", prompt_args = { "{prompt}" } },
  })
  t.assert_nil(err)

  local custom = Catalog.find(normalized, "custom")
  t.assert_true(Catalog.supports_prompt(custom))
  t.assert_eq(Catalog.build_argv(custom, "m%1", "hello % world"), {
    "custom-cli", "--config", "a b", "--model=m%1", "--ask", "prefix:hello % world:suffix",
  })

  local no_model = Catalog.find(normalized, "no-model")
  t.assert_eq(Catalog.build_argv(no_model, "ignored-model", "prompt text"), {
    "nomodel", "--prompt", "prompt text",
  })

  local configured_codex = Catalog.find(normalized, "codex")
  t.assert_true(Catalog.supports_prompt(configured_codex))
  t.assert_eq(Catalog.build_argv(configured_codex, "gpt", "hi"), { "codex", "--no-daemon", "--model", "gpt", "hi" })

  local configured_opencode = Catalog.find(normalized, "opencode")
  t.assert_true(Catalog.supports_prompt(configured_opencode))
  t.assert_eq(Catalog.build_argv(configured_opencode, nil, "hi"), { "/opt/agents/opencode", "--prompt", "hi" })

  local disabled = Catalog.find(normalized, "disabled-codex")
  t.assert_eq(Catalog.supports_prompt(disabled), false)
  t.assert_eq(Catalog.build_argv(disabled, nil, "should not appear"), { "codex" })

  local mystery = Catalog.find(normalized, "mystery")
  t.assert_eq(Catalog.supports_prompt(mystery), false)
  t.assert_eq(Catalog.build_argv(mystery, nil, "should not appear"), { "mystery-cli", "--interactive" })

  local wrapped = Catalog.find(normalized, "wrapped")
  t.assert_true(Catalog.supports_prompt(wrapped))
  t.assert_eq(Catalog.build_argv(wrapped, nil, "hi"), { "wrapper-cli", "hi" })
end)

t.test("agent catalog rejects malformed prompt_args configuration", function()
  local bad_type, err1 = Catalog.normalize_candidates({
    { id = "x", command = "x", prompt_args = "--prompt" },
  })
  t.assert_true(bad_type == nil)
  t.assert_contains(err1, "prompt_args")

  local missing, err2 = Catalog.normalize_candidates({
    { id = "x", command = "x", prompt_args = { "--prompt" } },
  })
  t.assert_true(missing == nil)
  t.assert_contains(err2, "{prompt}")

  local fake = t.new_fake(t.default_fixtures())
  t.configure(fake, {
    agents = {
      candidates = {
        { id = "x", command = "x", prompt_args = { "--prompt" } },
      },
    },
  })
  local agents = require("herdrctl.services.agents")
  local err3, result3 = t.call(agents.detect, {})
  t.assert_true(result3 == nil)
  t.assert_error(err3, "invalid_input", "prompt_args")
end)
