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

local function wait_inbox(ws, opts)
  opts = opts or {}
  h.wait_for(opts.timeout or 2000, function()
    local current = require("herdrctl.ui.workspace").get_state()
    if current ~= ws or current.dialog == nil or current.dialog.feature ~= "inbox" then
      return false
    end
    local state = current.dialog.inbox
    if opts.loaded and (state.loading or state.error) then
      return false
    end
    if opts.mode and state.mode ~= opts.mode then
      return false
    end
    if opts.detail and state.detail == nil then
      return false
    end
    return true
  end, opts.message or "inbox state")
  return ws.dialog
end

local function wait_dialog_closed(ws)
  h.wait_for(1000, function()
    local current = require("herdrctl.ui.workspace").get_state()
    return current ~= nil and current.dialog == nil
  end, "dialog closes")
end

local function sample_inbox()
  return {
    unread_count = 2,
    urgent_count = 1,
    messages = {
      {
        id = "msg-plan",
        planId = "plan-1",
        kind = "plan",
        title = "Plan alpha",
        priority = "action",
        createdAt = "2026-01-01T00:00:00Z",
        managerTerminal = "t-manager",
        unread = true,
        stale = false,
        decision = nil,
        revision_token = "rev-plan-1",
        body = "Plan body line for alpha.",
      },
      {
        id = "msg-blocker",
        planId = "",
        kind = "blocker",
        title = "Blocked on API",
        priority = "urgent",
        createdAt = "2026-01-01T00:01:00Z",
        managerTerminal = "t-manager",
        unread = true,
        stale = false,
        decision = nil,
        revision_token = "rev-blocker-2",
        body = "Blocker details here.",
      },
      {
        id = "msg-report",
        planId = "",
        kind = "report",
        title = "Worker report",
        priority = "normal",
        createdAt = "2026-01-01T00:02:00Z",
        managerTerminal = "t-manager",
        unread = false,
        stale = false,
        decision = nil,
        revision_token = "rev-report-3",
        body = "Report details.",
      },
    },
  }
end

local function find_line(text, needle)
  for _, line in ipairs(vim.split(text, "\n", { plain = true })) do
    if line:find(needle, 1, true) then
      return line
    end
  end
  return nil
end

test("Inbox top-right entry and Actions fallback show counts and watcher stops on close", function()
  local services, state, calls = fixtures.make({
    inbox_refresh_ms = 40,
  })
  state.inbox = sample_inbox()
  local ws = h.open_workspace(services, "/tmp/herdr-demo", { inbox_refresh_ms = 40 })
  local workspace = require("herdrctl.ui.workspace")
  local tabbar = require("herdrctl.ui.tabbar")
  h.wait_for(1500, function()
    return ws.inbox ~= nil and ws.inbox.loaded == true
      and ws.inbox.unread_count == 2 and ws.inbox.urgent_count == 1
  end, "inbox summary loads")
  h.assert_contains(ws.tabbar_line, "Inbox 2/1")
  h.assert_true(tabbar.entry_span(ws, "inbox") ~= nil)
  h.assert_true(tabbar.entry_span(ws, "dashboard") ~= nil)
  h.assert_true(tabbar.entry_span(ws, "pulls") ~= nil)
  h.assert_true(tabbar.actions_span(ws) ~= nil)

  h.focus_win(ws.tabbar_win)
  local inbox_span = tabbar.entry_span(ws, "inbox")
  api.nvim_win_set_cursor(ws.tabbar_win, { 1, inbox_span.start_col })
  h.feed("<CR>")
  local screen = wait_inbox(ws, { loaded = true, message = "inbox opens from top entry" })
  local text = dialog_lines(ws)
  h.assert_contains(text, "Unread: 2 · Urgent: 1")
  local plan_line = find_line(text, "[plan] Plan alpha")
  local blocker_line = find_line(text, "[blocker] Blocked on API")
  local report_line = find_line(text, "[report] Worker report")
  h.assert_true(plan_line ~= nil and blocker_line ~= nil and report_line ~= nil)
  h.assert_contains(plan_line, "priority:action")
  h.assert_contains(plan_line, "unread")
  h.assert_equals(plan_line:find("urgent", 1, true), nil,
    "routine action priority must not be marked urgent")
  h.assert_contains(blocker_line, "urgent")
  h.feed("<Esc>")
  wait_dialog_closed(ws)
  h.assert_true(screen.closed)

  h.focus_explorer()
  h.feed("p")
  h.wait_menu(ws)
  local menu_text = h.menu_text(ws)
  h.assert_contains(menu_text, "Inbox 2/1")
  h.assert_contains(menu_text, "Dashboard")
  h.assert_contains(menu_text, "PRs")
  h.feed("<Esc>")
  h.wait_for(500, function() return ws.actions_menu == nil end, "menu closes")

  local list_calls_before = fixtures.count_calls(calls, "inbox", "list")
  state.inbox.unread_count = 5
  state.inbox.urgent_count = 2
  h.wait_for(1500, function()
    return ws.inbox ~= nil and ws.inbox.unread_count == 5 and ws.inbox.urgent_count == 2
  end, "watcher updates inbox summary")
  h.assert_true(fixtures.count_calls(calls, "inbox", "list") > list_calls_before)
  h.assert_contains(ws.tabbar_line, "Inbox 5/2")

  vim.cmd("HerdrClose")
  h.assert_false(workspace.is_open())
  h.assert_equals(ws.inbox_timer, nil, "watcher timer stops on close")
  local calls_after_close = fixtures.count_calls(calls, "inbox", "list")
  h.wait_pending(140)
  h.assert_equals(fixtures.count_calls(calls, "inbox", "list"), calls_after_close,
    "no lightweight inbox updates after workspace close")
end)

test("Inbox opens detail, marks read, previews plan action and sends only on explicit confirm", function()
  local services, state, calls = fixtures.make()
  state.inbox = sample_inbox()
  local ws = h.open_workspace(services, "/tmp/herdr-demo")
  h.wait_for(1500, function()
    return ws.inbox ~= nil and ws.inbox.loaded == true
  end, "inbox summary loads")
  local workspace = require("herdrctl.ui.workspace")
  vim.cmd("HerdrInbox")
  local screen = wait_inbox(ws, { loaded = true, message = "inbox opens via command" })
  h.assert_contains(dialog_lines(ws), "Unread: 2 · Urgent: 1")

  h.feed("<CR>")
  wait_inbox(ws, { mode = "detail", detail = true, message = "plan detail loads" })
  local read_calls = fixtures.calls_for(calls, "inbox", "read")
  h.assert_equals(#read_calls, 1)
  h.assert_equals(read_calls[1].input, { project_id = "p-demo", id = "msg-plan" })
  local detail_text = dialog_lines(ws)
  h.assert_contains(detail_text, "Title: Plan alpha")
  h.assert_contains(detail_text, "ID: msg-plan · Kind: plan · Plan: plan-1")
  h.assert_contains(detail_text, "Recipient: t-manager")
  h.assert_contains(detail_text, "Revision: rev-plan-1")
  h.assert_contains(detail_text, "Plan body line for alpha.")
  h.assert_contains(detail_text, "Actions: approve (a) · request revision (v) · reject (x)")
  h.wait_for(1000, function()
    return ws.inbox.unread_count == 1 and state.inbox.unread_count == 1
  end, "read updates unread count")
  h.assert_contains(ws.tabbar_line, "Inbox 1/1")

  h.feed("a")
  wait_inbox(ws, { mode = "compose", message = "compose opens" })
  h.assert_contains(dialog_lines(ws), "Action: approve")
  h.assert_contains(dialog_lines(ws), "Note (optional):")
  h.feed("eLooks good<Esc>")
  h.wait_for(1000, function()
    return screen.inbox.editing == false and screen.inbox.note == "Looks good"
  end, "note edit commits")
  h.assert_contains(dialog_lines(ws), "Note (optional): Looks good")
  h.feed("s")
  wait_inbox(ws, { mode = "preview", message = "preview opens" })
  local preview = dialog_lines(ws)
  h.assert_contains(preview, "ID: msg-plan · Plan: plan-1")
  h.assert_contains(preview, "Recipient: t-manager")
  h.assert_contains(preview, "Revision: rev-plan-1")
  h.assert_contains(preview, "[HERDR INBOX ACTION] message=msg-plan plan=plan-1 action=approve")
  h.assert_contains(preview, "Tech Lead note: Looks good")
  h.assert_contains(preview, "s/Enter confirm send · Esc/q cancel")
  h.assert_equals(fixtures.count_calls(calls, "inbox", "respond"), 0,
    "preview must not send before explicit confirmation")

  h.feed("s")
  wait_dialog_closed(ws)
  local respond_calls = fixtures.calls_for(calls, "inbox", "respond")
  h.assert_equals(#respond_calls, 1)
  h.assert_equals(respond_calls[1].input, {
    project_id = "p-demo",
    id = "msg-plan",
    planId = "plan-1",
    managerTerminal = "t-manager",
    revision_token = "rev-plan-1",
    action = "approve",
    note = "Looks good",
    confirmed = true,
  })
  h.assert_equals(ws.status.kind, "success")
  h.assert_contains(ws.status.message, "Inbox approve sent to t-manager (approve)")
  h.assert_equals(api.nvim_get_current_win(), ws.explorer_win)
  h.assert_equals(state.inbox.messages[1].decision, "approve")

  h.assert_true(workspace.open_inbox() ~= nil)
  screen = wait_inbox(ws, { loaded = true, message = "inbox reopens" })
  h.assert_contains(dialog_lines(ws), "decision:approve")
  h.feed("<CR>")
  wait_inbox(ws, { mode = "detail", detail = true, message = "decided detail loads" })
  h.assert_contains(dialog_lines(ws), "Actions disabled: decision already recorded (approve).")
  h.feed("a")
  h.wait_pending(80)
  h.assert_equals(screen.inbox.mode, "detail", "decided message blocks actions")
  h.assert_equals(fixtures.count_calls(calls, "inbox", "respond"), 1,
    "duplicate decision must not send")
end)

test("Inbox reply requires note; revise/reject allow optional note; preview cancellation sends nothing", function()
  local services, state, calls = fixtures.make()
  state.inbox = sample_inbox()
  state.inbox.messages = {
    {
      id = "msg-blocker",
      planId = "",
      kind = "blocker",
      title = "Blocked on API",
      priority = "urgent",
      managerTerminal = "t-manager",
      unread = true,
      stale = false,
      revision_token = "rev-blocker-2",
      body = "Blocker details here.",
    },
  }
  state.inbox.unread_count = 1
  state.inbox.urgent_count = 1
  local ws = h.open_workspace(services, "/tmp/herdr-demo")
  local workspace = require("herdrctl.ui.workspace")
  h.wait_for(1500, function()
    return ws.inbox ~= nil and ws.inbox.loaded == true
  end, "inbox summary loads")
  workspace.open_inbox()
  local screen = wait_inbox(ws, { loaded = true })
  h.feed("<CR>")
  wait_inbox(ws, { mode = "detail", detail = true })
  h.feed("p")
  wait_inbox(ws, { mode = "compose" })
  h.assert_contains(dialog_lines(ws), "Note (required):")
  h.feed("s")
  h.wait_pending(60)
  h.assert_equals(screen.inbox.mode, "compose")
  h.assert_contains(dialog_lines(ws), "Error [validation]: Reply note is required")
  h.assert_equals(fixtures.count_calls(calls, "inbox", "respond"), 0,
    "blank reply must be rejected before preview/send")
  h.feed("<Esc>")
  wait_inbox(ws, { mode = "detail" })
  h.feed("p")
  wait_inbox(ws, { mode = "compose" })
  h.feed("eChecked API<Esc>")
  h.wait_for(1000, function()
    return screen.inbox.editing == false and screen.inbox.note == "Checked API"
  end, "reply note commits")
  h.feed("s")
  wait_inbox(ws, { mode = "preview" })
  local preview = dialog_lines(ws)
  h.assert_contains(preview, "[HERDR INBOX ACTION] message=msg-blocker plan= action=reply")
  h.assert_contains(preview, "Tech Lead note: Checked API")
  h.assert_contains(preview, "Recipient: t-manager")
  h.assert_contains(preview, "Revision: rev-blocker-2")
  h.feed("<Esc>")
  wait_inbox(ws, { mode = "detail" })
  h.assert_equals(fixtures.count_calls(calls, "inbox", "respond"), 0,
    "cancelling preview must not send")
  h.feed("p")
  wait_inbox(ws, { mode = "compose" })
  h.feed("eChecked API<Esc>")
  h.wait_for(1000, function()
    return screen.inbox.editing == false
  end, "reply note commits again")
  h.feed("s")
  wait_inbox(ws, { mode = "preview" })
  h.feed("s")
  wait_dialog_closed(ws)
  local replies = fixtures.calls_for(calls, "inbox", "respond")
  h.assert_equals(#replies, 1)
  h.assert_equals(replies[1].input.action, "reply")
  h.assert_equals(replies[1].input.note, "Checked API")
  h.assert_equals(replies[1].input.confirmed, true)
  h.assert_equals(state.inbox.messages[1].decision, "reply")

  state.inbox = sample_inbox()
  state.inbox.messages = { state.inbox.messages[1] }
  h.wait_pending(40)
  workspace.select_project("p-other")
  h.wait_for(1200, function()
    return ws.selected_project_id == "p-other" and not ws.loading.workers
  end, "switch project for optional note action")
  workspace.select_project("p-demo")
  h.wait_for(1200, function()
    return ws.selected_project_id == "p-demo" and not ws.loading.workers
  end, "switch back for optional note action")
  workspace.open_inbox()
  screen = wait_inbox(ws, { loaded = true, message = "plan inbox opens" })
  h.feed("<CR>")
  wait_inbox(ws, { mode = "detail", detail = true })
  h.feed("v")
  wait_inbox(ws, { mode = "compose" })
  h.feed("s")
  wait_inbox(ws, { mode = "preview" })
  preview = dialog_lines(ws)
  h.assert_contains(preview, "[HERDR INBOX ACTION] message=msg-plan plan=plan-1 action=revise")
  h.assert_equals(preview:find("Tech Lead note:", 1, true), nil,
    "optional omitted note must not add a Tech Lead note line")
  h.feed("s")
  wait_dialog_closed(ws)
  local revise = fixtures.calls_for(calls, "inbox", "respond")
  h.assert_equals(#revise, 2)
  h.assert_equals(revise[2].input.action, "revise")
  h.assert_equals(revise[2].input.note, "")
  h.assert_equals(state.inbox.messages[1].decision, "revise")

  state.inbox = sample_inbox()
  state.inbox.messages = { state.inbox.messages[1] }
  h.wait_pending(40)
  workspace.open_inbox()
  screen = wait_inbox(ws, { loaded = true, message = "reject inbox opens" })
  h.feed("<CR>")
  wait_inbox(ws, { mode = "detail", detail = true })
  h.feed("x")
  wait_inbox(ws, { mode = "compose" })
  h.feed("eNot aligned<Esc>")
  h.wait_for(1000, function()
    return screen.inbox.editing == false
  end, "reject note commits")
  h.feed("s")
  wait_inbox(ws, { mode = "preview" })
  h.assert_contains(dialog_lines(ws),
    "[HERDR INBOX ACTION] message=msg-plan plan=plan-1 action=reject")
  h.assert_contains(dialog_lines(ws), "Tech Lead note: Not aligned")
  h.feed("s")
  wait_dialog_closed(ws)
  local reject = fixtures.calls_for(calls, "inbox", "respond")
  h.assert_equals(#reject, 3)
  h.assert_equals(reject[3].input.action, "reject")
  h.assert_equals(reject[3].input.note, "Not aligned")
end)

test("Inbox blocks stale, decided and mismatched actions and never retries uncertain sends", function()
  local services, state, calls = fixtures.make()
  state.inbox = {
    unread_count = 1,
    urgent_count = 0,
    messages = {
      {
        id = "msg-stale",
        planId = "plan-s",
        kind = "plan",
        title = "Superseded plan",
        priority = "action",
        managerTerminal = "t-manager",
        unread = true,
        stale = true,
        revision_token = "rev-s",
      },
      {
        id = "msg-decided",
        planId = "plan-d",
        kind = "plan",
        title = "Decided plan",
        priority = "action",
        managerTerminal = "t-manager",
        unread = false,
        stale = false,
        decision = "approve",
        revision_token = "rev-d",
      },
      {
        id = "msg-ok",
        planId = "plan-o",
        kind = "plan",
        title = "Ready plan",
        priority = "action",
        managerTerminal = "t-manager",
        unread = false,
        stale = false,
        decision = nil,
        revision_token = "rev-o",
        body = "Ready body",
      },
    },
  }
  local ws = h.open_workspace(services, "/tmp/herdr-demo")
  local workspace = require("herdrctl.ui.workspace")
  h.wait_for(1500, function()
    return ws.inbox ~= nil and ws.inbox.loaded == true
  end, "inbox summary loads")
  workspace.open_inbox()
  local screen = wait_inbox(ws, { loaded = true })

  h.feed("<CR>")
  wait_inbox(ws, { mode = "detail", detail = true })
  h.assert_contains(dialog_lines(ws), "Actions disabled: message is stale.")
  h.feed("a")
  h.wait_pending(50)
  h.assert_equals(screen.inbox.mode, "detail", "stale message blocks actions")
  h.feed("<Esc>")
  wait_inbox(ws, { mode = "list" })
  h.feed("j")
  h.feed("<CR>")
  wait_inbox(ws, { mode = "detail", detail = true })
  h.assert_contains(dialog_lines(ws), "Actions disabled: decision already recorded (approve).")
  h.feed("v")
  h.wait_pending(50)
  h.assert_equals(screen.inbox.mode, "detail", "decided message blocks actions")

  h.feed("<Esc>")
  wait_inbox(ws, { mode = "list" })
  h.feed("j")
  h.feed("<CR>")
  wait_inbox(ws, { mode = "detail", detail = true })
  h.feed("a")
  wait_inbox(ws, { mode = "compose" })
  h.feed("s")
  wait_inbox(ws, { mode = "preview" })
  screen.inbox.detail.revision_token = "rev-tampered"
  h.feed("s")
  h.wait_pending(80)
  h.assert_contains(dialog_lines(ws), "Error [mismatch]:")
  h.assert_equals(fixtures.count_calls(calls, "inbox", "respond"), 0,
    "revision mismatch must block before backend send")
  h.feed("s")
  h.wait_pending(50)
  h.assert_equals(fixtures.count_calls(calls, "inbox", "respond"), 0,
    "blocked preview cannot confirm again")
  h.feed("<Esc>")
  wait_inbox(ws, { mode = "detail" })
  h.assert_contains(dialog_lines(ws), "Action not sent; press r to refresh the message before trying again.")
  h.feed("a")
  h.wait_pending(50)
  h.assert_equals(screen.inbox.mode, "detail", "blocked send requires refresh")
  h.feed("r")
  wait_inbox(ws, { mode = "detail", detail = true })
  h.assert_equals(screen.inbox.detail.revision_token, "rev-o")
  h.assert_equals(screen.inbox.blocked_after_error, false)

  state.errors["inbox.respond"] = { kind = "timeout", message = "Send timed out" }
  h.feed("a")
  wait_inbox(ws, { mode = "compose" })
  h.feed("s")
  wait_inbox(ws, { mode = "preview" })
  h.feed("s")
  h.wait_for(1000, function()
    return fixtures.count_calls(calls, "inbox", "respond") == 1
      and screen.inbox.respond_error ~= nil
  end, "respond timeout arrives")
  local timeout_text = dialog_lines(ws)
  h.assert_contains(timeout_text, "Error [timeout]: Send timed out")
  h.assert_contains(timeout_text,
    "Delivery outcome uncertain; check the manager terminal before any further action.")
  h.assert_contains(timeout_text, "Esc/q back · no automatic retry")
  h.assert_equals(timeout_text:find("refresh required before another attempt", 1, true), nil,
    "uncertain delivery must not encourage retry")
  h.assert_false(screen.inbox.submitting)
  h.wait_pending(80)
  h.assert_equals(fixtures.count_calls(calls, "inbox", "respond"), 1,
    "uncertain send is never retried automatically")
  h.feed("s")
  h.wait_pending(50)
  h.assert_equals(fixtures.count_calls(calls, "inbox", "respond"), 1,
    "preview blocks repeated confirm after uncertain send")
  h.feed("<Esc>")
  wait_inbox(ws, { mode = "detail" })
  h.assert_contains(dialog_lines(ws), "Actions disabled: delivery outcome is uncertain.")
  h.assert_contains(dialog_lines(ws),
    "Check the manager terminal (t-manager) before any further action.")
  h.feed("r")
  wait_inbox(ws, { mode = "detail", detail = true })
  h.assert_contains(dialog_lines(ws), "Actions disabled: delivery outcome is uncertain.")
  h.assert_contains(dialog_lines(ws), "Check the manager terminal (t-manager) before any further action.")
  h.feed("a")
  h.wait_pending(50)
  h.assert_equals(screen.inbox.mode, "detail", "uncertain delivery stays blocked after refresh")
  h.assert_equals(fixtures.count_calls(calls, "inbox", "respond"), 1)

  h.feed("<Esc>")
  wait_inbox(ws, { mode = "list" })
  h.feed("<Esc>")
  wait_dialog_closed(ws)
  state.errors["inbox.respond"] = nil
  workspace.open_inbox()
  screen = wait_inbox(ws, { loaded = true, message = "inbox reopens after uncertain block" })
  h.feed("j")
  h.feed("j")
  h.feed("<CR>")
  wait_inbox(ws, { mode = "detail", detail = true })
  state.errors["inbox.respond"] = { kind = "send_failed", message = "hc send exited 1" }
  h.feed("a")
  wait_inbox(ws, { mode = "compose" })
  h.feed("s")
  wait_inbox(ws, { mode = "preview" })
  h.feed("s")
  h.wait_for(1000, function()
    return fixtures.count_calls(calls, "inbox", "respond") == 2
      and screen.inbox.respond_error ~= nil
  end, "definitive send failure arrives")
  timeout_text = dialog_lines(ws)
  h.assert_contains(timeout_text, "Error [send_failed]: hc send exited 1")
  h.assert_contains(timeout_text, "Send failed and nothing was sent; refresh (r) before trying again.")
  h.assert_equals(timeout_text:find("check the manager terminal", 1, true), nil,
    "definitive failure is distinguished from uncertain delivery")
  h.feed("<Esc>")
  wait_inbox(ws, { mode = "detail" })
  h.assert_contains(dialog_lines(ws), "Send failed and nothing was sent; press r to refresh before trying again.")
  h.feed("r")
  wait_inbox(ws, { mode = "detail", detail = true })
  state.errors["inbox.respond"] = nil
  h.feed("a")
  wait_inbox(ws, { mode = "compose" })
  h.feed("s")
  wait_inbox(ws, { mode = "preview" })
  h.feed("s")
  wait_dialog_closed(ws)
  h.assert_equals(fixtures.count_calls(calls, "inbox", "respond"), 3)
  h.assert_equals(ws.status.kind, "success")
end)

test("Inbox renders multiline timeout errors with a note safely and keeps uncertain guidance visible", function()
  local function flatten(text)
    local value = tostring(text or ""):gsub("%s+", " ")
    return (value:gsub("^%s+", ""):gsub("%s+$", ""))
  end

  local function open_slow_approve_preview()
    local services, state, calls = fixtures.make()
    state.inbox = {
      unread_count = 1,
      urgent_count = 0,
      messages = {
        {
          id = "msg-plan",
          planId = "plan-1",
          kind = "plan",
          title = "Plan alpha",
          priority = "action",
          managerTerminal = "t-manager",
          unread = true,
          stale = false,
          decision = nil,
          revision_token = "rev-plan-1",
          body = "Plan body.",
        },
      },
    }
    local ws = h.open_workspace(services, "/tmp/herdr-demo")
    local workspace = require("herdrctl.ui.workspace")
    h.wait_for(1500, function()
      return ws.inbox ~= nil and ws.inbox.loaded == true
    end, "summary loads for timeout case")
    workspace.open_inbox()
    local screen = wait_inbox(ws, { loaded = true })
    h.feed("<CR>")
    wait_inbox(ws, { mode = "detail", detail = true })
    h.feed("a")
    wait_inbox(ws, { mode = "compose" })
    h.feed("eSlow approve<Esc>")
    h.wait_for(1000, function()
      return screen.inbox.editing == false and screen.inbox.note == "Slow approve"
    end, "slow approve note commits")
    h.feed("s")
    wait_inbox(ws, { mode = "preview" })
    return services, state, calls, ws, screen
  end

  for _, separator in ipairs({ "\n", "\r\n", "\r" }) do
    local _, state, calls, ws, screen = open_slow_approve_preview()
    local preview = dialog_lines(ws)
    h.assert_contains(preview,
      "[HERDR INBOX ACTION] message=msg-plan plan=plan-1 action=approve")
    h.assert_contains(preview, "Tech Lead note: Slow approve")
    h.assert_equals(screen.inbox.preview_wire,
      "[HERDR INBOX ACTION] message=msg-plan plan=plan-1 action=approve\nTech Lead note: Slow approve",
      "preview wire keeps its exact newline layout")
    local message = "hc send t-manager [HERDR INBOX ACTION] message=msg-plan plan=plan-1 action=approve"
      .. separator .. "Tech Lead note: Slow approve timed out after 150 ms"
    local hint = "The Herdr command did not finish in time; retry or check the machine connection."
    state.errors["inbox.respond"] = {
      kind = "timeout",
      message = message,
      hint = hint,
      sent = false,
      delivered = false,
      uncertain = true,
      delivery_uncertain = true,
      reservation_status = "uncertain",
      action = "approve",
      message_id = "msg-plan",
      plan_id = "plan-1",
      revision_token = "rev-plan-1",
    }
    h.feed("s")
    h.wait_for(1000, function()
      return fixtures.count_calls(calls, "inbox", "respond") == 1
        and screen.inbox.respond_error ~= nil
        and screen.inbox.submitting == false
    end, "integrated timer timeout arrives")
    local lines = api.nvim_buf_get_lines(screen.buf, 0, -1, false)
    local text = table.concat(lines, "\n")
    for _, line in ipairs(lines) do
      h.assert_equals(line:find("[\r\n]"), nil,
        "multiline timeout buffer line must not embed line breaks")
    end
    local flat = flatten(text)
    h.assert_contains(flat,
      "Error [timeout]: hc send t-manager [HERDR INBOX ACTION] message=msg-plan plan=plan-1 action=approve Tech Lead note: Slow approve timed out after 150 ms")
    h.assert_contains(flat, "Hint: " .. hint)
    h.assert_contains(text,
      "Delivery outcome uncertain; check the manager terminal before any further action.")
    h.assert_contains(text, "Esc/q back · no automatic retry")
    h.assert_equals(text:find("Sending...", 1, true), nil,
      "timeout must clear Sending state")
    h.assert_equals(text:find("nothing was sent", 1, true), nil,
      "uncertain timeout must not claim nothing was sent")
    h.assert_equals(text:find("refresh required before another attempt", 1, true), nil,
      "uncertain timeout must not encourage retry")
    h.assert_equals(screen.inbox.mode, "preview")
    h.assert_false(screen.inbox.submitting)
    h.assert_equals(api.nvim_get_current_win(), screen.win, "failed send keeps dialog focus")
    local respond = fixtures.calls_for(calls, "inbox", "respond")
    h.assert_equals(#respond, 1)
    h.assert_equals(respond[1].input, {
      project_id = "p-demo",
      id = "msg-plan",
      planId = "plan-1",
      managerTerminal = "t-manager",
      revision_token = "rev-plan-1",
      action = "approve",
      note = "Slow approve",
      confirmed = true,
    }, "wire input and note stay unchanged")
    h.feed("s")
    h.wait_pending(80)
    h.assert_equals(fixtures.count_calls(calls, "inbox", "respond"), 1,
      "repeated confirm after uncertain timeout must not call backend again")
    h.assert_equals(screen.inbox.mode, "preview", "repeated confirm stays blocked")
    h.feed("<Esc>")
    wait_inbox(ws, { mode = "detail" })
    h.assert_contains(dialog_lines(ws), "Actions disabled: delivery outcome is uncertain.")
    h.assert_contains(dialog_lines(ws),
      "Check the manager terminal (t-manager) before any further action.")
    h.feed("r")
    wait_inbox(ws, { mode = "detail", detail = true })
    h.assert_contains(dialog_lines(ws), "Actions disabled: delivery outcome is uncertain.")
    h.feed("a")
    h.wait_pending(50)
    h.assert_equals(screen.inbox.mode, "detail", "uncertain timeout stays blocked after refresh")
    h.assert_equals(fixtures.count_calls(calls, "inbox", "respond"), 1)
    vim.cmd("HerdrClose")
  end
end)

test("Inbox renders multiline loading errors, hints and recovery commands safely and retries", function()
  local function flatten(text)
    local value = tostring(text or ""):gsub("%s+", " ")
    return (value:gsub("^%s+", ""):gsub("%s+$", ""))
  end

  local services, state = fixtures.make()
  state.inbox = sample_inbox()
  local ws = h.open_workspace(services, "/tmp/herdr-demo")
  local workspace = require("herdrctl.ui.workspace")
  h.wait_for(1500, function()
    return ws.inbox ~= nil and ws.inbox.loaded == true
  end, "summary loads for multiline list error")
  local message = "Inbox backend failed\r\nSecond line of the failure " .. string.rep("detail ", 10)
  local hint = "Check backend status\r\n" .. string.rep("hint detail ", 10)
  local run = "hc inbox list\r\n" .. string.rep("hc inbox inspect ", 8)
  state.errors["inbox.list"] = {
    kind = "backend_unavailable",
    message = message,
    hint = hint,
    interactive_command = run,
  }
  workspace.open_inbox()
  h.wait_for(1500, function()
    return ws.dialog ~= nil and ws.dialog.inbox ~= nil
      and ws.dialog.inbox.loading == false and ws.dialog.inbox.error ~= nil
  end, "multiline inbox list error arrives")
  local screen = ws.dialog
  h.assert_equals(api.nvim_get_current_win(), screen.win, "inbox list error keeps focus")
  local lines = api.nvim_buf_get_lines(screen.buf, 0, -1, false)
  local text = table.concat(lines, "\n")
  local width = require("herdrctl.ui.model").display_width
  for _, line in ipairs(lines) do
    h.assert_equals(line:find("[\r\n]"), nil, "no embedded line breaks in inbox error")
    h.assert_true(width(line) <= screen.width, "wrapped inbox error line fits dialog width")
  end
  local flat = flatten(text)
  h.assert_contains(flat, flatten("Error [backend_unavailable]: " .. message))
  h.assert_contains(flat, flatten("Hint: " .. hint))
  h.assert_contains(flat, flatten("Run: " .. run))
  h.assert_contains(text, "r retry · Esc/q close")
  h.assert_equals(ws.last_error.kind, "backend_unavailable")
  state.errors["inbox.list"] = nil
  h.feed("r")
  wait_inbox(ws, { loaded = true, message = "inbox list retry recovers" })
  h.assert_equals(screen.inbox.error, nil)
  h.assert_equals(ws.last_error, nil)
  h.assert_contains(dialog_lines(ws), "Unread: 2 · Urgent: 1")
  h.assert_equals(api.nvim_get_current_win(), screen.win)
  vim.cmd("HerdrClose")
end)

test("Inbox reports state_error delivery states and distinguishes uncertain or malformed outcomes", function()
  local function open_action_case()
    local services, state, calls = fixtures.make()
    state.inbox = {
      unread_count = 1,
      urgent_count = 0,
      messages = {
        {
          id = "msg-plan",
          planId = "plan-1",
          kind = "plan",
          title = "Plan alpha",
          priority = "action",
          managerTerminal = "t-manager",
          unread = true,
          stale = false,
          decision = nil,
          revision_token = "rev-plan-1",
          body = "Plan body.",
        },
      },
    }
    local ws = h.open_workspace(services, "/tmp/herdr-demo")
    local workspace = require("herdrctl.ui.workspace")
    h.wait_for(1500, function()
      return ws.inbox ~= nil and ws.inbox.loaded == true
    end, "summary loads")
    workspace.open_inbox()
    local screen = wait_inbox(ws, { loaded = true })
    h.feed("<CR>")
    wait_inbox(ws, { mode = "detail", detail = true })
    h.feed("a")
    wait_inbox(ws, { mode = "compose" })
    h.feed("s")
    wait_inbox(ws, { mode = "preview" })
    return services, state, calls, ws, screen
  end

  -- Delivered after state_error (persistence failed): accurate delivered state.
  local services, state, calls, ws, screen = open_action_case()
  state.errors["inbox.respond"] = {
    kind = "state_error",
    message = "State update failed after delivery",
    sent = true,
    delivered = true,
    uncertain = false,
    decision = "approve",
  }
  h.feed("s")
  h.wait_for(1000, function()
    return fixtures.count_calls(calls, "inbox", "respond") == 1
      and screen.inbox.respond_error ~= nil
  end, "delivered state_error arrives")
  local text = dialog_lines(ws)
  h.assert_contains(text, "Error [state_error]: State update failed after delivery")
  h.assert_contains(text, "Delivered to t-manager (decision: approve).")
  h.assert_contains(text, "Do not send again; this action stays blocked.")
  h.assert_contains(text, "Warning: inbox state persistence failed; do not retry.")
  h.assert_contains(text, "Esc/q back · delivered; do not retry")
  h.assert_equals(text:find("nothing was sent", 1, true), nil)
  h.assert_equals(text:find("refresh required before another attempt", 1, true), nil)
  h.assert_equals(text:find("check the manager terminal", 1, true), nil)
  h.assert_equals(screen.inbox.mode, "preview")
  h.feed("s")
  h.wait_pending(60)
  h.assert_equals(fixtures.count_calls(calls, "inbox", "respond"), 1,
    "delivered state stays blocked")
  h.feed("<Esc>")
  wait_inbox(ws, { mode = "detail" })
  text = dialog_lines(ws)
  h.assert_contains(text, "Actions disabled: delivered to t-manager (decision: approve).")
  h.assert_contains(text, "Do not send again; this action stays blocked.")
  h.assert_contains(text, "Warning: inbox state persistence failed; do not retry.")
  h.assert_equals(text:find("decision already recorded", 1, true), nil)
  h.feed("r")
  wait_inbox(ws, { mode = "detail", detail = true })
  h.assert_contains(dialog_lines(ws), "Actions disabled: delivered to t-manager (decision: approve).")
  h.feed("a")
  h.wait_pending(50)
  h.assert_equals(screen.inbox.mode, "detail", "delivered block survives reread")
  h.assert_equals(fixtures.count_calls(calls, "inbox", "respond"), 1)
  vim.cmd("HerdrClose")

  -- Duplicate/already-delivered state_error with exact delivery payload.
  services, state, calls, ws, screen = open_action_case()
  state.errors["inbox.respond"] = {
    kind = "state_error",
    message = "Decision already delivered",
    sent = true,
    delivered = true,
    uncertain = false,
    decision = "approve",
    duplicate = true,
    persistence_failed = false,
  }
  h.feed("s")
  h.wait_for(1000, function()
    return fixtures.count_calls(calls, "inbox", "respond") == 1
      and screen.inbox.respond_error ~= nil
  end, "already delivered state_error arrives")
  text = dialog_lines(ws)
  h.assert_contains(text, "Error [state_error]: Decision already delivered")
  h.assert_contains(text, "Already delivered to t-manager (decision: approve).")
  h.assert_contains(text, "Do not send again; this action stays blocked.")
  h.assert_contains(text, "Esc/q back · delivered; do not retry")
  h.assert_equals(text:find("Warning: inbox state persistence failed", 1, true), nil,
    "no persistence failure warning when state_error is only a duplicate")
  h.assert_equals(text:find("nothing was sent", 1, true), nil)
  h.assert_equals(text:find("check the manager terminal", 1, true), nil)
  h.feed("s")
  h.wait_pending(60)
  h.assert_equals(fixtures.count_calls(calls, "inbox", "respond"), 1)
  h.feed("<Esc>")
  wait_inbox(ws, { mode = "detail" })
  h.assert_contains(dialog_lines(ws), "Actions disabled: already delivered to t-manager (decision: approve).")
  h.feed("a")
  h.wait_pending(50)
  h.assert_equals(screen.inbox.mode, "detail")
  vim.cmd("HerdrClose")

  -- uncertain_delivery with sent=false but uncertain=true stays blocked, no retry.
  services, state, calls, ws, screen = open_action_case()
  state.errors["inbox.respond"] = {
    kind = "uncertain_delivery",
    message = "Delivery could not be confirmed",
    sent = false,
    uncertain = true,
  }
  h.feed("s")
  h.wait_for(1000, function()
    return fixtures.count_calls(calls, "inbox", "respond") == 1
      and screen.inbox.respond_error ~= nil
  end, "uncertain_delivery arrives")
  text = dialog_lines(ws)
  h.assert_contains(text, "Error [uncertain_delivery]: Delivery could not be confirmed")
  h.assert_contains(text, "Delivery outcome uncertain; check the manager terminal before any further action.")
  h.assert_contains(text, "Esc/q back · no automatic retry")
  h.assert_equals(text:find("nothing was sent", 1, true), nil)
  h.assert_equals(text:find("Delivered to t-manager", 1, true), nil)
  h.wait_pending(80)
  h.assert_equals(fixtures.count_calls(calls, "inbox", "respond"), 1,
    "uncertain_delivery is never retried automatically")
  h.feed("s")
  h.wait_pending(50)
  h.assert_equals(fixtures.count_calls(calls, "inbox", "respond"), 1)
  h.feed("<Esc>")
  wait_inbox(ws, { mode = "detail" })
  h.assert_contains(dialog_lines(ws), "Actions disabled: delivery outcome is uncertain.")
  h.assert_contains(dialog_lines(ws),
    "Check the manager terminal (t-manager) before any further action.")
  h.feed("r")
  wait_inbox(ws, { mode = "detail", detail = true })
  h.assert_contains(dialog_lines(ws), "Actions disabled: delivery outcome is uncertain.")
  h.feed("a")
  h.wait_pending(50)
  h.assert_equals(screen.inbox.mode, "detail")
  h.assert_equals(fixtures.count_calls(calls, "inbox", "respond"), 1)
  vim.cmd("HerdrClose")

  -- Malformed or missing success payload without definitive failure.
  services, state, calls, ws, screen = open_action_case()
  local respond_count = 0
  local response_payload = nil
  services.inbox.respond = function(input, cb)
    respond_count = respond_count + 1
    vim.schedule(function()
      cb(nil, response_payload)
    end)
  end
  h.feed("s")
  h.wait_for(1000, function()
    return respond_count == 1 and screen.inbox.respond_error ~= nil
  end, "missing success payload arrives")
  text = dialog_lines(ws)
  h.assert_contains(text, "Delivery outcome uncertain; response did not confirm whether the message was sent.")
  h.assert_contains(text, "Check the manager terminal before any further action.")
  h.assert_contains(text, "Esc/q back · no automatic retry")
  h.assert_equals(text:find("nothing was sent", 1, true), nil,
    "missing success payload must not claim nothing was sent")
  h.assert_equals(text:find("Delivered to t-manager", 1, true), nil)
  h.feed("s")
  h.wait_pending(60)
  h.assert_equals(respond_count, 1, "malformed outcome must not auto retry")
  h.feed("<Esc>")
  wait_inbox(ws, { mode = "detail" })
  h.assert_contains(dialog_lines(ws), "Actions disabled: delivery outcome is uncertain.")
  h.feed("r")
  wait_inbox(ws, { mode = "detail", detail = true })
  h.assert_contains(dialog_lines(ws), "Actions disabled: delivery outcome is uncertain.")
  vim.cmd("HerdrClose")

  services, state, calls, ws, screen = open_action_case()
  respond_count = 0
  response_payload = { decision = "approve" }
  services.inbox.respond = function(input, cb)
    respond_count = respond_count + 1
    vim.schedule(function()
      cb(nil, response_payload)
    end)
  end
  h.feed("s")
  h.wait_for(1000, function()
    return respond_count == 1 and screen.inbox.respond_error ~= nil
  end, "malformed success payload arrives")
  text = dialog_lines(ws)
  h.assert_contains(text, "Delivery outcome uncertain; response did not confirm whether the message was sent.")
  h.assert_equals(text:find("nothing was sent", 1, true), nil,
    "malformed payload without sent field must not claim nothing was sent")
  h.feed("s")
  h.wait_pending(60)
  h.assert_equals(respond_count, 1)
  h.feed("<Esc>")
  wait_inbox(ws, { mode = "detail" })
  h.assert_contains(dialog_lines(ws), "Actions disabled: delivery outcome is uncertain.")
  vim.cmd("HerdrClose")

  -- Explicit definitive failed result still reports nothing sent.
  services, state, calls, ws, screen = open_action_case()
  respond_count = 0
  services.inbox.respond = function(input, cb)
    respond_count = respond_count + 1
    vim.schedule(function()
      cb(nil, { sent = false, uncertain = false, message = "Manager rejected send" })
    end)
  end
  h.feed("s")
  h.wait_for(1000, function()
    return respond_count == 1 and screen.inbox.respond_error ~= nil
  end, "definitive failed result arrives")
  text = dialog_lines(ws)
  h.assert_contains(text, "Send failed and nothing was sent; refresh (r) before trying again.")
  h.assert_equals(text:find("check the manager terminal", 1, true), nil)
  h.feed("<Esc>")
  wait_inbox(ws, { mode = "detail" })
  h.assert_contains(dialog_lines(ws), "Send failed and nothing was sent; press r to refresh before trying again.")
  vim.cmd("HerdrClose")

  -- Result-style uncertain failure with sent=false and uncertain=true.
  services, state, calls, ws, screen = open_action_case()
  respond_count = 0
  services.inbox.respond = function(input, cb)
    respond_count = respond_count + 1
    vim.schedule(function()
      cb(nil, { sent = false, uncertain = true })
    end)
  end
  h.feed("s")
  h.wait_for(1000, function()
    return respond_count == 1 and screen.inbox.respond_error ~= nil
  end, "result uncertain payload arrives")
  text = dialog_lines(ws)
  h.assert_contains(text, "Delivery outcome uncertain; check the manager terminal before any further action.")
  h.assert_contains(text, "Esc/q back · no automatic retry")
  h.assert_equals(text:find("nothing was sent", 1, true), nil)
  h.feed("s")
  h.wait_pending(60)
  h.assert_equals(respond_count, 1)
  vim.cmd("HerdrClose")
end)

test("Inbox handles loading, empty, failure, retry, missing data and stale callbacks", function()
  local services, state, calls = fixtures.make()
  local ws = h.open_workspace(services, "/tmp/herdr-demo")
  local workspace = require("herdrctl.ui.workspace")
  h.wait_for(1500, function()
    return ws.inbox ~= nil and ws.inbox.loaded == true
  end, "empty summary loads")
  h.assert_contains(ws.tabbar_line, "Inbox 0/0")

  workspace.open_inbox()
  local screen = wait_inbox(ws, { loaded = true })
  h.assert_contains(dialog_lines(ws), "Unread: 0 · Urgent: 0")
  h.assert_contains(dialog_lines(ws), "Inbox is empty.")
  h.feed("<Esc>")
  wait_dialog_closed(ws)

  state.errors["inbox.list"] = { kind = "backend_unavailable", message = "inbox service missing" }
  workspace.open_inbox()
  screen = wait_inbox(ws, { message = "inbox starts loading" })
  h.wait_for(1000, function()
    return screen.inbox.loading == false and screen.inbox.error ~= nil
  end, "inbox list failure arrives")
  local error_text = dialog_lines(ws)
  h.assert_contains(error_text, "Error [backend_unavailable]: inbox service missing")
  h.assert_contains(error_text, "r retry")
  h.assert_equals(fixtures.count_calls(calls, "inbox", "list") >= 1, true)
  state.errors["inbox.list"] = nil
  h.feed("r")
  wait_inbox(ws, { loaded = true, message = "inbox retry succeeds" })
  h.assert_contains(dialog_lines(ws), "Inbox is empty.")

  local original_list = services.inbox.list
  local pending = nil
  services.inbox.list = function(input, cb)
    pending = { input = input, cb = cb }
  end
  h.feed("<Esc>")
  wait_dialog_closed(ws)
  workspace.open_inbox()
  screen = wait_inbox(ws, { message = "inbox pending loads" })
  h.assert_true(pending ~= nil)
  h.assert_contains(dialog_lines(ws), "Loading inbox...")
  h.feed("<Esc>")
  wait_dialog_closed(ws)
  pending.cb(nil, sample_inbox())
  h.wait_pending(60)
  h.assert_equals(ws.dialog, nil, "closed inbox ignores stale list callback")
  services.inbox.list = original_list

  local original_read = services.inbox.read
  local pending_read = nil
  services.inbox.read = function(input, cb)
    pending_read = { input = input, cb = cb }
  end
  state.inbox = sample_inbox()
  workspace.open_inbox()
  screen = wait_inbox(ws, { loaded = true })
  h.feed("<CR>")
  wait_inbox(ws, { mode = "detail", message = "detail pending" })
  h.assert_true(pending_read ~= nil)
  h.assert_contains(dialog_lines(ws), "Loading message...")
  h.feed("<Esc>")
  wait_inbox(ws, { mode = "list" })
  pending_read.cb(nil, { message = { id = "msg-plan", title = "Stale detail" } })
  h.wait_pending(60)
  h.assert_equals(screen.inbox.detail, nil, "stale read callback ignored after back")
  h.assert_equals(screen.inbox.mode, "list")
  h.assert_equals(dialog_lines(ws):find("Stale detail", 1, true), nil)
  services.inbox.read = original_read
  state.inbox = { messages = {}, unread_count = 0, urgent_count = 0 }
  workspace.select_project("p-other")
  h.wait_for(1500, function()
    return ws.selected_project_id == "p-other" and not ws.loading.workers
      and ws.inbox ~= nil and ws.inbox.loaded == true
  end, "project switch closes inbox and refreshes summary")
  h.assert_equals(ws.dialog, nil, "project switch closes inbox dialog")
  h.assert_contains(ws.tabbar_line, "Inbox 0/0")
end)

test("Inbox watcher suspends outside workspace tab, resumes on re-entry, and stops on close", function()
  local services, state, calls = fixtures.make()
  state.inbox = sample_inbox()
  local original_tab = api.nvim_get_current_tabpage()
  local ws = h.open_workspace(services, "/tmp/herdr-demo", { inbox_refresh_ms = 40 })
  local workspace = require("herdrctl.ui.workspace")
  h.wait_for(1500, function()
    return ws.inbox ~= nil and ws.inbox.loaded == true
  end, "inbox summary loads")
  h.assert_true(ws.inbox_timer ~= nil, "watcher timer starts while workspace active")
  h.assert_true(api.nvim_get_current_tabpage() == ws.tabpage)
  local active_call = fixtures.count_calls(calls, "inbox", "list")
  h.wait_for(600, function()
    return fixtures.count_calls(calls, "inbox", "list") > active_call
  end, "watcher refreshes while workspace tab is active")

  vim.cmd("tabprevious")
  h.assert_true(api.nvim_get_current_tabpage() ~= ws.tabpage,
    "switched outside workspace tab")
  h.assert_true(api.nvim_get_current_tabpage() == original_tab)
  h.assert_equals(ws.inbox_timer, nil, "watcher timer suspended outside workspace tab")
  local calls_outside = fixtures.count_calls(calls, "inbox", "list")
  h.wait_pending(200)
  h.assert_equals(fixtures.count_calls(calls, "inbox", "list"), calls_outside,
    "no periodic backend inbox calls while outside workspace tab")
  h.assert_true(workspace.is_open(), "workspace still open in background")

  vim.cmd("tabnext")
  h.assert_true(api.nvim_get_current_tabpage() == ws.tabpage)
  h.wait_for(1000, function()
    return ws.inbox_timer ~= nil
      and fixtures.count_calls(calls, "inbox", "list") > calls_outside
  end, "watcher resumes on workspace tab re-entry")
  local calls_resumed = fixtures.count_calls(calls, "inbox", "list")
  h.wait_for(500, function()
    return fixtures.count_calls(calls, "inbox", "list") > calls_resumed
  end, "periodic refresh continues after resume")

  vim.cmd("HerdrClose")
  h.assert_false(workspace.is_open())
  h.assert_equals(ws.inbox_timer, nil, "watcher stops fully on close")
  local calls_closed = fixtures.count_calls(calls, "inbox", "list")
  h.wait_pending(200)
  h.assert_equals(fixtures.count_calls(calls, "inbox", "list"), calls_closed,
    "no backend inbox calls after close")
  h.assert_true(api.nvim_get_current_tabpage() == original_tab)
end)

test("Inbox dialog reflows on resize within editor bounds", function()
  local services, state = fixtures.make()
  state.inbox = sample_inbox()
  state.inbox.messages[1].body = string.rep("Long plan body text for wrapping. ", 12)
  vim.o.columns = 120
  vim.o.lines = 32
  local ws = h.open_workspace(services, "/tmp/herdr-demo")
  local workspace = require("herdrctl.ui.workspace")
  h.wait_for(1500, function()
    return ws.inbox ~= nil and ws.inbox.loaded == true
  end, "inbox summary loads")
  workspace.open_inbox()
  local screen = wait_inbox(ws, { loaded = true })
  h.feed("<CR>")
  wait_inbox(ws, { mode = "detail", detail = true })
  local text = dialog_lines(ws)
  h.assert_contains(text, "Long plan body text for wrapping.")
  for _, line in ipairs(vim.split(text, "\n", { plain = true })) do
    h.assert_true(require("herdrctl.ui.model").display_width(line) <= screen.width,
      "detail line must fit dialog width")
  end

  vim.o.columns = 60
  vim.o.lines = 18
  api.nvim_exec_autocmds("VimResized", {})
  h.wait_for(1000, function()
    return screen.width <= vim.o.columns - 2
  end, "dialog narrows on resize")
  local config = api.nvim_win_get_config(screen.win)
  h.assert_true(config.width <= vim.o.columns - 2)
  h.assert_true(config.height <= vim.o.lines - 2)
  h.assert_true(screen.width <= vim.o.columns - 2)
  text = dialog_lines(ws)
  h.assert_contains(text, "Title: Plan alpha")
  for _, line in ipairs(vim.split(text, "\n", { plain = true })) do
    h.assert_true(require("herdrctl.ui.model").display_width(line) <= screen.width,
      "resized detail line must fit dialog width")
  end

  vim.o.columns = 120
  vim.o.lines = 32
  api.nvim_exec_autocmds("VimResized", {})
  h.wait_for(1000, function()
    return screen.width > 60
  end, "dialog widens on resize")
  config = api.nvim_win_get_config(screen.win)
  h.assert_true(config.width <= vim.o.columns - 2)
  h.assert_true(config.height <= vim.o.lines - 2)
end)
