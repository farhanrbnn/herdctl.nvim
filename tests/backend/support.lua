-- Minimal backend test harness using only Neovim/LuaJIT native APIs.

local M = {}

local source = debug.getinfo(1, "S").source:sub(2)
M.root = vim.fn.fnamemodify(source, ":p:h:h:h")

local paths = {
  M.root .. "/?.lua",
  M.root .. "/lua/?.lua",
  M.root .. "/lua/?/init.lua",
}
local existing = package.path or ""
package.path = table.concat(paths, ";") .. ";" .. existing

M.queue = {}

function M.test(name, fn)
  M.queue[#M.queue + 1] = { name = name, fn = fn }
end

function M.write_file(path, text)
  local file, err = io.open(path, "wb")
  if not file then
    error("failed to open " .. tostring(path) .. " for writing: " .. tostring(err), 2)
  end
  file:write(text)
  file:close()
end

function M.read_file(path)
  local file = io.open(path, "rb")
  if not file then
    return nil
  end
  local content = file:read("*a")
  file:close()
  return content
end

function M.write_executable(path, text)
  M.write_file(path, text)
  vim.uv.fs_chmod(path, 493) -- 0755
  return path
end

function M.git(cwd, args)
  local argv = { "git", "-C", cwd }
  for _, value in ipairs(args or {}) do
    argv[#argv + 1] = tostring(value)
  end
  local output = vim.fn.system(argv)
  if vim.v.shell_error ~= 0 then
    error("git failed (" .. tostring(vim.v.shell_error) .. "): " .. table.concat(argv, " ") .. "\n" .. tostring(output), 2)
  end
  return output
end

function M.init_git_repo(path)
  vim.fn.mkdir(path, "p")
  M.git(path, { "init", "-q" })
  M.git(path, { "config", "user.email", "test@example.com" })
  M.git(path, { "config", "user.name", "Test User" })
  M.git(path, { "config", "commit.gpgsign", "false" })
  M.write_file(path .. "/README.md", "test\n")
  M.git(path, { "add", "README.md" })
  M.git(path, { "commit", "-q", "--no-verify", "-m", "init" })
  return path
end

-- Shared helper for fake hc exec_cmd.sh wrappers in remote tests: executes
-- the fixed remote command locally and emits an hc ExecResult JSON fixture.
function M.exec_wrapper_script()
  return [[while [ $# -gt 0 ]; do
  if [ "$1" = "--" ]; then
    shift
    break
  fi
  shift
done
out=$(mktemp)
err=$(mktemp)
"$@" >"$out" 2>"$err"
code=$?
b64out=$(base64 <"$out" | tr -d '\r\n')
b64err=$(base64 <"$err" | tr -d '\r\n')
rm -f "$out" "$err"
printf '{"code":%d,"ms":1,"signal":null,"stdout":"%s","stderr":"%s","timed_out":false,"truncated":false}\n' "$code" "$b64out" "$b64err"
exit 0]]
end

-- Parse fake executable logs: each CALL line holds tab-separated argv entries.
function M.read_calls(path)
  local content = M.read_file(path)
  local calls = {}
  if not content then
    return calls
  end
  for line in content:gmatch("[^\n]+") do
    if line ~= "" then
      local args = {}
      local first = true
      for part in line:gmatch("[^\t]+") do
        if first then
          first = false
        else
          args[#args + 1] = part
        end
      end
      calls[#calls + 1] = args
    end
  end
  return calls
end

-- Build an isolated hc exec ExecResult fixture.
function M.exec_result(stdout_text, opts)
  opts = opts or {}
  return {
    code = opts.code ~= nil and opts.code or 0,
    ms = opts.ms or 10,
    signal = opts.signal ~= nil and opts.signal or vim.NIL,
    stderr = opts.stderr_b64 ~= nil and opts.stderr_b64 or M.b64(opts.stderr or ""),
    stdout = opts.stdout_b64 ~= nil and opts.stdout_b64 or M.b64(stdout_text or ""),
    timed_out = opts.timed_out == true,
    truncated = opts.truncated == true,
  }
end

function M.assert_true(value, message)
  if not value then
    error(message or "expected a truthy value", 2)
  end
end

function M.assert_eq(actual, expected, message)
  if not vim.deep_equal(actual, expected) then
    error(string.format("%s\n  expected: %s\n  actual:   %s",
      message or "values are not equal", vim.inspect(expected), vim.inspect(actual)), 2)
  end
end

function M.assert_contains(text, needle, message)
  if type(text) ~= "string" or not text:find(needle, 1, true) then
    error(string.format("%s\n  expected to contain: %s\n  actual: %s",
      message or "missing substring", vim.inspect(needle), vim.inspect(text)), 2)
  end
end

function M.assert_nil(err, context)
  if err ~= nil then
    error(string.format("%s expected no error, got: %s", context or "operation", vim.inspect(err)), 2)
  end
end

function M.assert_error(err, kind, pattern, context)
  if type(err) ~= "table" then
    error(string.format("%s expected error table, got: %s", context or "operation", vim.inspect(err)), 2)
  end
  M.assert_true(type(err.kind) == "string" and err.kind ~= "", "error.kind must be a non-empty string")
  M.assert_true(type(err.message) == "string" and err.message ~= "", "error.message must be a non-empty string")
  if kind ~= nil then
    M.assert_eq(err.kind, kind, (context or "error") .. " kind")
  end
  if pattern ~= nil then
    local haystack = table.concat({ err.message or "", err.hint or "" }, " ")
    M.assert_true(haystack:lower():find(pattern:lower(), 1, true) ~= nil,
      string.format("%s error should mention %s, got: %s", context or "error", vim.inspect(pattern), vim.inspect(err)))
  end
end

-- Call an async service method and wait for its callback.
-- Returns err, result. `opts` may include timeout (ms) and immediate_ref.
function M.call(fn, input, opts)
  opts = type(opts) == "table" and opts or {}
  local done = false
  local err, result
  fn(input, function(e, r)
    done = true
    err = e
    result = r
  end)
  if opts.expect_async and done then
    error("callback was invoked synchronously; expected async delivery", 2)
  end
  local waited = vim.wait(opts.timeout or 5000, function() return done end, 5)
  if not waited or not done then
    error("timed out waiting for async callback", 2)
  end
  return err, result
end

function M.call_no_input(fn, opts)
  opts = type(opts) == "table" and opts or {}
  local done = false
  local err, result
  fn(function(e, r)
    done = true
    err = e
    result = r
  end)
  local waited = vim.wait(opts.timeout or 5000, function() return done end, 5)
  if not waited or not done then
    error("timed out waiting for async callback", 2)
  end
  return err, result
end

----------------------------------------------------------------------------
-- Fake hc setup
----------------------------------------------------------------------------

local Fake = {}
Fake.__index = Fake

function M.new_fake(initial)
  local base = vim.fn.tempname()
  vim.fn.mkdir(base .. "/fx", "p")
  vim.fn.mkdir(base .. "/data", "p")
  local fake = setmetatable({
    base = base,
    dir = base .. "/fx",
    data_dir = base .. "/data",
    log = base .. "/hc.log",
    hc_path = M.root .. "/tests/backend/fake_hc.sh",
    gh_log = base .. "/gh.log",
    gh_path = M.root .. "/tests/backend/fake_gh.sh",
  }, Fake)
  if type(initial) == "table" then
    for name, value in pairs(initial) do
      fake:fixture(name, value)
    end
  end
  return fake
end

function Fake:fixture(name, value)
  self:remove(name)
  local base = self.dir .. "/" .. name
  local is_wrapper = type(value) == "table" and (
    value.json ~= nil or value.raw ~= nil or value.err ~= nil or value.empty ~= nil
    or (value.code ~= nil and vim.tbl_count(value) == 1)
  )
  if is_wrapper then
    if value.raw ~= nil then
      M.write_file(base .. ".json", tostring(value.raw))
    elseif value.json ~= nil then
      if type(value.json) == "string" then
        M.write_file(base .. ".json", value.json)
      else
        M.write_file(base .. ".json", vim.json.encode(value.json))
      end
    end
    if value.err ~= nil then
      local err_text = value.err
      if type(err_text) == "table" then
        err_text = vim.json.encode(err_text)
      end
      M.write_file(base .. ".err", tostring(err_text))
    end
    if value.code ~= nil then
      M.write_file(base .. ".code", tostring(value.code))
    end
    if value.empty == true then
      M.write_file(base .. ".json", "")
    end
  else
    M.write_file(base .. ".json", vim.json.encode(value))
  end
end

function Fake:remove(name)
  for _, suffix in ipairs({ ".json", ".err", ".code" }) do
    pcall(vim.uv.fs_unlink, self.dir .. "/" .. name .. suffix)
  end
end

function Fake:script(filename, body)
  local path = self.dir .. "/" .. filename
  M.write_file(path, "#!/bin/sh\n" .. body .. "\n")
  vim.uv.fs_chmod(path, 493) -- 0755
  return path
end

local function split_tabs(line)
  local parts = {}
  local start = 1
  while true do
    local index = line:find("\t", start, true)
    if not index then
      parts[#parts + 1] = line:sub(start)
      break
    end
    parts[#parts + 1] = line:sub(start, index - 1)
    start = index + 1
  end
  return parts
end

-- Fake CLI logs write each argv entry as a tab-separated base64 token so
-- multiline arguments (such as startup workflow prompts) round-trip exactly.
local function decode_calls(content)
  local calls = {}
  if not content then
    return calls
  end
  for line in content:gmatch("[^\n]+") do
    if line ~= "" then
      local parts = split_tabs(line)
      if parts[1] == "CALL" then
        local args = {}
        for index = 2, #parts do
          local encoded = parts[index]
          local value = ""
          if encoded ~= "" then
            local ok, decoded = pcall(vim.base64.decode, encoded)
            value = ok and type(decoded) == "string" and decoded or encoded
          end
          args[#args + 1] = value
        end
        calls[#calls + 1] = args
      end
    end
  end
  return calls
end

function Fake:calls()
  return decode_calls(M.read_file(self.log))
end

function Fake:gh_calls()
  return decode_calls(M.read_file(self.gh_log))
end

function Fake:clear_log()
  pcall(vim.uv.fs_unlink, self.log)
  pcall(vim.uv.fs_unlink, self.gh_log)
end

function M.configure(fake, overrides)
  overrides = overrides or {}
  local common = {
    hc_path = fake.hc_path,
    env = {
      FAKE_HC_DIR = fake.dir,
      FAKE_HC_LOG = fake.log,
      FAKE_GH_DIR = fake.dir,
      FAKE_GH_LOG = fake.gh_log,
    },
    data_dir = fake.data_dir,
    timeout_ms = 4000,
    gh_path = fake.gh_path,
  }
  local function merged(extra)
    local cfg = {}
    for k, v in pairs(common) do
      cfg[k] = v
    end
    if type(extra) == "table" then
      for k, v in pairs(extra) do
        if k == "env" and type(v) == "table" then
          local env = {}
          for ek, ev in pairs(common.env) do
            env[ek] = ev
          end
          for ek, ev in pairs(v) do
            env[ek] = ev
          end
          cfg.env = env
        else
          cfg[k] = v
        end
      end
    end
    return cfg
  end
  require("herdrctl.services.machines").configure(merged(overrides.machines))
  require("herdrctl.services.agents").configure(merged(overrides.agents))
  require("herdrctl.services.projects").configure(merged(overrides.projects))
  require("herdrctl.services.sessions").configure(merged(overrides.sessions))
  require("herdrctl.services.inbox").configure(merged(overrides.inbox))
  require("herdrctl.services.dashboard").configure(merged(overrides.dashboard))
  require("herdrctl.services.pulls").configure(merged(overrides.pulls))
end

function M.default_fixtures()
  return {
    server_status = {
      core = { id = "local-core-id", name = "test-host" },
      version = "0.1.23",
      pid = 4321,
      live = 1,
      finished = 0,
      uptime_ms = 12345,
      keeps_running_after_logout = true,
      logout_linger_user = "tester",
    },
    machine_ls = { machines = {} },
    ls = { hidden_finished = 0, machines = {}, terminals = {} },
    ls_manager = { hidden_finished = 0, machines = {}, terminals = {} },
    ls_worker = { hidden_finished = 0, machines = {}, terminals = {} },
    send = { ok = true },
    gh_pr_list = { raw = "[]" },
    gh_pr_view = { raw = "{}" },
  }
end

-- Shallow fixture override: extra top-level entries replace defaults wholesale.
function M.fixtures(extra)
  local out = vim.tbl_extend("force", {}, M.default_fixtures())
  if type(extra) == "table" then
    for k, v in pairs(extra) do
      out[k] = v
    end
  end
  return out
end

-- Base64 helper for hc exec fixtures.
function M.b64(text)
  return vim.base64.encode(text)
end

-- Run all queued tests in a file and return pass/fail counts.
function M.run_file(path)
  local chunk, load_err = loadfile(path)
  if not chunk then
    io.stdout:write("not ok - load " .. path .. "\n" .. tostring(load_err) .. "\n")
    return 0, 1
  end
  M.queue = {}
  local ok, err = xpcall(chunk, debug.traceback)
  if not ok then
    io.stdout:write("not ok - load " .. path .. "\n" .. tostring(err) .. "\n")
    M.queue = {}
    return 0, 1
  end
  local passed, failed = 0, 0
  for _, case in ipairs(M.queue) do
    local case_ok, case_err = xpcall(case.fn, debug.traceback)
    if case_ok then
      passed = passed + 1
      io.stdout:write("ok - " .. path:match("([^/]+)$") .. " :: " .. case.name .. "\n")
    else
      failed = failed + 1
      io.stdout:write("not ok - " .. path:match("([^/]+)$") .. " :: " .. case.name .. "\n")
      io.stdout:write("  " .. tostring(case_err):gsub("\n", "\n  ") .. "\n")
    end
  end
  M.queue = {}
  return passed, failed
end

return M
