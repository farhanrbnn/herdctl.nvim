local t = require("tests.backend.support")

local function make_bin(fake, names)
  local dir = fake.base .. "/bin"
  vim.fn.mkdir(dir, "p")
  for _, name in ipairs(names or {}) do
    local path = dir .. "/" .. name
    t.write_file(path, "#!/bin/sh\nexit 0\n")
    vim.uv.fs_chmod(path, 493)
  end
  return dir
end

local function setup(fixtures, opts)
  opts = opts or {}
  local fake = t.new_fake(t.fixtures(fixtures or {}))
  local bin = make_bin(fake, opts.bin or { "codex", "opencode" })
  t.configure(fake, { agents = { path = bin } })
  return fake, bin, require("herdrctl.services.projects")
end

local function make_project_dir(fake, name)
  local dir = fake.base .. "/" .. name
  vim.fn.mkdir(dir, "p")
  return dir
end

local function add_project(projects, name, path, machine_id)
  local err, project = t.call(projects.add, {
    name = name,
    path = path,
    machine_id = machine_id or "local",
  })
  t.assert_nil(err, "add project " .. name)
  return project
end

local function has_call(fake, first, second)
  for _, call in ipairs(fake:calls()) do
    if call[1] == first and (second == nil or call[2] == second) then
      return true
    end
  end
  return false
end

local function count_calls(fake, first, second)
  local count = 0
  for _, call in ipairs(fake:calls()) do
    if call[1] == first and (second == nil or call[2] == second) then
      count = count + 1
    end
  end
  return count
end

local function arg_index(call, value)
  for i, arg in ipairs(call) do
    if arg == value then
      return i
    end
  end
  return nil
end

local function has_arg_pairs(call, pairs)
  for _, pair in ipairs(pairs) do
    local found = false
    for i = 1, #call - 1 do
      if call[i] == pair[1] and call[i + 1] == pair[2] then
        found = true
        break
      end
    end
    if not found then
      return false, pair[1] .. " " .. pair[2]
    end
  end
  return true
end

t.test("projects.add validates, normalizes and persists local projects", function()
  local fake, _, projects = setup()
  local alpha = make_project_dir(fake, "alpha")
  local beta = make_project_dir(fake, "beta")
  local err, project = t.call(projects.add, {
    name = "  Alpha  ",
    path = alpha .. "/",
    machine_id = "local",
  }, { expect_async = true })
  t.assert_nil(err)
  t.assert_eq(project.name, "Alpha")
  t.assert_eq(project.path, alpha)
  t.assert_eq(project.machine_id, "local")
  t.assert_true(type(project.id) == "string" and project.id:match("^project%-") ~= nil)
  t.assert_true(type(project.created_at) == "string" and project.created_at:match("^%d%d%d%d%-") ~= nil)

  local raw = t.read_file(fake.data_dir .. "/projects.json")
  t.assert_true(type(raw) == "string" and raw ~= "")
  local stored = vim.json.decode(raw)
  t.assert_eq(stored.projects[1].id, project.id)

  -- Path with dot segments normalizes to the same canonical directory.
  local err2, project2 = t.call(projects.add, {
    name = "Beta",
    path = fake.base .. "/alpha/../beta",
    machine_id = "local",
  })
  t.assert_nil(err2)
  t.assert_eq(project2.path, beta)

  -- Reload from disk in a fresh service configuration.
  t.configure(fake, { agents = { path = fake.base .. "/bin" } })
  projects = require("herdrctl.services.projects")
  local err3, result = t.call(projects.list, {})
  t.assert_nil(err3)
  t.assert_eq(#result.projects, 2)
  t.assert_eq(result.projects[1].name, "Alpha")
  t.assert_eq(result.projects[2].name, "Beta")

  local err4, filtered = t.call(projects.list, { machine_id = "local" })
  t.assert_nil(err4)
  t.assert_eq(#filtered.projects, 2)
  local err5, remote_only = t.call(projects.list, { machine_id = "prod" })
  t.assert_nil(err5)
  t.assert_eq(#remote_only.projects, 0)
end)

t.test("projects.add normalizes relative local paths", function()
  local fake, _, projects = setup()
  local rel_dir = make_project_dir(fake, "relative-project")
  local old_cwd = vim.fn.getcwd()
  vim.fn.chdir(fake.base)
  local ok, add_err, added = pcall(t.call, projects.add, {
    name = "Relative",
    path = "relative-project",
    machine_id = "local",
  })
  vim.fn.chdir(old_cwd)
  t.assert_true(ok, tostring(add_err))
  t.assert_nil(add_err)
  t.assert_eq(added.path, vim.uv.fs_realpath(rel_dir))
end)

t.test("projects.add rejects duplicate names and canonical paths", function()
  local fake, _, projects = setup()
  local alpha = make_project_dir(fake, "alpha")
  local beta = make_project_dir(fake, "beta")
  add_project(projects, "Alpha", alpha)

  local err, result = t.call(projects.add, { name = "Alpha2", path = alpha, machine_id = "local" })
  t.assert_true(result == nil)
  t.assert_error(err, "duplicate_path", "already exists at path")
  t.assert_eq(err.field, "path")

  local err2, result2 = t.call(projects.add, { name = "alpha", path = beta, machine_id = "local" })
  t.assert_true(result2 == nil)
  t.assert_error(err2, "duplicate_name", "already exists")
  t.assert_eq(err2.field, "name")

  -- Duplicate check also catches a trailing slash and dot-dot normalization.
  local err3, result3 = t.call(projects.add, {
    name = "Alpha3",
    path = fake.base .. "/alpha/../alpha/",
    machine_id = "local",
  })
  t.assert_true(result3 == nil)
  t.assert_error(err3, "duplicate_path", "already exists at path")
end)

t.test("projects.add rejects a symlinked duplicate path and stores canonical paths", function()
  local fake, _, projects = setup()
  local alpha = make_project_dir(fake, "alpha")
  local link = fake.base .. "/alpha-link"
  local ok, symlink_err = vim.uv.fs_symlink(alpha, link)
  t.assert_true(ok ~= nil, "symlink creation failed: " .. tostring(symlink_err))
  local project = add_project(projects, "Alpha", alpha)
  t.assert_eq(project.path, alpha)
  local err, result = t.call(projects.add, {
    name = "Linked",
    path = link,
    machine_id = "local",
  })
  t.assert_true(result == nil)
  t.assert_error(err, "duplicate_path", "already exists at path")
  t.assert_eq(err.field, "path")
end)

t.test("projects.add validates project name, path existence and directory type", function()
  local fake, _, projects = setup()
  local alpha = make_project_dir(fake, "alpha")
  local file_path = fake.base .. "/not-a-dir"
  t.write_file(file_path, "file")

  local e1, r1 = t.call(projects.add, { name = "", path = alpha, machine_id = "local" })
  t.assert_true(r1 == nil)
  t.assert_error(e1, "invalid_input", "name")

  local e2, r2 = t.call(projects.add, { name = "Alpha", path = "", machine_id = "local" })
  t.assert_true(r2 == nil)
  t.assert_error(e2, "invalid_input", "path")

  local e3, r3 = t.call(projects.add, { name = "Ghost", path = fake.base .. "/missing", machine_id = "local" })
  t.assert_true(r3 == nil)
  t.assert_error(e3, "invalid_path", "does not exist")

  local e4, r4 = t.call(projects.add, { name = "File", path = file_path, machine_id = "local" })
  t.assert_true(r4 == nil)
  t.assert_error(e4, "invalid_path", "not a directory")
end)

t.test("projects.add validates remote paths with hc exec and persists them", function()
  local fake, _, projects = setup({
    exec = {
      code = 0,
      stdout = t.b64(""),
      stderr = t.b64(""),
      ms = 12,
      signal = vim.NIL,
      timed_out = false,
      truncated = false,
    },
  })
  local err, project = t.call(projects.add, {
    name = "Remote App",
    path = "/srv/app/../app",
    machine_id = "prod",
  })
  t.assert_nil(err)
  t.assert_eq(project.machine_id, "prod")
  t.assert_eq(project.path, "/srv/app")

  local calls = fake:calls()
  t.assert_eq(#calls, 1)
  local call = calls[1]
  t.assert_eq(call[1], "exec")
  local on_idx = arg_index(call, "--on")
  t.assert_true(on_idx ~= nil)
  t.assert_eq(call[on_idx + 1], "prod")
  t.assert_eq(call[#call], "/srv/app")

  local err2, local_list = t.call(projects.list, { machine_id = "local" })
  t.assert_nil(err2)
  t.assert_eq(#local_list.projects, 0)
  local err3, remote_list = t.call(projects.list, { machine_id = "prod" })
  t.assert_nil(err3)
  t.assert_eq(#remote_list.projects, 1)
  t.assert_eq(remote_list.projects[1].name, "Remote App")

  -- Duplicate detection uses the same machine id.
  local err4, dup = t.call(projects.add, { name = "Other", path = "/srv/app", machine_id = "prod" })
  t.assert_true(dup == nil)
  t.assert_error(err4, "duplicate_path", "already exists")
end)

t.test("projects.add rejects relative remote paths before calling hc", function()
  local fake, _, projects = setup()
  local err, result = t.call(projects.add, {
    name = "Bad",
    path = "srv/app",
    machine_id = "prod",
  })
  t.assert_true(result == nil)
  t.assert_error(err, "invalid_path", "absolute")
  t.assert_eq(#fake:calls(), 0)
end)

t.test("projects.add surfaces remote path and machine errors", function()
  local fake, _, projects = setup({
    exec = {
      code = 1,
      stdout = t.b64(""),
      stderr = t.b64("missing"),
      ms = 12,
      signal = vim.NIL,
      timed_out = false,
      truncated = false,
    },
  })
  local err, result = t.call(projects.add, {
    name = "Missing Remote",
    path = "/srv/missing",
    machine_id = "prod",
  })
  t.assert_true(result == nil)
  t.assert_error(err, "invalid_path", "does not exist")
  t.assert_eq(err.machine_id, "prod")
  t.assert_contains(err.message, "missing")

  fake:fixture("exec", {
    err = { error = { kind = "machine_unknown", message = "no such machine" } },
    code = 1,
  })
  local err2, result2 = t.call(projects.add, {
    name = "Unknown Machine",
    path = "/srv/app",
    machine_id = "ghost",
  })
  t.assert_true(result2 == nil)
  t.assert_error(err2, "machine_unknown", "no such machine")
end)

t.test("projects.launch_manager launches once with labels and model", function()
  local fake, _, projects = setup({
    ls_manager = { hidden_finished = 0, machines = {}, terminals = {} },
    run = {
      address = "t42",
      name = "herdr-mgr-project",
      cwd = "/tmp/project",
      state = "live",
      status = "idle",
      turn = 0,
    },
  })
  local alpha = make_project_dir(fake, "alpha")
  local project = add_project(projects, "Alpha", alpha)
  fake:clear_log()

  local err, result = t.call(projects.launch_manager, {
    project_id = project.id,
    agent_kind = "codex",
    model = "gpt-test",
  }, { expect_async = true })
  t.assert_nil(err)
  t.assert_eq(result.launched, true)
  t.assert_eq(result.reconnected, false)
  local manager = result.manager
  t.assert_eq(manager.address, "t42")
  t.assert_eq(manager.id, "t42")
  t.assert_eq(manager.role, "manager")
  t.assert_eq(manager.kind, "codex")
  t.assert_eq(manager.agent, "codex")
  t.assert_eq(manager.project_id, project.id)
  t.assert_eq(manager.agent_kind, "codex")
  t.assert_eq(manager.model, "gpt-test")
  t.assert_eq(manager.name, "Alpha manager")
  t.assert_eq(manager.title, "Alpha manager")
  t.assert_eq(manager.machine_id, "local")
  t.assert_eq(manager.persistent, true)
  t.assert_eq(manager.labels["herdr.project"], project.id)
  t.assert_eq(manager.labels["herdr.role"], "manager")

  t.assert_eq(count_calls(fake, "ls"), 1)
  t.assert_eq(count_calls(fake, "run"), 1)
  local run_call
  for _, call in ipairs(fake:calls()) do
    if call[1] == "run" then
      run_call = call
    end
  end
  t.assert_true(run_call ~= nil)
  t.assert_true(arg_index(run_call, "--bg") ~= nil)
  t.assert_true(arg_index(run_call, "--json") ~= nil)
  t.assert_true(arg_index(run_call, "--no-parent") ~= nil)
  t.assert_true(arg_index(run_call, "--outlive-parent") ~= nil)
  t.assert_true(arg_index(run_call, "--on") == nil, "local manager should not use --on")
  local ok_pairs, missing_pair = has_arg_pairs(run_call, {
    { "--cwd", alpha },
    { "--label", "herdr.project=" .. project.id },
    { "--label", "herdr.role=manager" },
    { "--label", "herdr.kind=manager" },
    { "--label", "herdr.agent=codex" },
    { "--label", "herdr.model=gpt-test" },
  })
  t.assert_true(ok_pairs, "run args missing " .. tostring(missing_pair))
  local dash_idx = arg_index(run_call, "--")
  t.assert_true(dash_idx ~= nil)
  t.assert_eq(run_call[dash_idx + 1], "codex")
  t.assert_eq(run_call[dash_idx + 2], "--no-daemon")
  t.assert_eq(run_call[dash_idx + 3], "--model")
  t.assert_eq(run_call[dash_idx + 4], "gpt-test")
  local workflow_err, workflow = t.call(projects.worker_workflow, {
    project_id = project.id,
  }, { expect_async = true })
  t.assert_nil(workflow_err)
  t.assert_true(type(workflow.text) == "string" and workflow.text ~= "")
  t.assert_true(workflow.text:find("\n", 1, true) ~= nil, "workflow should be multiline text")
  t.assert_eq(run_call[dash_idx + 5], workflow.text, "fresh supported launch must append the workflow startup prompt")
  t.assert_contains(run_call[dash_idx + 5], "## Coordinator rules (read first)")
  t.assert_eq(#run_call, dash_idx + 5, "workflow prompt must be the final agent argv entry")
  local workflow_err2, workflow2 = t.call(projects.worker_workflow, {
    project_id = project.id,
  })
  t.assert_nil(workflow_err2)
  t.assert_eq(workflow2.text, workflow.text, "copied workflow text must be identical to the fresh launch prompt")
  t.assert_eq(count_calls(fake, "send"), 0)
  t.assert_eq(count_calls(fake, "get"), 0)
  t.assert_eq(count_calls(fake, "exec"), 0)
  t.assert_eq(count_calls(fake, "kill"), 0)
  t.assert_eq(count_calls(fake, "rm"), 0)
end)

t.test("projects.launch_manager reconnects to an existing manager without spawning", function()
  local fake, _, projects = setup({
    ls = { hidden_finished = 0, machines = {}, terminals = {} },
    run = { address = "t-new", state = "live" },
  })
  local alpha = make_project_dir(fake, "alpha")
  local project = add_project(projects, "Alpha", alpha)
  fake:fixture("ls_manager", {
    hidden_finished = 0,
    machines = {},
    terminals = {
      { address = "t7", name = "old-manager", cwd = alpha, state = "live", status = "idle", turn = 2 },
    },
  })
  fake:clear_log()

  local err, result = t.call(projects.launch_manager, {
    project_id = project.id,
    agent_kind = "codex",
  })
  t.assert_nil(err)
  t.assert_eq(result.launched, false)
  t.assert_eq(result.reconnected, true)
  t.assert_eq(result.manager.address, "t7")
  t.assert_eq(result.manager.role, "manager")
  t.assert_eq(result.manager.name, "Alpha manager")
  t.assert_eq(result.manager.project_id, project.id)
  t.assert_eq(count_calls(fake, "ls"), 1)
  t.assert_eq(count_calls(fake, "run"), 0)
  t.assert_eq(count_calls(fake, "send"), 0, "reconnect must not auto-send the workflow")
  t.assert_eq(count_calls(fake, "get"), 0)
  t.assert_eq(count_calls(fake, "exec"), 0)
  t.assert_eq(count_calls(fake, "kill"), 0)
  t.assert_eq(count_calls(fake, "rm"), 0)

  local workflow_err, workflow = t.call(projects.worker_workflow, {
    project_id = project.id,
  }, { expect_async = true })
  t.assert_nil(workflow_err)
  t.assert_contains(workflow.text, "herdr.project=" .. project.id)
  t.assert_contains(workflow.text, "## Coordinator rules (read first)")
end)

t.test("projects.launch_manager ignores non-matching labeled managers", function()
  local fake, _, projects = setup({
    ls_manager = {
      hidden_finished = 0,
      machines = {},
      terminals = {
        { address = "t9", state = "live", labels = { ["herdr.project"] = "other", ["herdr.role"] = "manager" } },
      },
    },
    run = { address = "t55", state = "live" },
  })
  local alpha = make_project_dir(fake, "alpha")
  local project = add_project(projects, "Alpha", alpha)
  fake:clear_log()
  local err, result = t.call(projects.launch_manager, {
    project_id = project.id,
    agent_kind = "codex",
  })
  t.assert_nil(err)
  t.assert_eq(result.launched, true)
  t.assert_eq(result.reconnected, false)
  t.assert_eq(result.manager.address, "t55")
  t.assert_eq(count_calls(fake, "run"), 1)
  local run_call
  for _, call in ipairs(fake:calls()) do
    if call[1] == "run" then
      run_call = call
    end
  end
  local dash_idx = arg_index(run_call, "--")
  t.assert_true(dash_idx ~= nil)
  t.assert_eq(run_call[dash_idx + 1], "codex")
  t.assert_eq(run_call[dash_idx + 2], "--no-daemon")
  t.assert_true(type(run_call[dash_idx + 3]) == "string" and run_call[dash_idx + 3] ~= "",
    "fresh launch without a model must still deliver the workflow prompt")
  t.assert_eq(run_call[dash_idx + 4], nil, "no model or extra args should be appended")
end)

t.test("projects.launch_manager serializes concurrent launches per project", function()
  local fake, _, projects = setup({
    ls_manager = { hidden_finished = 0, machines = {}, terminals = {} },
  })
  local alpha = make_project_dir(fake, "alpha")
  local project = add_project(projects, "Alpha", alpha)
  local pid = project.id

  fake:fixture("run_after", {
    address = "t99",
    cwd = alpha,
    state = "live",
    status = "idle",
    turn = 0,
  })
  fake:fixture("ls_manager_after", {
    hidden_finished = 0,
    machines = {},
    terminals = {
      { address = "t99", cwd = alpha, state = "live", status = "idle", turn = 0 },
    },
  })
  fake:script("ls_cmd.sh", [[
if [ -f "$FAKE_HC_DIR/manager_exists" ]; then
  cat "$FAKE_HC_DIR/ls_manager_after.json"
else
  cat "$FAKE_HC_DIR/ls_manager.json"
fi]])
  fake:script("run_cmd.sh", [[
sleep 0.2
touch "$FAKE_HC_DIR/manager_exists"
cat "$FAKE_HC_DIR/run_after.json"]])
  fake:clear_log()

  local completed = 0
  local results = {}
  local function start(index)
    projects.launch_manager({ project_id = pid, agent_kind = "codex" }, function(err, result)
      results[index] = { err = err, result = result }
      completed = completed + 1
    end)
  end
  start(1)
  start(2)

  local ok = vim.wait(5000, function() return completed == 2 end, 10)
  t.assert_true(ok, "both concurrent launch callbacks should complete")
  t.assert_nil(results[1].err)
  t.assert_nil(results[2].err)

  local launched_count, reconnected_count = 0, 0
  for _, entry in ipairs(results) do
    if entry.result.launched then
      launched_count = launched_count + 1
    end
    if entry.result.reconnected then
      reconnected_count = reconnected_count + 1
    end
    t.assert_eq(entry.result.manager.address, "t99")
  end
  t.assert_eq(launched_count, 1)
  t.assert_eq(reconnected_count, 1)
  t.assert_eq(count_calls(fake, "run"), 1)
  t.assert_eq(count_calls(fake, "kill"), 0)
  t.assert_eq(count_calls(fake, "rm"), 0)
end)

t.test("projects.launch_manager reports unknown and missing agents without launching", function()
  local fake, _, projects = setup({
    ls_manager = { hidden_finished = 0, machines = {}, terminals = {} },
    run = { address = "t42", state = "live" },
  })
  local alpha = make_project_dir(fake, "alpha")
  local project = add_project(projects, "Alpha", alpha)
  fake:clear_log()

  local err, result = t.call(projects.launch_manager, {
    project_id = project.id,
    agent_kind = "does-not-exist",
  })
  t.assert_true(result == nil)
  t.assert_error(err, "unknown_agent", "Unknown coding agent")
  t.assert_true(type(err.available) == "table" and #err.available > 0)
  t.assert_eq(count_calls(fake, "run"), 0)

  t.configure(fake, { agents = { path = fake.base .. "/empty-bin" } })
  projects = require("herdrctl.services.projects")
  local err2, result2 = t.call(projects.launch_manager, {
    project_id = project.id,
    agent_kind = "codex",
  })
  t.assert_true(result2 == nil)
  t.assert_error(err2, "agent_not_installed", "not installed")
  t.assert_eq(count_calls(fake, "run"), 0)

  local err3, result3 = t.call(projects.launch_manager, {
    project_id = project.id,
  })
  t.assert_true(result3 == nil)
  t.assert_error(err3, "no_agent_installed", "No supported coding agent")
  t.assert_eq(count_calls(fake, "run"), 0)
end)

t.test("projects.launch_manager launches remote projects with --on and detected agent", function()
  local detection = t.b64("codex\t/opt/bin/codex\n")
  local fake, _, projects = setup({
    exec = {
      code = 0,
      stdout = detection,
      stderr = t.b64(""),
      ms = 10,
      signal = vim.NIL,
      timed_out = false,
      truncated = false,
    },
    ls_manager = { hidden_finished = 0, machines = {}, terminals = {} },
    run = {
      address = "prod/t8",
      state = "live",
      status = "idle",
      cwd = "/srv/app",
    },
  })
  local err, project = t.call(projects.add, {
    name = "Remote",
    path = "/srv/app",
    machine_id = "prod",
  })
  t.assert_nil(err)
  fake:clear_log()

  local launch_err, result = t.call(projects.launch_manager, {
    project_id = project.id,
    agent_kind = "codex",
  })
  t.assert_nil(launch_err)
  t.assert_eq(result.launched, true)
  t.assert_eq(result.manager.address, "prod/t8")
  t.assert_eq(result.manager.machine_id, "prod")
  t.assert_eq(result.manager.role, "manager")

  local run_call
  for _, call in ipairs(fake:calls()) do
    if call[1] == "run" then
      run_call = call
    end
  end
  t.assert_true(run_call ~= nil)
  local ok_pairs, missing = has_arg_pairs(run_call, {
    { "--on", "prod" },
    { "--cwd", "/srv/app" },
    { "--label", "herdr.project=" .. project.id },
    { "--label", "herdr.role=manager" },
  })
  t.assert_true(ok_pairs, "remote run args missing " .. tostring(missing))
  local dash_idx = arg_index(run_call, "--")
  t.assert_true(dash_idx ~= nil)
  t.assert_eq(run_call[dash_idx + 1], "codex")
  t.assert_eq(run_call[dash_idx + 2], "--no-daemon")
  local prompt = run_call[dash_idx + 3]
  t.assert_true(type(prompt) == "string" and prompt ~= "")
  t.assert_eq(#run_call, dash_idx + 3)
  local _, workflow = t.call(projects.worker_workflow, { project_id = project.id })
  t.assert_eq(prompt, workflow.text, "remote fresh launch must receive the same workflow text")
  t.assert_contains(prompt, "--on 'prod'")
  t.assert_contains(prompt, "'/srv/.herdr-worktrees/" .. project.id .. "/backend'")
  t.assert_contains(prompt, "'/srv/.herdr-worktrees/" .. project.id .. "/frontend'")
  t.assert_contains(prompt, "'/srv/.herdr-worktrees/" .. project.id .. "/qa'")
  t.assert_eq(count_calls(fake, "run"), 1)
  t.assert_eq(count_calls(fake, "send"), 0)
end)

t.test("projects.launch_manager injects workflow through the verified opencode mini interface", function()
  local fake, _, projects = setup({
    ls_manager = { hidden_finished = 0, machines = {}, terminals = {} },
    run = {
      address = "t43",
      state = "live",
      status = "idle",
      cwd = "/tmp/project",
    },
  }, { bin = { "opencode" } })
  local alpha = make_project_dir(fake, "alpha")
  local project = add_project(projects, "Alpha", alpha)
  fake:clear_log()

  local err, result = t.call(projects.launch_manager, {
    project_id = project.id,
    agent_kind = "opencode",
    model = "vendor/model%1%s",
  }, { expect_async = true })
  t.assert_nil(err)
  t.assert_eq(result.launched, true)
  local run_call
  for _, call in ipairs(fake:calls()) do
    if call[1] == "run" then
      run_call = call
    end
  end
  t.assert_true(run_call ~= nil)
  local dash_idx = arg_index(run_call, "--")
  t.assert_true(dash_idx ~= nil)
  t.assert_eq(run_call[dash_idx + 1], "opencode")
  t.assert_eq(run_call[dash_idx + 2], "mini")
  t.assert_eq(run_call[dash_idx + 3], "--model")
  t.assert_eq(run_call[dash_idx + 4], "vendor/model%1%s")
  t.assert_eq(run_call[dash_idx + 5], "--prompt")
  local _, workflow = t.call(projects.worker_workflow, { project_id = project.id })
  t.assert_eq(run_call[dash_idx + 6], workflow.text)
  t.assert_eq(#run_call, dash_idx + 6)
  local mini_count = 0
  for index = dash_idx + 1, #run_call do
    if run_call[index] == "mini" then
      mini_count = mini_count + 1
    end
  end
  t.assert_eq(mini_count, 1)
  t.assert_eq(count_calls(fake, "send"), 0)
  t.assert_eq(count_calls(fake, "kill"), 0)
  t.assert_eq(count_calls(fake, "rm"), 0)
end)

t.test("projects.launch_manager uses root opencode prompt form without a model", function()
  local fake, _, projects = setup({
    ls_manager = { hidden_finished = 0, machines = {}, terminals = {} },
    run = {
      address = "t45",
      state = "live",
      status = "idle",
      cwd = "/tmp/project",
    },
  }, { bin = { "opencode" } })
  local alpha = make_project_dir(fake, "alpha")
  local project = add_project(projects, "Alpha", alpha)
  fake:clear_log()

  local err, result = t.call(projects.launch_manager, {
    project_id = project.id,
    agent_kind = "opencode",
  }, { expect_async = true })
  t.assert_nil(err)
  t.assert_eq(result.launched, true)
  local run_call
  for _, call in ipairs(fake:calls()) do
    if call[1] == "run" then
      run_call = call
    end
  end
  t.assert_true(run_call ~= nil)
  local dash_idx = arg_index(run_call, "--")
  t.assert_true(dash_idx ~= nil)
  t.assert_eq(run_call[dash_idx + 1], "opencode")
  t.assert_eq(run_call[dash_idx + 2], "--prompt")
  local _, workflow = t.call(projects.worker_workflow, { project_id = project.id })
  t.assert_eq(run_call[dash_idx + 3], workflow.text)
  t.assert_eq(#run_call, dash_idx + 3)
  local ok_pairs, missing = has_arg_pairs(run_call, {
    { "--cwd", alpha },
    { "--label", "herdr.project=" .. project.id },
    { "--label", "herdr.role=manager" },
    { "--label", "herdr.agent=opencode" },
  })
  t.assert_true(ok_pairs, "no-model opencode launch args missing " .. tostring(missing))
  t.assert_eq(count_calls(fake, "send"), 0)
  t.assert_eq(count_calls(fake, "kill"), 0)
  t.assert_eq(count_calls(fake, "rm"), 0)
end)

t.test("projects.launch_manager preserves configured opencode custom args without duplicate mini", function()
  local fake, bin, projects = setup({
    ls_manager = { hidden_finished = 0, machines = {}, terminals = {} },
    run = {
      address = "t46",
      state = "live",
      status = "idle",
      cwd = "/tmp/project",
    },
  }, { bin = { "opencode" } })
  t.configure(fake, {
    agents = {
      path = bin,
      candidates = {
        {
          id = "opencode",
          kind = "opencode",
          command = "opencode",
          args = { "mini", "--standalone", "--agent", "build" },
        },
      },
    },
  })
  projects = require("herdrctl.services.projects")
  local alpha = make_project_dir(fake, "alpha")
  local project = add_project(projects, "Alpha", alpha)
  fake:clear_log()

  local err, result = t.call(projects.launch_manager, {
    project_id = project.id,
    agent_kind = "opencode",
    model = "custom/model",
  }, { expect_async = true })
  t.assert_nil(err)
  t.assert_eq(result.launched, true)
  local run_call
  for _, call in ipairs(fake:calls()) do
    if call[1] == "run" then
      run_call = call
    end
  end
  t.assert_true(run_call ~= nil)
  local dash_idx = arg_index(run_call, "--")
  t.assert_true(dash_idx ~= nil)
  local expected_agent_prefix = {
    "opencode", "mini", "--standalone", "--agent", "build",
    "--model", "custom/model", "--prompt",
  }
  for offset, value in ipairs(expected_agent_prefix) do
    t.assert_eq(run_call[dash_idx + offset], value)
  end
  local _, workflow = t.call(projects.worker_workflow, { project_id = project.id })
  t.assert_eq(run_call[dash_idx + #expected_agent_prefix + 1], workflow.text)
  t.assert_eq(#run_call, dash_idx + #expected_agent_prefix + 1)
  local mini_count = 0
  for index = dash_idx + 1, #run_call do
    if run_call[index] == "mini" then
      mini_count = mini_count + 1
    end
  end
  t.assert_eq(mini_count, 1)
  t.assert_eq(count_calls(fake, "send"), 0)
  t.assert_eq(count_calls(fake, "kill"), 0)
  t.assert_eq(count_calls(fake, "rm"), 0)

  -- Without an explicit mini arg, fresh launch inserts mini before configured args.
  t.configure(fake, {
    agents = {
      path = bin,
      candidates = {
        {
          id = "opencode",
          kind = "opencode",
          command = "opencode",
          args = { "--standalone", "--agent", "build" },
        },
      },
    },
  })
  projects = require("herdrctl.services.projects")
  local beta = make_project_dir(fake, "beta")
  local project2 = add_project(projects, "Beta", beta)
  fake:clear_log()
  local err2, result2 = t.call(projects.launch_manager, {
    project_id = project2.id,
    agent_kind = "opencode",
    model = "custom/model2",
  }, { expect_async = true })
  t.assert_nil(err2)
  t.assert_eq(result2.launched, true)
  local run_call2
  for _, call in ipairs(fake:calls()) do
    if call[1] == "run" then
      run_call2 = call
    end
  end
  t.assert_true(run_call2 ~= nil)
  local dash_idx2 = arg_index(run_call2, "--")
  t.assert_true(dash_idx2 ~= nil)
  local expected_agent_prefix2 = {
    "opencode", "mini", "--standalone", "--agent", "build",
    "--model", "custom/model2", "--prompt",
  }
  for offset, value in ipairs(expected_agent_prefix2) do
    t.assert_eq(run_call2[dash_idx2 + offset], value)
  end
  local _, workflow2 = t.call(projects.worker_workflow, { project_id = project2.id })
  t.assert_eq(run_call2[dash_idx2 + #expected_agent_prefix2 + 1], workflow2.text)
  t.assert_eq(#run_call2, dash_idx2 + #expected_agent_prefix2 + 1)
  t.assert_eq(count_calls(fake, "send"), 0)
  t.assert_eq(count_calls(fake, "kill"), 0)
  t.assert_eq(count_calls(fake, "rm"), 0)
end)

t.test("projects.launch_manager launches remote opencode with model using verified mini argv", function()
  local detection = t.b64("opencode\t/usr/bin/opencode\n")
  local fake, _, projects = setup({
    exec = {
      code = 0,
      stdout = detection,
      stderr = t.b64(""),
      ms = 10,
      signal = vim.NIL,
      timed_out = false,
      truncated = false,
    },
    ls_manager = { hidden_finished = 0, machines = {}, terminals = {} },
    run = {
      address = "prod/t9",
      state = "live",
      status = "idle",
      cwd = "/srv/app",
    },
  })
  local err, project = t.call(projects.add, {
    name = "Remote OpenCode",
    path = "/srv/app",
    machine_id = "prod",
  })
  t.assert_nil(err)
  fake:clear_log()

  local launch_err, result = t.call(projects.launch_manager, {
    project_id = project.id,
    agent_kind = "opencode",
    model = "provider/model%1",
  })
  t.assert_nil(launch_err)
  t.assert_eq(result.launched, true)
  t.assert_eq(result.reconnected, false)
  t.assert_eq(result.manager.address, "prod/t9")
  t.assert_eq(result.manager.machine_id, "prod")

  local run_call
  for _, call in ipairs(fake:calls()) do
    if call[1] == "run" then
      run_call = call
    end
  end
  t.assert_true(run_call ~= nil)
  local ok_pairs, missing = has_arg_pairs(run_call, {
    { "--on", "prod" },
    { "--cwd", "/srv/app" },
    { "--label", "herdr.project=" .. project.id },
    { "--label", "herdr.role=manager" },
    { "--label", "herdr.agent=opencode" },
    { "--label", "herdr.model=provider/model%1" },
  })
  t.assert_true(ok_pairs, "remote opencode run args missing " .. tostring(missing))
  local dash_idx = arg_index(run_call, "--")
  t.assert_true(dash_idx ~= nil)
  t.assert_eq(run_call[dash_idx + 1], "opencode")
  t.assert_eq(run_call[dash_idx + 2], "mini")
  t.assert_eq(run_call[dash_idx + 3], "--model")
  t.assert_eq(run_call[dash_idx + 4], "provider/model%1")
  t.assert_eq(run_call[dash_idx + 5], "--prompt")
  local _, workflow = t.call(projects.worker_workflow, { project_id = project.id })
  t.assert_eq(run_call[dash_idx + 6], workflow.text)
  t.assert_eq(#run_call, dash_idx + 6)
  t.assert_contains(workflow.text, "--on 'prod'")
  t.assert_contains(workflow.text, "'/srv/.herdr-worktrees/" .. project.id .. "/backend'")
  local mini_count = 0
  for index = dash_idx + 1, #run_call do
    if run_call[index] == "mini" then
      mini_count = mini_count + 1
    end
  end
  t.assert_eq(mini_count, 1)
  t.assert_eq(count_calls(fake, "run"), 1)
  t.assert_eq(count_calls(fake, "send"), 0)
end)

t.test("projects.launch_manager leaves unsupported clients without a startup prompt", function()
  local fake, _, projects = setup({
    ls_manager = { hidden_finished = 0, machines = {}, terminals = {} },
    run = {
      address = "t44",
      state = "live",
      status = "idle",
      cwd = "/tmp/project",
    },
  }, { bin = { "aider" } })
  local alpha = make_project_dir(fake, "alpha")
  local project = add_project(projects, "Alpha", alpha)
  fake:clear_log()

  local err, result = t.call(projects.launch_manager, {
    project_id = project.id,
    agent_kind = "aider",
    model = "aid%model",
  }, { expect_async = true })
  t.assert_nil(err)
  t.assert_eq(result.launched, true)
  local run_call
  for _, call in ipairs(fake:calls()) do
    if call[1] == "run" then
      run_call = call
    end
  end
  t.assert_true(run_call ~= nil)
  local dash_idx = arg_index(run_call, "--")
  t.assert_true(dash_idx ~= nil)
  t.assert_eq(run_call[dash_idx + 1], "aider")
  t.assert_eq(run_call[dash_idx + 2], "--model")
  t.assert_eq(run_call[dash_idx + 3], "aid%model")
  t.assert_eq(#run_call, dash_idx + 3, "unsupported clients must not receive a guessed prompt flag")
  t.assert_eq(count_calls(fake, "send"), 0, "unsupported clients must not be auto-sent the workflow")

  local workflow_err, workflow = t.call(projects.worker_workflow, {
    project_id = project.id,
  }, { expect_async = true })
  t.assert_nil(workflow_err)
  t.assert_true(type(workflow.text) == "string" and workflow.text ~= "")
  t.assert_contains(workflow.text, "herdr.project=" .. project.id)

  -- Configured clients without a verified prompt interface also receive only
  -- their explicit interactive argv, with configured args/model args preserved.
  local bin = make_bin(fake, { "mycli" })
  t.configure(fake, {
    agents = {
      path = bin,
      candidates = {
        {
          id = "mycli",
          command = "mycli",
          args = { "--interactive" },
          model_args = { "--model", "{model}" },
        },
      },
    },
  })
  projects = require("herdrctl.services.projects")
  local beta = make_project_dir(fake, "beta")
  local project2 = add_project(projects, "Beta", beta)
  fake:clear_log()
  local err2, result2 = t.call(projects.launch_manager, {
    project_id = project2.id,
    agent_kind = "mycli",
    model = "m%2",
  }, { expect_async = true })
  t.assert_nil(err2)
  t.assert_eq(result2.launched, true)
  local run_call2
  for _, call in ipairs(fake:calls()) do
    if call[1] == "run" then
      run_call2 = call
    end
  end
  t.assert_true(run_call2 ~= nil)
  local dash_idx2 = arg_index(run_call2, "--")
  t.assert_true(dash_idx2 ~= nil)
  t.assert_eq(run_call2[dash_idx2 + 1], "mycli")
  t.assert_eq(run_call2[dash_idx2 + 2], "--interactive")
  t.assert_eq(run_call2[dash_idx2 + 3], "--model")
  t.assert_eq(run_call2[dash_idx2 + 4], "m%2")
  t.assert_eq(#run_call2, dash_idx2 + 4)
  t.assert_eq(count_calls(fake, "send"), 0)
  local workflow_err2, workflow2 = t.call(projects.worker_workflow, {
    project_id = project2.id,
  }, { expect_async = true })
  t.assert_nil(workflow_err2)
  t.assert_contains(workflow2.text, "herdr.project=" .. project2.id)
end)

t.test("projects.worker_workflow returns project-specific safe text and validates input", function()
  local fake, _, projects = setup()
  local weird_name = "Alpha's $(project) `quoted`"
  local weird_dir = fake.base .. "/alpha's $(dir)"
  vim.fn.mkdir(weird_dir, "p")
  local err, project = t.call(projects.add, {
    name = weird_name,
    path = weird_dir,
    machine_id = "local",
  }, { expect_async = true })
  t.assert_nil(err)
  local WorkerWorkflow = require("herdrctl.core.worker_workflow")
  local q = WorkerWorkflow.shell_quote
  local expected_root = fake.base .. "/.herdr-worktrees/" .. project.id
  fake:clear_log()

  local workflow_err, result = t.call(projects.worker_workflow, {
    project_id = project.id,
  }, { expect_async = true })
  t.assert_nil(workflow_err)
  t.assert_eq(#fake:calls(), 0, "worker_workflow must not call hc")
  local text = result.text
  t.assert_true(type(text) == "string" and text ~= "")
  t.assert_contains(text, q(project.id))
  t.assert_contains(text, q(project.name))
  t.assert_contains(text, q(project.path))
  t.assert_contains(text, q(expected_root))
  t.assert_true(text:find(weird_name, 1, true) == nil, "raw user data must not be spliced unquoted into shell syntax")
  t.assert_contains(text, q(weird_name))

  for _, role in ipairs({ "backend", "frontend", "qa" }) do
    t.assert_contains(text, "herdr.worker-role=" .. role)
    t.assert_contains(text, q(expected_root .. "/" .. role))
    t.assert_contains(text, q("worker/" .. role .. "/" .. project.id))
    t.assert_contains(text, "--name " .. q("herdr-" .. role .. "-<ASSIGNMENT_ID>"))
    t.assert_contains(text, "--cwd " .. q(expected_root .. "/" .. role))
  end

  local required = {
    "Backend",
    "Frontend",
    "QA",
    "at most six (6) active workers",
    "Coordinator rules (read first)",
    "Treat any implementation request, including a one-line change, as a task to plan and delegate",
    "No worker starts on startup or before approval",
    "one persistent process",
    "dedicated safe Git worktree per role",
    "reuse",
    "queue the assignment",
    "Preserve existing worker records and existing changes",
    "distinct verified live terminal address",
    'hc run --bg --json --outlive-parent --parent "$HC_TERMINAL_ID"',
    "--label herdr.role=worker",
    "--label herdr.worker-persistent=true",
    "herdr.assignment=<ASSIGNMENT_ID>",
    "herdr.assignment-status=working",
    "herdr.agent=<AGENT_KIND>",
    "herdr.model=<MODEL>",
    "codex",
    "claude",
    "opencode",
    "opencode --help",
    "opencode mini --help",
    "a flag missing from help is unverified, not a proven rejection",
    "opencode --prompt <PROMPT>",
    "opencode mini --model <MODEL> --prompt <PROMPT>",
    "do not duplicate `mini` when args already include it",
    "opencode --prompt '<PROMPT>'",
    "opencode mini --model '<MODEL>' --prompt '<PROMPT>'",
    "--prompt '<PROMPT>'",
    "gemini",
    "agy",
    "--prompt-interactive '<PROMPT>'",
    "hc get <address> --json",
    "hc send",
    "hc ls --json --label " .. q("herdr.project=" .. project.id) .. " --label herdr.role=worker",
    "No internal subagents",
    "no nested delegation",
    "no shell background jobs",
    "no polling loops",
    "Run normal foreground checks and `hc send` reporting as needed",
    "do not spawn child workers or subagents, use nested delegation, run shell background jobs, or enter polling loops",
    "Do not automatically migrate existing background jobs, start services, edit repository policy files, deploy, or merge",
    "How to tell when a worker is missing",
    "Failure handling",
    "Inbox messages, revisions, and Tech Lead decisions",
    "HERDR_INBOX",
    "Only `urgent`, `critical`, and `high` priorities are urgent",
    "superseded plan revision is stale even if it was never answered",
    "re-reads all messages for the same `planId` before sending",
    "[HERDR INBOX ACTION] message=<id> plan=<planId> action=<action>",
    "Tech Lead note: <note>",
    "Plans allow `approve`, `revise`, or `reject` with an optional note",
    "non-plan messages allow only `reply` with a required non-empty note",
    "never auto-send, force delivery, redirect to another manager, or silently retry an uncertain send",
    "PR attribution for authorized PRs",
    "Workers never push branches or create PRs",
    "the Manager alone publishes ready-for-review PRs when the Tech Lead authorizes publication",
    "<!-- herdr-pr project=<registry ID> worker=<backend|frontend|qa> assignment=<ASSIGNMENT_ID> -->",
    "<!-- herdr-manager-review status=passed commit=<full SHA> -->",
    "Existing JSON `HERDR_PR` markers remain recognized for compatibility",
    "conflicting markers",
    "After creation, report the PR URL",
    "Do not merge, deploy, force-push, or perform any other GitHub mutation",
    "never reuse or relabel another project's PR",
    "Plugin PR listing and inspection are read-only",
  }
  for _, needle in ipairs(required) do
    t.assert_contains(text, needle)
  end
  t.assert_true(text:find(" --on ", 1, true) == nil, "local workflow must not include a remote --on launch flag")
  t.assert_true(text:find("Wait for further assignments instead of exiting.", 1, true) ~= nil)
  t.assert_true(text:find("child processes", 1, true) == nil,
    "assignment template must allow normal foreground child processes such as checks and hc reporting")
  t.assert_true(text:find("Do not spawn subagents or child processes", 1, true) == nil,
    "assignment template must not prohibit all child processes")
  t.assert_true(text:find("opencode [--model '<MODEL>'] --prompt '<PROMPT>'", 1, true) == nil,
    "workflow must not recommend unverified root opencode --model argv")
  t.assert_true(text:find("opencode --model", 1, true) == nil,
    "workflow must keep opencode --model paired with the verified mini subcommand")

  local bad_input, bad_result = t.call(projects.worker_workflow, "not-a-table", { expect_async = true })
  t.assert_true(bad_result == nil)
  t.assert_error(bad_input, "invalid_input", "table")

  local missing_id, missing_result = t.call(projects.worker_workflow, {}, { expect_async = true })
  t.assert_true(missing_result == nil)
  t.assert_error(missing_id, "invalid_input", "project_id")

  local unknown_err, unknown_result = t.call(projects.worker_workflow, {
    project_id = "project-does-not-exist",
  }, { expect_async = true })
  t.assert_true(unknown_result == nil)
  t.assert_error(unknown_err, "not_found", "Project not found")
end)

t.test("projects.worker_workflow places coordinator rules first and tests approval, revision/rejection, no direct edits, dispatch and blocked cases", function()
  local fake, _, projects = setup()
  local alpha = make_project_dir(fake, "alpha")
  local project = add_project(projects, "Alpha", alpha)
  fake:clear_log()

  local err, result = t.call(projects.worker_workflow, { project_id = project.id }, { expect_async = true })
  t.assert_nil(err)
  local text = result.text
  t.assert_true(type(text) == "string" and text ~= "")

  -- Coordinator rules must be first, before project data and all other sections.
  local rules_pos = text:find("## Coordinator rules (read first)", 1, true)
  local project_pos = text:find("Project data", 1, true)
  t.assert_true(rules_pos ~= nil, "workflow must start with coordinator rules")
  t.assert_true(project_pos ~= nil, "workflow must include project data")
  t.assert_true(rules_pos < project_pos, "coordinator rules must precede project data")
  t.assert_true(text:find("## Activation and manager rules", 1, true) == nil,
    "conflicting legacy activation section must be removed")
  t.assert_true(text:find("Wait for explicit user authorization", 1, true) == nil,
    "old separate authorization wording must be removed")
  t.assert_true(text:find("When the user authorizes delegation", 1, true) == nil,
    "old delegation authorization wording must be removed")
  t.assert_true(text:find("Do not do any delegation work automatically on startup", 1, true) == nil,
    "old startup delegation wording must be removed")

  local required = {
    -- Any implementation request, including small changes, is planned and delegated.
    "Treat any implementation request, including a one-line change, as a task to plan and delegate",
    "The manager may inspect, plan, review and report",
    "The manager must not edit project files directly or implement a fallback, even while waiting for approval",
    "Leave questions and ordinary chat alone",
    -- Full plan -> exact revision approval -> dispatch -> launch verification sequence.
    "publish a scoped Inbox plan with Backend, Frontend and QA",
    "Wait for that exact plan revision's approval before any implementation or dispatch",
    "No worker starts on startup or before approval",
    "Approval of that plan revision authorizes dispatch without another request to \"spawn a worker\"",
    "After approval, reuse compatible idle workers or launch separate persistent Herdr terminals",
    "Verify live role addresses, assigned worktrees and project labels through Herdr",
    "report the verified addresses",
    "surface launch failures as blockers",
    "If dispatch, identity verification, or a worker is blocked or fails, report the exact blocker and preserve sessions",
    "No silent fallback to manager edits or internal subagents",
    "preserve the six-worker cap and existing safeguards",
    -- Revision, rejection, no direct edits and blocked/failure cases.
    "Revision requests require a new plan revision and fresh approval; rejection stops the request",
    "must not edit files or launch workers for a rejected or unapproved revision",
    "Plans allow `approve`, `revise`, or `reject` with an optional note",
    "superseded plan revision is stale even if it was never answered",
    -- Small-change font example.
    "Small-change example: for a font change, Frontend implements, Backend reviews with evidence and QA verifies",
    "review only, no edits",
    "the manager must not make the font edit itself or fall back to direct edits",
    "Backend reviews with evidence and QA verifies",
    "report blockers instead of falling back to direct edits",
    "How to tell when a worker is missing",
    "Failure handling",
  }
  for _, needle in ipairs(required) do
    t.assert_contains(text, needle)
  end

  local plan_pos = text:find("publish a scoped Inbox plan with Backend, Frontend and QA", 1, true)
  local approval_pos = text:find("Wait for that exact plan revision's approval", 1, true)
  local dispatch_pos = text:find("Approval of that plan revision authorizes dispatch", 1, true)
  local launch_pos = text:find("After approval, reuse compatible idle workers or launch separate persistent Herdr terminals", 1, true)
  local verify_pos = text:find("Verify live role addresses, assigned worktrees and project labels through Herdr", 1, true)
  local report_pos = text:find("report the verified addresses", 1, true)
  t.assert_true(plan_pos and approval_pos and plan_pos < approval_pos)
  t.assert_true(dispatch_pos and approval_pos < dispatch_pos)
  t.assert_true(launch_pos and dispatch_pos < launch_pos)
  t.assert_true(verify_pos and launch_pos < verify_pos)
  t.assert_true(report_pos and verify_pos < report_pos)

  -- Generated instructions are deterministic for copied workflows.
  local err2, copy1 = t.call(projects.worker_workflow, { project_id = project.id })
  local err3, copy2 = t.call(projects.worker_workflow, { project_id = project.id })
  t.assert_nil(err2)
  t.assert_nil(err3)
  t.assert_eq(copy1.text, text)
  t.assert_eq(copy2.text, text)
  t.assert_eq(#fake:calls(), 0)
end)

t.test("projects.workers discovers workers by project and role labels", function()
  local fake, _, projects = setup({
    ls_worker = { hidden_finished = 0, machines = {}, terminals = {} },
  })
  local alpha = make_project_dir(fake, "alpha")
  local project = add_project(projects, "Alpha", alpha)
  local pid = project.id
  fake:fixture("ls_manager", {
    hidden_finished = 0,
    machines = {},
    terminals = {
      {
        address = "t19",
        agent = "codex",
        cwd = alpha,
        state = "live",
        status = "idle",
        turn = 1,
        labels = {
          ["herdr.project"] = pid,
          ["herdr.role"] = "manager",
          ["herdr.agent"] = "codex",
        },
      },
    },
  })
  fake:fixture("ls_worker", {
    hidden_finished = 0,
    machines = {},
    terminals = {
      {
        address = "t20",
        name = "worker-one",
        agent = "opencode",
        cwd = alpha,
        state = "live",
        status = "working",
        turn = 3,
        labels = {
          ["herdr.project"] = pid,
          ["herdr.role"] = "worker",
          ["herdr.worker-role"] = "backend",
          ["herdr.agent"] = "opencode",
          ["herdr.model"] = "big-model",
        },
      },
      {
        address = "t21",
        state = "live",
        labels = { ["herdr.project"] = pid, ["herdr.role"] = "manager" },
      },
      {
        address = "t22",
        state = "live",
        labels = { ["herdr.project"] = "someone-else", ["herdr.role"] = "worker" },
      },
      {
        address = "t23",
        name = "worker-two",
        agent = "codex",
        cwd = alpha,
        state = "live",
        turn = 0,
      },
      { address = "t24", state = "finished", labels = { ["herdr.project"] = pid, ["herdr.role"] = "worker" } },
    },
  })
  fake:clear_log()

  local err, result = t.call(projects.workers, { project_id = pid }, { expect_async = true })
  t.assert_nil(err)
  t.assert_eq(#result.workers, 2)
  local w1, w2 = result.workers[1], result.workers[2]
  t.assert_eq(w1.address, "t20")
  t.assert_eq(w1.id, "t20")
  t.assert_eq(w1.role, "worker")
  t.assert_eq(w1.worker_role, "backend")
  t.assert_eq(w1.project_id, pid)
  t.assert_eq(w1.agent_kind, "opencode")
  t.assert_eq(w1.agent, "opencode")
  t.assert_eq(w1.kind, "opencode")
  t.assert_eq(w1.model, "big-model")
  t.assert_eq(w1.status, "working")
  t.assert_eq(w1.labels["herdr.project"], pid)
  t.assert_eq(w1.labels["herdr.role"], "worker")
  t.assert_eq(w1.labels["herdr.worker-role"], "backend")
  t.assert_eq(w2.address, "t23")
  t.assert_eq(w2.role, "worker")
  t.assert_eq(w2.worker_role, nil)
  t.assert_eq(w2.project_id, pid)
  t.assert_true(type(result.manager) == "table", "workers result should also include live manager for explorer")
  t.assert_eq(result.manager.address, "t19")
  t.assert_eq(result.manager.role, "manager")
  t.assert_eq(result.manager.kind, "codex")
  t.assert_eq(result.manager.name, "Alpha manager")

  t.assert_eq(count_calls(fake, "ls"), 2)
  local ls_call
  for _, call in ipairs(fake:calls()) do
    if call[1] == "ls" then
      for i = 1, #call - 1 do
        if call[i] == "--label" and call[i + 1] == "herdr.role=worker" then
          ls_call = call
        end
      end
    end
  end
  local ok_pairs = has_arg_pairs(ls_call, {
    { "--label", "herdr.project=" .. pid },
    { "--label", "herdr.role=worker" },
  })
  t.assert_true(ok_pairs, "worker discovery must filter by project and role labels")
  t.assert_eq(count_calls(fake, "kill"), 0)
  t.assert_eq(count_calls(fake, "rm"), 0)

  local missing_err, missing_result = t.call(projects.workers, { project_id = "project-unknown" })
  t.assert_true(missing_result == nil)
  t.assert_error(missing_err, "not_found", "Project not found")
end)
