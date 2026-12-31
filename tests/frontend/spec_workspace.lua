local h = require("harness")
local fixtures = require("fixtures")
local api = vim.api
local test = h.test

test(":Herdr opens a dedicated workspace tabpage and renders a focused sidebar", function()
  local services, state, calls = fixtures.make()
  local original_tab = api.nvim_get_current_tabpage()
  local ws = h.open_workspace(services, "/tmp/herdr-demo")
  local workspace = require("herdrctl.ui.workspace")

  h.assert_true(workspace.is_open())
  h.assert_true(api.nvim_tabpage_is_valid(ws.tabpage))
  h.assert_true(ws.tabpage ~= original_tab)
  h.assert_equals(api.nvim_get_current_tabpage(), ws.tabpage)
  h.assert_equals(#api.nvim_list_tabpages(), 2)
  h.assert_true(api.nvim_win_is_valid(ws.explorer_win))
  h.assert_true(api.nvim_win_is_valid(ws.tabbar_win))
  h.assert_true(api.nvim_win_is_valid(ws.area_win))
  local explorer_pos = api.nvim_win_get_position(ws.explorer_win)
  local area_pos = api.nvim_win_get_position(ws.area_win)
  local tabbar_pos = api.nvim_win_get_position(ws.tabbar_win)
  h.assert_true(explorer_pos[2] < area_pos[2], "sidebar should be left of the terminal area")
  h.assert_true(tabbar_pos[1] < area_pos[1], "tab bar should be above the terminal area")
  h.assert_true(vim.wo[ws.explorer_win].winfixwidth)
  h.assert_true(vim.wo[ws.tabbar_win].winfixheight)
  h.assert_equals(api.nvim_win_get_height(ws.tabbar_win), 1)
  h.assert_false(vim.bo[ws.explorer_buf].modifiable)
  h.assert_equals(vim.bo[ws.explorer_buf].buftype, "nofile")
  h.assert_equals(vim.bo[ws.placeholder_buf].filetype, "herdrctl")

  h.assert_equals(ws.selected_machine_id, "local")
  h.assert_equals(ws.selected_project_id, "p-demo")
  h.assert_equals(#ws.machines, 2)
  h.assert_equals(#ws.projects, 2)
  h.assert_equals(#ws.agents, 3)

  local lines = ws.explorer_lines
  h.assert_equals(lines[1], "demo")
  h.assert_equals(lines[2], "Local")
  h.assert_equals(lines[3], "")
  h.assert_contains(h.explorer_text(ws), "  demo manager\n  working · manager · codex · gpt-5")
  h.assert_contains(h.explorer_text(ws), "  worker-1\n  working · backend · codex · gpt-5")
  h.assert_contains(h.explorer_text(ws), "  worker-2\n  needs approval · frontend · opencode")
  h.assert_equals(#lines, 9, "sidebar should only contain project, machine, and agent rows")

  local text = h.explorer_text(ws)
  for _, forbidden in ipairs({
    "herdrctl workspace", "Machines", "Projects", "Agents", "Terminals", "Sessions",
    "Status", "Path:", "/tmp/herdr-demo", "Add machine", "Register project",
    "Manager setup", "New shell", "old shell", "t-manager",
  }) do
    h.assert_equals(text:find(forbidden, 1, true), nil, "sidebar should not contain " .. forbidden)
  end
  h.assert_true(ws.explorer_rows[4] ~= nil and ws.explorer_rows[4].type == "agent")
  h.assert_true(ws.explorer_rows[5] ~= nil and ws.explorer_rows[5].type == "agent",
    "second line of agent row must activate the same agent")
  h.assert_equals(ws.explorer_rows[1], nil)

  h.assert_contains(ws.tabbar_line, "[+]")
  h.assert_contains(ws.tabbar_line, "Actions")
  local tabbar = require("herdrctl.ui.tabbar")
  h.assert_true(tabbar.actions_span(ws) ~= nil)
  h.assert_true(h.transient_text(ws):find("Project: demo", 1, true) ~= nil)
  h.assert_true(ws.transient_win ~= nil and api.nvim_win_is_valid(ws.transient_win))
  local transient_config = api.nvim_win_get_config(ws.transient_win)
  h.assert_equals(transient_config.relative, "win")
  h.assert_equals(transient_config.win, ws.area_win)

  local project_list_calls = fixtures.calls_for(calls, "projects", "list")
  h.assert_true(#project_list_calls >= 1)
  h.assert_equals(project_list_calls[#project_list_calls].input.machine_id, "local")
  local worker_calls = fixtures.calls_for(calls, "projects", "workers")
  h.assert_true(#worker_calls >= 1)
  h.assert_equals(worker_calls[#worker_calls].input.project_id, "p-demo")
  local session_calls = fixtures.calls_for(calls, "sessions", "list")
  h.assert_true(#session_calls >= 1)
  h.assert_equals(session_calls[#session_calls].input.machine_id, "local")
end)

test("Herdr is a singleton and HerdrClose restores editor layout and state", function()
  local services, _, calls = fixtures.make()
  local original_tab = api.nvim_get_current_tabpage()
  local original_buf = api.nvim_get_current_buf()
  api.nvim_buf_set_lines(original_buf, 0, -1, false, {
    "first line",
    "second line",
    "third line",
  })
  api.nvim_win_set_cursor(0, { 2, 2 })
  local second_buf = api.nvim_create_buf(false, true)
  api.nvim_buf_set_lines(second_buf, 0, -1, false, { "side pane" })
  vim.cmd("vsplit")
  api.nvim_win_set_buf(0, second_buf)
  local current_win_before = api.nvim_get_current_win()

  local function snapshot_tab(tab)
    local entries = {}
    for _, win in ipairs(api.nvim_tabpage_list_wins(tab)) do
      local pos = api.nvim_win_get_position(win)
      table.insert(entries, {
        win = win,
        buf = api.nvim_win_get_buf(win),
        row = pos[1],
        col = pos[2],
        width = api.nvim_win_get_width(win),
        height = api.nvim_win_get_height(win),
        cursor = api.nvim_win_get_cursor(win),
      })
    end
    table.sort(entries, function(a, b)
      if a.row == b.row then
        return a.col < b.col
      end
      return a.row < b.row
    end)
    return entries
  end

  local before = snapshot_tab(original_tab)
  local ws = h.open_workspace(services, "/tmp/herdr-demo")
  local workspace = require("herdrctl.ui.workspace")
  h.assert_equals(#api.nvim_list_tabpages(), 2)
  h.assert_equals(api.nvim_get_current_tabpage(), ws.tabpage)

  vim.cmd("Herdr /tmp/herdr-demo")
  h.assert_equals(#api.nvim_list_tabpages(), 2, ":Herdr must reuse the workspace tabpage")
  h.assert_equals(workspace.get_state().tabpage, ws.tabpage)
  h.assert_equals(workspace.get_state().explorer_buf, ws.explorer_buf)

  vim.cmd("HerdrClose")
  h.assert_false(workspace.is_open())
  h.assert_equals(#api.nvim_list_tabpages(), 1)
  h.assert_equals(api.nvim_get_current_tabpage(), original_tab)
  h.assert_equals(api.nvim_get_current_win(), current_win_before)
  h.assert_true(vim.deep_equal(snapshot_tab(original_tab), before), "editor windows and cursors must be restored")
  h.assert_equals(api.nvim_buf_get_lines(original_buf, 0, -1, false)[2], "second line")
  h.assert_equals(fixtures.count_calls(calls, "sessions", "close"), 0)
  h.assert_equals(fixtures.count_calls(calls, "sessions", "detach"), 0)
  for _, win in ipairs(api.nvim_list_wins()) do
    h.assert_equals(api.nvim_win_get_config(win).relative, "", "no floating overlays should remain")
  end
end)

test("hnvim path selects matching project or offers registration for unregistered path", function()
  local services = fixtures.make()
  local ws = h.open_workspace(services, "/tmp/herdr-demo/")
  h.assert_equals(ws.selected_project_id, "p-demo")
  h.assert_equals(ws.unregistered_path, nil)
  require("herdrctl.ui.workspace").close()

  local services2, _, calls2 = fixtures.make()
  local ws2 = h.open_workspace(services2, "/tmp/new-project")
  h.assert_equals(ws2.selected_project_id, nil)
  h.assert_equals(ws2.unregistered_path, "/tmp/new-project")
  local text = h.explorer_text(ws2)
  h.assert_contains(text, "new-project")
  h.assert_contains(text, "Local")
  h.assert_contains(text, "Not registered")
  h.assert_contains(text, "Press a to register")
  h.assert_equals(text:find("/tmp/new-project", 1, true), nil, "sidebar must not show full paths")
  h.assert_contains(h.transient_text(ws2), "Project not registered:")

  h.focus_explorer()
  h.feed("a")
  h.wait_for(1000, function()
    local current = require("herdrctl.ui.workspace").get_state()
    return current ~= nil and current.dialog ~= nil
  end, "project dialog opens")
  local dialog = require("herdrctl.ui.workspace").get_state().dialog
  h.assert_equals(dialog.title, "Register project")
  h.assert_equals(dialog.values.name, "new-project")
  h.assert_equals(dialog.values.path, "/tmp/new-project")
  h.assert_equals(dialog.values.machine, "local")
  h.assert_true(dialog:set_value("name", "brand-new"))
  h.assert_true(dialog:set_value("path", "/tmp/herdr-brand-new"))
  dialog:submit()
  h.wait_for(1500, function()
    local current = require("herdrctl.ui.workspace").get_state()
    return current ~= nil and current.dialog == nil
      and current.selected_project_id ~= nil
      and current.selected_project_id:match("^p%-new")
      and not current.loading.projects
      and not current.loading.workers
  end, "project registration completes")
  ws2 = require("herdrctl.ui.workspace").get_state()
  h.assert_equals(ws2.unregistered_path, nil)
  h.assert_equals(ws2.status.kind, "success")
  h.assert_contains(ws2.status.message, "Project registered: brand-new")
  local sidebar = h.explorer_text(ws2)
  h.assert_contains(sidebar, "brand-new")
  h.assert_contains(sidebar, "No agents yet")
  h.assert_contains(sidebar, "Press m for manager")
  h.assert_equals(sidebar:find("/tmp/herdr-brand-new", 1, true), nil)
  h.assert_contains(h.transient_text(ws2), "Project registered: brand-new")
  local add_calls = fixtures.calls_for(calls2, "projects", "add")
  h.assert_equals(#add_calls, 1)
  h.assert_equals(add_calls[1].input, {
    name = "brand-new",
    path = "/tmp/herdr-brand-new",
    machine_id = "local",
  })
end)

test("machine and project switching reloads scoped agents and clears stale rows", function()
  local services, _, calls = fixtures.make()
  local ws = h.open_workspace(services, "/tmp/herdr-demo")
  local workspace = require("herdrctl.ui.workspace")

  workspace.select_machine("prod")
  h.wait_for(2000, function()
    local current = workspace.get_state()
    return current ~= nil and current.selected_machine_id == "prod"
      and current.selected_project_id == "p-remote"
      and not current.loading.projects
      and not current.loading.workers
      and not current.loading.sessions
  end, "remote machine selection")
  ws = workspace.get_state()
  h.assert_contains(h.transient_text(ws), "Machine: prod")
  local sidebar = h.explorer_text(ws)
  h.assert_contains(sidebar, "remote")
  h.assert_contains(sidebar, "prod")
  h.assert_contains(sidebar, "No agents yet")
  h.assert_equals(sidebar:find("worker-1", 1, true), nil)
  h.assert_equals(sidebar:find("demo manager", 1, true), nil)
  h.assert_equals(sidebar:find("/srv/remote", 1, true), nil)
  local remote_workers = fixtures.calls_for(calls, "projects", "workers")
  h.assert_equals(remote_workers[#remote_workers].input.project_id, "p-remote")
  local project_calls = fixtures.calls_for(calls, "projects", "list")
  h.assert_equals(project_calls[#project_calls].input.machine_id, "prod")

  workspace.select_machine("local")
  h.wait_for(2000, function()
    local current = workspace.get_state()
    return current ~= nil and current.selected_machine_id == "local"
      and current.selected_project_id == "p-demo"
      and not current.loading.projects
      and not current.loading.workers
      and not current.loading.sessions
  end, "local machine selection")
  ws = workspace.get_state()
  h.assert_equals(#ws.agents, 3)
  h.assert_contains(h.explorer_text(ws), "worker-1")

  workspace.select_project("p-other")
  h.wait_for(1500, function()
    local current = workspace.get_state()
    return current ~= nil and current.selected_project_id == "p-other"
      and not current.loading.workers
  end, "project selection")
  ws = workspace.get_state()
  h.assert_equals(ws.status.message, "Project: other")
  sidebar = h.explorer_text(ws)
  h.assert_contains(sidebar, "other")
  h.assert_contains(sidebar, "  worker-3\n  complete · qa · agy · gemini")
  h.assert_equals(sidebar:find("demo manager", 1, true), nil)
  h.assert_equals(sidebar:find("worker-1", 1, true), nil)
  h.assert_equals(sidebar:find("worker-2", 1, true), nil)
  local worker_calls = fixtures.calls_for(calls, "projects", "workers")
  h.assert_equals(worker_calls[#worker_calls].input.project_id, "p-other")
end)
