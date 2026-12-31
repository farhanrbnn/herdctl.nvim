-- Asynchronous adapter for the `hc` CLI built on Neovim's native vim.system.
-- Never blocks Neovim; normalizes missing binaries, timeouts, structured hc
-- errors and malformed JSON output into { kind, message, ... } errors.

local E = require("herdrctl.core.errors")
local json = require("herdrctl.core.json")
local U = require("herdrctl.core.util")

local M = {}
local Cli = {}
Cli.__index = Cli

local unpack = table.unpack or unpack

local function args_summary(args)
  local parts = {}
  for _, arg in ipairs(args) do
    parts[#parts + 1] = tostring(arg)
  end
  local text = table.concat(parts, " ")
  if #text > 160 then
    text = text:sub(1, 157) .. "..."
  end
  return text
end

local function command_prefix(hc_path)
  if type(hc_path) == "table" then
    local out = {}
    for i, value in ipairs(hc_path) do
      out[i] = tostring(value)
    end
    return out
  end
  return { tostring(hc_path or "hc") }
end

function M.new(opts)
  opts = opts or {}
  local self = setmetatable({}, Cli)
  self.hc_path = opts.hc_path or os.getenv("HERDRCTL_HC_PATH") or "hc"
  self.default_timeout_ms = opts.timeout_ms or 30000
  self.env = opts.env
  self.cwd = opts.cwd
  return self
end

function Cli:configure(opts)
  opts = opts or {}
  self.hc_path = opts.hc_path or os.getenv("HERDRCTL_HC_PATH") or "hc"
  self.default_timeout_ms = opts.timeout_ms or 30000
  self.env = opts.env
  self.cwd = opts.cwd
  return self
end

-- Full argv including the configured hc executable, useful for interactive
-- commands surfaced to the UI.
function Cli:command(args)
  local argv = command_prefix(self.hc_path)
  for _, arg in ipairs(args or {}) do
    argv[#argv + 1] = tostring(arg)
  end
  return argv
end

function Cli:command_string(args)
  return U.command_string(self:command(args))
end

function Cli:_failure_from_exit(args, out)
  local parsed = E.parse_hc_error(out.stderr or "")
  if parsed then
    local kind = parsed.kind or "hc_failed"
    local message = parsed.message or ("hc " .. args_summary(args) .. " failed")
    return E.new(kind, message, {
      hint = parsed.hint,
      exit_code = out.code,
      signal = out.signal,
      stderr = out.stderr,
      source = "hc",
      command = args,
    })
  end
  local stderr = U.trim(out.stderr) or ""
  local message = string.format("hc %s failed with exit code %s", args_summary(args), tostring(out.code))
  if stderr ~= "" then
    if #stderr > 800 then
      stderr = stderr:sub(1, 797) .. "..."
    end
    message = message .. ": " .. stderr
  end
  return E.new("hc_failed", message, {
    exit_code = out.code,
    signal = out.signal,
    stderr = out.stderr,
    stdout = out.stdout,
    source = "hc",
    command = args,
  })
end

-- Execute hc asynchronously. opts: timeout_ms, cwd, env.
-- Calls back with (err, { code=0, signal=..., stdout=..., stderr=... }).
function Cli:exec(args, opts, cb)
  if type(opts) == "function" then
    cb, opts = opts, {}
  end
  opts = type(opts) == "table" and opts or {}
  local function fail(err)
    U.deliver(cb, err, nil)
  end

  if type(args) ~= "table" then
    fail(E.new("invalid_input", "hc command arguments must be a list"))
    return
  end
  local argv = self:command(args)
  if type(argv[1]) ~= "string" or argv[1] == "" then
    fail(E.new("cli_missing", "No hc executable is configured.", {
      hint = "Install Herdr Core so `hc` is on PATH, or configure hc_path.",
    }))
    return
  end
  if vim.fn.executable(argv[1]) ~= 1 then
    fail(E.new("cli_missing", string.format("Herdr CLI executable '%s' was not found or is not executable.", argv[1]), {
      hint = "Install Herdr Core so `hc` is on PATH, or configure the hc_path option.",
      executable = argv[1],
    }))
    return
  end

  local timeout_ms = opts.timeout_ms or opts.timeout or self.default_timeout_ms
  local system_opts = { text = true }
  local cwd = opts.cwd or self.cwd
  if cwd then
    system_opts.cwd = cwd
  end
  local env = {}
  if type(self.env) == "table" then
    for k, v in pairs(self.env) do
      env[k] = v
    end
  end
  if type(opts.env) == "table" then
    for k, v in pairs(opts.env) do
      env[k] = v
    end
  end
  if next(env) ~= nil then
    system_opts.env = env
  end

  local done = false
  local timed_out = false
  local proc
  local timer
  local timeout_error = E.new("timeout", string.format("hc %s timed out after %s ms", args_summary(args), tostring(timeout_ms)), {
    hint = "The Herdr command did not finish in time; retry or check the machine connection.",
    command = args,
    timeout_ms = timeout_ms,
  })

  local function finish(err, result)
    if done then
      return
    end
    done = true
    if timer then
      pcall(timer.stop, timer)
      pcall(timer.close, timer)
      timer = nil
    end
    U.deliver(cb, err, result)
  end

  local ok, spawn_result = pcall(vim.system, argv, system_opts, function(out)
    if timed_out then
      finish(timeout_error, nil)
      return
    end
    out = out or {}
    if out.code ~= 0 then
      finish(self:_failure_from_exit(args, out), nil)
      return
    end
    finish(nil, {
      code = out.code or 0,
      signal = out.signal,
      stdout = out.stdout or "",
      stderr = out.stderr or "",
    })
  end)
  if not ok then
    local spawn_error = tostring(spawn_result)
    local kind = spawn_error:find("ENOENT", 1, true) and "cli_missing" or "hc_failed"
    finish(E.new(kind, string.format("Failed to start hc: %s", spawn_error), {
      hint = kind == "cli_missing" and "Install Herdr Core so `hc` is on PATH, or configure the hc_path option." or nil,
      executable = argv[1],
    }), nil)
    return
  end
  proc = spawn_result

  if type(timeout_ms) == "number" and timeout_ms > 0 then
    timer = vim.uv.new_timer()
    if timer then
      timer:start(timeout_ms, 0, vim.schedule_wrap(function()
        if done then
          return
        end
        timed_out = true
        if proc and proc.kill then
          pcall(proc.kill, proc, "sigterm")
        end
        vim.defer_fn(function()
          if done then
            return
          end
          if proc and proc.kill then
            pcall(proc.kill, proc, "sigkill")
          end
          vim.defer_fn(function()
            if not done then
              finish(timeout_error, nil)
            end
          end, 100)
        end, 100)
      end))
    end
  end
end

-- Execute hc expecting JSON on stdout.
-- Calls back with (err, decoded_value).
function Cli:json(args, opts, cb)
  if type(opts) == "function" then
    cb, opts = opts, {}
  end
  opts = type(opts) == "table" and opts or {}
  self:exec(args, opts, function(err, out)
    if err then
      if type(cb) == "function" then
        cb(err, nil)
      end
      return
    end
    local stdout = out and out.stdout or ""
    if U.trim(stdout) == "" then
      if type(cb) == "function" then
        cb(E.new("invalid_output", string.format("hc %s returned no output where JSON was expected.", args_summary(args)), {
          hint = "Check that the installed hc version supports --json for this command.",
          command = args,
          stderr = out and out.stderr or nil,
        }), nil)
      end
      return
    end
    local value, decode_err = json.decode(stdout)
    if value == nil then
      if type(cb) == "function" then
        local preview = U.trim(stdout) or ""
        if #preview > 300 then
          preview = preview:sub(1, 297) .. "..."
        end
        cb(E.new("invalid_output", string.format("hc %s returned malformed JSON: %s", args_summary(args), tostring(decode_err)), {
          hint = "Check the hc installation or CLI output format.",
          command = args,
          output_preview = preview,
        }), nil)
      end
      return
    end
    if type(cb) == "function" then
      cb(nil, value)
    end
  end)
end

return M
