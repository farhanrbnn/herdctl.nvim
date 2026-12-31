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

-- Model catalog listing tests ------------------------------------------------

local FAKE_AGENT_SCRIPT = [[#!/bin/sh
if [ -n "$FAKE_AGENT_LOG" ]; then
  {
    printf 'CALL'
    for a in "$@"; do printf '\t%s' "$a"; done
    printf '\n'
  } >> "$FAKE_AGENT_LOG"
fi
if [ -n "$FAKE_AGENT_SLEEP" ]; then
  sleep "$FAKE_AGENT_SLEEP"
fi
if [ -n "$FAKE_AGENT_STDERR" ]; then
  cat "$FAKE_AGENT_STDERR" >&2
fi
if [ -n "$FAKE_AGENT_OUT" ]; then
  cat "$FAKE_AGENT_OUT"
fi
if [ -n "$FAKE_AGENT_STALL" ]; then
  exec sleep "$FAKE_AGENT_STALL"
fi
exit "${FAKE_AGENT_EXIT:-0}"
]]

local function setup_models(opts)
  opts = opts or {}
  local fake = t.new_fake(t.fixtures(opts.fixtures or {}))
  local bin = opts.bin or (fake.base .. "/bin")
  vim.fn.mkdir(bin, "p")
  for _, name in ipairs(opts.agents or { "opencode", "codex", "agy" }) do
    t.write_executable(bin .. "/" .. name, opts.script or FAKE_AGENT_SCRIPT)
  end
  local out_path = fake.base .. "/agent.out"
  t.write_file(out_path, opts.stdout or "")
  local err_path = fake.base .. "/agent.err"
  t.write_file(err_path, opts.stderr or "")
  local log_path = fake.base .. "/agent.log"
  local env = {
    FAKE_AGENT_OUT = out_path,
    FAKE_AGENT_STDERR = err_path,
    FAKE_AGENT_LOG = log_path,
    FAKE_AGENT_EXIT = tostring(opts.exit_code or 0),
  }
  if opts.sleep ~= nil then
    env.FAKE_AGENT_SLEEP = tostring(opts.sleep)
  end
  if opts.stall ~= nil then
    env.FAKE_AGENT_STALL = tostring(opts.stall)
  end
  local agents_cfg = {
    path = opts.path or bin,
    env = env,
  }
  for key, value in pairs(opts.agents_config or {}) do
    agents_cfg[key] = value
  end
  t.configure(fake, { agents = agents_cfg })
  return fake, require("herdrctl.services.agents"), {
    bin = bin,
    log = log_path,
    out = out_path,
    err = err_path,
  }
end

local function model_ids(models)
  local ids = {}
  for i, model in ipairs(models or {}) do
    ids[i] = model.id
  end
  return ids
end

t.test("agents.models uses configured candidate models and preserves labels", function()
  local fake, agents = setup_models({
    agents = {},
    agents_config = {
      candidates = {
        {
          id = "custom",
          kind = "custom",
          name = "Custom",
          command = "custom-agent-not-installed",
          models = {
            "z/model",
            { id = "provider/model", label = "Pretty Model" },
            "z/model",
          },
        },
      },
    },
  })
  local err, result = t.call(agents.models, { agent_kind = "custom" }, { expect_async = true })
  t.assert_nil(err)
  t.assert_eq(result.source, "configured")
  t.assert_eq(result.available, true)
  t.assert_eq(result.agent_kind, "custom")
  t.assert_eq(result.machine_id, "local")
  t.assert_eq(result.models, {
    { id = "z/model", label = "z/model" },
    { id = "provider/model", label = "Pretty Model" },
  })
  t.assert_eq(#t.read_calls(fake.base .. "/agent.log"), 0)
  t.assert_eq(#fake:calls(), 0)
end)

t.test("agents.models configured models take precedence over a supported CLI source", function()
  local fake, agents = setup_models({
    stdout = "cli/ignored\n",
    agents_config = {
      candidates = {
        { id = "opencode", command = "opencode", models = { "configured/model" } },
      },
    },
  })
  local err, result = t.call(agents.models, { agent_kind = "opencode" })
  t.assert_nil(err)
  t.assert_eq(result.source, "configured")
  t.assert_eq(result.models, { { id = "configured/model", label = "configured/model" } })
  local log = t.read_file(fake.base .. "/agent.log")
  t.assert_eq(log, nil)
end)

t.test("agents.models rejects malformed configured model entries", function()
  local _, agents = setup_models({
    agents = {},
    agents_config = {
      candidates = {
        { id = "bad", command = "bad", models = { { label = "Missing id" } } },
      },
    },
  })
  local err, result = t.call(agents.models, { agent_kind = "bad" })
  t.assert_true(result == nil)
  t.assert_error(err, "invalid_input", "malformed")
  t.assert_eq(err.field, "models")
  t.assert_eq(err.source, "configured")
end)

t.test("agents.models lists OpenCode models locally and deduplicates exact IDs", function()
  local _, agents, paths = setup_models({
    agents = { "opencode" },
    stdout = "openai/gpt-5\nanthropic/claude-sonnet-4\nopenai/gpt-5\n\n",
  })
  local err, result = t.call(agents.models, {
    machine_id = "local",
    agent_kind = "opencode",
  }, { expect_async = true })
  t.assert_nil(err)
  t.assert_eq(result.source, "opencode")
  t.assert_eq(result.available, true)
  t.assert_eq(result.agent_kind, "opencode")
  t.assert_eq(result.machine_id, "local")
  t.assert_eq(result.models, {
    { id = "openai/gpt-5", label = "openai/gpt-5" },
    { id = "anthropic/claude-sonnet-4", label = "anthropic/claude-sonnet-4" },
  })
  t.assert_eq(t.read_calls(paths.log), { { "models" } })
end)

t.test("agents.models lists Codex debug models JSON locally with display labels", function()
  local codex_json = vim.json.encode({
    models = {
      { slug = "gpt-6.3-astra", display_name = "GPT-6.3-Astra" },
      { slug = "gpt-5.5" },
      { slug = "gpt-6.3-astra", display_name = "Duplicate ignored" },
      { slug = "gpt-x", display_name = "" },
    },
  })
  local _, agents, paths = setup_models({
    agents = { "codex" },
    stdout = codex_json,
  })
  local err, result = t.call(agents.models, { agent_kind = "codex" })
  t.assert_nil(err)
  t.assert_eq(result.source, "codex")
  t.assert_eq(result.available, true)
  t.assert_eq(result.models, {
    { id = "gpt-6.3-astra", label = "GPT-6.3-Astra" },
    { id = "gpt-5.5", label = "gpt-5.5" },
    { id = "gpt-x", label = "gpt-x" },
  })
  t.assert_eq(t.read_calls(paths.log), { { "debug", "models", "--bundled" } })
end)

t.test("agents.models lists agy models locally with headers, tabs and dedupe", function()
  local _, agents, paths = setup_models({
    agents = { "agy" },
    stdout = table.concat({
      "Available models:",
      "Gemini Models",
      "\27[1mgemini-4-hydrogen-low\27[0m\tGemini 4 Hydrogen (Low)",
      "claude-sonnet-5-5-max\tClaude Sonnet 5.5 (Max)",
      "Gemini 4 Hydrogen (Low)\tgemini-4-hydrogen-low",
      "Third-Party Models",
      "",
      "gemini-simple-id",
    }, "\n"),
  })
  local err, result = t.call(agents.models, { agent_kind = "agy" })
  t.assert_nil(err)
  t.assert_eq(result.source, "agy")
  t.assert_eq(result.available, true)
  t.assert_eq(result.models, {
    { id = "gemini-4-hydrogen-low", label = "Gemini 4 Hydrogen (Low)" },
    { id = "claude-sonnet-5-5-max", label = "Claude Sonnet 5.5 (Max)" },
    { id = "gemini-simple-id", label = "gemini-simple-id" },
  })
  t.assert_eq(t.read_calls(paths.log), { { "models" } })
end)

t.test("agents.models parses agy JSON fallback shapes", function()
  local _, agents = setup_models({
    agents = { "agy" },
    stdout = vim.json.encode({
      available_models = {
        { modelId = "gemini-4-neon-high", name = "Gemini 4 Neon (High)" },
        "gemini-4-neon-high",
      },
    }),
  })
  local err, result = t.call(agents.models, { agent_kind = "agy" })
  t.assert_nil(err)
  t.assert_eq(result.source, "agy")
  t.assert_eq(result.models, {
    { id = "gemini-4-neon-high", label = "Gemini 4 Neon (High)" },
  })
end)

t.test("agents.models returns an explicit unavailable state for unsupported agents", function()
  local fake, agents = setup_models({ agents = {} })
  local err, result = t.call(agents.models, {
    machine_id = "local",
    agent_kind = "claude",
  }, { expect_async = true })
  t.assert_nil(err)
  t.assert_eq(result.models, {})
  t.assert_eq(result.source, "unavailable")
  t.assert_eq(result.available, false)
  t.assert_eq(result.agent_kind, "claude")
  t.assert_contains(result.reason, "not supported")
  t.assert_eq(#fake:calls(), 0)
end)

t.test("agents.models configured models provide fallback for otherwise unsupported agents", function()
  local _, agents = setup_models({
    agents = {},
    agents_config = {
      candidates = {
        { id = "claude", command = "claude", models = { { id = "claude-sonnet-5-5", label = "Claude Sonnet 5.5" } } },
      },
    },
  })
  local err, result = t.call(agents.models, { agent_kind = "claude" })
  t.assert_nil(err)
  t.assert_eq(result.source, "configured")
  t.assert_eq(result.available, true)
  t.assert_eq(result.models, { { id = "claude-sonnet-5-5", label = "Claude Sonnet 5.5" } })
end)

t.test("agents.models validates input and reports unknown agents", function()
  local _, agents = setup_models({ agents = {} })
  local e1, r1 = t.call(agents.models, { agent_kind = "  " }, { expect_async = true })
  t.assert_true(r1 == nil)
  t.assert_error(e1, "invalid_input", "agent_kind")
  t.assert_eq(e1.field, "agent_kind")

  local e2, r2 = t.call(agents.models, { agent_kind = "ghost" }, { expect_async = true })
  t.assert_true(r2 == nil)
  t.assert_error(e2, "unknown_agent", "ghost")
  t.assert_true(type(e2.available) == "table" and #e2.available > 0)

  local e3, r3 = t.call(agents.models, { agent_kind = "opencode", machine_id = 7 })
  t.assert_true(r3 == nil)
  t.assert_error(e3, "invalid_input", "machine_id")

  local e4, r4 = t.call(agents.models, "not-a-table")
  t.assert_true(r4 == nil)
  t.assert_error(e4, "invalid_input", "table")
end)

t.test("agents.models reports missing local agent CLI as agent_not_installed", function()
  local fake, agents = setup_models({ agents = {}, path = vim.fn.tempname() .. "-empty" })
  local err, result = t.call(agents.models, { agent_kind = "opencode" })
  t.assert_true(result == nil)
  t.assert_error(err, "agent_not_installed", "not installed")
  t.assert_eq(err.machine_id, "local")
  t.assert_eq(err.source, "opencode")
  t.assert_eq(#fake:calls(), 0)
end)

t.test("agents.models rejects malformed Codex JSON and malformed entries", function()
  local fake, agents, paths = setup_models({
    agents = { "codex" },
    stdout = "{ broken json",
  })
  local e1, r1 = t.call(agents.models, { agent_kind = "codex" })
  t.assert_true(r1 == nil)
  t.assert_error(e1, "invalid_output", "invalid JSON")

  t.write_file(paths.out, vim.json.encode({ models = { { display_name = "No slug" } } }))
  local e2, r2 = t.call(agents.models, { agent_kind = "codex" })
  t.assert_true(r2 == nil)
  t.assert_error(e2, "invalid_output", "slug")

  t.write_file(paths.out, vim.json.encode({ models = { { slug = "bad id", display_name = "Bad" } } }))
  local e3, r3 = t.call(agents.models, { agent_kind = "codex" })
  t.assert_true(r3 == nil)
  t.assert_error(e3, "invalid_output", "whitespace")

  t.write_file(paths.out, vim.json.encode({ models = { { slug = "ok", display_name = 123 } } }))
  local e4, r4 = t.call(agents.models, { agent_kind = "codex" })
  t.assert_true(r4 == nil)
  t.assert_error(e4, "invalid_output", "display_name")
  t.assert_eq(#t.read_calls(paths.log), 4)
  t.assert_eq(#fake:calls(), 0)
end)

t.test("agents.models rejects malformed OpenCode and agy entries", function()
  local _, agents, paths = setup_models({
    agents = { "opencode", "agy" },
    stdout = "not a model id\n",
  })
  local e1, r1 = t.call(agents.models, { agent_kind = "opencode" })
  t.assert_true(r1 == nil)
  t.assert_error(e1, "invalid_output", "whitespace")

  t.write_file(paths.out, "just display words only\n")
  local e2, r2 = t.call(agents.models, { agent_kind = "agy" })
  t.assert_true(r2 == nil)
  t.assert_error(e2, "invalid_output", "recognizable model id")

  t.write_file(paths.out, "You are currently not signed in.\n")
  local e3, r3 = t.call(agents.models, { agent_kind = "agy" })
  t.assert_true(r3 == nil)
  t.assert_error(e3, "not_authenticated", "not signed in")
end)

t.test("agents.models returns empty success for empty supported catalogs", function()
  local _, agents, paths = setup_models({
    agents = { "opencode", "codex", "agy" },
    stdout = "",
  })
  local e1, r1 = t.call(agents.models, { agent_kind = "opencode" })
  t.assert_nil(e1)
  t.assert_eq(r1.models, {})
  t.assert_eq(r1.source, "opencode")
  t.assert_eq(r1.available, true)

  t.write_file(paths.out, vim.json.encode({ models = {} }))
  local e2, r2 = t.call(agents.models, { agent_kind = "codex" })
  t.assert_nil(e2)
  t.assert_eq(r2.models, {})
  t.assert_eq(r2.source, "codex")
  t.assert_eq(r2.available, true)

  t.write_file(paths.out, "Available models:\nGemini Models\n")
  local e3, r3 = t.call(agents.models, { agent_kind = "agy" })
  t.assert_nil(e3)
  t.assert_eq(r3.models, {})
  t.assert_eq(r3.source, "agy")
  t.assert_eq(r3.available, true)
end)

t.test("agents.models reports local command failure, timeout and output limit", function()
  local _, agents, paths = setup_models({
    agents = { "opencode" },
    stdout = "",
    stderr = "listing exploded\n",
    exit_code = 2,
  })
  local e1, r1 = t.call(agents.models, { agent_kind = "opencode" })
  t.assert_true(r1 == nil)
  t.assert_error(e1, "agent_models_failed", "listing exploded")
  t.assert_eq(e1.exit_code, 2)
  t.assert_eq(e1.source, "opencode")

  -- Timeout is bounded and reported asynchronously.
  local _, slow_agents = setup_models({
    agents = { "opencode" },
    stdout = "openai/gpt-5\n",
    sleep = 1,
    agents_config = { timeout_ms = 80 },
  })
  local started = vim.uv.hrtime()
  local e2, r2 = t.call(slow_agents.models, { agent_kind = "opencode" })
  local elapsed_ms = (vim.uv.hrtime() - started) / 1e6
  t.assert_true(r2 == nil)
  t.assert_error(e2, "timeout", "timed out")
  t.assert_true(elapsed_ms < 900, "model timeout should return promptly")

  -- Output bound rejects oversized stdout before parsing.
  t.write_file(paths.out, string.rep("openai/gpt-5\n", 40))
  local _, limited_agents = setup_models({
    agents = { "opencode" },
    stdout = string.rep("openai/gpt-5\n", 40),
    agents_config = { models_max_output_bytes = 64 },
  })
  local e3, r3 = t.call(limited_agents.models, { agent_kind = "opencode" })
  t.assert_true(r3 == nil)
  t.assert_error(e3, "output_too_large", "output limit")
end)

t.test("agents.models supports remote machines through hc exec for all sources", function()
  local fake, agents = setup_models({
    agents = {},
    agents_config = { timeout_ms = 5000 },
    fixtures = {
      exec = t.exec_result("openai/gpt-5\nopencode/big-pickle\n"),
    },
  })
  local e1, r1 = t.call(agents.models, {
    machine_id = "prod",
    agent_kind = "opencode",
  }, { expect_async = true })
  t.assert_nil(e1)
  t.assert_eq(r1.source, "opencode")
  t.assert_eq(r1.machine_id, "prod")
  t.assert_eq(model_ids(r1.models), { "openai/gpt-5", "opencode/big-pickle" })
  local calls = fake:calls()
  t.assert_eq(#calls, 1)
  t.assert_eq(calls[1], {
    "exec", "--on", "prod", "--json", "--timeout", "5", "--", "opencode", "models",
  })

  fake:fixture("exec", t.exec_result(vim.json.encode({
    models = { { slug = "gpt-6.3-astra", display_name = "GPT-6.3-Astra" } },
  })))
  fake:clear_log()
  local e2, r2 = t.call(agents.models, {
    machine_id = "prod",
    agent_kind = "codex",
  })
  t.assert_nil(e2)
  t.assert_eq(r2.source, "codex")
  t.assert_eq(r2.models, { { id = "gpt-6.3-astra", label = "GPT-6.3-Astra" } })
  calls = fake:calls()
  t.assert_eq(calls[1], {
    "exec", "--on", "prod", "--json", "--timeout", "5", "--", "codex", "debug", "models", "--bundled",
  })

  fake:fixture("exec", t.exec_result("gemini-4-hydrogen-low\tGemini 4 Hydrogen (Low)\n"))
  fake:clear_log()
  local e3, r3 = t.call(agents.models, {
    machine_id = "prod",
    agent_kind = "agy",
  })
  t.assert_nil(e3)
  t.assert_eq(r3.source, "agy")
  t.assert_eq(r3.models, { { id = "gemini-4-hydrogen-low", label = "Gemini 4 Hydrogen (Low)" } })
  calls = fake:calls()
  t.assert_eq(calls[1], {
    "exec", "--on", "prod", "--json", "--timeout", "5", "--", "agy", "models",
  })
end)

t.test("agents.models normalizes remote hc failures", function()
  local fake, agents = setup_models({
    agents = {},
    fixtures = {
      exec = {
        err = { error = { kind = "needs_login", message = "machine needs login" } },
        code = 1,
      },
    },
  })
  local e1, r1 = t.call(agents.models, { machine_id = "prod", agent_kind = "opencode" })
  t.assert_true(r1 == nil)
  t.assert_error(e1, "needs_login", "interactive SSH login")
  t.assert_contains(e1.interactive.command, "machine login prod")
  t.assert_eq(e1.needs_terminal, true)
  t.assert_eq(e1.source, "opencode")

  fake:fixture("exec", {
    err = { error = { kind = "spawn_failed", message = "spawn failed" } },
    code = 1,
  })
  local e2, r2 = t.call(agents.models, { machine_id = "prod", agent_kind = "opencode" })
  t.assert_true(r2 == nil)
  t.assert_error(e2, "agent_not_installed", "not installed")
  t.assert_eq(e2.machine_id, "prod")

  fake:fixture("exec", t.exec_result("ignored\n", { truncated = true }))
  local e3, r3 = t.call(agents.models, { machine_id = "prod", agent_kind = "opencode" })
  t.assert_true(r3 == nil)
  t.assert_error(e3, "output_too_large", "truncated")

  fake:fixture("exec", t.exec_result("", { code = 1, stderr = "remote failed" }))
  local e4, r4 = t.call(agents.models, { machine_id = "prod", agent_kind = "opencode" })
  t.assert_true(r4 == nil)
  t.assert_error(e4, "agent_models_failed", "remote failed")
  t.assert_eq(e4.exit_code, 1)

  fake:fixture("exec", t.exec_result("", { code = 127, stderr = "sh: opencode: not found" }))
  local e5, r5 = t.call(agents.models, { machine_id = "prod", agent_kind = "opencode" })
  t.assert_true(r5 == nil)
  t.assert_error(e5, "agent_not_installed", "not installed")

  fake:fixture("exec", t.exec_result("", { timed_out = true }))
  local e6, r6 = t.call(agents.models, { machine_id = "prod", agent_kind = "opencode" })
  t.assert_true(r6 == nil)
  t.assert_error(e6, "timeout", "timed out")
end)

t.test("agents.models reports missing hc CLI for remote machines as cli_missing", function()
  local fake = t.new_fake(t.fixtures({}))
  t.configure(fake, {
    agents = {
      hc_path = "/nonexistent/herdr/hc",
      candidates = {
        { id = "opencode", command = "opencode" },
      },
    },
  })
  local agents = require("herdrctl.services.agents")
  local err, result = t.call(agents.models, { machine_id = "prod", agent_kind = "opencode" })
  t.assert_true(result == nil)
  t.assert_error(err, "cli_missing", "not found")
end)

local function call_counted(agents, input, timeout)
  local state = { count = 0, err = nil, result = nil }
  local started = vim.uv.hrtime()
  agents.models(input, function(e, r)
    state.count = state.count + 1
    state.err = e
    state.result = r
  end)
  local ok = vim.wait(timeout or 1000, function() return state.count > 0 end, 5)
  local elapsed_ms = (vim.uv.hrtime() - started) / 1e6
  local function get_count()
    return state.count
  end
  return ok, state.err, state.result, get_count, elapsed_ms
end

t.test("agents.models streams stdout with a hard limit and reports once before timeout", function()
  local _, agents = setup_models({
    agents = { "opencode" },
    stdout = string.rep("openai/gpt-5\n", 8), -- 104 bytes > 64 byte limit
    stall = 5,
    agents_config = { models_max_output_bytes = 64, timeout_ms = 1000 },
  })
  local ok, err, result, get_count, elapsed_ms = call_counted(agents, { agent_kind = "opencode" }, 1500)
  t.assert_true(ok, "stdout overflow callback did not arrive")
  t.assert_true(result == nil)
  t.assert_error(err, "output_too_large", "output limit")
  t.assert_eq(err.max_output_bytes, 64)
  t.assert_true(elapsed_ms < 800, "stdout overflow must be reported before the 1000ms timeout, got " .. tostring(elapsed_ms))
  t.assert_eq(get_count(), 1)
  vim.wait(math.max(150, 1150 - math.floor(elapsed_ms)), function() return false end, 10)
  t.assert_eq(get_count(), 1, "overflow must not trigger a second callback")
end)

t.test("agents.models streams stderr with a hard limit and reports once before timeout", function()
  local _, agents = setup_models({
    agents = { "opencode" },
    stdout = "",
    stderr = string.rep("diagnostic-noise\n", 8), -- > 64 byte limit
    stall = 5,
    agents_config = { models_max_output_bytes = 64, timeout_ms = 1000 },
  })
  local ok, err, result, get_count, elapsed_ms = call_counted(agents, { agent_kind = "opencode" }, 1500)
  t.assert_true(ok, "stderr overflow callback did not arrive")
  t.assert_true(result == nil)
  t.assert_error(err, "output_too_large", "output limit")
  t.assert_eq(err.max_output_bytes, 64)
  t.assert_true(elapsed_ms < 800, "stderr overflow must be reported before the 1000ms timeout, got " .. tostring(elapsed_ms))
  t.assert_eq(get_count(), 1)
  vim.wait(math.max(150, 1150 - math.floor(elapsed_ms)), function() return false end, 10)
  t.assert_eq(get_count(), 1, "stderr overflow must not trigger a second callback")
end)

t.test("agents.models stops a continuously writing child on overflow without a second callback", function()
  local fake = t.new_fake(t.fixtures({}))
  local bin = fake.base .. "/bin"
  vim.fn.mkdir(bin, "p")
  t.write_executable(bin .. "/opencode", [[#!/bin/sh
while :; do
  printf 'openai/continuous-model\n'
done
]])
  local log_path = fake.base .. "/agent.log"
  t.configure(fake, {
    agents = {
      path = bin,
      timeout_ms = 1000,
      models_max_output_bytes = 64,
      env = { FAKE_AGENT_LOG = log_path },
    },
  })
  local agents = require("herdrctl.services.agents")
  local ok, err, result, get_count, elapsed_ms = call_counted(agents, { agent_kind = "opencode" }, 1500)
  t.assert_true(ok, "continuous overflow callback did not arrive")
  t.assert_true(result == nil)
  t.assert_error(err, "output_too_large", "output limit")
  t.assert_true(elapsed_ms < 800, "continuous overflow must be prompt, got " .. tostring(elapsed_ms))
  t.assert_eq(get_count(), 1)
  vim.wait(math.max(150, 1150 - math.floor(elapsed_ms)), function() return false end, 10)
  t.assert_eq(get_count(), 1, "continuous overflow must not trigger a second callback")
end)

t.test("agents.models accepts output exactly at the byte limit", function()
  local stdout = "openai/gpt-5\n"
  local _, agents = setup_models({
    agents = { "opencode" },
    stdout = stdout,
    agents_config = { models_max_output_bytes = #stdout },
  })
  local ok, err, result, get_count = call_counted(agents, { agent_kind = "opencode" }, 1000)
  t.assert_true(ok, "exact-limit callback did not arrive")
  t.assert_nil(err)
  t.assert_eq(get_count(), 1)
  t.assert_eq(result.models, { { id = "openai/gpt-5", label = "openai/gpt-5" } })
  t.assert_eq(result.source, "opencode")
  t.assert_eq(result.available, true)
end)

t.test("agents.models timeout kills the listing and calls back exactly once", function()
  local _, agents = setup_models({
    agents = { "opencode" },
    stdout = "",
    stall = 5,
    agents_config = { timeout_ms = 100 },
  })
  local ok, err, result, get_count, elapsed_ms = call_counted(agents, { agent_kind = "opencode" }, 1500)
  t.assert_true(ok, "timeout callback did not arrive")
  t.assert_true(result == nil)
  t.assert_error(err, "timeout", "timed out")
  t.assert_true(elapsed_ms < 500, "timeout should fire promptly, got " .. tostring(elapsed_ms))
  t.assert_eq(get_count(), 1)
  vim.wait(300, function() return false end, 10)
  t.assert_eq(get_count(), 1, "timeout must not trigger a second callback")
end)

t.test("agents.models counts combined stdout and stderr toward the output limit", function()
  local stdout = string.rep("openai/gpt-5\n", 3) -- 39 bytes, below 64
  local stderr = string.rep("warn\n", 7) -- 35 bytes, below 64
  local _, agents = setup_models({
    agents = { "opencode" },
    stdout = stdout,
    stderr = stderr,
    agents_config = { models_max_output_bytes = 64 },
  })
  t.assert_true(#stdout < 64 and #stderr < 64, "each stream must be below the limit")
  t.assert_true(#stdout + #stderr > 64, "combined streams must exceed the limit")
  local ok, err, result, get_count = call_counted(agents, { agent_kind = "opencode" }, 1000)
  t.assert_true(ok, "combined-limit callback did not arrive")
  t.assert_true(result == nil)
  t.assert_error(err, "output_too_large", "output limit")
  t.assert_eq(err.max_output_bytes, 64)
  t.assert_eq(get_count(), 1)
  vim.wait(100, function() return false end, 10)
  t.assert_eq(get_count(), 1, "combined overflow must call back once")
end)

t.test("call_counted exposes live count after a deliberately delayed second callback", function()
  local stub = {
    models = function(_, cb)
      cb(nil, { models = {}, source = "stub" })
      vim.defer_fn(function()
        cb(nil, { models = {}, source = "stub" })
      end, 60)
    end,
  }
  local ok, err, result, get_count = call_counted(stub, { agent_kind = "stub" }, 300)
  t.assert_true(ok, "stub callback did not arrive")
  t.assert_nil(err)
  t.assert_true(result ~= nil)
  t.assert_eq(get_count(), 1, "first stub callback should be counted")
  vim.wait(150, function() return false end, 10)
  t.assert_eq(get_count(), 2, "live getter must observe the delayed second callback")
end)

t.test("agent catalog builds verified interactive prompt argv for default agents", function()
  local candidates = Catalog.copy_defaults()
  local cases = {
    { id = "codex", prefix = { "codex", "--no-daemon" }, prompt = { "PROMPT" } },
    { id = "claude", prefix = { "claude" }, prompt = { "PROMPT" } },
    { id = "opencode", prefix = { "opencode", "mini" }, prompt = { "--prompt", "PROMPT" } },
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
  local candidates = Catalog.copy_defaults()
  local codex = Catalog.find(candidates, "codex")
  t.assert_eq(Catalog.build_argv(codex), { "codex", "--no-daemon" })
  t.assert_eq(Catalog.build_argv(codex, "gpt-5"), { "codex", "--no-daemon", "--model", "gpt-5" })
  t.assert_eq(Catalog.build_argv(codex, "gpt-5", ""), { "codex", "--no-daemon", "--model", "gpt-5" })
  t.assert_eq(Catalog.build_argv(codex, nil, nil), { "codex", "--no-daemon" })

  local opencode = Catalog.find(candidates, "opencode")
  t.assert_eq(Catalog.build_argv(opencode), { "opencode" })
  t.assert_eq(Catalog.build_argv(opencode, nil, "workflow prompt"), { "opencode", "--prompt", "workflow prompt" })
  t.assert_eq(Catalog.build_argv(opencode, "", "workflow prompt"), { "opencode", "--prompt", "workflow prompt" })
  t.assert_eq(Catalog.build_argv(opencode, "provider/model"), { "opencode", "mini", "--model", "provider/model" })
end)

t.test("agent catalog substitutes model and prompt placeholders literally", function()
  local prompt = "line 1\nline '2' $HOME $(id) 100% %s %1 \"quoted\" \\ end"
  local model = "vendor/model%1%s"
  local codex = Catalog.find(Catalog.copy_defaults(), "codex")
  t.assert_eq(Catalog.build_argv(codex, model, prompt), { "codex", "--no-daemon", "--model", model, prompt })
  local opencode = Catalog.find(Catalog.copy_defaults(), "opencode")
  t.assert_eq(Catalog.build_argv(opencode, model, prompt), {
    "opencode", "mini", "--model", model, "--prompt", prompt,
  })
end)

t.test("agent catalog uses opencode mini for explicit models while preserving custom args", function()
  local candidates = Catalog.copy_defaults()
  local opencode = Catalog.find(candidates, "opencode")
  t.assert_eq(Catalog.build_argv(opencode, "provider/model", "workflow prompt"), {
    "opencode", "mini", "--model", "provider/model", "--prompt", "workflow prompt",
  })
  t.assert_eq(Catalog.build_argv(opencode, nil, "workflow prompt"), {
    "opencode", "--prompt", "workflow prompt",
  })

  local custom_args, err = Catalog.normalize_candidates({
    { id = "opencode", command = "opencode", args = { "--standalone", "--agent", "build" } },
  })
  t.assert_nil(err)
  t.assert_eq(Catalog.build_argv(custom_args[1], "provider/model", "workflow prompt"), {
    "opencode", "mini", "--standalone", "--agent", "build", "--model", "provider/model", "--prompt", "workflow prompt",
  })
  t.assert_eq(Catalog.build_argv(custom_args[1], nil, "workflow prompt"), {
    "opencode", "--standalone", "--agent", "build", "--prompt", "workflow prompt",
  })

  local already_mini, err2 = Catalog.normalize_candidates({
    { id = "opencode", command = "opencode", args = { "mini", "--standalone" } },
  })
  t.assert_nil(err2)
  t.assert_eq(Catalog.build_argv(already_mini[1], "provider/model", "workflow prompt"), {
    "opencode", "mini", "--standalone", "--model", "provider/model", "--prompt", "workflow prompt",
  })

  local mid_args_mini, err3 = Catalog.normalize_candidates({
    { id = "opencode", command = "opencode", args = { "--standalone", "mini", "--agent", "build" } },
  })
  t.assert_nil(err3)
  t.assert_eq(Catalog.build_argv(mid_args_mini[1], "provider/model", "workflow prompt"), {
    "opencode", "--standalone", "mini", "--agent", "build", "--model", "provider/model", "--prompt", "workflow prompt",
  })

  -- Other built-in agents keep their verified interactive argv.
  t.assert_eq(Catalog.build_argv(Catalog.find(candidates, "codex"), "gpt", "prompt"), {
    "codex", "--no-daemon", "--model", "gpt", "prompt",
  })
  t.assert_eq(Catalog.build_argv(Catalog.find(candidates, "claude"), "claude-sonnet", "prompt"), {
    "claude", "--model", "claude-sonnet", "prompt",
  })
  t.assert_eq(Catalog.build_argv(Catalog.find(candidates, "gemini"), "gemini-pro", "prompt"), {
    "gemini", "--model", "gemini-pro", "--prompt-interactive", "prompt",
  })
  t.assert_eq(Catalog.build_argv(Catalog.find(candidates, "agy"), "agy-1", "prompt"), {
    "agy", "--model", "agy-1", "--prompt-interactive", "prompt",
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
  t.assert_eq(Catalog.build_argv(configured_opencode, "vendor/model", "hi"), {
    "/opt/agents/opencode", "mini", "--model", "vendor/model", "--prompt", "hi",
  })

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
