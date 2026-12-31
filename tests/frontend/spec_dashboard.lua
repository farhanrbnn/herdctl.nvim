local h = require("harness")
local fixtures = require("fixtures")
local api = vim.api
local test = h.test

local function dialog_lines(ws)
  if not ws or not ws.dialog or not api.nvim_buf_is_valid(ws.dialog.buf) then
    return ""
  end
  return table.concat(api.nvim_buf_get_lines(ws.dialog.buf, 0, -1, false), "\n")
end

local function wait_dashboard(ws, opts)
  opts = opts or {}
  h.wait_for(opts.timeout or 2000, function()
    local current = require("herdrctl.ui.workspace").get_state()
    if current ~= ws or current.dialog == nil or current.dialog.feature ~= "dashboard" then
      return false
    end
    local state = current.dialog.dashboard
    if opts.ready and (state.loading or state.error or not state.data
        or state.data.state ~= "ready") then
      return false
    end
    if opts.error and state.error == nil then
      return false
    end
    if opts.state and (state.loading or not state.data or state.data.state ~= opts.state) then
      return false
    end
    return true
  end, opts.message or "dashboard state")
  return ws.dialog
end

local function wait_dialog_closed(ws)
  h.wait_for(1000, function()
    local current = require("herdrctl.ui.workspace").get_state()
    return current ~= nil and current.dialog == nil
  end, "dialog closes")
end

test("Dashboard top entry shows manager, counts, roles, models and statuses; attach uses live addresses without duplicates", function()
  local services, state, calls = fixtures.make()
  table.insert(state.sessions, {
    id = "t-worker-2",
    address = "t-worker-2",
    name = "worker-2",
    title = "worker-2",
    kind = "worker",
    role = "worker",
    worker_role = "frontend",
    agent_kind = "opencode",
    agent = "opencode",
    model = "deepseek",
    status = "blocked",
    project_id = "p-demo",
    machine_id = "local",
    persistent = true,
    labels = {
      ["herdr.project"] = "p-demo",
      ["herdr.role"] = "worker",
      ["herdr.worker-role"] = "frontend",
      ["herdr.agent"] = "opencode",
      ["herdr.model"] = "deepseek",
    },
  })
  local ws = h.open_workspace(services, "/tmp/herdr-demo")
  local tabbar = require("herdrctl.ui.tabbar")
  local workspace = require("herdrctl.ui.workspace")
  h.wait_for(1500, function()
    return ws.inbox ~= nil and ws.inbox.loaded == true
  end, "workspace summary loads")
  local span = tabbar.entry_span(ws, "dashboard")
  h.assert_true(span ~= nil, "dashboard top-right entry is rendered")
  h.focus_win(ws.tabbar_win)
  api.nvim_win_set_cursor(ws.tabbar_win, { 1, span.start_col })
  h.feed("<CR>")
  local screen = wait_dashboard(ws, { ready = true, message = "dashboard loads" })
  local calls_dash = fixtures.calls_for(calls, "dashboard", "get")
  h.assert_equals(#calls_dash, 1)
  h.assert_equals(calls_dash[1].input, { project_id = "p-demo" })
  local text = dialog_lines(ws)
  h.assert_contains(text, "Workers: 2 total · 1 needs approval")
  h.assert_contains(text, "Roles: backend 1 · frontend 1")
  h.assert_contains(text, "Models: gpt-5 1 · deepseek 1")
  h.assert_contains(text, "Needs approval: worker-2 (frontend)")
  h.assert_contains(text, "Manager: demo manager · manager · codex · gpt-5 · working · t-manager")
  h.assert_contains(text, "worker-1 · backend · codex · gpt-5 · working · t-worker-1")
  h.assert_contains(text, "worker-2 · frontend · opencode · deepseek · needs approval · t-worker-2")
  h.assert_equals(text:find("blocked", 1, true), nil,
    "blocked status must display through normalized needs approval")

  h.feed("j")
  h.assert_contains(dialog_lines(ws), "Address: t-worker-1 · Enter attach")
  h.feed("<CR>")
  h.wait_for(2500, function()
    return #workspace.get_state().terminals == 1
  end, "worker-1 attaches from dashboard")
  ws = workspace.get_state()
  local first_tab = ws.terminals[1]
  h.assert_equals(first_tab.session_id, "t-worker-1")
  h.assert_equals(first_tab.title, "worker-1")
  local attach_calls = fixtures.calls_for(calls, "sessions", "attach_info")
  h.assert_equals(#attach_calls, 1)
  h.assert_equals(attach_calls[1].input.id, "t-worker-1")

  vim.cmd("HerdrDashboard")
  screen = wait_dashboard(ws, { ready = true, message = "dashboard reopens" })
  h.assert_contains(dialog_lines(ws), "Address: t-manager · Enter attach")
  h.feed("<CR>")
  h.wait_for(2500, function()
    return #workspace.get_state().terminals == 2
  end, "manager attaches from dashboard")
  ws = workspace.get_state()
  local manager_tab = ws.terminals[2]
  h.assert_equals(manager_tab.session_id, "t-manager")
  h.assert_equals(fixtures.count_calls(calls, "sessions", "attach_info"), 2)

  vim.cmd("HerdrDashboard")
  screen = wait_dashboard(ws, { ready = true, message = "dashboard reopens again" })
  h.feed("j")
  h.feed("j")
  h.assert_contains(dialog_lines(ws), "Address: t-worker-2 · Enter attach")
  h.feed("<CR>")
  h.wait_for(2500, function()
    return #workspace.get_state().terminals == 3
  end, "worker-2 attaches as a distinct tab")
  ws = workspace.get_state()
  local second_tab = ws.terminals[3]
  h.assert_equals(second_tab.session_id, "t-worker-2")
  h.assert_true(first_tab.buf ~= second_tab.buf)
  attach_calls = fixtures.calls_for(calls, "sessions", "attach_info")
  h.assert_equals(#attach_calls, 3)
  h.assert_equals(attach_calls[3].input.id, "t-worker-2")

  vim.cmd("HerdrDashboard")
  screen = wait_dashboard(ws, { ready = true, message = "dashboard opens for dedupe" })
  h.feed("j")
  h.feed("<CR>")
  h.wait_pending(150)
  ws = workspace.get_state()
  h.assert_equals(#ws.terminals, 3, "dashboard attach must focus existing tab without duplicates")
  h.assert_equals(fixtures.count_calls(calls, "sessions", "attach_info"), 3)
  h.assert_equals(ws.active_terminal_id, first_tab.id)
end)

test("Dashboard distinguishes unavailable, unknown and zero workers and disables attach without an address", function()
  local services, state, calls = fixtures.make()
  state.dashboard = {
    available = true,
    manager = nil,
    workers = {},
    counts = { total = 0, needs_approval = 0 },
  }
  local ws = h.open_workspace(services, "/tmp/herdr-demo")
  local workspace = require("herdrctl.ui.workspace")
  workspace.open_dashboard()
  wait_dashboard(ws, { ready = true, message = "zero-worker dashboard loads" })
  local text = dialog_lines(ws)
  h.assert_contains(text, "Workers: 0 total · 0 needs approval")
  h.assert_contains(text, "No workers")
  h.assert_equals(text:find("unavailable", 1, true), nil)
  h.assert_equals(text:find("unknown", 1, true), nil)
  h.feed("<CR>")
  h.wait_pending(60)
  h.assert_equals(fixtures.count_calls(calls, "sessions", "attach_info"), 0)
  h.assert_true(ws.dialog ~= nil, "empty dashboard stays open")

  h.feed("<Esc>")
  wait_dialog_closed(ws)
  state.dashboard = { available = false, reason = "Machine offline" }
  workspace.open_dashboard()
  wait_dashboard(ws, { state = "unavailable", message = "unavailable dashboard loads" })
  text = dialog_lines(ws)
  h.assert_contains(text, "Dashboard unavailable")
  h.assert_contains(text, "Reason: Machine offline")
  h.assert_equals(text:find("Workers: 0", 1, true), nil,
    "unavailable dashboard must not look like zero workers")
  h.feed("r")
  h.wait_pending(80)
  h.assert_contains(dialog_lines(ws), "Dashboard unavailable")

  h.feed("<Esc>")
  wait_dialog_closed(ws)
  state.dashboard = {
    manager = { role = "manager", address = "t-manager", name = "demo manager" },
    counts = { total = 0 },
  }
  workspace.open_dashboard()
  wait_dashboard(ws, { state = "unknown", message = "unknown dashboard loads" })
  text = dialog_lines(ws)
  h.assert_contains(text, "Dashboard data unknown")
  h.assert_equals(text:find("Workers: 0", 1, true), nil)

  h.feed("<Esc>")
  wait_dialog_closed(ws)
  state.dashboard = {
    available = true,
    manager = nil,
    counts = { total = 1, needs_approval = 0 },
    workers = {
      {
        id = "w-no-address",
        name = "offline-worker",
        role = "worker",
        worker_role = "qa",
        agent_kind = "codex",
        status = "idle",
        project_id = "p-demo",
        machine_id = "local",
      },
    },
  }
  workspace.open_dashboard()
  wait_dashboard(ws, { ready = true, message = "addressless dashboard loads" })
  text = dialog_lines(ws)
  h.assert_contains(text, "offline-worker · qa · codex · idle · no live address")
  h.assert_contains(text, "Address: none · attach unavailable")
  h.feed("<CR>")
  h.wait_pending(80)
  h.assert_equals(fixtures.count_calls(calls, "sessions", "attach_info"), 0,
    "attach is unavailable without a live address")
  h.assert_true(ws.dialog ~= nil, "disabled attach leaves dashboard open")
  h.assert_contains(dialog_lines(ws), "Attach unavailable: selected agent has no live terminal address")
end)

test("Dashboard handles loading, failure, retry and missing service", function()
  local services, _, calls = fixtures.make()
  local ws = h.open_workspace(services, "/tmp/herdr-demo")
  local workspace = require("herdrctl.ui.workspace")
  local attempt = 0
  local function install_pending()
    services.dashboard.get = function(input, cb)
      attempt = attempt + 1
      local current_attempt = attempt
      vim.schedule(function()
        if current_attempt == 1 then
          cb({ kind = "offline", message = "Dashboard backend offline" }, nil)
        elseif current_attempt == 2 then
          cb(nil, {
            available = true,
            manager = nil,
            workers = {},
            counts = { total = 0, needs_approval = 0 },
          })
        else
          cb({ kind = "backend_unavailable", message = "dashboard service missing" }, nil)
        end
      end)
    end
  end
  install_pending()
  workspace.open_dashboard()
  local screen = wait_dashboard(ws, { message = "dashboard starts loading" })
  h.assert_contains(dialog_lines(ws), "Loading dashboard...")
  h.wait_for(1000, function()
    return screen.dashboard.loading == false and screen.dashboard.error ~= nil
  end, "dashboard failure arrives")
  local text = dialog_lines(ws)
  h.assert_contains(text, "Error [offline]: Dashboard backend offline")
  h.assert_contains(text, "r retry")
  h.assert_equals(ws.last_error.kind, "offline")
  h.feed("r")
  wait_dashboard(ws, { ready = true, message = "dashboard retry succeeds" })
  h.assert_contains(dialog_lines(ws), "Workers: 0 total · 0 needs approval")
  h.assert_equals(attempt, 2)

  h.feed("<Esc>")
  wait_dialog_closed(ws)
  attempt = 10
  install_pending()
  workspace.open_dashboard()
  screen = wait_dashboard(ws, { message = "missing service starts loading" })
  h.wait_for(1000, function()
    return screen.dashboard.loading == false and screen.dashboard.error ~= nil
  end, "missing dashboard service error arrives")
  h.assert_contains(dialog_lines(ws), "Error [backend_unavailable]: dashboard service missing")
end)

test("Dashboard ignores stale callbacks, closes on context switch and reflows on resize", function()
  local services, state = fixtures.make()
  local ws = h.open_workspace(services, "/tmp/herdr-demo")
  local workspace = require("herdrctl.ui.workspace")
  local pending = {}
  services.dashboard.get = function(input, cb)
    table.insert(pending, { input = input, cb = cb })
  end
  workspace.open_dashboard()
  h.wait_for(1000, function()
    return ws.dialog ~= nil and ws.dialog.feature == "dashboard" and #pending == 1
  end, "dashboard request pending")
  workspace.select_project("p-other")
  h.wait_for(1500, function()
    return ws.selected_project_id == "p-other" and not ws.loading.workers
  end, "project switches away while dashboard pending")
  h.assert_equals(ws.dialog, nil, "context switch closes dashboard")
  pending[1].cb(nil, {
    available = true,
    manager = nil,
    workers = {
      { id = "w-stale", name = "stale-worker", role = "worker", status = "working" },
    },
    counts = { total = 1, needs_approval = 0 },
  })
  h.wait_pending(80)
  h.assert_equals(ws.dialog, nil, "stale dashboard callback must not reopen or update")

  pending = {}
  services.dashboard.get = function(input, cb)
    table.insert(pending, { input = input, cb = cb })
  end
  workspace.open_dashboard()
  h.wait_for(1000, function()
    return ws.dialog ~= nil and #pending == 1
  end, "dashboard request pending on other project")
  h.feed("r")
  h.wait_for(1000, function()
    return #pending == 2
  end, "manual refresh starts second request")
  pending[1].cb(nil, {
    available = true,
    manager = nil,
    workers = {
      { id = "w-stale", name = "stale-worker", role = "worker", status = "working" },
    },
    counts = { total = 1, needs_approval = 0 },
  })
  h.wait_pending(60)
  h.assert_contains(dialog_lines(ws), "Loading dashboard...")
  h.assert_equals(dialog_lines(ws):find("stale-worker", 1, true), nil)
  pending[2].cb(nil, {
    available = true,
    manager = nil,
    workers = {},
    counts = { total = 0, needs_approval = 0 },
  })
  h.wait_for(1000, function()
    return ws.dialog ~= nil and ws.dialog.dashboard.data ~= nil
      and ws.dialog.dashboard.data.state == "ready"
  end, "fresh dashboard response applies")
  local screen = ws.dialog
  h.assert_contains(dialog_lines(ws), "Workers: 0 total · 0 needs approval")

  vim.o.columns = 60
  vim.o.lines = 18
  api.nvim_exec_autocmds("VimResized", {})
  h.wait_for(1000, function()
    return screen.width <= vim.o.columns - 2
  end, "dashboard narrows on resize")
  local config = api.nvim_win_get_config(screen.win)
  h.assert_true(config.width <= vim.o.columns - 2)
  h.assert_true(config.height <= vim.o.lines - 2)
  for _, line in ipairs(vim.split(dialog_lines(ws), "\n", { plain = true })) do
    h.assert_true(require("herdrctl.ui.model").display_width(line) <= screen.width)
  end
  vim.o.columns = 120
  vim.o.lines = 30
  api.nvim_exec_autocmds("VimResized", {})
  h.wait_for(1000, function()
    return screen.width > 60
  end, "dashboard widens on resize")
  config = api.nvim_win_get_config(screen.win)
  h.assert_true(config.width <= vim.o.columns - 2)
  h.assert_true(config.height <= vim.o.lines - 2)
end)
