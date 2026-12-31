local h = require("harness")
local fixtures = require("fixtures")
local test = h.test

test("loading state and backend errors render in explorer and notify", function()
  local services, state, calls = fixtures.make()
  local original_list = services.machines.list
  local pending_cb = nil
  services.machines.list = function(_, cb)
    pending_cb = cb
  end
  h.setup(services, {
    auto_open = false,
    notify_errors = true,
    auto_insert_terminal = false,
  })
  local captured = h.capture_notify()
  vim.cmd("Herdr /tmp/herdr-demo")
  local workspace = require("herdrctl.ui.workspace")
  h.wait_for(1000, function()
    local ws = workspace.get_state()
    return ws ~= nil and ws.loading.machines == true and pending_cb ~= nil
  end, "machines request pending")
  local ws = workspace.get_state()
  h.assert_contains(h.explorer_text(ws), "Status: Loading machines...")

  pending_cb({
    kind = "hc_missing",
    message = "hc executable not found",
    hint = "Install hc and retry",
  }, nil)
  h.wait_for(2000, function()
    local current = workspace.get_state()
    return current ~= nil and current.loading.machines == false
      and current.last_error ~= nil
      and current.last_error.kind == "hc_missing"
      and not current.loading.projects
      and not current.loading.workers
  end, "machines error displayed")
  ws = workspace.get_state()
  h.assert_equals(ws.status.kind, "error")
  h.assert_equals(ws.status.message, "hc_missing: hc executable not found")
  local text = h.explorer_text(ws)
  h.assert_contains(text, "Error [hc_missing]: hc executable not found")
  h.assert_contains(text, "Hint: Install hc and retry")
  h.assert_equals(#captured, 1)
  h.assert_equals(captured[1].level, vim.log.levels.ERROR)
  h.assert_contains(captured[1].message, "machines.list")
  h.assert_contains(captured[1].message, "[hc_missing] hc executable not found")
  h.assert_contains(captured[1].message, "Hint: Install hc and retry")
  h.assert_true(workspace.is_open(), "workspace stays open and responsive after an error")

  services.machines.list = original_list
  workspace.refresh()
  h.wait_for(2500, function()
    local current = workspace.get_state()
    return current ~= nil and current.last_error == nil
      and current.status.kind == "success"
      and not current.loading.machines
      and not current.loading.projects
      and not current.loading.workers
      and not current.loading.sessions
      and #current.machines == 2
  end, "refresh recovers from error")
  ws = workspace.get_state()
  h.assert_equals(ws.status.message, "Workspace refreshed")
  h.assert_contains(h.explorer_text(ws), "Local  (local)")
  h.assert_equals(#captured, 1)
end)

test("missing backend service produces actionable backend_unavailable errors", function()
  local services = {
    machines = false,
    agents = false,
    projects = false,
    sessions = false,
  }
  h.setup(services, { auto_open = false, notify_errors = false })
  vim.cmd("Herdr /tmp/herdr-demo")
  local workspace = require("herdrctl.ui.workspace")
  h.wait_for(2000, function()
    local ws = workspace.get_state()
    return ws ~= nil and not ws.loading.machines and not ws.loading.projects
      and not ws.loading.workers and not ws.loading.sessions
      and ws.last_error ~= nil
  end, "backend_unavailable error displayed")
  local ws = workspace.get_state()
  h.assert_equals(ws.last_error.kind, "backend_unavailable")
  h.assert_contains(ws.last_error.message, "Backend service '")
  h.assert_contains(ws.last_error.message, "is not available")
  h.assert_equals(ws.status.kind, "error")
  local text = h.explorer_text(ws)
  h.assert_contains(text, "Error [backend_unavailable]:")
  h.assert_contains(text, "is not available")
  h.assert_true(workspace.is_open())
  vim.cmd("HerdrClose")
  h.assert_false(workspace.is_open())
end)

test("backend.call normalizes errors, preserves extras, and delivers once", function()
  local backend = require("herdrctl.ui.backend")
  h.assert_equals(backend.normalize_error(nil), nil)
  local from_string = backend.normalize_error("plain failure")
  h.assert_equals(from_string.kind, "error")
  h.assert_equals(from_string.message, "plain failure")
  local from_table = backend.normalize_error({
    kind = "needs_login",
    message = "auth needed",
    hint = "run hc machine login",
    interactive = { command = "hc machine login prod" },
  })
  h.assert_equals(from_table.kind, "needs_login")
  h.assert_equals(from_table.message, "auth needed")
  h.assert_equals(from_table.hint, "run hc machine login")
  h.assert_equals(from_table.interactive.command, "hc machine login prod")
  local from_code = backend.normalize_error({ code = "timeout", msg = "timed out" })
  h.assert_equals(from_code.kind, "timeout")
  h.assert_equals(from_code.message, "timed out")
  local number_error = backend.normalize_error(42)
  h.assert_equals(number_error.kind, "error")
  h.assert_equals(number_error.message, "42")

  local seen = {}
  local input_seen = nil
  require("herdrctl.config").setup({
    auto_open = false,
    services = {
      machines = {
        list = function(input, cb)
          input_seen = input
          cb(nil, { ok = true })
        end,
        status = function(_, cb)
          cb("sync failure", nil)
        end,
        add = function(_, cb)
          cb({ kind = "invalid_input", message = "bad label", field = "label" }, nil)
          cb(nil, { ignored = true })
        end,
      },
      projects = {
        list = function(_, cb)
          cb({ kind = "boom", message = "cannot list", hint = "retry" }, nil)
        end,
        workers = function()
          error("unexpected failure")
        end,
      },
      sessions = {},
      agents = {},
    },
  })

  backend.call("machines", "list", function(err, result)
    table.insert(seen, { name = "sync_success", err = err, result = result })
  end)
  h.wait_for(500, function() return #seen == 1 end, "sync success callback")
  h.assert_equals(seen[1].err, nil)
  h.assert_equals(seen[1].result, { ok = true })
  h.assert_equals(input_seen, {})

  backend.call("machines", "status", {}, function(err, result)
    table.insert(seen, { name = "string_error", err = err, result = result })
  end)
  h.wait_for(500, function() return #seen == 2 end, "string error callback")
  h.assert_equals(seen[2].err.kind, "error")
  h.assert_equals(seen[2].err.message, "sync failure")
  h.assert_equals(seen[2].result, nil)

  backend.call("machines", "add", {}, function(err, result)
    table.insert(seen, { name = "once", err = err, result = result })
  end)
  h.wait_pending(80)
  h.assert_equals(#seen, 3, "callback must fire only once")
  h.assert_equals(seen[3].err.kind, "invalid_input")
  h.assert_equals(seen[3].err.message, "bad label")
  h.assert_equals(seen[3].err.field, "label")

  backend.call("projects", "list", {}, function(err, result)
    table.insert(seen, { name = "table_error", err = err, result = result })
  end)
  h.wait_for(500, function() return #seen == 4 end, "table error callback")
  h.assert_equals(seen[4].err.kind, "boom")
  h.assert_equals(seen[4].err.hint, "retry")

  backend.call("projects", "workers", {}, function(err, result)
    table.insert(seen, { name = "thrown", err = err, result = result })
  end)
  h.wait_for(500, function() return #seen == 5 end, "thrown error callback")
  h.assert_equals(seen[5].err.kind, "backend_error")
  h.assert_contains(seen[5].err.message, "projects.workers")

  backend.call("projects", "missing_method", {}, function(err, result)
    table.insert(seen, { name = "missing_method", err = err, result = result })
  end)
  h.wait_for(500, function() return #seen == 6 end, "missing method callback")
  h.assert_equals(seen[6].err.kind, "backend_unavailable")
  h.assert_contains(seen[6].err.message, "does not implement")

  backend.call("sessions", "list", {}, function(err, result)
    table.insert(seen, { name = "missing_service", err = err, result = result })
  end)
  h.wait_for(500, function() return #seen == 7 end, "missing service callback")
  h.assert_equals(seen[7].err.kind, "backend_unavailable")
  h.assert_contains(seen[7].err.message, "sessions")
end)
