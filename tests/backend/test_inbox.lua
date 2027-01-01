local t = require("tests.backend.support")

local function setup(fixtures, overrides)
  local fake = t.new_fake(t.fixtures(fixtures or {}))
  t.configure(fake, overrides)
  return fake, require("herdrctl.services.projects"), require("herdrctl.services.inbox")
end

local function make_repo(fake, name)
  local path = fake.base .. "/" .. (name or "repo")
  return t.init_git_repo(path)
end

local function add_local_project(projects, name, path)
  local err, project = t.call(projects.add, {
    name = name,
    path = path,
    machine_id = "local",
  })
  t.assert_nil(err)
  return project
end

local function add_remote_project(projects, name, path, machine)
  local err, project = t.call(projects.add, {
    name = name,
    path = path,
    machine_id = machine or "prod",
  })
  t.assert_nil(err)
  return project
end

local function inbox_dir_for(repo)
  return repo .. "/.git/herdr-inbox"
end

local function write_message(inbox_dir, filename, header, body)
  vim.fn.mkdir(inbox_dir, "p")
  local merged = vim.tbl_extend("force", {
    id = filename:gsub("%.md$", ""),
    planId = "plan-x",
    kind = "plan",
    title = "Message " .. filename,
    createdAt = "2026-01-01T00:00:00Z",
    priority = "normal",
    managerTerminal = "t1m",
  }, header or {})
  local content = "<!-- HERDR_INBOX " .. vim.json.encode(merged) .. " -->\n\n"
    .. (body or ("Body for " .. merged.id)) .. "\n"
  local path = inbox_dir .. "/" .. filename
  t.write_file(path, content)
  return content, path
end

local function set_manager(fake, project_id, address, opts)
  opts = opts or {}
  local terminal = {
    address = address,
    state = opts.state or "live",
    labels = {
      ["herdr.project"] = project_id,
      ["herdr.role"] = "manager",
    },
  }
  if opts.labels ~= nil then
    terminal.labels = opts.labels
  end
  fake:fixture("ls_manager", {
    hidden_finished = 0,
    machines = {},
    terminals = { terminal },
  })
end

local function set_get(fake, value)
  fake:fixture("get", value)
end

local function find_message(inbox, project_id, id)
  local err, result = t.call(inbox.list, { project_id = project_id })
  t.assert_nil(err)
  for _, message in ipairs(result.messages) do
    if message.id == id then
      return message, result
    end
  end
  error("message not found in list: " .. tostring(id), 2)
end

local function respond_input(project_id, message, action, note, overrides)
  local input = {
    project_id = project_id,
    id = message.id,
    planId = message.planId,
    managerTerminal = message.managerTerminal,
    revision_token = message.revision_token,
    action = action or "approve",
    note = note,
    confirmed = true,
  }
  for k, v in pairs(overrides or {}) do
    input[k] = v
  end
  return input
end

local function send_calls(fake)
  local out = {}
  for _, call in ipairs(fake:calls()) do
    if call[1] == "send" then
      out[#out + 1] = call
    end
  end
  return out
end

local function calls_named(fake, name)
  local out = {}
  for _, call in ipairs(fake:calls()) do
    if call[1] == name then
      out[#out + 1] = call
    end
  end
  return out
end

local function has_call_prefix(call, prefix)
  for index, value in ipairs(prefix) do
    if call[index] ~= value then
      return false
    end
  end
  return true
end

local function count_calls(fake, first)
  local count = 0
  for _, call in ipairs(fake:calls()) do
    if call[1] == first then
      count = count + 1
    end
  end
  return count
end

t.test("inbox.list parses HERDR_INBOX headers, counts unread and urgent independently, and read marks read", function()
  local fake, projects, inbox = setup()
  local repo = make_repo(fake, "alpha")
  local project = add_local_project(projects, "Alpha", repo)
  local inbox_dir = inbox_dir_for(repo)
  local urgent_content, urgent_path = write_message(inbox_dir, "plan-urgent.md", {
    id = "plan-urgent",
    planId = "plan-urgent",
    kind = "plan",
    title = "Urgent plan",
    createdAt = "2026-01-01T00:00:00Z",
    priority = "urgent",
    managerTerminal = "t1m",
  }, "Plan urgent body")
  write_message(inbox_dir, "blocker-critical.md", {
    id = "blocker-critical",
    planId = "plan-critical",
    kind = "blocker",
    title = "Critical blocker",
    createdAt = "2026-01-03T00:00:00Z",
    priority = "critical",
    managerTerminal = "t1m",
  })
  write_message(inbox_dir, "report-high.md", {
    id = "report-high",
    planId = "plan-high",
    kind = "report",
    title = "High report",
    createdAt = "2026-01-02T00:00:00Z",
    priority = "high",
    managerTerminal = "t1m",
  })
  write_message(inbox_dir, "plan-action.md", {
    id = "plan-action",
    planId = "plan-action",
    kind = "plan",
    title = "Routine action plan",
    createdAt = "2026-01-04T00:00:00Z",
    priority = "action",
    managerTerminal = "t1m",
  })
  write_message(inbox_dir, "report-normal.md", {
    id = "report-normal",
    planId = "plan-normal",
    kind = "report",
    title = "Normal report",
    createdAt = "2026-01-05T00:00:00Z",
    priority = "normal",
    managerTerminal = "t1m",
  })
  t.write_file(inbox_dir .. "/notes.md", "# Not an inbox message\n")
  fake:clear_log()

  local err, result = t.call(inbox.list, { project_id = project.id }, { expect_async = true })
  t.assert_nil(err)
  t.assert_eq(#result.messages, 5)
  t.assert_eq(result.unread_count, 5)
  t.assert_eq(result.urgent_count, 3, "only urgent/critical/high count as urgent; action is not urgent")
  t.assert_eq(result.messages[1].id, "report-normal")
  t.assert_eq(result.messages[2].id, "plan-action")
  t.assert_eq(result.messages[3].id, "blocker-critical")
  t.assert_eq(result.messages[4].id, "report-high")
  t.assert_eq(result.messages[5].id, "plan-urgent")

  local listed = result.messages[5]
  t.assert_eq(listed.planId, "plan-urgent")
  t.assert_eq(listed.kind, "plan")
  t.assert_eq(listed.title, "Urgent plan")
  t.assert_eq(listed.priority, "urgent")
  t.assert_eq(listed.createdAt, "2026-01-01T00:00:00Z")
  t.assert_eq(listed.managerTerminal, "t1m")
  t.assert_eq(listed.unread, true)
  t.assert_eq(listed.stale, false)
  t.assert_eq(listed.decision, nil)
  t.assert_true(type(listed.revision_token) == "string" and listed.revision_token ~= "")
  t.assert_eq(listed.body, nil, "list messages omit body; inbox.read includes it")
  t.assert_eq(#fake:calls(), 0)

  local read_err, read_result = t.call(inbox.read, {
    project_id = project.id,
    id = "plan-urgent",
  }, { expect_async = true })
  t.assert_nil(read_err)
  local read_message = read_result.message
  t.assert_eq(read_message.id, "plan-urgent")
  t.assert_eq(read_message.body, "Plan urgent body")
  t.assert_eq(read_message.unread, false)
  t.assert_eq(read_message.revision_token, listed.revision_token)
  t.assert_eq(read_message.managerTerminal, "t1m")

  local err2, after = t.call(inbox.list, { project_id = project.id })
  t.assert_nil(err2)
  t.assert_eq(after.unread_count, 4)
  t.assert_eq(after.urgent_count, 3, "reading does not change priority-based urgent count")
  for _, message in ipairs(after.messages) do
    if message.id == "plan-urgent" then
      t.assert_eq(message.unread, false)
    else
      t.assert_eq(message.unread, true)
    end
  end
  t.assert_eq(t.read_file(urgent_path), urgent_content, "source message must remain untouched")
  t.assert_eq(#fake:calls(), 0)
end)

t.test("inbox reads shared messages in linked worktrees and scopes state by repository and machine", function()
  local fake, projects, inbox = setup()
  local main_repo = make_repo(fake, "main")
  local worktree_path = fake.base .. "/linked-wt"
  t.git(main_repo, { "worktree", "add", "-q", "-b", "feature-wt", worktree_path })
  local main_project = add_local_project(projects, "Main", main_repo)
  local worktree_project = add_local_project(projects, "Worktree", worktree_path)
  local content, path = write_message(inbox_dir_for(main_repo), "plan-wt.md", {
    id = "plan-wt",
    planId = "plan-wt",
    kind = "plan",
    createdAt = "2026-01-01T00:00:00Z",
  })

  local err, result = t.call(inbox.list, { project_id = worktree_project.id })
  t.assert_nil(err)
  t.assert_eq(#result.messages, 1)
  t.assert_eq(result.messages[1].id, "plan-wt")
  t.assert_eq(result.messages[1].unread, true)

  local read_err, read_result = t.call(inbox.read, {
    project_id = worktree_project.id,
    id = "plan-wt",
  })
  t.assert_nil(read_err)
  t.assert_eq(read_result.message.unread, false)

  local main_err, main_result = t.call(inbox.list, { project_id = main_project.id })
  t.assert_nil(main_err)
  t.assert_eq(#main_result.messages, 1)
  t.assert_eq(main_result.messages[1].id, "plan-wt")
  t.assert_eq(main_result.messages[1].unread, false, "linked worktrees share Git common dir read state")
  t.assert_eq(t.read_file(path), content)

  local other_repo = make_repo(fake, "other")
  local other_project = add_local_project(projects, "Other", other_repo)
  write_message(inbox_dir_for(other_repo), "plan-wt.md", {
    id = "plan-wt",
    planId = "plan-wt",
    kind = "plan",
    createdAt = "2026-01-01T00:00:00Z",
  })
  local other_err, other_result = t.call(inbox.list, { project_id = other_project.id })
  t.assert_nil(other_err)
  t.assert_eq(#other_result.messages, 1)
  t.assert_eq(other_result.messages[1].unread, true, "different repositories must not share read state")
end)

t.test("inbox rejects malformed input, traversal, symlinks, malformed/duplicate messages and oversized reads", function()
  local fake, projects, inbox = setup()
  local repo = make_repo(fake, "unsafe")
  local project = add_local_project(projects, "Unsafe", repo)
  local inbox_dir = inbox_dir_for(repo)

  local e1, r1 = t.call(inbox.list, "bad", { expect_async = true })
  t.assert_true(r1 == nil)
  t.assert_error(e1, "invalid_input", "table")
  local e2, r2 = t.call(inbox.list, {}, { expect_async = true })
  t.assert_true(r2 == nil)
  t.assert_error(e2, "invalid_input", "project_id")
  local e3, r3 = t.call(inbox.list, { project_id = "missing" })
  t.assert_true(r3 == nil)
  t.assert_error(e3, "not_found", "Project not found")
  local e4, r4 = t.call(inbox.read, { project_id = project.id, id = "../outside" })
  t.assert_true(r4 == nil)
  t.assert_error(e4, "invalid_input", "id")
  local e5, r5 = t.call(inbox.read, { project_id = project.id, id = "dir/message" })
  t.assert_true(r5 == nil)
  t.assert_error(e5, "invalid_input", "id")
  local e6, r6 = t.call(inbox.read, { project_id = project.id, id = ".." })
  t.assert_true(r6 == nil)
  t.assert_error(e6, "invalid_input", "id")
  local e7, r7 = t.call(inbox.read, { project_id = project.id, id = "missing-id" })
  t.assert_true(r7 == nil)
  t.assert_error(e7, "not_found", "not found")

  local outside = fake.base .. "/outside-secret.md"
  t.write_file(outside, "<!-- HERDR_INBOX {\"id\":\"outside\",\"planId\":\"p\",\"kind\":\"plan\",\"title\":\"secret\",\"createdAt\":\"2026-01-01T00:00:00Z\",\"priority\":\"urgent\",\"managerTerminal\":\"t1m\"} -->\nsecret\n")
  vim.fn.mkdir(inbox_dir, "p")
  local link_path = inbox_dir .. "/evil.md"
  vim.uv.fs_symlink(outside, link_path)
  local sym_err, sym_result = t.call(inbox.list, { project_id = project.id })
  t.assert_true(sym_result == nil)
  t.assert_error(sym_err, "unsafe_path", "symlink")
  vim.uv.fs_unlink(link_path)

  local real_inbox = inbox_dir
  local moved_inbox = repo .. "/.git/herdr-inbox-moved"
  vim.uv.fs_rename(real_inbox, moved_inbox)
  vim.uv.fs_symlink(fake.base .. "/outside-inbox", real_inbox)
  local dir_sym_err, dir_sym_result = t.call(inbox.list, { project_id = project.id })
  t.assert_true(dir_sym_result == nil)
  t.assert_error(dir_sym_err, "unsafe_path", "symlink")
  vim.uv.fs_unlink(real_inbox)
  vim.uv.fs_rename(moved_inbox, real_inbox)

  local bad_path = inbox_dir .. "/bad.md"
  t.write_file(bad_path, "<!-- HERDR_INBOX {not-json} -->\n\nBad\n")
  local bad_err, bad_result = t.call(inbox.list, { project_id = project.id })
  t.assert_true(bad_result == nil)
  t.assert_error(bad_err, "invalid_message", "malformed")
  vim.uv.fs_unlink(bad_path)

  write_message(inbox_dir, "dup-a.md", { id = "same-id" })
  write_message(inbox_dir, "dup-b.md", { id = "same-id" })
  local dup_err, dup_result = t.call(inbox.list, { project_id = project.id })
  t.assert_true(dup_result == nil)
  t.assert_error(dup_err, "duplicate_message", "Duplicate")
  vim.uv.fs_unlink(inbox_dir .. "/dup-a.md")
  vim.uv.fs_unlink(inbox_dir .. "/dup-b.md")

  local large_content = "<!-- HERDR_INBOX {\"id\":\"large\",\"planId\":\"p\",\"kind\":\"report\",\"title\":\"Large\",\"createdAt\":\"2026-01-01T00:00:00Z\",\"priority\":\"normal\",\"managerTerminal\":\"t1m\"} -->\n\n"
    .. string.rep("x", 200)
  t.write_file(inbox_dir .. "/large.md", large_content)
  t.configure(fake, { inbox = { max_message_bytes = 100 } })
  inbox = require("herdrctl.services.inbox")
  local size_err, size_result = t.call(inbox.list, { project_id = project.id })
  t.assert_true(size_result == nil)
  t.assert_error(size_err, "output_too_large", "read limit")
end)

t.test("inbox.respond sends the exact confirmed wire text and blocks malformed, stale, mismatched and duplicate decisions", function()
  local fake, projects, inbox = setup()
  local repo = make_repo(fake, "decide")
  local project = add_local_project(projects, "Decide", repo)
  local inbox_dir = inbox_dir_for(repo)
  local content, path = write_message(inbox_dir, "plan-1.md", {
    id = "plan-1",
    planId = "plan-x",
    kind = "plan",
    title = "Plan one",
    createdAt = "2026-01-01T00:00:00Z",
    managerTerminal = "t1m",
  }, "Plan body")
  write_message(inbox_dir, "report-1.md", {
    id = "report-1",
    planId = "plan-x",
    kind = "report",
    title = "Report one",
    createdAt = "2026-01-02T00:00:00Z",
    managerTerminal = "t1m",
  }, "Report body")
  write_message(inbox_dir, "plan-2.md", {
    id = "plan-2",
    planId = "plan-two",
    kind = "plan",
    title = "Plan two",
    createdAt = "2026-01-03T00:00:00Z",
    managerTerminal = "t1m",
  }, "Plan two body")
  set_manager(fake, project.id, "t1m")
  fake:clear_log()

  local message = find_message(inbox, project.id, "plan-1")
  local base = respond_input(project.id, message, "approve", "Please proceed")

  local no_confirm = vim.tbl_extend("force", {}, base)
  no_confirm.confirmed = nil
  local e1, r1 = t.call(inbox.respond, no_confirm, { expect_async = true })
  t.assert_true(r1 == nil)
  t.assert_error(e1, "invalid_input", "confirmed")
  t.assert_eq(#send_calls(fake), 0)

  local false_confirm = vim.tbl_extend("force", {}, base)
  false_confirm.confirmed = false
  local e2, r2 = t.call(inbox.respond, false_confirm)
  t.assert_true(r2 == nil)
  t.assert_error(e2, "invalid_input", "confirmation")
  t.assert_eq(#send_calls(fake), 0)

  local e3, r3 = t.call(inbox.respond, respond_input(project.id, message, "approve", nil, {
    planId = "wrong-plan",
  }))
  t.assert_true(r3 == nil)
  t.assert_error(e3, "mismatch", "planId")
  t.assert_eq(#send_calls(fake), 0)

  local e4, r4 = t.call(inbox.respond, respond_input(project.id, message, "approve", nil, {
    managerTerminal = "t99",
  }))
  t.assert_true(r4 == nil)
  t.assert_error(e4, "mismatch", "managerTerminal")
  t.assert_eq(#send_calls(fake), 0)

  local e5, r5 = t.call(inbox.respond, respond_input(project.id, message, "approve", nil, {
    revision_token = "stale-token",
  }))
  t.assert_true(r5 == nil)
  t.assert_error(e5, "stale", "stale")
  t.assert_eq(#send_calls(fake), 0)

  local e6, r6 = t.call(inbox.respond, respond_input(project.id, message, "reply", "not allowed"))
  t.assert_true(r6 == nil)
  t.assert_error(e6, "invalid_input", "not allowed")
  t.assert_eq(#send_calls(fake), 0)

  local e7, r7 = t.call(inbox.respond, respond_input(project.id, message, "approve", 123))
  t.assert_true(r7 == nil)
  t.assert_error(e7, "invalid_input", "note")
  t.assert_eq(#send_calls(fake), 0)

  local report = find_message(inbox, project.id, "report-1")
  local e8, r8 = t.call(inbox.respond, respond_input(project.id, report, "reply", "   "))
  t.assert_true(r8 == nil)
  t.assert_error(e8, "invalid_input", "note")
  t.assert_eq(#send_calls(fake), 0)
  local e9, r9 = t.call(inbox.respond, respond_input(project.id, report, "approve", "x"))
  t.assert_true(r9 == nil)
  t.assert_error(e9, "invalid_input", "not allowed")
  t.assert_eq(#send_calls(fake), 0)

  local err, result = t.call(inbox.respond, base, { expect_async = true })
  t.assert_nil(err)
  t.assert_eq(result.sent, true)
  t.assert_eq(result.decision, "approve")
  local sends = send_calls(fake)
  t.assert_eq(#sends, 1)
  t.assert_eq(sends[1], {
    "send",
    "t1m",
    "[HERDR INBOX ACTION] message=plan-1 plan=plan-x action=approve\nTech Lead note: Please proceed",
  })
  t.assert_eq(t.read_file(path), content, "respond must not modify source message")

  local after = find_message(inbox, project.id, "plan-1")
  t.assert_eq(after.decision, "approve")
  t.assert_eq(after.stale, false)

  -- Reading after a decision must record read state without losing decision state.
  local read_after_err, read_after = t.call(inbox.read, {
    project_id = project.id,
    id = "plan-1",
  })
  t.assert_nil(read_after_err)
  t.assert_eq(read_after.message.unread, false)
  t.assert_eq(read_after.message.decision, "approve")
  local after_read = find_message(inbox, project.id, "plan-1")
  t.assert_eq(after_read.unread, false)
  t.assert_eq(after_read.decision, "approve")

  local dup_err, dup_result = t.call(inbox.respond, base)
  t.assert_true(dup_result == nil)
  t.assert_error(dup_err, "duplicate", "duplicate")
  t.assert_eq(#send_calls(fake), 1)

  local reply_err, reply_result = t.call(inbox.respond, respond_input(project.id, report, "reply", "Acknowledged"))
  t.assert_nil(reply_err)
  t.assert_eq(reply_result.sent, true)
  t.assert_eq(reply_result.decision, "reply")
  sends = send_calls(fake)
  t.assert_eq(#sends, 2)
  t.assert_eq(sends[2], {
    "send",
    "t1m",
    "[HERDR INBOX ACTION] message=report-1 plan=plan-x action=reply\nTech Lead note: Acknowledged",
  })

  local plan2 = find_message(inbox, project.id, "plan-2")
  local revise_err, revise_result = t.call(inbox.respond, respond_input(project.id, plan2, "revise", nil))
  t.assert_nil(revise_err)
  t.assert_eq(revise_result.sent, true)
  t.assert_eq(revise_result.decision, "revise")
  sends = send_calls(fake)
  t.assert_eq(#sends, 3)
  t.assert_eq(sends[3], {
    "send",
    "t1m",
    "[HERDR INBOX ACTION] message=plan-2 plan=plan-two action=revise",
  })
  for _, call in ipairs(sends) do
    for _, arg in ipairs(call) do
      t.assert_true(arg ~= "--force", "actions must never force delivery")
    end
  end

  -- State persists separately from source files across service reconfiguration.
  t.configure(fake, {})
  inbox = require("herdrctl.services.inbox")
  local persisted = find_message(inbox, project.id, "plan-1")
  t.assert_eq(persisted.decision, "approve")
  t.assert_eq(t.read_file(path), content)
  local state_file = t.read_file(fake.data_dir .. "/inbox-state.json")
  t.assert_true(type(state_file) == "string" and state_file ~= "")
end)

t.test("inbox.respond blocks stale superseded plan revisions and re-reads across messages before send", function()
  local fake, projects, inbox = setup()
  local repo = make_repo(fake, "revisions")
  local project = add_local_project(projects, "Revisions", repo)
  local inbox_dir = inbox_dir_for(repo)
  write_message(inbox_dir, "plan-r1.md", {
    id = "plan-r1",
    planId = "plan-rev",
    kind = "plan",
    title = "Plan revision 1",
    createdAt = "2026-01-01T00:00:00Z",
    managerTerminal = "t1m",
  })
  set_manager(fake, project.id, "t1m")
  fake:clear_log()

  local r1 = find_message(inbox, project.id, "plan-r1")
  t.assert_eq(r1.stale, false)
  write_message(inbox_dir, "plan-r2.md", {
    id = "plan-r2",
    planId = "plan-rev",
    kind = "plan",
    title = "Plan revision 2",
    createdAt = "2026-01-02T00:00:00Z",
    managerTerminal = "t1m",
  })
  local r1_again, listed = find_message(inbox, project.id, "plan-r1")
  t.assert_eq(r1_again.stale, true, "superseded plan must be stale even when never answered")
  t.assert_eq(r1_again.decision, nil)
  local r2
  for _, item in ipairs(listed.messages) do
    if item.id == "plan-r2" then
      r2 = item
    end
  end
  t.assert_true(r2 ~= nil)
  t.assert_eq(r2.stale, false)

  local stale_err, stale_result = t.call(inbox.respond, respond_input(project.id, r1, "approve", "approve r1"))
  t.assert_true(stale_result == nil)
  t.assert_error(stale_err, "stale", "superseded")
  t.assert_eq(#send_calls(fake), 0, "superseded r1 approval must make zero sends")

  -- Fresh r1-only scenario where r2 appears while the manager check is in
  -- flight: re-read across all same-planId messages before hc send catches it.
  vim.uv.fs_unlink(inbox_dir .. "/plan-r2.md")
  local r1_only = find_message(inbox, project.id, "plan-r1")
  t.assert_eq(r1_only.stale, false)
  local r2_content = "<!-- HERDR_INBOX " .. vim.json.encode({
    id = "plan-r2",
    planId = "plan-rev",
    kind = "plan",
    title = "Plan revision 2 racing",
    createdAt = "2026-01-03T00:00:00Z",
    priority = "normal",
    managerTerminal = "t1m",
  }) .. " -->\n\nRace revision 2\n"
  t.write_file(fake.dir .. "/racing-r2.md", r2_content)
  local script_path = fake:script("ls_cmd.sh", string.format(
    "cp \"$FAKE_HC_DIR/racing-r2.md\" %s\ncat \"$FAKE_HC_DIR/ls_manager.json\"",
    vim.fn.shellescape(inbox_dir .. "/plan-r2.md")))
  t.assert_true(type(script_path) == "string")
  fake:clear_log()

  local race_err, race_result = t.call(inbox.respond, respond_input(project.id, r1_only, "approve", "race"))
  t.assert_true(race_result == nil)
  t.assert_error(race_err, "stale", "superseded")
  t.assert_eq(#send_calls(fake), 0, "re-read before send must prevent approving a raced superseded revision")
  t.assert_eq(count_calls(fake, "ls"), 1)
end)

t.test("inbox.respond verifies compact and ambiguous manager identity with hc get", function()
  local fake, projects, inbox = setup()
  local repo = make_repo(fake, "compact")
  local project = add_local_project(projects, "Compact", repo)
  local inbox_dir = inbox_dir_for(repo)
  write_message(inbox_dir, "plan-compact.md", {
    id = "plan-compact",
    planId = "plan-compact",
    kind = "plan",
    managerTerminal = "t1m",
  })
  write_message(inbox_dir, "plan-ambiguous.md", {
    id = "plan-ambiguous",
    planId = "plan-ambiguous",
    kind = "plan",
    managerTerminal = "t1m",
  })
  fake:fixture("ls_manager", {
    hidden_finished = 0,
    machines = {},
    terminals = {
      { address = "t1m", state = "live" },
    },
  })
  set_get(fake, {
    address = "t1m",
    state = "live",
    labels = {
      ["herdr.project"] = project.id,
      ["herdr.role"] = "manager",
    },
  })
  fake:clear_log()

  local compact = find_message(inbox, project.id, "plan-compact")
  local err, result = t.call(inbox.respond, respond_input(project.id, compact, "approve", "compact verified"))
  t.assert_nil(err)
  t.assert_eq(result.sent, true)
  local gets = calls_named(fake, "get")
  t.assert_eq(#gets, 1)
  t.assert_eq(gets[1], { "get", "t1m", "--json" })
  t.assert_eq(#send_calls(fake), 1)

  fake:fixture("ls_manager", {
    hidden_finished = 0,
    machines = {},
    terminals = {
      { address = "t1m", state = "live" },
      { address = "t99", state = "live" },
    },
  })
  fake:clear_log()
  local ambiguous = find_message(inbox, project.id, "plan-ambiguous")
  local err2, result2 = t.call(inbox.respond, respond_input(project.id, ambiguous, "approve", "ambiguous verified"))
  t.assert_nil(err2)
  t.assert_eq(result2.sent, true)
  local gets2 = calls_named(fake, "get")
  t.assert_eq(#gets2, 1)
  t.assert_eq(gets2[1], { "get", "t1m", "--json" })
  local sends = send_calls(fake)
  t.assert_eq(#sends, 1)
  t.assert_eq(sends[1][2], "t1m")
end)

t.test("inbox.respond rejects mismatched live manager identity, machine mismatch and wrong hc get results without redirecting", function()
  local fake, projects, inbox = setup()
  local repo = make_repo(fake, "manager-check")
  local project = add_local_project(projects, "Manager Check", repo)
  local inbox_dir = inbox_dir_for(repo)
  write_message(inbox_dir, "plan-m.md", {
    id = "plan-m",
    planId = "plan-m",
    kind = "plan",
    managerTerminal = "t1m",
  })
  fake:clear_log()
  local message = find_message(inbox, project.id, "plan-m")

  -- Other live manager: never redirect.
  set_manager(fake, project.id, "t99")
  fake:clear_log()
  local e1, r1 = t.call(inbox.respond, respond_input(project.id, message, "approve", "x"))
  t.assert_true(r1 == nil)
  t.assert_error(e1, "manager_mismatch", "t99")
  t.assert_eq(#send_calls(fake), 0)
  t.assert_eq(#calls_named(fake, "get"), 0)

  -- Compact row verified by hc get, but get returns a different address.
  fake:fixture("ls_manager", { hidden_finished = 0, machines = {}, terminals = { { address = "t1m", state = "live" } } })
  set_get(fake, {
    address = "t99",
    state = "live",
    labels = { ["herdr.project"] = project.id, ["herdr.role"] = "manager" },
  })
  fake:clear_log()
  local e2, r2 = t.call(inbox.respond, respond_input(project.id, message, "approve", "x"))
  t.assert_true(r2 == nil)
  t.assert_error(e2, "manager_mismatch", "redirect")
  t.assert_eq(#send_calls(fake), 0)
  t.assert_eq(count_calls(fake, "get"), 1)

  -- Compact row, get has wrong role label.
  set_get(fake, {
    address = "t1m",
    state = "live",
    labels = { ["herdr.project"] = project.id, ["herdr.role"] = "worker" },
  })
  fake:clear_log()
  local e3, r3 = t.call(inbox.respond, respond_input(project.id, message, "approve", "x"))
  t.assert_true(r3 == nil)
  t.assert_error(e3, "manager_mismatch", "manager")
  t.assert_eq(#send_calls(fake), 0)

  -- Compact row, get has wrong project label.
  set_get(fake, {
    address = "t1m",
    state = "live",
    labels = { ["herdr.project"] = "other-project", ["herdr.role"] = "manager" },
  })
  fake:clear_log()
  local e4, r4 = t.call(inbox.respond, respond_input(project.id, message, "approve", "x"))
  t.assert_true(r4 == nil)
  t.assert_error(e4, "manager_mismatch", "project")
  t.assert_eq(#send_calls(fake), 0)

  -- Compact row, get reports finished state.
  set_get(fake, {
    address = "t1m",
    state = "finished",
    labels = { ["herdr.project"] = project.id, ["herdr.role"] = "manager" },
  })
  fake:clear_log()
  local e5, r5 = t.call(inbox.respond, respond_input(project.id, message, "approve", "x"))
  t.assert_true(r5 == nil)
  t.assert_error(e5, "manager_unavailable", "not live")
  t.assert_eq(#send_calls(fake), 0)

  -- Local project with a labeled live manager (no get) also validates machine.
  fake:fixture("ls_manager", {
    hidden_finished = 0,
    machines = {},
    terminals = {
      {
        address = "prod/t1m",
        state = "live",
        labels = { ["herdr.project"] = project.id, ["herdr.role"] = "manager" },
      },
    },
  })
  fake:clear_log()
  local e6, r6 = t.call(inbox.respond, respond_input(project.id, message, "approve", "x"))
  t.assert_true(r6 == nil)
  t.assert_error(e6, "manager_mismatch", "machine")
  t.assert_eq(#send_calls(fake), 0)

  -- Remote project requires the exact machine/address prefix.
  local exec_path = fake:script("exec_cmd.sh", t.exec_wrapper_script())
  t.assert_true(type(exec_path) == "string")
  local remote_repo = make_repo(fake, "remote-machine")
  local remote_project = add_remote_project(projects, "RemoteMachine", remote_repo, "prod")
  write_message(inbox_dir_for(remote_repo), "plan-rm.md", {
    id = "plan-rm",
    planId = "plan-rm",
    kind = "plan",
    managerTerminal = "prod/t1m",
  })
  set_manager(fake, remote_project.id, "t1m")
  fake:clear_log()
  local remote_message = find_message(inbox, remote_project.id, "plan-rm")
  -- list called ls_manager? No, list does not; set_manager fixture remains.
  local e7, r7 = t.call(inbox.respond, respond_input(remote_project.id, remote_message, "approve", "x"))
  t.assert_true(r7 == nil)
  t.assert_error(e7, "manager_mismatch", "machine")
  t.assert_eq(#send_calls(fake), 0)
end)

t.test("inbox.respond guards concurrent decisions and uncertain sends without retrying", function()
  local fake, projects, inbox = setup()
  local repo = make_repo(fake, "concurrent")
  local project = add_local_project(projects, "Concurrent", repo)
  local inbox_dir = inbox_dir_for(repo)
  write_message(inbox_dir, "plan-c.md", {
    id = "plan-c",
    planId = "plan-c",
    kind = "plan",
    managerTerminal = "t1m",
  })
  write_message(inbox_dir, "plan-u.md", {
    id = "plan-u",
    planId = "plan-u",
    kind = "plan",
    managerTerminal = "t1m",
  })
  write_message(inbox_dir, "plan-f.md", {
    id = "plan-f",
    planId = "plan-f",
    kind = "plan",
    managerTerminal = "t1m",
  })
  set_manager(fake, project.id, "t1m")
  fake:script("send_cmd.sh", [[
sleep 0.15
cat "$FAKE_HC_DIR/send.json"]])
  fake:clear_log()

  local message = find_message(inbox, project.id, "plan-c")
  local input = respond_input(project.id, message, "approve", "concurrent")
  local completed = 0
  local results = {}
  local function start(index)
    inbox.respond(input, function(err, result)
      completed = completed + 1
      results[index] = { err = err, result = result }
    end)
  end
  start(1)
  start(2)
  local waited = vim.wait(5000, function() return completed == 2 end, 10)
  t.assert_true(waited, "both concurrent responses should complete")
  local ok_count, duplicate_count = 0, 0
  for _, entry in ipairs(results) do
    if entry.err == nil then
      ok_count = ok_count + 1
      t.assert_eq(entry.result.sent, true)
      t.assert_eq(entry.result.decision, "approve")
    else
      t.assert_error(entry.err, "duplicate")
      duplicate_count = duplicate_count + 1
    end
  end
  t.assert_eq(ok_count, 1)
  t.assert_eq(duplicate_count, 1)
  t.assert_eq(#send_calls(fake), 1, "concurrent decisions must send exactly once")

  -- Timeout during hc send is uncertain: report it once, never retry, and do
  -- not persist a delivered decision.
  fake:script("send_cmd.sh", "exec sleep 2")
  t.configure(fake, { inbox = { send_timeout_ms = 80 } })
  inbox = require("herdrctl.services.inbox")
  local timeout_message = find_message(inbox, project.id, "plan-u")
  fake:clear_log()
  local timeout_input = respond_input(project.id, timeout_message, "approve", "slow send")
  local timeout_err, timeout_result = t.call(inbox.respond, timeout_input)
  t.assert_true(timeout_result == nil)
  t.assert_error(timeout_err, "timeout", "timed out")
  t.assert_eq(timeout_err.sent, false)
  t.assert_eq(timeout_err.uncertain, true)
  t.assert_eq(#send_calls(fake), 1)
  vim.wait(300, function() return false end, 10)
  t.assert_eq(#send_calls(fake), 1, "uncertain sends must not be silently retried")
  local after_timeout = find_message(inbox, project.id, "plan-u")
  t.assert_eq(after_timeout.decision, nil)
  local retry_err, retry_result = t.call(inbox.respond, timeout_input)
  t.assert_true(retry_result == nil)
  t.assert_error(retry_err, "uncertain_delivery", "uncertain")
  t.assert_eq(retry_err.uncertain, true)
  t.assert_eq(retry_err.delivered, false)
  t.assert_eq(#send_calls(fake), 1, "uncertain delivery must block a duplicate send")

  -- Restart after uncertainty: durable reservation blocks retry without even
  -- verifying or calling the manager again.
  t.configure(fake, { inbox = { send_timeout_ms = 80 } })
  inbox = require("herdrctl.services.inbox")
  fake:clear_log()
  local restart_uncertain_err, restart_uncertain = t.call(inbox.respond, timeout_input)
  t.assert_true(restart_uncertain == nil)
  t.assert_error(restart_uncertain_err, "uncertain_delivery", "uncertain")
  t.assert_eq(restart_uncertain_err.uncertain, true)
  t.assert_eq(restart_uncertain_err.delivered, false)
  t.assert_eq(restart_uncertain_err.reservation_status, "uncertain")
  t.assert_eq(#fake:calls(), 0, "restart after uncertainty must fail closed before manager verification")
  t.assert_eq(#send_calls(fake), 0)

  -- Definite hc send failure also leaves state undecided and does not retry.
  pcall(vim.uv.fs_unlink, fake.dir .. "/send_cmd.sh")
  fake:fixture("send", {
    err = { error = { kind = "hc_failed", message = "send failed" } },
    code = 1,
  })
  t.configure(fake, {})
  inbox = require("herdrctl.services.inbox")
  local fail_message = find_message(inbox, project.id, "plan-f")
  local fail_input = respond_input(project.id, fail_message, "approve", "fail send")
  fake:clear_log()
  local fail_err, fail_result = t.call(inbox.respond, fail_input)
  t.assert_true(fail_result == nil)
  t.assert_error(fail_err, "hc_failed", "send failed")
  t.assert_eq(fail_err.sent, false)
  t.assert_eq(fail_err.delivered, false)
  t.assert_eq(fail_err.uncertain, true)
  t.assert_eq(#send_calls(fake), 1)
  local after_fail = find_message(inbox, project.id, "plan-f")
  t.assert_eq(after_fail.decision, nil)
  local fail_retry_err, fail_retry = t.call(inbox.respond, fail_input)
  t.assert_true(fail_retry == nil)
  t.assert_error(fail_retry_err, "uncertain_delivery", "uncertain")
  t.assert_eq(#send_calls(fake), 1)
end)

local function spawn_inbox_client(fake, input, output_path)
  local script_path = output_path .. ".lua"
  local env = {
    FAKE_HC_DIR = fake.dir,
    FAKE_HC_LOG = fake.log,
    FAKE_GH_DIR = fake.dir,
    FAKE_GH_LOG = fake.gh_log,
  }
  local script = string.format([[
package.path = %s .. "/?.lua;" .. %s .. "/lua/?.lua;" .. %s .. "/lua/?/init.lua;" .. (package.path or "")
local inbox = require("herdrctl.services.inbox")
inbox.configure({
  hc_path = %s,
  data_dir = %s,
  env = %s,
  timeout_ms = 4000,
})
local done = false
inbox.respond(%s, function(err, result)
  done = true
  local out = { err = err, result = result }
  local file = assert(io.open(%s, "wb"))
  file:write(vim.json.encode(out))
  file:close()
end)
vim.wait(5000, function() return done end, 5)
if not done then os.exit(2) end
os.exit(0)
]], vim.inspect(t.root), vim.inspect(t.root), vim.inspect(t.root),
    vim.inspect(fake.hc_path), vim.inspect(fake.data_dir), vim.inspect(env),
    vim.inspect(input), vim.inspect(output_path))
  t.write_file(script_path, script)
  return script_path
end

t.test("two independent clients racing one decision share one durable reservation and one send", function()
  local fake, projects, inbox = setup()
  local repo = make_repo(fake, "process-race")
  local project = add_local_project(projects, "Process Race", repo)
  write_message(inbox_dir_for(repo), "plan-race.md", {
    id = "plan-race",
    planId = "plan-race",
    kind = "plan",
    managerTerminal = "t1m",
  })
  set_manager(fake, project.id, "t1m")
  fake:script("send_cmd.sh", [[
sleep 0.25
printf 'SEND\n' >> "$FAKE_HC_DIR/sends.log"
cat "$FAKE_HC_DIR/send.json"]])
  local message = find_message(inbox, project.id, "plan-race")
  local input = respond_input(project.id, message, "approve", "race")
  local out1 = fake.base .. "/client1.json"
  local out2 = fake.base .. "/client2.json"
  local script1 = spawn_inbox_client(fake, input, out1)
  local script2 = spawn_inbox_client(fake, input, out2)
  local nvim = (vim.v.progpath and vim.v.progpath ~= "") and vim.v.progpath or "nvim"
  local proc1 = vim.system({ nvim, "--headless", "-u", "NONE", "-l", script1 }, { text = true })
  local proc2 = vim.system({ nvim, "--headless", "-u", "NONE", "-l", script2 }, { text = true })
  local result1 = proc1:wait()
  local result2 = proc2:wait()
  t.assert_eq(result1.code, 0, "client 1 failed: " .. tostring(result1.stderr or ""))
  t.assert_eq(result2.code, 0, "client 2 failed: " .. tostring(result2.stderr or ""))
  local data1 = vim.json.decode(t.read_file(out1))
  local data2 = vim.json.decode(t.read_file(out2))
  t.assert_true(data1 ~= nil and data2 ~= nil)
  local successes, errors = 0, 0
  for _, data in ipairs({ data1, data2 }) do
    if data.err == nil then
      successes = successes + 1
      t.assert_eq(data.result.sent, true)
      t.assert_eq(data.result.decision, "approve")
    else
      errors = errors + 1
      t.assert_true(data.err.kind == "uncertain_delivery" or data.err.kind == "duplicate",
        "loser should fail closed: " .. vim.inspect(data.err))
      if data.err.kind == "duplicate" then
        t.assert_eq(data.err.delivered, true)
        t.assert_eq(data.err.uncertain, false)
      else
        t.assert_eq(data.err.uncertain, true)
        t.assert_eq(data.err.delivered, false)
      end
    end
  end
  t.assert_eq(successes, 1)
  t.assert_eq(errors, 1)
  local sends_log = t.read_file(fake.dir .. "/sends.log") or ""
  local send_count = 0
  for line in sends_log:gmatch("[^\n]+") do
    if line == "SEND" then
      send_count = send_count + 1
    end
  end
  t.assert_eq(send_count, 1, "two independent clients must produce exactly one fake send")
  local final = find_message(inbox, project.id, "plan-race")
  t.assert_eq(final.decision, "approve")
  t.assert_eq(final.stale, false)
end)

t.test("inbox handles post-send state write errors durably, recovers delivered decisions, and fails closed on unsecured state", function()
  local fake, projects, inbox = setup()
  local repo = make_repo(fake, "state-errors")
  local project = add_local_project(projects, "State Errors", repo)
  local inbox_dir = inbox_dir_for(repo)
  write_message(inbox_dir, "plan-state.md", {
    id = "plan-state",
    planId = "plan-state",
    kind = "plan",
    managerTerminal = "t1m",
  })
  write_message(inbox_dir, "plan-secure.md", {
    id = "plan-secure",
    planId = "plan-secure",
    kind = "plan",
    managerTerminal = "t1m",
  })
  set_manager(fake, project.id, "t1m")
  local state_dir = fake.base .. "/state-store"
  local state_path = state_dir .. "/inbox-state.json"
  t.configure(fake, { inbox = { inbox_state_path = state_path } })
  inbox = require("herdrctl.services.inbox")
  fake:script("send_cmd.sh", "rm -f " .. vim.fn.shellescape(state_path)
    .. "\nmkdir -p " .. vim.fn.shellescape(state_path)
    .. "\ncat \"$FAKE_HC_DIR/send.json\"")
  local message = find_message(inbox, project.id, "plan-state")
  local input = respond_input(project.id, message, "approve", "state failure")
  fake:clear_log()

  local err, result = t.call(inbox.respond, input)
  t.assert_true(result == nil)
  t.assert_error(err, "state_error", "delivered")
  t.assert_eq(err.sent, true)
  t.assert_eq(err.delivered, true)
  t.assert_eq(err.uncertain, false)
  t.assert_eq(err.decision, "approve")
  t.assert_eq(#send_calls(fake), 1)
  local reservation_dir = state_dir .. "/inbox-reservations"
  local reservation_files = vim.fn.glob(reservation_dir .. "/*.json", false, true)
  t.assert_eq(#reservation_files, 1)
  local reservation = vim.json.decode(t.read_file(reservation_files[1]))
  t.assert_eq(reservation.status, "delivered")
  t.assert_eq(reservation.action, "approve")

  -- Repair the state location and restart: the durable delivered reservation
  -- blocks a duplicate send and is distinguished from uncertainty.
  vim.fn.delete(state_path, "rf")
  t.configure(fake, { inbox = { inbox_state_path = state_path } })
  inbox = require("herdrctl.services.inbox")
  fake:clear_log()
  local repeat_err, repeat_result = t.call(inbox.respond, input)
  t.assert_true(repeat_result == nil)
  t.assert_error(repeat_err, "duplicate", "delivered")
  t.assert_eq(repeat_err.delivered, true)
  t.assert_eq(repeat_err.uncertain, false)
  t.assert_eq(repeat_err.decision, "approve")
  t.assert_eq(#fake:calls(), 0, "delivered reservation must block before manager verification")
  t.assert_eq(#send_calls(fake), 0)
  local listed = find_message(inbox, project.id, "plan-state")
  t.assert_eq(listed.decision, "approve")

  -- Reading recovers the delivered decision into the separately persisted state.
  local read_err, read_result = t.call(inbox.read, {
    project_id = project.id,
    id = "plan-state",
  })
  t.assert_nil(read_err)
  t.assert_eq(read_result.message.decision, "approve")
  local state_file = t.read_file(state_path)
  t.assert_true(type(state_file) == "string" and state_file:find("approve", 1, true) ~= nil)

  -- If the state lock cannot be secured (owned by a live process), fail closed
  -- before creating a reservation or sending.
  local secure_message = find_message(inbox, project.id, "plan-secure")
  local secure_input = respond_input(project.id, secure_message, "approve", "locked")
  local lock_path = state_path .. ".lock"
  t.write_file(lock_path, vim.json.encode({
    pid = vim.fn.getpid(),
    token = "other-owner",
    created_at = "now",
  }))
  t.configure(fake, { inbox = { inbox_state_path = state_path, state_lock_timeout_ms = 100 } })
  inbox = require("herdrctl.services.inbox")
  fake:clear_log()
  local lock_err, lock_result = t.call(inbox.respond, secure_input)
  t.assert_true(lock_result == nil)
  t.assert_error(lock_err, "storage_error", "lock")
  t.assert_eq(lock_err.sent, false)
  t.assert_eq(#send_calls(fake), 0)
  pcall(vim.uv.fs_unlink, lock_path)
  -- No reservation was created for the blocked send.
  local msg_files = vim.fn.glob(reservation_dir .. "/*.json", false, true)
  t.assert_eq(#msg_files, 1)
end)

t.test("inbox supports remote projects through hc exec --on argv and preserves source files", function()
  local fake, projects, inbox = setup()
  local repo = make_repo(fake, "remote-inbox")
  local exec_path = fake:script("exec_cmd.sh", t.exec_wrapper_script())
  t.assert_true(type(exec_path) == "string")
  local project = add_remote_project(projects, "RemoteInbox", repo, "prod")
  local inbox_dir = inbox_dir_for(repo)
  local content, path = write_message(inbox_dir, "plan-remote.md", {
    id = "plan-remote",
    planId = "plan-remote",
    kind = "plan",
    title = "Remote plan",
    managerTerminal = "prod/t1m",
  }, "Remote plan body")
  set_manager(fake, project.id, "prod/t1m")
  fake:clear_log()

  local list_err, listed = t.call(inbox.list, { project_id = project.id }, { expect_async = true })
  t.assert_nil(list_err)
  t.assert_eq(#listed.messages, 1)
  t.assert_eq(listed.messages[1].id, "plan-remote")
  local exec_calls = calls_named(fake, "exec")
  t.assert_eq(#exec_calls, 1)
  t.assert_true(has_call_prefix(exec_calls[1], { "exec", "--on", "prod", "--json", "--", "sh", "-c" }))
  local saw_script_sh = false
  local expected_path_arg = nil
  for index, value in ipairs(exec_calls[1]) do
    if value == "sh" and index > 7 then
      saw_script_sh = true
      expected_path_arg = exec_calls[1][index + 1]
    end
  end
  t.assert_true(saw_script_sh)
  t.assert_eq(expected_path_arg, repo)

  local read_err, read_result = t.call(inbox.read, { project_id = project.id, id = "plan-remote" })
  t.assert_nil(read_err)
  t.assert_eq(read_result.message.body, "Remote plan body")
  t.assert_eq(read_result.message.unread, false)

  local message = find_message(inbox, project.id, "plan-remote")
  fake:clear_log()
  local respond_err, respond_result = t.call(inbox.respond, respond_input(project.id, message, "approve", "remote approved"))
  t.assert_nil(respond_err)
  t.assert_eq(respond_result.sent, true)
  t.assert_eq(respond_result.decision, "approve")
  local sends = send_calls(fake)
  t.assert_eq(#sends, 1)
  t.assert_eq(sends[1], {
    "send",
    "prod/t1m",
    "[HERDR INBOX ACTION] message=plan-remote plan=plan-remote action=approve\nTech Lead note: remote approved",
  })
  local respond_execs = calls_named(fake, "exec")
  t.assert_eq(#respond_execs, 2, "respond re-reads exact content before send")
  for _, call in ipairs(respond_execs) do
    t.assert_true(has_call_prefix(call, { "exec", "--on", "prod", "--json", "--", "sh", "-c" }))
  end
  t.assert_eq(t.read_file(path), content, "remote source message must remain untouched")
end)

t.test("inbox reports offline/auth failures without sending", function()
  local fake, projects, inbox = setup()
  local repo = make_repo(fake, "errors-inbox")
  local exec_path = fake:script("exec_cmd.sh", t.exec_wrapper_script())
  t.assert_true(type(exec_path) == "string")
  local project = add_remote_project(projects, "ErrorsInbox", repo, "prod")
  write_message(inbox_dir_for(repo), "plan-e.md", {
    id = "plan-e",
    planId = "plan-e",
    kind = "plan",
    managerTerminal = "prod/t1m",
  })
  pcall(vim.uv.fs_unlink, fake.dir .. "/exec_cmd.sh")
  fake:fixture("exec", {
    err = { error = { kind = "needs_login", message = "machine needs login" } },
    code = 1,
  })
  local list_err, list_result = t.call(inbox.list, { project_id = project.id })
  t.assert_true(list_result == nil)
  t.assert_error(list_err, "needs_login", "interactive SSH login")
  t.assert_contains(list_err.interactive.command, "machine login prod")

  local fake2, projects2, inbox2 = setup()
  local repo2 = make_repo(fake2, "offline-inbox")
  local project2 = add_local_project(projects2, "OfflineInbox", repo2)
  write_message(inbox_dir_for(repo2), "plan-o.md", {
    id = "plan-o",
    planId = "plan-o",
    kind = "plan",
    managerTerminal = "t1m",
  })
  local message = find_message(inbox2, project2.id, "plan-o")
  fake2:fixture("ls_manager", {
    err = { error = { kind = "needs_login", message = "machine needs login" } },
    code = 1,
  })
  local send_err, send_result = t.call(inbox2.respond, respond_input(project2.id, message, "approve", "x"))
  t.assert_true(send_result == nil)
  t.assert_error(send_err, "needs_login", "machine needs login")
  t.assert_eq(#send_calls(fake2), 0)
end)
