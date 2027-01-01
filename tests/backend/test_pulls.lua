local t = require("tests.backend.support")

local function setup(fixtures, overrides)
  local fake = t.new_fake(t.fixtures(fixtures or {}))
  t.configure(fake, overrides)
  return fake, require("herdrctl.services.projects"), require("herdrctl.services.pulls")
end

local function make_repo(fake, name, remote_url)
  local repo = t.init_git_repo(fake.base .. "/" .. (name or "repo"))
  t.git(repo, { "remote", "add", "origin", remote_url or "https://github.com/acme/repo.git" })
  return repo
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

local function marker(project_id, worker_role, assignment, machine)
  return "<!-- HERDR_PR " .. vim.json.encode({
    project = project_id,
    role = "worker",
    worker_role = worker_role,
    assignment = assignment,
    machine = machine or "local",
  }) .. " -->"
end

local function has_prefix(call, prefix)
  for index, value in ipairs(prefix) do
    if call[index] ~= value then
      return false
    end
  end
  return true
end

local function assert_read_only_gh(fake)
  for _, call in ipairs(fake:gh_calls()) do
    t.assert_eq(call[1], "pr")
    t.assert_true(call[2] == "list" or call[2] == "view", "gh operations must stay read-only")
  end
end

t.test("pulls.list normalizes PR fields/checks and filters markers and wrong repositories", function()
  local fake, projects, pulls = setup()
  local repo = make_repo(fake, "pr-repo")
  local project = add_local_project(projects, "PR Project", repo)
  local pid = project.id
  fake:fixture("gh_pr_list", {
    {
      number = 12,
      title = "Backend worker PR",
      url = "https://github.com/acme/repo/pull/12",
      state = "OPEN",
      isDraft = false,
      author = { login = "alice" },
      baseRefName = "master",
      headRefName = "feat/backend",
      reviewDecision = "APPROVED",
      body = "Backend description\n\n" .. marker(pid, "backend", "job-backend", "local"),
      statusCheckRollup = {
        { name = "tests", status = "COMPLETED", conclusion = "SUCCESS" },
        { __typename = "StatusContext", context = "lint", state = "SUCCESS" },
      },
    },
    {
      number = 13,
      title = "Human PR",
      url = "https://github.com/acme/repo/pull/13",
      state = "OPEN",
      isDraft = true,
      author = "bob",
      baseRefName = "main",
      headRefName = "topic",
      body = "No Herdr marker here",
      statusCheckRollup = {},
    },
    {
      number = 14,
      title = "Foreign project PR",
      url = "https://github.com/acme/repo/pull/14",
      state = "OPEN",
      author = { login = "carol" },
      body = marker("other-project", "frontend", "job-front", "local"),
    },
    {
      number = 15,
      title = "Wrong repository PR",
      url = "https://github.com/other/repo/pull/15",
      state = "OPEN",
      author = { login = "dave" },
      body = marker(pid, "backend", "job-backend", "local"),
    },
    {
      number = 16,
      title = "Line marker PR",
      url = "https://github.com/acme/repo/pull/16",
      state = "MERGED",
      isDraft = false,
      author = { login = "erin" },
      baseRefName = "master",
      headRefName = "feat/frontend",
      body = "Frontend description\nherdr.project=" .. pid
        .. "\nherdr.worker-role=frontend\nherdr.assignment=job-front\nherdr.role=worker\n",
    },
    {
      number = 17,
      title = "Malformed marker PR",
      url = "https://github.com/acme/repo/pull/17",
      state = "OPEN",
      author = { login = "frank" },
      body = "<!-- HERDR_PR {oops -->",
    },
  })
  fake:clear_log()

  local err, result = t.call(pulls.list, { project_id = pid }, { expect_async = true })
  t.assert_nil(err)
  t.assert_eq(#result.pulls, 3)
  local by_number = {}
  for _, pull in ipairs(result.pulls) do
    by_number[pull.number] = pull
  end
  t.assert_eq(result.pulls[1].number, 12)
  t.assert_eq(result.pulls[2].number, 13)
  t.assert_eq(result.pulls[3].number, 16)
  t.assert_true(by_number[14] == nil, "foreign-project markers must be filtered out")
  t.assert_true(by_number[15] == nil, "wrong-repository URLs must be filtered out")
  t.assert_true(by_number[17] == nil, "malformed markers must be filtered out")

  local p12 = by_number[12]
  t.assert_eq(p12.title, "Backend worker PR")
  t.assert_eq(p12.url, "https://github.com/acme/repo/pull/12")
  t.assert_eq(p12.state, "OPEN")
  t.assert_eq(p12.isDraft, false)
  t.assert_eq(p12.author, "alice")
  t.assert_eq(p12.baseRefName, "master")
  t.assert_eq(p12.headRefName, "feat/backend")
  t.assert_eq(p12.reviewDecision, "APPROVED")
  t.assert_eq(p12.worker, "backend")
  t.assert_eq(p12.assignment, "job-backend")
  t.assert_contains(p12.body, "Backend description")
  t.assert_eq(p12.checks, {
    { name = "tests", status = "COMPLETED", conclusion = "SUCCESS" },
    { name = "lint", status = "SUCCESS", conclusion = "SUCCESS" },
  })

  local p13 = by_number[13]
  t.assert_eq(p13.isDraft, true)
  t.assert_eq(p13.author, "bob")
  t.assert_eq(p13.worker, nil)
  t.assert_eq(p13.assignment, nil)
  t.assert_eq(p13.reviewDecision, nil)
  t.assert_eq(p13.checks, {})

  local p16 = by_number[16]
  t.assert_eq(p16.worker, "frontend")
  t.assert_eq(p16.assignment, "job-front")
  t.assert_eq(p16.state, "MERGED")

  local calls = fake:gh_calls()
  t.assert_eq(#calls, 1)
  t.assert_true(has_prefix(calls[1], { "pr", "list", "--state", "all", "--limit" }))
  t.assert_true(calls[1][1] == "pr" and calls[1][2] == "list")
  assert_read_only_gh(fake)
end)

t.test("pulls.list works from a linked worktree using the shared repository remote", function()
  local fake, projects, pulls = setup()
  local main_repo = make_repo(fake, "pull-main")
  local worktree_path = fake.base .. "/pull-wt"
  t.git(main_repo, { "worktree", "add", "-q", "-b", "pr-wt", worktree_path })
  local project = add_local_project(projects, "Pull Worktree", worktree_path)
  fake:fixture("gh_pr_list", {
    {
      number = 21,
      title = "Worktree PR",
      url = "https://github.com/acme/repo/pull/21",
      state = "OPEN",
      author = { login = "alice" },
      body = marker(project.id, "qa", "job-qa", "local"),
    },
  })
  fake:clear_log()
  local err, result = t.call(pulls.list, { project_id = project.id })
  t.assert_nil(err)
  t.assert_eq(#result.pulls, 1)
  t.assert_eq(result.pulls[1].number, 21)
  t.assert_eq(result.pulls[1].worker, "qa")
  t.assert_eq(result.pulls[1].assignment, "job-qa")
  t.assert_eq(#fake:gh_calls(), 1)
end)

t.test("pulls.get returns a normalized pull and rejects foreign markers, wrong repositories and not-found PRs", function()
  local fake, projects, pulls = setup()
  local repo = make_repo(fake, "pr-get")
  local project = add_local_project(projects, "PR Get", repo)
  local pid = project.id
  fake:fixture("gh_pr_view", {
    number = 12,
    title = "Backend worker PR",
    url = "https://github.com/acme/repo/pull/12",
    state = "OPEN",
    isDraft = false,
    author = { login = "alice" },
    baseRefName = "master",
    headRefName = "feat/backend",
    reviewDecision = "REVIEW_REQUIRED",
    body = "Backend description\n" .. marker(pid, "backend", "job-backend", "local"),
    statusCheckRollup = {
      { name = "ci", status = "COMPLETED", conclusion = "SUCCESS" },
    },
  })
  fake:clear_log()
  local err, result = t.call(pulls.get, { project_id = pid, number = 12 }, { expect_async = true })
  t.assert_nil(err)
  local pull = result.pull
  t.assert_eq(pull.number, 12)
  t.assert_eq(pull.title, "Backend worker PR")
  t.assert_eq(pull.author, "alice")
  t.assert_eq(pull.worker, "backend")
  t.assert_eq(pull.assignment, "job-backend")
  t.assert_eq(pull.reviewDecision, "REVIEW_REQUIRED")
  t.assert_eq(pull.checks, { { name = "ci", status = "COMPLETED", conclusion = "SUCCESS" } })
  local calls = fake:gh_calls()
  t.assert_eq(#calls, 1)
  t.assert_true(has_prefix(calls[1], { "pr", "view", "12", "--json" }))
  assert_read_only_gh(fake)

  -- String PR number is accepted when numeric.
  local err_str, result_str = t.call(pulls.get, { project_id = pid, number = "12" })
  t.assert_nil(err_str)
  t.assert_eq(result_str.pull.number, 12)

  -- Unmarked PR still returns with nil worker/assignment.
  fake:fixture("gh_pr_view", {
    number = 13,
    title = "Human PR",
    url = "https://github.com/acme/repo/pull/13",
    state = "OPEN",
    author = { login = "bob" },
    body = "Plain body",
  })
  local unmarked_err, unmarked = t.call(pulls.get, { project_id = pid, number = 13 })
  t.assert_nil(unmarked_err)
  t.assert_eq(unmarked.pull.worker, nil)
  t.assert_eq(unmarked.pull.assignment, nil)
  t.assert_eq(unmarked.pull.checks, {})
  t.assert_eq(unmarked.pull.author, "bob")

  -- Foreign project marker is rejected.
  fake:fixture("gh_pr_view", {
    number = 14,
    title = "Foreign PR",
    url = "https://github.com/acme/repo/pull/14",
    state = "OPEN",
    author = { login = "carol" },
    body = marker("other-project", "frontend", "job-front", "local"),
  })
  local foreign_err, foreign = t.call(pulls.get, { project_id = pid, number = 14 })
  t.assert_true(foreign == nil)
  t.assert_error(foreign_err, "mismatch", "other-project")

  -- Malformed marker is rejected.
  fake:fixture("gh_pr_view", {
    number = 17,
    title = "Bad marker",
    url = "https://github.com/acme/repo/pull/17",
    state = "OPEN",
    author = { login = "frank" },
    body = "<!-- HERDR_PR {oops -->",
  })
  local marker_err, marker_result = t.call(pulls.get, { project_id = pid, number = 17 })
  t.assert_true(marker_result == nil)
  t.assert_error(marker_err, "invalid_marker", "marker")

  -- Wrong repository URL is rejected.
  fake:fixture("gh_pr_view", {
    number = 15,
    title = "Wrong repo",
    url = "https://github.com/other/repo/pull/15",
    state = "OPEN",
    author = { login = "dave" },
    body = marker(pid, "backend", "job-backend", "local"),
  })
  local repo_err, repo_result = t.call(pulls.get, { project_id = pid, number = 15 })
  t.assert_true(repo_result == nil)
  t.assert_error(repo_err, "wrong_repository", "repository")

  -- Missing PR maps to not_found.
  fake:fixture("gh_pr_view", {
    err = "Could not resolve to a PullRequest with the number of 999.",
    code = 1,
  })
  local nf_err, nf_result = t.call(pulls.get, { project_id = pid, number = 999 })
  t.assert_true(nf_result == nil)
  t.assert_error(nf_err, "not_found", "999")
  assert_read_only_gh(fake)
end)

t.test("pulls recognizes actual herdr-pr and herdr-manager-review markers and filters foreign/conflicting markers", function()
  local fake, projects, pulls = setup()
  local repo = make_repo(fake, "pr-hyphen-markers")
  local project = add_local_project(projects, "PR Hyphen Markers", repo)
  local pid = project.id
  local matching_body = "Description\n\n<!-- herdr-pr project=" .. pid .. " worker=backend assignment=job-b1 -->\n"
    .. "<!-- herdr-manager-review status=passed commit=abc1234 -->"
  local minimal_body = "<!-- herdr-pr project=" .. pid .. " worker=qa assignment=job-q -->"
  fake:fixture("gh_pr_list", {
    {
      number = 41,
      title = "Actual marker PR",
      url = "https://github.com/acme/repo/pull/41",
      state = "OPEN",
      author = { login = "alice" },
      body = matching_body,
    },
    {
      number = 42,
      title = "Foreign ID PR",
      url = "https://github.com/acme/repo/pull/42",
      state = "OPEN",
      author = { login = "bob" },
      body = "<!-- herdr-pr project=foreign-project worker=frontend assignment=job-f -->\n"
        .. "<!-- herdr-manager-review status=passed commit=def5678 -->",
    },
    {
      number = 43,
      title = "Conflicting herdr-pr PR",
      url = "https://github.com/acme/repo/pull/43",
      state = "OPEN",
      author = { login = "carol" },
      body = "<!-- herdr-pr project=" .. pid .. " worker=backend assignment=job-a -->\n"
        .. "<!-- herdr-pr project=" .. pid .. " worker=frontend assignment=job-b -->",
    },
    {
      number = 44,
      title = "Conflicting JSON and herdr-pr PR",
      url = "https://github.com/acme/repo/pull/44",
      state = "OPEN",
      author = { login = "dave" },
      body = marker(pid, "backend", "job-json", "local") .. "\n"
        .. "<!-- herdr-pr project=" .. pid .. " worker=frontend assignment=job-hyphen -->",
    },
    {
      number = 45,
      title = "Matching JSON and herdr-pr PR",
      url = "https://github.com/acme/repo/pull/45",
      state = "OPEN",
      author = { login = "erin" },
      body = marker(pid, "backend", "job-b1", "local") .. "\n"
        .. "<!-- herdr-pr project=" .. pid .. " worker=backend assignment=job-b1 -->\n"
        .. "<!-- herdr-manager-review status=passed commit=abc1234 -->",
    },
    {
      number = 46,
      title = "Wrong machine marker PR",
      url = "https://github.com/acme/repo/pull/46",
      state = "OPEN",
      author = { login = "frank" },
      body = "<!-- herdr-pr project=" .. pid .. " worker=backend assignment=job-m machine=prod -->",
    },
    {
      number = 47,
      title = "Minimal herdr-pr PR",
      url = "https://github.com/acme/repo/pull/47",
      state = "OPEN",
      author = { login = "gina" },
      body = minimal_body,
    },
  })
  fake:clear_log()

  local err, result = t.call(pulls.list, { project_id = pid }, { expect_async = true })
  t.assert_nil(err)
  t.assert_eq(#result.pulls, 3)
  local by_number = {}
  for _, pull in ipairs(result.pulls) do
    by_number[pull.number] = pull
  end
  t.assert_eq(by_number[41].worker, "backend")
  t.assert_eq(by_number[41].assignment, "job-b1")
  t.assert_contains(by_number[41].body, "<!-- herdr-pr project=" .. pid)
  t.assert_contains(by_number[41].body, "<!-- herdr-manager-review status=passed commit=abc1234 -->")
  t.assert_eq(by_number[45].worker, "backend")
  t.assert_eq(by_number[45].assignment, "job-b1")
  t.assert_eq(by_number[47].worker, "qa")
  t.assert_eq(by_number[47].assignment, "job-q")
  t.assert_true(by_number[42] == nil, "foreign herdr-pr project id must be filtered")
  t.assert_true(by_number[43] == nil, "conflicting herdr-pr markers must be filtered")
  t.assert_true(by_number[44] == nil, "conflicting JSON and herdr-pr markers must be filtered")
  t.assert_true(by_number[46] == nil, "machine mismatch marker must be filtered")
  assert_read_only_gh(fake)

  fake:fixture("gh_pr_view", {
    number = 41,
    title = "Actual marker PR",
    url = "https://github.com/acme/repo/pull/41",
    state = "OPEN",
    author = { login = "alice" },
    body = matching_body,
    statusCheckRollup = {},
  })
  local get_err, got = t.call(pulls.get, { project_id = pid, number = 41 })
  t.assert_nil(get_err)
  t.assert_eq(got.pull.worker, "backend")
  t.assert_eq(got.pull.assignment, "job-b1")
  t.assert_eq(got.pull.author, "alice")
  t.assert_contains(got.pull.body, "herdr-manager-review")

  fake:fixture("gh_pr_view", {
    number = 42,
    title = "Foreign ID PR",
    url = "https://github.com/acme/repo/pull/42",
    state = "OPEN",
    author = { login = "bob" },
    body = "<!-- herdr-pr project=foreign-project worker=frontend assignment=job-f -->\n"
      .. "<!-- herdr-manager-review status=passed commit=def5678 -->",
  })
  local foreign_err, foreign = t.call(pulls.get, { project_id = pid, number = 42 })
  t.assert_true(foreign == nil)
  t.assert_error(foreign_err, "mismatch", "foreign-project")

  fake:fixture("gh_pr_view", {
    number = 43,
    title = "Conflicting herdr-pr PR",
    url = "https://github.com/acme/repo/pull/43",
    state = "OPEN",
    author = { login = "carol" },
    body = "<!-- herdr-pr project=" .. pid .. " worker=backend assignment=job-a -->\n"
      .. "<!-- herdr-pr project=" .. pid .. " worker=frontend assignment=job-b -->",
  })
  local conflict_err, conflict = t.call(pulls.get, { project_id = pid, number = 43 })
  t.assert_true(conflict == nil)
  t.assert_error(conflict_err, "invalid_marker", "conflicting")
  assert_read_only_gh(fake)
end)

t.test("pulls validates input and handles malformed CLI output", function()
  local fake, projects, pulls = setup()
  local repo = make_repo(fake, "pr-errors")
  local project = add_local_project(projects, "PR Errors", repo)
  local pid = project.id

  local e1, r1 = t.call(pulls.list, "bad", { expect_async = true })
  t.assert_true(r1 == nil)
  t.assert_error(e1, "invalid_input", "table")
  local e2, r2 = t.call(pulls.list, {}, { expect_async = true })
  t.assert_true(r2 == nil)
  t.assert_error(e2, "invalid_input", "project_id")
  local e3, r3 = t.call(pulls.list, { project_id = "missing" })
  t.assert_true(r3 == nil)
  t.assert_error(e3, "not_found", "Project not found")
  local e4, r4 = t.call(pulls.list, { project_id = pid, limit = 0 })
  t.assert_true(r4 == nil)
  t.assert_error(e4, "invalid_input", "limit")
  local e5, r5 = t.call(pulls.get, { project_id = pid, number = 0 })
  t.assert_true(r5 == nil)
  t.assert_error(e5, "invalid_input", "number")
  local e6, r6 = t.call(pulls.get, { project_id = pid, number = "abc" })
  t.assert_true(r6 == nil)
  t.assert_error(e6, "invalid_input", "number")
  local e7, r7 = t.call(pulls.get, { project_id = pid, number = 1.5 })
  t.assert_true(r7 == nil)
  t.assert_error(e7, "invalid_input", "number")

  fake:fixture("gh_pr_list", { raw = "{not-json" })
  local json_err, json_result = t.call(pulls.list, { project_id = pid })
  t.assert_true(json_result == nil)
  t.assert_error(json_err, "invalid_output", "malformed JSON")
  fake:fixture("gh_pr_list", { raw = '{"not":"a list"}' })
  local shape_err, shape_result = t.call(pulls.list, { project_id = pid })
  t.assert_true(shape_result == nil)
  t.assert_error(shape_err, "invalid_output", "list")
  fake:fixture("gh_pr_list", { raw = '[{"title":"missing number"}]' })
  local number_err, number_result = t.call(pulls.list, { project_id = pid })
  t.assert_true(number_result == nil)
  t.assert_error(number_err, "invalid_output", "number")
end)

t.test("pulls maps GitHub auth, offline, missing CLI and timeout errors without mutations", function()
  local fake, projects, pulls = setup()
  local repo = make_repo(fake, "pr-auth")
  local project = add_local_project(projects, "PR Auth", repo)
  local pid = project.id

  fake:fixture("gh_pr_list", {
    err = "To get started with GitHub CLI, please run:  gh auth login",
    code = 1,
  })
  fake:clear_log()
  local auth_err, auth_result = t.call(pulls.list, { project_id = pid })
  t.assert_true(auth_result == nil)
  t.assert_error(auth_err, "not_authenticated", "authenticated")
  t.assert_contains(auth_err.hint, "gh auth login")
  assert_read_only_gh(fake)

  fake:fixture("gh_pr_list", {
    err = "error connecting to api.github.com: dial tcp: lookup api.github.com: no such host",
    code = 1,
  })
  local offline_err, offline_result = t.call(pulls.list, { project_id = pid })
  t.assert_true(offline_result == nil)
  t.assert_error(offline_err, "network_error", "could not reach GitHub")
  t.assert_eq(offline_err.offline, true)

  fake:fixture("gh_pr_list", {
    err = "/bin/sh: gh: command not found",
    code = 127,
  })
  local missing_err, missing_result = t.call(pulls.list, { project_id = pid })
  t.assert_true(missing_result == nil)
  t.assert_error(missing_err, "cli_missing", "GitHub CLI")
  t.assert_contains(missing_err.hint, "gh")

  fake:script("gh_list_cmd.sh", "exec sleep 2")
  t.configure(fake, { pulls = { timeout_ms = 150 } })
  pulls = require("herdrctl.services.pulls")
  local timeout_err, timeout_result = t.call(pulls.list, { project_id = pid }, { timeout = 5000 })
  t.assert_true(timeout_result == nil)
  t.assert_error(timeout_err, "timeout", "timed out")
  pcall(vim.uv.fs_unlink, fake.dir .. "/gh_list_cmd.sh")

  t.configure(fake, {})
  pulls = require("herdrctl.services.pulls")
  fake:fixture("gh_pr_list", { err = "HTTP 500: server error", code = 1 })
  local failed_err, failed_result = t.call(pulls.list, { project_id = pid })
  t.assert_true(failed_result == nil)
  t.assert_error(failed_err, "gh_failed", "500")
  assert_read_only_gh(fake)
end)

t.test("pulls supports remote projects through hc exec --on argv and read-only remote gh", function()
  local fake, projects, pulls = setup()
  local repo = make_repo(fake, "pr-remote")
  local exec_path = fake:script("exec_cmd.sh", t.exec_wrapper_script())
  t.assert_true(type(exec_path) == "string")
  local bin = fake.base .. "/bin"
  vim.fn.mkdir(bin, "p")
  t.write_executable(bin .. "/gh", "#!/bin/sh\nexec " .. vim.fn.shellescape(fake.gh_path) .. " \"$@\"\n")
  t.configure(fake, {
    pulls = {
      env = {
        PATH = bin .. ":" .. (vim.env.PATH or ""),
      },
    },
  })
  pulls = require("herdrctl.services.pulls")
  local project = add_remote_project(projects, "PR Remote", repo, "prod")
  local pid = project.id
  fake:fixture("gh_pr_list", {
    {
      number = 31,
      title = "Remote worker PR",
      url = "https://github.com/acme/repo/pull/31",
      state = "OPEN",
      author = { login = "alice" },
      body = marker(pid, "backend", "job-remote", "prod"),
    },
    {
      number = 32,
      title = "Remote wrong repo",
      url = "https://github.com/wrong/repo/pull/32",
      state = "OPEN",
      author = { login = "bob" },
      body = marker(pid, "qa", "job-qa", "prod"),
    },
  })
  fake:fixture("gh_pr_view", {
    number = 31,
    title = "Remote worker PR",
    url = "https://github.com/acme/repo/pull/31",
    state = "OPEN",
    author = { login = "alice" },
    body = marker(pid, "backend", "job-remote", "prod"),
    statusCheckRollup = { { name = "ci", status = "COMPLETED", conclusion = "SUCCESS" } },
  })
  fake:clear_log()

  local err, result = t.call(pulls.list, { project_id = pid }, { expect_async = true })
  t.assert_nil(err)
  t.assert_eq(#result.pulls, 1)
  t.assert_eq(result.pulls[1].number, 31)
  t.assert_eq(result.pulls[1].worker, "backend")
  local hc_calls = {}
  for _, call in ipairs(fake:calls()) do
    if call[1] == "exec" then
      hc_calls[#hc_calls + 1] = call
    end
  end
  t.assert_eq(#hc_calls, 1)
  local call = hc_calls[1]
  t.assert_true(has_prefix(call, { "exec", "--on", "prod", "--json", "--", "sh", "-c" }))
  local found_path_arg, found_pr_list = false, false
  for index, value in ipairs(call) do
    if value == "sh" and index > 8 and call[index + 1] == repo then
      found_path_arg = true
      if call[index + 2] == "pr" and call[index + 3] == "list" then
        found_pr_list = true
      end
    end
  end
  t.assert_true(found_path_arg, "remote argv must carry the project path as a separate argument")
  t.assert_true(found_pr_list, "remote argv must carry gh pr list args separately")
  local gh_calls = fake:gh_calls()
  t.assert_eq(#gh_calls, 1)
  t.assert_true(has_prefix(gh_calls[1], { "pr", "list", "--state", "all" }))

  local get_err, got = t.call(pulls.get, { project_id = pid, number = 31 })
  t.assert_nil(get_err)
  t.assert_eq(got.pull.number, 31)
  t.assert_eq(got.pull.checks, { { name = "ci", status = "COMPLETED", conclusion = "SUCCESS" } })
  assert_read_only_gh(fake)

  -- Remote GitHub auth failure is normalized without mutating GitHub.
  fake:fixture("gh_pr_view", {
    err = "To get started with GitHub CLI, please run: gh auth login",
    code = 1,
  })
  local auth_err, auth_result = t.call(pulls.get, { project_id = pid, number = 31 })
  t.assert_true(auth_result == nil)
  t.assert_error(auth_err, "not_authenticated", "authenticated")
  t.assert_contains(auth_err.message, "prod")
  assert_read_only_gh(fake)
end)

t.test("pulls maps remote hc authentication failures to needs_login with interactive command", function()
  local fake, projects, pulls = setup()
  local repo = make_repo(fake, "pr-remote-auth")
  fake:fixture("exec", t.exec_result(""))
  local project = add_remote_project(projects, "PR Remote Auth", repo, "prod")
  fake:fixture("exec", {
    err = { error = { kind = "needs_login", message = "machine needs login" } },
    code = 1,
  })
  local err, result = t.call(pulls.list, { project_id = project.id })
  t.assert_true(result == nil)
  t.assert_error(err, "needs_login", "interactive SSH login")
  t.assert_contains(err.interactive.command, "machine login prod")
  t.assert_eq(#fake:gh_calls(), 0)
end)
