local t = require("tests.backend.support")
local Cli = require("herdrctl.core.cli")

local function call_json(cli, args, opts, timeout)
  local done = false
  local err, result
  cli:json(args, opts or {}, function(e, r)
    done = true
    err = e
    result = r
  end)
  local ok = vim.wait(timeout or 5000, function() return done end, 5)
  t.assert_true(ok, "cli json callback timed out")
  return err, result
end

local function call_exec(cli, args, opts, timeout)
  local done = false
  local err, result
  cli:exec(args, opts or {}, function(e, r)
    done = true
    err = e
    result = r
  end)
  local ok = vim.wait(timeout or 5000, function() return done end, 5)
  t.assert_true(ok, "cli exec callback timed out")
  return err, result
end

local function fake_cli(fixtures, opts)
  local fake = t.new_fake(t.fixtures(fixtures or {}))
  opts = opts or {}
  opts.hc_path = opts.hc_path or fake.hc_path
  opts.env = vim.tbl_extend("force", {
    FAKE_HC_DIR = fake.dir,
    FAKE_HC_LOG = fake.log,
  }, opts.env or {})
  return fake, Cli.new(opts)
end

t.test("cli json succeeds asynchronously and forwards arguments", function()
  local fake, cli = fake_cli({
    machine_ls = { machines = {
      { name = "prod", target = "user@prod", id = "r1", host = "prod", version = "0.1.23", state = "connected" },
    } },
  })
  local err, result = call_json(cli, { "machine", "ls", "--json" })
  t.assert_nil(err)
  t.assert_eq(result.machines[1].name, "prod")
  local calls = fake:calls()
  t.assert_eq(#calls, 1)
  t.assert_eq(calls[1], { "machine", "ls", "--json" })
end)

t.test("cli json calls back asynchronously", function()
  local _, cli = fake_cli({})
  local done = false
  cli:json({ "machine", "ls", "--json" }, function(err)
    done = true
    t.assert_nil(err)
  end)
  t.assert_true(not done, "callback should not run before cli:json returns")
  vim.wait(2000, function() return done end, 5)
  t.assert_true(done, "callback did not run")
end)

t.test("cli normalizes structured hc errors", function()
  local _, cli = fake_cli({
    machine_add = {
      err = { error = { kind = "name_taken", message = "machine name already exists", hint = "choose another name" } },
      code = 1,
    },
  })
  local err, result = call_json(cli, { "machine", "add", "--json", "--name", "prod", "user@prod" })
  t.assert_true(result == nil, "error should not return a result")
  t.assert_error(err, "name_taken", "already exists")
  t.assert_eq(err.hint, "choose another name")
  t.assert_eq(err.exit_code, 1)
  t.assert_eq(err.source, "hc")
end)

t.test("cli rejects malformed JSON with actionable invalid_output", function()
  local _, cli = fake_cli({
    server_status = { raw = "this is not json" },
  })
  local err, result = call_json(cli, { "server", "status", "--json" })
  t.assert_true(result == nil, "malformed output should not produce a result")
  t.assert_error(err, "invalid_output", "malformed JSON")
  t.assert_true(type(err.hint) == "string" and err.hint ~= "", "invalid_output should include a hint")
end)

t.test("cli rejects empty JSON output with invalid_output", function()
  local _, cli = fake_cli({
    machine_ls = { empty = true },
  })
  local err, result = call_json(cli, { "machine", "ls", "--json" })
  t.assert_true(result == nil, "empty output should not produce a result")
  t.assert_error(err, "invalid_output", "no output")
end)

t.test("cli reports missing executable as actionable cli_missing", function()
  local cli = Cli.new({ hc_path = "/nonexistent/herdr/bin/hc-does-not-exist" })
  local err, result = call_exec(cli, { "ls", "--json" })
  t.assert_true(result == nil, "missing hc should not produce a result")
  t.assert_error(err, "cli_missing", "not found")
  t.assert_contains(err.message, "hc-does-not-exist")
  t.assert_contains(err.hint, "PATH")
end)

t.test("cli timeout returns normalized timeout error", function()
  local fake = t.new_fake({})
  local script = fake:script("slow_hc.sh", "sleep 2")
  local cli = Cli.new({ hc_path = script, timeout_ms = 60 })
  local started = vim.uv.hrtime()
  local err, result = call_exec(cli, { "ls" }, {}, 3000)
  local elapsed_ms = (vim.uv.hrtime() - started) / 1e6
  t.assert_true(result == nil, "timeout should not produce a result")
  t.assert_error(err, "timeout", "timed out")
  t.assert_true(elapsed_ms < 1800, "timeout should not wait for the slow process to finish")
end)

t.test("cli maps non-JSON nonzero exits to hc_failed", function()
  local _, cli = fake_cli({
    machine_ls = { err = "ssh exploded", code = 3 },
  })
  local err, result = call_json(cli, { "machine", "ls", "--json" })
  t.assert_true(result == nil)
  t.assert_error(err, "hc_failed", "ssh exploded")
  t.assert_eq(err.exit_code, 3)
  t.assert_contains(err.message, "exit code 3")
end)

t.test("cli exec returns stdout and stderr on success", function()
  local fake, cli = fake_cli({})
  local err, out = call_exec(cli, { "machine", "ls", "--json" })
  t.assert_nil(err)
  t.assert_eq(out.code, 0)
  t.assert_contains(out.stdout, "\"machines\"")
  t.assert_eq(out.stderr, "")
  t.assert_eq(#fake:calls(), 1)
end)
