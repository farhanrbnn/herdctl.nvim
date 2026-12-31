local h = require("harness")
local fixtures = require("fixtures")
local api = vim.api
local model = require("herdrctl.ui.model")
local test = h.test

local function marks_for_line(buf, line_number)
  local ns = api.nvim_get_namespaces()["herdrctl-explorer"]
  local marks = api.nvim_buf_get_extmarks(buf, ns, { line_number - 1, 0 }, { line_number - 1, -1 }, {
    details = true,
  })
  local groups = {}
  for _, mark in ipairs(marks) do
    local details = mark[4] or {}
    if details.hl_group then
      groups[details.hl_group] = true
    end
    if details.line_hl_group then
      groups[details.line_hl_group] = true
    end
  end
  return groups, marks
end

local function assert_fits(lines, width, label)
  for index, line in ipairs(lines) do
    local display_width = model.display_width(line)
    h.assert_true(display_width <= width,
      string.format("%s line %d is %d columns wide (max %d): %q", label, index, display_width, width, line))
  end
end

local function copy(value)
  return vim.deepcopy(value)
end

test("sidebar empty states for projects without agents and no project selected", function()
  local services, state = fixtures.make()
  table.insert(state.projects, {
    id = "p-empty",
    name = "empty",
    path = "/tmp/herdr-empty",
    machine_id = "local",
  })
  local ws = h.open_workspace(services, "/tmp/herdr-empty")
  local workspace = require("herdrctl.ui.workspace")
  h.assert_equals(ws.selected_project_id, "p-empty")
  h.assert_equals(#ws.agents, 0)
  local lines = ws.explorer_lines
  h.assert_equals(lines[1], "empty")
  h.assert_equals(lines[2], "Local")
  h.assert_equals(lines[3], "")
  h.assert_equals(lines[4], "No agents yet")
  h.assert_equals(lines[5], "Press m for manager")
  h.assert_equals(#lines, 5)
  h.assert_equals(ws.explorer_rows[4], nil)
  h.assert_contains(h.transient_text(ws), "Project: empty")

  workspace.select_project(nil)
  h.wait_pending(80)
  ws = workspace.get_state()
  h.assert_equals(ws.selected_project_id, nil)
  h.assert_equals(#ws.agents, 0)
  h.assert_false(ws.loading.workers)
  lines = ws.explorer_lines
  h.assert_equals(lines[1], "No project selected")
  h.assert_equals(lines[2], "Local")
  h.assert_equals(lines[3], "")
  h.assert_equals(lines[4], "Press p for Actions")
  h.assert_equals(#lines, 4)
  h.assert_contains(h.transient_text(ws), "No project selected")
  h.assert_equals(h.explorer_text(ws):find("empty", 1, true), nil)
  h.assert_equals(h.explorer_text(ws):find("worker-", 1, true), nil)
end)

test("sidebar only renders selected project agents and highlights the focused row", function()
  local services, state = fixtures.make()
  local ws = h.open_workspace(services, "/tmp/herdr-demo")
  local workspace = require("herdrctl.ui.workspace")
  h.assert_equals(#ws.agents, 3)
  h.assert_equals(#ws.sessions, 3)
  h.assert_equals(ws.sessions[3].id, "t-old-shell")
  h.assert_equals(ws.sessions[3].project_id, nil)
  h.assert_equals(h.explorer_text(ws):find("old shell", 1, true), nil,
    "unknown sessions are never attributed to the selected project")
  h.assert_equals(h.explorer_text(ws):find("▸", 1, true), nil, "nothing is focused before attaching")

  h.activate_explorer_line(ws, "demo manager")
  h.wait_for(2000, function()
    local current = workspace.get_state()
    return current ~= nil and #current.terminals == 1
  end, "manager attaches")
  ws = workspace.get_state()
  local lines = ws.explorer_lines
  h.assert_equals(lines[4], "▸ demo manager")
  h.assert_equals(lines[5], "  working · manager · codex · gpt-5")
  h.assert_equals(lines[6], "  worker-1")
  h.assert_equals(lines[7], "  working · backend · codex · gpt-5")
  h.assert_equals(lines[8], "  worker-2")
  h.assert_true(lines[9]:find("  needs approval · frontend · opencode", 1, true) ~= nil)
  local focused_groups = marks_for_line(ws.explorer_buf, 4)
  h.assert_true(focused_groups["Visual"], "focused row must use Visual line highlight")
  h.assert_true(focused_groups["Special"], "focused row marker must use Special")
  h.assert_true(focused_groups["Title"], "focused row name must use Title")
  local focused_meta = marks_for_line(ws.explorer_buf, 5)
  h.assert_true(focused_meta["DiagnosticInfo"], "working status uses native DiagnosticInfo")
  h.assert_true(focused_meta["Comment"], "kind and model use Comment")
  local unfocused_meta = marks_for_line(ws.explorer_buf, 9)
  h.assert_true(unfocused_meta["DiagnosticWarn"], "needs approval uses native DiagnosticWarn")
  h.assert_true(unfocused_meta["Comment"])
  local unfocused_groups = marks_for_line(ws.explorer_buf, 6)
  h.assert_false(unfocused_groups["Visual"])
  h.assert_true(unfocused_groups["Identifier"], "unfocused agent name uses Identifier")
end)

test("project rows show role, agent, model, and status with missing metadata and refresh", function()
  local services, state = fixtures.make()
  state.workers[1].worker_role = "backend"
  state.workers[1].labels["herdr.worker-role"] = "backend"
  table.insert(state.workers, {
    id = "t-sparse",
    address = "t-sparse",
    name = "sparse",
    title = "sparse",
    kind = "worker",
    role = "worker",
    project_id = "p-demo",
    machine_id = "local",
  })
  table.insert(state.workers, {
    id = "t-norole",
    address = "t-norole",
    name = "norole",
    title = "norole",
    status = "idle",
    project_id = "p-demo",
    machine_id = "local",
  })
  local ws = h.open_workspace(services, "/tmp/herdr-demo")
  local workspace = require("herdrctl.ui.workspace")
  local text = h.explorer_text(ws)
  h.assert_contains(text, "  worker-1\n  working · backend · codex · gpt-5")
  h.assert_contains(text, "  worker-2\n  needs approval · frontend · opencode")
  h.assert_contains(text, "  sparse\n  unknown · worker")
  h.assert_contains(text, "  norole\n  idle")
  h.assert_equals(text:find("worker · worker", 1, true), nil)
  h.assert_equals(text:find("nil", 1, true), nil)
  h.assert_equals(#ws.agents, 5)
  local sparse_line = h.find_explorer_line(ws, "sparse")
  h.assert_true(sparse_line ~= nil)
  h.assert_true(ws.explorer_rows[sparse_line].type == "agent")
  h.assert_true(ws.explorer_rows[sparse_line + 1].type == "agent")

  state.workers[1].worker_role = "frontend"
  state.workers[1].labels["herdr.worker-role"] = "frontend"
  state.workers[1].status = "idle"
  state.workers[1].model = "gpt-5.2"
  state.workers[2].status = "done"
  h.focus_explorer()
  h.feed("r")
  h.wait_for(2000, function()
    local current = workspace.get_state()
    return current ~= nil and not current.loading.machines
      and not current.loading.projects and not current.loading.workers
      and not current.loading.sessions
  end, "refresh reloads worker roles and statuses")
  ws = workspace.get_state()
  text = h.explorer_text(ws)
  h.assert_contains(text, "  worker-1\n  idle · frontend · codex · gpt-5.2")
  h.assert_contains(text, "  worker-2\n  complete · frontend · opencode")

  workspace.select_project("p-other")
  h.wait_for(1500, function()
    local current = workspace.get_state()
    return current ~= nil and current.selected_project_id == "p-other"
      and not current.loading.workers
  end, "other project loads")
  ws = workspace.get_state()
  text = h.explorer_text(ws)
  h.assert_contains(text, "  worker-3\n  complete · qa · agy · gemini")
  h.assert_equals(text:find("worker-1", 1, true), nil)
  h.assert_equals(text:find("worker-2", 1, true), nil)
  h.assert_equals(text:find("sparse", 1, true), nil)
  for _, forbidden in ipairs({ "Copy worker workflow", "Manager setup", "Add machine", "Register project", "Actions" }) do
    h.assert_equals(text:find(forbidden, 1, true), nil,
      "sidebar must not contain setup action " .. forbidden)
  end
end)

test("agent metadata handles sparse raw fields, labels-only fields, missing values, and conflicts", function()
  local raw_only = model.agent({ role = "worker", address = "t1", agent = "codex" }, 1)
  h.assert_equals(raw_only.session_id, "t1")
  h.assert_equals(raw_only.kind, "codex")
  h.assert_equals(raw_only.agent_kind, "codex")
  h.assert_equals(raw_only.model, "")
  h.assert_equals(model.agent_meta_parts(raw_only), { "unknown", "worker", "codex" })
  h.assert_equals(table.concat(model.agent_meta_parts(raw_only), " · "), "unknown · worker · codex")

  local labels_only = model.agent({
    labels = {
      ["herdr.agent"] = "codex",
      ["herdr.worker-role"] = "backend",
    },
  }, 2)
  h.assert_equals(labels_only.role, "")
  h.assert_equals(labels_only.worker_role, "backend")
  h.assert_equals(labels_only.kind, "codex")
  h.assert_equals(labels_only.agent_kind, "codex")
  h.assert_equals(labels_only.model, "")
  h.assert_equals(model.agent_meta_parts(labels_only), { "unknown", "backend", "codex" })

  local labels_with_model = model.agent({
    labels = {
      ["herdr.agent"] = "opencode",
      ["herdr.worker-role"] = "frontend",
      ["herdr.model"] = "deepseek",
    },
  })
  h.assert_equals(labels_with_model.model, "deepseek")
  h.assert_equals(model.agent_meta_parts(labels_with_model),
    { "unknown", "frontend", "opencode", "deepseek" })

  local missing = model.agent({ kind = "worker", role = "worker", status = "idle" })
  h.assert_equals(missing.agent_kind, "")
  h.assert_equals(model.agent_meta_parts(missing), { "idle", "worker" })
  h.assert_equals(model.agent_meta_parts(model.agent({}, 3)), { "unknown" })
  h.assert_equals(model.agent_meta_parts(nil), { "unknown" })

  local no_duplicate = model.agent({
    role = "worker",
    agent = "worker",
    status = "working",
    labels = { ["herdr.agent"] = "codex" },
  })
  h.assert_equals(no_duplicate.kind, "worker")
  h.assert_equals(no_duplicate.agent_kind, "codex")
  h.assert_equals(model.agent_meta_parts(no_duplicate), { "working", "worker", "codex" })

  local conflict = model.agent({
    role = "worker",
    worker_role = "backend",
    agent = "codex",
    kind = "worker",
    model = "raw-model",
    labels = {
      ["herdr.role"] = "qa",
      ["herdr.worker-role"] = "frontend",
      ["herdr.agent"] = "opencode",
      ["herdr.model"] = "label-model",
    },
  })
  h.assert_equals(conflict.role, "worker")
  h.assert_equals(conflict.worker_role, "backend")
  h.assert_equals(conflict.kind, "codex")
  h.assert_equals(conflict.agent_kind, "codex")
  h.assert_equals(conflict.model, "raw-model")
  h.assert_equals(model.agent_meta_parts(conflict), { "unknown", "backend", "codex", "raw-model" })

  local explicit = model.agent({
    role = "worker",
    worker_role = "",
    agent_kind = "custom-kind",
    agent = "codex",
    model = "",
    labels = { ["herdr.agent"] = "opencode", ["herdr.model"] = "label-model" },
  })
  h.assert_equals(explicit.kind, "custom-kind")
  h.assert_equals(explicit.agent_kind, "custom-kind")
  h.assert_equals(explicit.model, "label-model")
  h.assert_equals(model.agent_meta_parts(explicit),
    { "unknown", "worker", "custom-kind", "label-model" })

  local same_role = model.agent({
    role = "worker",
    worker_role = "codex",
    agent = "codex",
  })
  h.assert_equals(model.agent_meta_parts(same_role), { "unknown", "codex" })

  local services, state = fixtures.make()
  state.workers = {
    {
      id = "t-raw-only",
      address = "t-raw-only",
      name = "raw-only",
      title = "raw-only",
      role = "worker",
      agent = "codex",
      status = "working",
      project_id = "p-demo",
      machine_id = "local",
    },
    {
      id = "t-labels-only",
      address = "t-labels-only",
      name = "labels-only",
      title = "labels-only",
      status = "idle",
      project_id = "p-demo",
      machine_id = "local",
      labels = {
        ["herdr.agent"] = "codex",
        ["herdr.worker-role"] = "backend",
        ["herdr.model"] = "gpt-5-label",
      },
    },
  }
  local ws = h.open_workspace(services, "/tmp/herdr-demo")
  local text = h.explorer_text(ws)
  h.assert_contains(text, "  raw-only\n  working · worker · codex")
  h.assert_contains(text, "  labels-only\n  idle · backend · codex · gpt-5-label")
end)

test("worker attachments use addresses, distinct tabs, reopen focus, detach only, and persist", function()
  local services, state, calls = fixtures.make()
  state.workers[1].id = "w-backend-1"
  state.workers[1].address = "t-worker-1"
  state.workers[1].worker_role = "backend"
  state.workers[2].id = "w-frontend-2"
  state.workers[2].address = "t-worker-2"
  state.workers[2].worker_role = "frontend"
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
  local workspace = require("herdrctl.ui.workspace")

  local meta_line = h.move_explorer_cursor(ws, "working · backend · codex · gpt-5")
  h.assert_true(meta_line ~= nil and ws.explorer_rows[meta_line].type == "agent")
  h.feed("<CR>")
  h.wait_for(2000, function()
    local current = workspace.get_state()
    return current ~= nil and #current.terminals == 1
  end, "backend worker attaches by address")
  ws = workspace.get_state()
  local backend_tab = ws.terminals[1]
  h.assert_equals(backend_tab.session_id, "t-worker-1")
  h.assert_equals(backend_tab.title, "worker-1")
  local attach_calls = fixtures.calls_for(calls, "sessions", "attach_info")
  h.assert_equals(#attach_calls, 1)
  h.assert_equals(attach_calls[1].input.id, "t-worker-1",
    "attach must use worker address rather than internal worker id")
  h.assert_equals(attach_calls[1].input.machine_id, "local")
  h.assert_contains(h.explorer_text(ws), "▸ worker-1")

  h.activate_explorer_line(ws, "worker-2")
  h.wait_for(2000, function()
    local current = workspace.get_state()
    return current ~= nil and #current.terminals == 2
  end, "frontend worker opens a distinct tab")
  ws = workspace.get_state()
  h.assert_equals(#ws.terminals, 2)
  local frontend_tab = ws.terminals[2]
  h.assert_equals(frontend_tab.session_id, "t-worker-2")
  h.assert_equals(frontend_tab.title, "worker-2")
  h.assert_true(backend_tab.buf ~= frontend_tab.buf)
  h.assert_true(api.nvim_buf_is_valid(backend_tab.buf))
  h.assert_equals(ws.active_terminal_id, frontend_tab.id)
  h.assert_contains(ws.tabbar_line, "[1]")
  h.assert_contains(ws.tabbar_line, "[2]")
  attach_calls = fixtures.calls_for(calls, "sessions", "attach_info")
  h.assert_equals(#attach_calls, 2)
  h.assert_equals(attach_calls[2].input.id, "t-worker-2")

  h.activate_explorer_line(ws, "worker-1")
  h.wait_pending(80)
  ws = workspace.get_state()
  h.assert_equals(#ws.terminals, 2, "reopening a worker focuses the existing tab")
  h.assert_equals(ws.active_terminal_id, backend_tab.id)
  h.assert_equals(api.nvim_get_current_win(), ws.area_win)
  h.assert_equals(fixtures.count_calls(calls, "sessions", "attach_info"), 2)
  h.assert_contains(h.explorer_text(ws), "▸ worker-1")

  h.focus_explorer()
  h.feed("x")
  h.wait_for(1000, function()
    return #workspace.get_state().terminals == 1
  end, "backend attachment closes")
  ws = workspace.get_state()
  h.assert_equals(ws.terminals[1].session_id, "t-worker-2")
  h.assert_equals(ws.active_terminal_id, frontend_tab.id)
  h.assert_false(api.nvim_buf_is_valid(backend_tab.buf))
  local detach_calls = fixtures.calls_for(calls, "sessions", "detach")
  h.assert_equals(#detach_calls, 1)
  h.assert_equals(detach_calls[1].input.id, "t-worker-1")
  h.assert_equals(fixtures.count_calls(calls, "sessions", "close"), 0)
  local persisted_backend = false
  for _, session in ipairs(state.sessions) do
    if session.id == "t-worker-1" or session.address == "t-worker-1" then
      persisted_backend = true
    end
  end
  h.assert_true(persisted_backend, "closing a tab detaches without deleting the worker session")

  workspace.select_project("p-other")
  h.wait_for(1500, function()
    local current = workspace.get_state()
    return current ~= nil and current.selected_project_id == "p-other"
      and not current.loading.workers
  end, "project switches with attachment alive")
  ws = workspace.get_state()
  h.assert_contains(h.explorer_text(ws), "worker-3")
  h.assert_equals(h.explorer_text(ws):find("worker-1", 1, true), nil)
  h.assert_true(api.nvim_buf_is_valid(frontend_tab.buf), "attachment survives project switch")
  h.assert_equals(#ws.terminals, 1)
  h.assert_contains(ws.tabbar_line, "@demo")

  workspace.select_project("p-demo")
  h.wait_for(1500, function()
    local current = workspace.get_state()
    return current ~= nil and current.selected_project_id == "p-demo"
      and not current.loading.workers
  end, "project switches back")
  ws = workspace.get_state()
  h.activate_explorer_line(ws, "worker-1")
  h.wait_for(2000, function()
    local current = workspace.get_state()
    return current ~= nil and #current.terminals == 2
  end, "worker reattaches after tab close")
  ws = workspace.get_state()
  h.assert_equals(ws.terminals[2].session_id, "t-worker-1")
  h.assert_equals(ws.active_terminal_id, ws.terminals[2].id)

  local session_count = #state.sessions
  vim.cmd("HerdrClose")
  h.assert_false(workspace.is_open())
  h.assert_equals(fixtures.count_calls(calls, "sessions", "close"), 0)
  h.assert_equals(#state.sessions, session_count)
  local detach_count = fixtures.count_calls(calls, "sessions", "detach")
  h.assert_true(detach_count >= 3, "workspace close detaches remaining attachments")
  vim.cmd("Herdr /tmp/herdr-demo")
  h.wait_for(1500, function()
    return workspace.get_state() ~= nil
  end, "workspace reopens")
  ws = workspace.get_state()
  h.wait_loaded(ws)
  h.assert_equals(#ws.terminals, 0)
  h.assert_contains(h.explorer_text(ws), "worker-1\n  working · backend · codex · gpt-5")
  h.assert_contains(h.explorer_text(ws), "worker-2\n  needs approval · frontend · opencode")
  h.assert_equals(fixtures.count_calls(calls, "sessions", "close"), 0)
end)

test("sidebar trusts projects.workers manager and discard conflicting project records", function()
  local services, state = fixtures.make()
  table.insert(state.sessions, {
    id = "t-other-mgr",
    address = "t-other-mgr",
    name = "other manager",
    title = "other manager",
    kind = "manager",
    role = "manager",
    agent_kind = "opencode",
    agent = "opencode",
    model = "other-model",
    status = "working",
    project_id = "p-other",
    machine_id = "local",
    persistent = true,
    labels = {
      ["herdr.project"] = "p-other",
      ["herdr.role"] = "manager",
      ["herdr.agent"] = "opencode",
      ["herdr.model"] = "other-model",
    },
  })
  local original_workers = services.projects.workers
  services.projects.workers = function(input, cb)
    original_workers(input, function(err, result)
      if err then
        cb(err)
        return
      end
      if input.project_id == "p-demo" then
        result = copy(result)
        result.manager = {
          id = "t-auth-mgr",
          address = "t-auth-mgr",
          name = "authoritative manager",
          title = "authoritative manager",
          kind = "manager",
          role = "manager",
          agent_kind = "codex",
          agent = "codex",
          model = "auth-model",
          status = "working",
          project_id = "p-demo",
          machine_id = "local",
          labels = {
            ["herdr.project"] = "p-demo",
            ["herdr.role"] = "manager",
            ["herdr.agent"] = "codex",
            ["herdr.model"] = "auth-model",
          },
        }
        result.workers = {
          result.workers[1],
          {
            id = "t-scoped",
            address = "t-scoped",
            name = "scoped worker",
            title = "scoped worker",
            kind = "worker",
            role = "worker",
            agent_kind = "agy",
            agent = "agy",
            model = "gemini",
            status = "idle",
            machine_id = "local",
          },
          {
            id = "t-leak",
            address = "t-leak",
            name = "leaked direct worker",
            title = "leaked direct worker",
            kind = "worker",
            role = "worker",
            agent_kind = "codex",
            model = "gpt-5",
            status = "working",
            project_id = "p-other",
            machine_id = "local",
          },
          {
            id = "t-label-leak",
            address = "t-label-leak",
            name = "leaked label worker",
            title = "leaked label worker",
            kind = "worker",
            role = "worker",
            agent_kind = "codex",
            model = "gpt-5",
            status = "working",
            machine_id = "local",
            labels = { ["herdr.project"] = "p-other" },
          },
          {
            id = "t-mixed-leak",
            address = "t-mixed-leak",
            name = "mixed conflict worker",
            title = "mixed conflict worker",
            kind = "worker",
            role = "worker",
            agent_kind = "codex",
            model = "gpt-5",
            status = "working",
            project_id = "p-demo",
            machine_id = "local",
            labels = { ["herdr.project"] = "p-other" },
          },
        }
      end
      cb(nil, result)
    end)
  end

  local ws = h.open_workspace(services, "/tmp/herdr-demo")
  local workspace = require("herdrctl.ui.workspace")
  h.assert_equals(ws.selected_project_id, "p-demo")
  h.assert_equals(#ws.agents, 3)
  local expected = table.concat({
    "demo",
    "Local",
    "",
    "  authoritative manager",
    "  working · manager · codex · auth-model",
    "  worker-1",
    "  working · backend · codex · gpt-5",
    "  scoped worker",
    "  idle · worker · agy · gemini",
  }, "\n")
  local sidebar = h.explorer_text(ws)
  h.assert_equals(sidebar, expected)
  for _, forbidden in ipairs({
    "demo manager", "other manager", "leaked direct worker", "leaked label worker",
    "mixed conflict worker", "old shell",
  }) do
    h.assert_equals(sidebar:find(forbidden, 1, true), nil, "sidebar must not contain " .. forbidden)
  end

  workspace.select_project("p-other")
  h.wait_for(1500, function()
    local current = workspace.get_state()
    return current ~= nil and current.selected_project_id == "p-other"
      and not current.loading.workers
  end, "other project loads")
  ws = workspace.get_state()
  h.assert_equals(#ws.agents, 2)
  expected = table.concat({
    "other",
    "Local",
    "",
    "  other manager",
    "  working · manager · opencode · other-~",
    "  worker-3",
    "  complete · qa · agy · gemini",
  }, "\n")
  sidebar = h.explorer_text(ws)
  h.assert_equals(sidebar, expected)
  for _, forbidden in ipairs({
    "authoritative manager", "worker-1", "scoped worker", "demo manager",
  }) do
    h.assert_equals(sidebar:find(forbidden, 1, true), nil, "sidebar must not contain " .. forbidden)
  end
end)

test("delayed workers responses are ignored after project switches and clearing selection", function()
  local services, _, calls = fixtures.make()
  local ws = h.open_workspace(services, "/tmp/herdr-demo")
  local workspace = require("herdrctl.ui.workspace")
  local pending = {}
  services.projects.workers = function(input, cb)
    pending[input.project_id] = cb
  end

  workspace.select_project("p-other")
  h.assert_true(pending["p-other"] ~= nil)
  ws = workspace.get_state()
  h.assert_equals(ws.selected_project_id, "p-other")
  h.assert_true(ws.loading.workers)
  h.assert_contains(h.explorer_text(ws), "Loading agents...")
  h.assert_contains(h.explorer_text(ws), "other")

  workspace.select_project("p-demo")
  h.assert_true(pending["p-demo"] ~= nil)
  ws = workspace.get_state()
  h.assert_equals(ws.selected_project_id, "p-demo")
  h.assert_true(ws.loading.workers)
  h.assert_contains(h.explorer_text(ws), "demo manager")
  h.assert_equals(h.explorer_text(ws):find("worker-1", 1, true), nil,
    "old workers are cleared immediately on switch")

  pending["p-other"](nil, {
    manager = {
      id = "t-stale-other-mgr",
      address = "t-stale-other-mgr",
      name = "stale other manager",
      title = "stale other manager",
      role = "manager",
      kind = "manager",
      agent_kind = "opencode",
      model = "stale",
      status = "working",
      project_id = "p-other",
      machine_id = "local",
    },
    workers = {
      {
        id = "t-stale-other",
        address = "t-stale-other",
        name = "stale other worker",
        title = "stale other worker",
        role = "worker",
        kind = "worker",
        agent_kind = "codex",
        model = "stale",
        status = "working",
        project_id = "p-other",
        machine_id = "local",
      },
    },
  })
  h.wait_pending(40)
  ws = workspace.get_state()
  h.assert_true(ws.loading.workers, "stale response must not finish the current load")
  h.assert_equals(h.explorer_text(ws):find("stale other", 1, true), nil)
  h.assert_equals(ws.selected_project_id, "p-demo")

  pending["p-demo"](nil, {
    manager = {
      id = "t-fresh-mgr",
      address = "t-fresh-mgr",
      name = "fresh manager",
      title = "fresh manager",
      role = "manager",
      kind = "manager",
      agent_kind = "codex",
      model = "fresh-model",
      status = "working",
      project_id = "p-demo",
      machine_id = "local",
    },
    workers = {
      {
        id = "t-fresh-worker",
        address = "t-fresh-worker",
        name = "fresh worker",
        title = "fresh worker",
        role = "worker",
        kind = "worker",
        agent_kind = "opencode",
        model = "fresh-other",
        status = "idle",
        project_id = "p-demo",
        machine_id = "local",
      },
    },
  })
  h.wait_for(1500, function()
    local current = workspace.get_state()
    return current ~= nil and not current.loading.workers
  end, "fresh workers load")
  ws = workspace.get_state()
  local expected = table.concat({
    "demo",
    "Local",
    "",
    "  fresh manager",
    "  working · manager · codex · fresh-mod~",
    "  fresh worker",
    "  idle · worker · opencode · fresh-other",
  }, "\n")
  h.assert_equals(h.explorer_text(ws), expected)
  for _, forbidden in ipairs({ "demo manager", "worker-1", "worker-2", "stale other" }) do
    h.assert_equals(h.explorer_text(ws):find(forbidden, 1, true), nil)
  end

  workspace.select_project("p-other")
  h.assert_true(pending["p-other"] ~= nil)
  workspace.select_project(nil)
  h.assert_false(workspace.get_state().loading.workers)
  ws = workspace.get_state()
  h.assert_equals(ws.selected_project_id, nil)
  h.assert_equals(#ws.agents, 0)
  local sidebar = h.explorer_text(ws)
  h.assert_contains(sidebar, "No project selected")
  h.assert_contains(sidebar, "Press p for Actions")
  h.assert_equals(sidebar:find("fresh ", 1, true), nil)
  pending["p-other"](nil, {
    workers = {
      {
        id = "t-late-other",
        address = "t-late-other",
        name = "late other worker",
        title = "late other worker",
        role = "worker",
        kind = "worker",
        agent_kind = "codex",
        model = "late",
        status = "working",
        project_id = "p-other",
        machine_id = "local",
      },
    },
  })
  h.wait_pending(40)
  ws = workspace.get_state()
  h.assert_false(ws.loading.workers, "stale response after clearing selection must not stick loading")
  h.assert_equals(ws.selected_project_id, nil)
  h.assert_equals(#ws.agents, 0)
  h.assert_equals(h.explorer_text(ws):find("late other", 1, true), nil)
  h.assert_contains(h.transient_text(ws), "No project selected")
  h.assert_true(#fixtures.calls_for(calls, "machines", "list") >= 1)
end)

test("stale project and session responses from a previous machine are ignored", function()
  local services, _, calls = fixtures.make()
  local ws = h.open_workspace(services, "/tmp/herdr-demo")
  local workspace = require("herdrctl.ui.workspace")
  local pending_sessions = {}
  local pending_projects = {}
  services.sessions.list = function(input, cb)
    pending_sessions[input.machine_id or "all"] = cb
  end
  services.projects.list = function(input, cb)
    pending_projects[input.machine_id or "all"] = cb
  end

  workspace.select_machine("prod")
  h.assert_true(pending_sessions["prod"] ~= nil)
  h.assert_true(pending_projects["prod"] ~= nil)
  h.assert_equals(workspace.get_state().selected_machine_id, "prod")
  workspace.select_machine("local")
  h.assert_true(pending_sessions["local"] ~= nil)
  h.assert_true(pending_projects["local"] ~= nil)
  ws = workspace.get_state()
  h.assert_equals(ws.selected_machine_id, "local")
  h.assert_true(ws.loading.sessions)
  h.assert_true(ws.loading.projects)

  pending_sessions["local"](nil, {
    sessions = {
      {
        id = "t-local-mgr",
        address = "t-local-mgr",
        name = "local manager",
        title = "local manager",
        kind = "manager",
        role = "manager",
        agent_kind = "codex",
        agent = "codex",
        model = "gpt-5",
        status = "working",
        project_id = "p-demo",
        labels = {
          ["herdr.project"] = "p-demo",
          ["herdr.role"] = "manager",
          ["herdr.agent"] = "codex",
          ["herdr.model"] = "gpt-5",
        },
      },
      {
        id = "t-local-shell",
        address = "t-local-shell",
        name = "local shell",
        title = "local shell",
        kind = "shell",
        role = "shell",
        status = "idle",
      },
    },
  })
  pending_projects["local"](nil, {
    projects = {
      { id = "p-demo", name = "demo", path = "/tmp/herdr-demo", machine_id = "local" },
      { id = "p-other", name = "other", path = "/tmp/herdr-other", machine_id = "local" },
    },
  })
  h.wait_for(2500, function()
    local current = workspace.get_state()
    return current ~= nil and current.selected_machine_id == "local"
      and current.selected_project_id == "p-demo"
      and not current.loading.sessions
      and not current.loading.projects
      and not current.loading.workers
  end, "local data loads")
  ws = workspace.get_state()
  h.assert_equals(#ws.projects, 2)
  h.assert_equals(#ws.sessions, 2)
  for _, session in ipairs(ws.sessions) do
    h.assert_equals(session.machine_id, "local", "sessions without machine_id fall back to the requested machine")
  end
  local sidebar = h.explorer_text(ws)
  h.assert_contains(sidebar, "local manager")
  h.assert_contains(sidebar, "worker-1")
  h.assert_contains(sidebar, "worker-2")
  h.assert_equals(sidebar:find("stale remote", 1, true), nil)
  h.assert_equals(sidebar:find("local shell", 1, true), nil)

  pending_sessions["prod"](nil, {
    sessions = {
      {
        id = "t-remote-mgr",
        address = "t-remote-mgr",
        name = "stale remote manager",
        title = "stale remote manager",
        kind = "manager",
        role = "manager",
        agent_kind = "opencode",
        model = "remote",
        status = "working",
        project_id = "p-demo",
        machine_id = "prod",
      },
    },
  })
  pending_projects["prod"]({
    kind = "stale_failure",
    message = "stale project error",
  }, nil)
  h.wait_pending(60)
  ws = workspace.get_state()
  h.assert_equals(ws.selected_machine_id, "local")
  h.assert_equals(ws.selected_project_id, "p-demo")
  h.assert_equals(#ws.projects, 2)
  h.assert_equals(#ws.sessions, 2)
  h.assert_equals(ws.last_error, nil, "stale errors from an old machine must not surface")
  h.assert_equals(h.explorer_text(ws):find("stale remote", 1, true), nil)
  h.assert_false(ws.loading.sessions)
  h.assert_false(ws.loading.projects)
  h.assert_false(ws.loading.workers)
  h.assert_true(#fixtures.calls_for(calls, "sessions", "list") >= 1)
end)

test("sidebar, tab bar, and Actions menu remain responsive at 80, 120, and narrow widths", function()
  vim.o.columns = 80
  vim.o.lines = 24
  local services, state, calls = fixtures.make()
  local long_project = "extremely-long-project-name-for-sidebar-layout"
  local long_machine = "Local Machine With An Extremely Long Display Label"
  local long_manager = "manager-with-a-very-long-name-for-layout"
  state.projects[1].name = long_project
  state.machines[1].label = long_machine
  state.sessions[1].name = long_manager
  state.sessions[1].title = long_manager
  state.sessions[1].model = "gpt-5-extremely-long-model-name"
  state.workers[1].name = "worker-with-a-very-long-name"
  state.workers[1].title = "worker-with-a-very-long-name"
  state.workers[1].model = "very-long-model-name"
  state.sessions[3].title = "very-long-persistent-shell-tab-title"

  local ws = h.open_workspace(services, "/tmp/herdr-demo")
  local workspace = require("herdrctl.ui.workspace")
  local tabbar = require("herdrctl.ui.tabbar")
  local explorer_width = api.nvim_win_get_width(ws.explorer_win)
  h.assert_equals(explorer_width, 40, "default explorer_width")
  h.assert_equals(api.nvim_win_get_height(ws.tabbar_win), 1)
  h.assert_equals(#ws.explorer_lines, 9)
  assert_fits(ws.explorer_lines, explorer_width, "sidebar@80")
  h.assert_true(ws.explorer_lines[1]:sub(-1) == "~", "long project name is clipped")
  h.assert_true(ws.explorer_lines[2]:sub(-1) == "~", "long machine label is clipped")
  h.assert_true(h.find_explorer_line(ws, "manager-with") ~= nil)
  h.assert_equals(ws.explorer_lines[4]:sub(-1), "~")
  h.assert_false(vim.wo[ws.explorer_win].wrap, "sidebar must not wrap long lines")
  local tabbar_width = api.nvim_win_get_width(ws.tabbar_win)
  h.assert_true(model.display_width(ws.tabbar_line) <= tabbar_width)
  h.assert_contains(ws.tabbar_line, "[+]")
  h.assert_contains(ws.tabbar_line, "Actions")
  h.assert_true(tabbar.actions_span(ws) ~= nil)

  h.focus_explorer()
  h.feed("p")
  h.wait_menu(ws)
  local menu = ws.actions_menu
  h.assert_true(menu.width <= vim.o.columns - 4)
  assert_fits(menu.lines, menu.width, "menu@80")
  h.assert_contains(h.menu_text(ws), "Switch project...")
  h.assert_contains(h.menu_text(ws), "Help")
  h.feed("<Esc>")
  h.wait_for(500, function() return ws.actions_menu == nil end, "menu closes at 80")

  local old_shell = nil
  for _, session in ipairs(ws.sessions) do
    if session.id == "t-old-shell" then
      old_shell = session
      break
    end
  end
  h.assert_true(old_shell ~= nil)
  workspace.open_session_tab(old_shell, { focus = true, insert = true })
  h.wait_for(2000, function()
    return #workspace.get_state().terminals == 1
  end, "long-titled session attaches")
  ws = workspace.get_state()
  h.assert_equals(ws.terminals[1].title, "very-long-persistent-shell-tab-title")
  h.assert_true(model.display_width(ws.tabbar_line) <= api.nvim_win_get_width(ws.tabbar_win))
  h.assert_contains(ws.tabbar_line, "[1]")
  h.assert_contains(ws.tabbar_line, "Actions")
  h.assert_true(tabbar.actions_span(ws) ~= nil)

  workspace.new_shell_tab()
  h.wait_for(2000, function()
    return #workspace.get_state().terminals == 2
  end, "second shell tab opens")
  ws = workspace.get_state()
  local active_id = ws.active_terminal_id
  h.assert_true(model.display_width(ws.tabbar_line) <= api.nvim_win_get_width(ws.tabbar_win))
  h.assert_contains(ws.tabbar_line, "Actions")
  h.assert_equals(ws.tabbar_hidden_tabs, 0)

  vim.o.columns = 120
  vim.cmd("wincmd =")
  api.nvim_exec_autocmds("VimResized", {})
  h.wait_for(1000, function()
    return api.nvim_win_is_valid(ws.explorer_win)
      and api.nvim_win_get_width(ws.explorer_win) == 40
      and api.nvim_win_get_width(ws.tabbar_win) >= 70
  end, "resize to 120")
  h.assert_equals(#ws.explorer_lines, 9)
  assert_fits(ws.explorer_lines, 40, "sidebar@120")
  tabbar_width = api.nvim_win_get_width(ws.tabbar_win)
  h.assert_true(model.display_width(ws.tabbar_line) <= tabbar_width)
  h.assert_contains(ws.tabbar_line, "Actions")
  h.assert_contains(ws.tabbar_line, "[2] shell*")
  local active_span_120 = nil
  for _, span in ipairs(ws.tabbar_spans) do
    if span.type == "terminal" and span.id == active_id then
      active_span_120 = span
    end
  end
  h.assert_true(active_span_120 ~= nil)
  h.assert_equals(ws.tabbar_hidden_tabs, 0)
  h.focus_explorer()
  h.feed("p")
  h.wait_menu(ws)
  h.assert_true(ws.actions_menu.width <= vim.o.columns - 4)
  assert_fits(ws.actions_menu.lines, ws.actions_menu.width, "menu@120")
  h.feed("<Esc>")
  h.wait_for(500, function() return ws.actions_menu == nil end, "menu closes at 120")

  vim.o.columns = 60
  vim.cmd("wincmd =")
  api.nvim_exec_autocmds("VimResized", {})
  h.wait_for(1000, function()
    return api.nvim_win_is_valid(ws.explorer_win)
      and api.nvim_win_get_width(ws.explorer_win) == 36
  end, "resize to narrow width")
  explorer_width = api.nvim_win_get_width(ws.explorer_win)
  tabbar_width = api.nvim_win_get_width(ws.tabbar_win)
  h.assert_equals(explorer_width, 36)
  h.assert_true(tabbar_width <= 24)
  h.assert_equals(#ws.explorer_lines, 9)
  assert_fits(ws.explorer_lines, explorer_width, "sidebar@60")
  h.assert_true(model.display_width(ws.tabbar_line) <= tabbar_width)
  h.assert_contains(ws.tabbar_line, "[+]")
  h.assert_contains(ws.tabbar_line, "Actions")
  local actions_span = tabbar.actions_span(ws)
  h.assert_true(actions_span ~= nil)
  h.assert_equals(actions_span.finish_col, #ws.tabbar_line)
  local active_span_narrow = nil
  for _, span in ipairs(ws.tabbar_spans) do
    if span.type == "terminal" and span.id == active_id then
      active_span_narrow = span
    end
  end
  h.assert_true(active_span_narrow ~= nil, "active tab stays visible at narrow width")
  h.assert_contains(ws.tabbar_line, "[2]")
  h.focus_explorer()
  h.feed("p")
  h.wait_menu(ws)
  h.assert_true(ws.actions_menu.width <= vim.o.columns - 4)
  assert_fits(ws.actions_menu.lines, ws.actions_menu.width, "menu@60")
  h.assert_contains(h.menu_text(ws), "Switch project...")
  h.assert_contains(h.menu_text(ws), "Status details")
  h.feed("<Esc>")
  h.wait_for(500, function() return ws.actions_menu == nil end, "menu closes at 60")
  h.assert_true(#fixtures.calls_for(calls, "sessions", "create") == 1)
end)
