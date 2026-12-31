local h = require("harness")
local fixtures = require("fixtures")
local api = vim.api
local test = h.test

test(":Herdr opens a dedicated workspace tabpage and renders the explorer", function()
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
  h.assert_true(explorer_pos[2] < area_pos[2], "explorer should be to the left of the terminal area")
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
  h.assert_equals(#state.workers, 3)

  local text = h.explorer_text(ws)
  h.assert_contains(text, "herdrctl workspace")
  h.assert_contains(text, "> Local  (local) [connected]")
  h.assert_contains(text, "prod  (ssh) me@prod [offline]")
  h.assert_contains(text, "> demo  /tmp/herdr-demo")
  h.assert_contains(text, "other  /tmp/herdr-other")
  h.assert_contains(text, "[codex] demo manager gpt-5 (working) manager")
  h.assert_contains(text, "[codex] worker-1 gpt-5 (working) worker")
  h.assert_contains(text, "[opencode] worker-2 deepseek (needs approval) worker")
  h.assert_contains(text, "Sessions")
  h.assert_contains(text, "old shell")
  h.assert_contains(text, "Status: Project: demo")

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
  h.assert_contains(text, "unregistered: /tmp/new-project")
  h.assert_contains(text, "Project not registered: /tmp/new-project")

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
  h.assert_contains(h.explorer_text(ws2), "brand-new  /tmp/herdr-brand-new")
  local add_calls = fixtures.calls_for(calls2, "projects", "add")
  h.assert_equals(#add_calls, 1)
  h.assert_equals(add_calls[1].input, {
    name = "brand-new",
    path = "/tmp/herdr-brand-new",
    machine_id = "local",
  })
end)

test("machine, project, and agent selection reloads workers through the backend contract", function()
  local services, state, calls = fixtures.make()
  local ws = h.open_workspace(services, "/tmp/herdr-demo")
  h.assert_equals(h.find_explorer_line(ws, "worker-3"), nil)

  h.activate_explorer_line(ws, "prod  (ssh)")
  h.wait_for(2000, function()
    local current = require("herdrctl.ui.workspace").get_state()
    return current ~= nil and current.selected_machine_id == "prod"
      and current.selected_project_id == "p-remote"
      and not current.loading.projects
      and not current.loading.workers
      and not current.loading.sessions
  end, "remote machine selection")
  ws = require("herdrctl.ui.workspace").get_state()
  h.assert_equals(ws.status.message, "Machine: prod")
  h.assert_contains(h.explorer_text(ws), "> remote  /srv/remote")
  local remote_workers = fixtures.calls_for(calls, "projects", "workers")
  h.assert_equals(remote_workers[#remote_workers].input.project_id, "p-remote")
  h.assert_true(#fixtures.calls_for(calls, "projects", "list") >= 2)
  h.assert_equals(fixtures.calls_for(calls, "projects", "list")[#fixtures.calls_for(calls, "projects", "list")].input.machine_id, "prod")

  h.activate_explorer_line(ws, "Local  (local)")
  h.wait_for(2000, function()
    local current = require("herdrctl.ui.workspace").get_state()
    return current ~= nil and current.selected_machine_id == "local"
      and current.selected_project_id == "p-demo"
      and not current.loading.projects
      and not current.loading.workers
      and not current.loading.sessions
  end, "local machine selection")
  ws = require("herdrctl.ui.workspace").get_state()
  h.assert_equals(#ws.agents, 3)

  h.activate_explorer_line(ws, "other  /tmp/herdr-other")
  h.wait_for(1500, function()
    local current = require("herdrctl.ui.workspace").get_state()
    return current ~= nil and current.selected_project_id == "p-other"
      and not current.loading.workers
  end, "project selection")
  ws = require("herdrctl.ui.workspace").get_state()
  h.assert_equals(ws.status.message, "Project: other")
  local text = h.explorer_text(ws)
  h.assert_contains(text, "[agy] worker-3 gemini (complete) worker")
  local worker_calls = fixtures.calls_for(calls, "projects", "workers")
  h.assert_equals(worker_calls[#worker_calls].input.project_id, "p-other")
end)
