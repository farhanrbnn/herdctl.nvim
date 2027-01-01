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

local function find_line(text, needle)
  for _, line in ipairs(vim.split(text, "\n", { plain = true })) do
    if line:find(needle, 1, true) then
      return line
    end
  end
  return nil
end

local function wait_pulls(ws, opts)
  opts = opts or {}
  h.wait_for(opts.timeout or 2000, function()
    local current = require("herdrctl.ui.workspace").get_state()
    if current ~= ws or current.dialog == nil or current.dialog.feature ~= "pulls" then
      return false
    end
    local state = current.dialog.pulls
    if opts.list_loaded and (state.mode ~= "list" or state.loading or state.error) then
      return false
    end
    if opts.detail_loaded and (state.mode ~= "detail" or state.detail_loading
        or state.detail_error or state.detail == nil) then
      return false
    end
    if opts.error and state.error == nil then
      return false
    end
    if opts.mode and state.mode ~= opts.mode then
      return false
    end
    return true
  end, opts.message or "pulls state")
  return ws.dialog
end

local function wait_dialog_closed(ws)
  h.wait_for(1000, function()
    local current = require("herdrctl.ui.workspace").get_state()
    return current ~= nil and current.dialog == nil
  end, "dialog closes")
end

local function flatten(text)
  local value = tostring(text or ""):gsub("%s+", " ")
  return (value:gsub("^%s+", ""):gsub("%s+$", ""))
end

local function assert_no_raw_newlines(lines, label)
  for _, line in ipairs(lines) do
    h.assert_equals(line:find("[\r\n]"), nil, label .. ": line must not embed line breaks")
  end
end

local function visual_row_highlighted(buf, line_number)
  local ns = api.nvim_get_namespaces()["herdrctl-dialog"]
  if not ns then
    return false
  end
  local marks = api.nvim_buf_get_extmarks(buf, ns, 0, -1, { details = true })
  for _, mark in ipairs(marks) do
    if mark[2] == line_number - 1 and mark[4] and mark[4].line_hl_group == "Visual" then
      return true
    end
  end
  return false
end

local function selected_row_line(screen)
  for line_number, index in pairs(screen.pulls.row_lines or {}) do
    if index == screen.pulls.selected then
      return line_number
    end
  end
  return nil
end

local function sample_pulls()
  return {
    {
      number = 12,
      title = "Add inbox UI",
      url = "https://github.com/acme/demo/pull/12",
      state = "OPEN",
      isDraft = false,
      author = "alice",
      baseRefName = "main",
      headRefName = "feat/inbox",
      reviewDecision = "APPROVED",
      worker = "worker-1",
      assignment = "asg-1",
      body = "Implements inbox UI details.",
      checks = {
        { name = "ci/test", status = "COMPLETED", conclusion = "SUCCESS" },
        { name = "ci/lint", status = "IN_PROGRESS", conclusion = "" },
      },
    },
    {
      number = 13,
      title = "Fix docs",
      url = "https://github.com/acme/demo/pull/13",
      state = "MERGED",
      isDraft = false,
      author = "bob",
      baseRefName = "main",
      headRefName = "docs/worker",
      reviewDecision = "",
      body = "Herdr marker\n<!-- herdr-pr project=p-demo worker=frontend assignment=asg-2 -->",
      checks = {},
    },
    {
      number = 14,
      title = "Chore update",
      url = "https://github.com/acme/demo/pull/14",
      state = "MERGED",
      isDraft = true,
      author = "carol",
      baseRefName = "main",
      headRefName = "chore/draft",
      reviewDecision = "",
      body = "Routine maintenance.",
      checks = {},
    },
  }
end

test("PR markers parse herdr-pr comments, HERDR_PR JSON and legacy marker text", function()
  local model = require("herdrctl.ui.model")
  local comment = model.pull({
    number = 21,
    title = "Comment marker",
    body = "Body\n<!-- herdr-pr project=p-demo worker=backend assignment=asg-comment -->\nmore",
  })
  h.assert_true(comment.is_worker)
  h.assert_equals(comment.worker, "backend")
  h.assert_equals(comment.assignment, "asg-comment")

  local json_marker = model.pull({
    number = 22,
    title = "JSON marker",
    body = 'HERDR_PR: {"project":"p-demo","worker":"frontend","assignment":"asg-json"}',
  })
  h.assert_true(json_marker.is_worker)
  h.assert_equals(json_marker.worker, "frontend")
  h.assert_equals(json_marker.assignment, "asg-json")

  local comment_json = model.pull({
    number = 23,
    title = "Comment JSON marker",
    body = '<!-- HERDR_PR {"project":"p-demo","worker":{"name":"qa"},"assignment":"asg-q"} -->',
  })
  h.assert_true(comment_json.is_worker)
  h.assert_equals(comment_json.worker, "qa")
  h.assert_equals(comment_json.assignment, "asg-q")

  local legacy = model.pull({
    number = 24,
    title = "Legacy words",
    body = "herdr.worker-role=backend\nherdr.assignment=asg-legacy",
  })
  h.assert_true(legacy.is_worker)
  h.assert_equals(legacy.worker, "backend")
  h.assert_equals(legacy.assignment, "asg-legacy")

  local raw_fields = model.pull({
    number = 25,
    title = "Raw fields win",
    worker = "raw-worker",
    assignment = "raw-asg",
    body = "<!-- herdr-pr project=p-demo worker=backend assignment=asg-comment -->",
  })
  h.assert_true(raw_fields.is_worker)
  h.assert_equals(raw_fields.worker, "raw-worker")
  h.assert_equals(raw_fields.assignment, "raw-asg")

  local plain = model.pull({
    number = 26,
    title = "Plain PR",
    body = "No markers here.",
  })
  h.assert_false(plain.is_worker)
  h.assert_equals(plain.worker, nil)
  h.assert_equals(plain.assignment, "")

  local wrong_project = model.pull({
    number = 27,
    title = "Wrong repository marker",
    body = "<!-- herdr-pr project=p-other worker=backend assignment=asg-wrong -->",
  }, nil, "p-demo")
  h.assert_false(wrong_project.is_worker,
    "marker for another project must not identify a worker PR")
  h.assert_equals(wrong_project.worker, nil)
  h.assert_equals(wrong_project.assignment, "")

  local matching_project = model.pull({
    number = 28,
    title = "Matching repository marker",
    body = "<!-- herdr-pr project=p-demo worker=backend assignment=asg-right -->",
  }, nil, "p-demo")
  h.assert_true(matching_project.is_worker)
  h.assert_equals(matching_project.worker, "backend")
  h.assert_equals(matching_project.assignment, "asg-right")
end)

test("PRs list identifies worker PRs and detail shows description, author, branches, review, checks and URL read-only", function()
  local services, state, calls = fixtures.make()
  state.pulls = sample_pulls()
  local ws = h.open_workspace(services, "/tmp/herdr-demo")
  local tabbar = require("herdrctl.ui.tabbar")
  local workspace = require("herdrctl.ui.workspace")
  h.wait_for(1500, function()
    return ws.inbox ~= nil and ws.inbox.loaded == true
  end, "workspace summary loads")
  local span = tabbar.entry_span(ws, "pulls")
  h.assert_true(span ~= nil, "PRs top-right entry is rendered")
  h.focus_win(ws.tabbar_win)
  api.nvim_win_set_cursor(ws.tabbar_win, { 1, span.start_col })
  h.feed("<CR>")
  local screen = wait_pulls(ws, { list_loaded = true, message = "pulls load" })
  local list_calls = fixtures.calls_for(calls, "pulls", "list")
  h.assert_equals(#list_calls, 1)
  h.assert_equals(list_calls[1].input, { project_id = "p-demo" })
  local text = dialog_lines(ws)
  h.assert_contains(text, "Pull requests: 3 (read-only)")
  local row12 = find_line(text, "#12 Add inbox UI")
  local row13 = find_line(text, "#13 Fix docs")
  local row14 = find_line(text, "#14 Chore update")
  h.assert_true(row12 ~= nil and row13 ~= nil and row14 ~= nil)
  h.assert_contains(row12, "[worker] worker-1")
  h.assert_contains(row12, "asg-1")
  h.assert_contains(row12, "OPEN")
  h.assert_contains(row12, "feat/inbox → main")
  h.assert_contains(row13, "[worker] frontend")
  h.assert_contains(row13, "asg-2")
  h.assert_equals(row14:find("worker", 1, true), nil,
    "non-worker PR must not be flagged as a worker PR")
  h.assert_contains(row14, "MERGED")
  h.assert_contains(row14, "draft")

  h.feed("<CR>")
  wait_pulls(ws, { detail_loaded = true, message = "PR detail loads" })
  local get_calls = fixtures.calls_for(calls, "pulls", "get")
  h.assert_equals(#get_calls, 1)
  h.assert_equals(get_calls[1].input, { project_id = "p-demo", number = 12 })
  text = dialog_lines(ws)
  h.assert_contains(text, "#12 Add inbox UI")
  h.assert_contains(text, "URL: https://github.com/acme/demo/pull/12")
  h.assert_contains(text, "State: OPEN · Draft: no · Review: APPROVED")
  h.assert_contains(text, "Author: alice")
  h.assert_contains(text, "Branches: feat/inbox → main")
  h.assert_contains(text, "Worker: worker-1 · Assignment: asg-1")
  h.assert_contains(text, "Checks: 2 (")
  h.assert_contains(text, "  - ci/test — COMPLETED / SUCCESS")
  h.assert_contains(text, "  - ci/lint — IN_PROGRESS")
  h.assert_contains(text, "Description:")
  h.assert_contains(text, "Implements inbox UI details.")
  h.assert_contains(text, "Read-only GitHub view")

  h.feed("<Esc>")
  wait_pulls(ws, { list_loaded = true, message = "back to PR list" })
  h.feed("j")
  h.feed("<CR>")
  wait_pulls(ws, { detail_loaded = true, message = "second PR detail loads" })
  get_calls = fixtures.calls_for(calls, "pulls", "get")
  h.assert_equals(get_calls[2].input, { project_id = "p-demo", number = 13 })
  text = dialog_lines(ws)
  h.assert_contains(text, "URL: https://github.com/acme/demo/pull/13")
  h.assert_contains(text, "Worker: frontend · Assignment: asg-2")
  h.assert_contains(text, "Review: (none)")
  h.assert_contains(text, "Checks: none reported")

  h.feed("<Esc>")
  wait_pulls(ws, { list_loaded = true })
  h.feed("j")
  h.feed("<CR>")
  wait_pulls(ws, { detail_loaded = true, message = "third PR detail loads" })
  text = dialog_lines(ws)
  h.assert_contains(text, "URL: https://github.com/acme/demo/pull/14")
  h.assert_contains(text, "State: MERGED · Draft: yes · Review: (none)")
  h.assert_contains(text, "Worker: no")
  h.assert_contains(text, "Description:")
  h.assert_contains(text, "Routine maintenance.")

  h.feed("<Esc>")
  wait_pulls(ws, { list_loaded = true, message = "back to PR list before close" })
  h.feed("q")
  wait_dialog_closed(ws)
  h.assert_true(screen.closed)
  h.assert_equals(api.nvim_get_current_win(), ws.tabbar_win)
  local allowed = { list = true, get = true }
  for _, call in ipairs(calls) do
    if call.service == "pulls" then
      h.assert_true(allowed[call.method] == true,
        "GitHub operations must stay read-only; saw pulls." .. tostring(call.method))
    end
  end
end)

test("PRs handle loading, empty, failure, retry and missing service states", function()
  local services, state, calls = fixtures.make()
  state.pulls = {}
  local ws = h.open_workspace(services, "/tmp/herdr-demo")
  local workspace = require("herdrctl.ui.workspace")
  local original_pulls = services.pulls
  local original_list = services.pulls.list
  local pending = {}
  services.pulls.list = function(input, cb)
    table.insert(pending, { input = input, cb = cb })
  end
  vim.cmd("HerdrPRs")
  local screen = wait_pulls(ws, { message = "pulls starts loading" })
  h.assert_contains(dialog_lines(ws), "Loading pull requests...")
  h.assert_true(ws.dialog.pulls.loading)
  pending[1].cb(nil, { pulls = {} })
  wait_pulls(ws, { list_loaded = true, message = "empty PR list loads" })
  h.assert_contains(dialog_lines(ws), "No pull requests.")
  h.feed("<Esc>")
  wait_dialog_closed(ws)

  services.pulls.list = original_list
  state.errors["pulls.list"] = {
    kind = "gh_failed",
    message = "gh auth required",
    hint = "Run gh auth login",
    interactive_command = "gh auth login",
  }
  workspace.open_pulls()
  screen = wait_pulls(ws, { error = true, message = "PR list error state" })
  local text = dialog_lines(ws)
  h.assert_contains(text, "Error [gh_failed]: gh auth required")
  h.assert_contains(text, "Hint: Run gh auth login")
  h.assert_contains(text, "Run: gh auth login")
  h.assert_contains(text, "r retry")
  h.assert_equals(ws.last_error.kind, "gh_failed")
  state.errors["pulls.list"] = nil
  h.feed("r")
  wait_pulls(ws, { list_loaded = true, message = "PR list retry succeeds" })
  h.assert_contains(dialog_lines(ws), "No pull requests.")
  h.feed("<Esc>")
  wait_dialog_closed(ws)

  -- Inject an empty pulls service so this exercises missing method handling
  -- even when the real backend module is resolvable on runtimepath.
  services.pulls = {}
  workspace.open_pulls()
  screen = wait_pulls(ws, { error = true, message = "missing pulls service error" })
  text = dialog_lines(ws)
  h.assert_contains(text, "Error [backend_unavailable]:")
  local normalized_text = (text:gsub("%s+", " "))
  h.assert_contains(normalized_text,
    "Error [backend_unavailable]: Backend service 'pulls' does not implement 'list()'")
  h.assert_contains(text, "pulls")
  h.assert_contains(text, "r retry")
  h.assert_true(screen.pulls.error ~= nil)
  h.assert_equals(ws.last_error.kind, "backend_unavailable")
  h.assert_equals(ws.last_error.context, "pulls.list")
  services.pulls = original_pulls
  h.feed("r")
  wait_pulls(ws, { list_loaded = true, message = "missing method retry recovers with injected service" })
  h.assert_contains(dialog_lines(ws), "No pull requests.")
  h.assert_equals(screen.pulls.error, nil)
  h.assert_equals(ws.last_error, nil)
end)

test("PRs render multiline list and detail errors, hints and recovery commands safely", function()
  local services, state, calls = fixtures.make()
  state.pulls = sample_pulls()
  local ws = h.open_workspace(services, "/tmp/herdr-demo")
  local workspace = require("herdrctl.ui.workspace")

  local list_message = "gh failed\r\nList request could not complete " .. string.rep("detail ", 10)
  local list_hint = "Authenticate gh\r\n" .. string.rep("hint detail ", 10)
  local list_run = "gh auth login\r\n" .. string.rep("gh auth status ", 8)
  state.errors["pulls.list"] = {
    kind = "gh_failed",
    message = list_message,
    hint = list_hint,
    interactive_command = list_run,
  }
  workspace.open_pulls()
  local screen = wait_pulls(ws, { error = true, message = "multiline PR list error arrives" })
  h.assert_equals(api.nvim_get_current_win(), screen.win, "PR list error keeps focus")
  local lines = api.nvim_buf_get_lines(screen.buf, 0, -1, false)
  local width = require("herdrctl.ui.model").display_width
  assert_no_raw_newlines(lines, "PR list error")
  for _, line in ipairs(lines) do
    h.assert_true(width(line) <= screen.width, "wrapped PR list error line fits dialog width")
  end
  local text = table.concat(lines, "\n")
  local flat = flatten(text)
  h.assert_contains(flat, flatten("Error [gh_failed]: " .. list_message))
  h.assert_contains(flat, flatten("Hint: " .. list_hint))
  h.assert_contains(flat, flatten("Run: " .. list_run))
  h.assert_contains(text, "r retry · Esc/q close")
  h.assert_true(screen.pulls.error ~= nil)
  h.assert_equals(ws.last_error.kind, "gh_failed")
  h.assert_equals(ws.last_error.context, "pulls.list")
  h.assert_equals(fixtures.count_calls(calls, "pulls", "list"), 1)

  state.errors["pulls.list"] = nil
  h.feed("r")
  screen = wait_pulls(ws, { list_loaded = true, message = "PR list retry recovers" })
  h.assert_equals(screen.pulls.error, nil)
  h.assert_equals(ws.last_error, nil)
  h.assert_contains(dialog_lines(ws), "Pull requests: 3 (read-only)")
  h.assert_equals(fixtures.count_calls(calls, "pulls", "list"), 2)
  h.assert_equals(api.nvim_get_current_win(), screen.win, "PR list retry keeps focus")
  h.assert_equals(screen.pulls.selected, 1)
  local selected_line = selected_row_line(screen)
  h.assert_true(selected_line ~= nil, "selected PR row line exists")
  h.assert_equals(api.nvim_win_get_cursor(screen.win)[1], selected_line)
  h.assert_true(visual_row_highlighted(screen.buf, selected_line),
    "selected PR row highlight preserved after retry")

  h.feed("j")
  h.assert_equals(screen.pulls.selected, 2)
  h.assert_equals(screen.pulls.selected_id, 13)
  local second_line = selected_row_line(screen)
  h.assert_equals(api.nvim_win_get_cursor(screen.win)[1], second_line)
  h.assert_true(visual_row_highlighted(screen.buf, second_line),
    "moved PR selection highlight preserved")

  local detail_message = "gh detail failed\r\nSecond detail line " .. string.rep("detail ", 6)
    .. "\rThird line after lone CR"
  local detail_hint = "Check repository access\r\n" .. string.rep("access detail ", 8)
  local detail_run = "gh pr view 13\r\n" .. string.rep("gh api repos ", 8)
  state.errors["pulls.get"] = {
    kind = "gh_failed",
    message = detail_message,
    hint = detail_hint,
    interactive_command = detail_run,
  }
  h.feed("<CR>")
  h.wait_for(2000, function()
    local dialog = ws.dialog
    return dialog ~= nil and dialog.pulls ~= nil
      and dialog.pulls.mode == "detail"
      and dialog.pulls.detail_loading == false
      and dialog.pulls.detail_error ~= nil
  end, "multiline PR detail error arrives")
  screen = ws.dialog
  h.assert_equals(api.nvim_get_current_win(), screen.win, "PR detail error keeps focus")
  lines = api.nvim_buf_get_lines(screen.buf, 0, -1, false)
  assert_no_raw_newlines(lines, "PR detail error")
  for _, line in ipairs(lines) do
    h.assert_true(width(line) <= screen.width, "wrapped PR detail error line fits dialog width")
  end
  text = table.concat(lines, "\n")
  flat = flatten(text)
  h.assert_contains(flat, flatten("Error [gh_failed]: " .. detail_message))
  h.assert_contains(flat, flatten("Hint: " .. detail_hint))
  h.assert_contains(flat, flatten("Run: " .. detail_run))
  h.assert_contains(text, "r retry · Esc/q back")
  h.assert_true(screen.pulls.detail_error ~= nil)
  h.assert_equals(ws.last_error.kind, "gh_failed")
  h.assert_equals(ws.last_error.context, "pulls.get")
  h.assert_equals(screen.pulls.selected, 2)
  h.assert_equals(screen.pulls.selected_id, 13)
  h.assert_equals(fixtures.count_calls(calls, "pulls", "get"), 1)

  state.errors["pulls.get"] = nil
  h.feed("r")
  screen = wait_pulls(ws, { detail_loaded = true, message = "PR detail retry recovers" })
  h.assert_equals(screen.pulls.detail_error, nil)
  h.assert_equals(ws.last_error, nil)
  h.assert_equals(screen.pulls.detail.number, 13)
  text = dialog_lines(ws)
  h.assert_contains(text, "#13 Fix docs")
  h.assert_contains(text, "URL: https://github.com/acme/demo/pull/13")
  h.assert_equals(fixtures.count_calls(calls, "pulls", "get"), 2)
  h.assert_equals(api.nvim_get_current_win(), screen.win, "PR detail retry keeps focus")

  h.feed("<Esc>")
  screen = wait_pulls(ws, { list_loaded = true, message = "back to PR list after detail retry" })
  h.assert_equals(screen.pulls.selected, 2)
  h.assert_equals(screen.pulls.selected_id, 13)
  selected_line = selected_row_line(screen)
  h.assert_equals(selected_line, second_line)
  h.assert_equals(api.nvim_win_get_cursor(screen.win)[1], selected_line)
  h.assert_true(visual_row_highlighted(screen.buf, selected_line),
    "PR selection and highlight survive detail error and retry")
  h.assert_equals(api.nvim_get_current_win(), screen.win)
  h.feed("q")
  wait_dialog_closed(ws)
end)

test("PRs ignore stale detail callbacks, close on context switch and reflow on resize", function()
  local services, state = fixtures.make()
  state.pulls = sample_pulls()
  local ws = h.open_workspace(services, "/tmp/herdr-demo")
  local workspace = require("herdrctl.ui.workspace")
  local pending = {}
  services.pulls.get = function(input, cb)
    table.insert(pending, { input = input, cb = cb })
  end
  workspace.open_pulls()
  local screen = wait_pulls(ws, { list_loaded = true })
  h.feed("<CR>")
  h.wait_for(1000, function()
    return ws.dialog ~= nil and ws.dialog.pulls.mode == "detail" and #pending == 1
  end, "PR detail request pending")
  h.assert_contains(dialog_lines(ws), "Loading pull request #12...")
  h.feed("<Esc>")
  wait_pulls(ws, { list_loaded = true, message = "cancel pending detail back to list" })
  pending[1].cb(nil, { pull = { number = 12, title = "Stale title", body = "stale" } })
  h.wait_pending(60)
  h.assert_equals(screen.pulls.mode, "list")
  h.assert_equals(dialog_lines(ws):find("Stale title", 1, true), nil,
    "stale detail callback must be ignored after cancellation")

  h.feed("<CR>")
  h.wait_for(1000, function()
    return ws.dialog ~= nil and ws.dialog.pulls.mode == "detail" and #pending == 2
  end, "second PR detail request pending")
  pending[2].cb(nil, { pull = sample_pulls()[1] })
  wait_pulls(ws, { detail_loaded = true, message = "detail response applies" })
  h.assert_contains(dialog_lines(ws), "URL: https://github.com/acme/demo/pull/12")
  local config = api.nvim_win_get_config(screen.win)
  h.assert_true(config.width <= vim.o.columns - 2)

  vim.o.columns = 60
  vim.o.lines = 18
  api.nvim_exec_autocmds("VimResized", {})
  h.wait_for(1000, function()
    return screen.width <= vim.o.columns - 2
  end, "PR detail narrows on resize")
  config = api.nvim_win_get_config(screen.win)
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
  end, "PR detail widens on resize")

  h.feed("r")
  h.wait_for(1000, function()
    return #pending == 3
  end, "detail manual refresh request pending")
  workspace.select_project("p-other")
  h.wait_for(1500, function()
    return ws.selected_project_id == "p-other" and not ws.loading.workers
  end, "context switch while detail pending")
  h.assert_equals(ws.dialog, nil, "context switch closes PR dialog")
  pending[3].cb(nil, { pull = sample_pulls()[1] })
  h.wait_pending(60)
  h.assert_equals(ws.dialog, nil, "stale detail callback must not reopen PR dialog")
  h.assert_equals(ws.selected_project_id, "p-other")
end)
