local t = require("tests.backend.support")
local Storage = require("herdrctl.core.storage")

t.test("storage creates parent directories and survives reload", function()
  local base = vim.fn.tempname()
  vim.fn.mkdir(base, "p")
  local path = base .. "/nested/dir/projects.json"
  local storage = Storage.new({ path = path })
  local initial, err = storage:load({ version = 1, projects = {} })
  t.assert_nil(err)
  t.assert_eq(initial, { version = 1, projects = {} })

  local value = { version = 1, projects = { { id = "project-1", name = "Alpha", path = "/tmp/alpha", machine_id = "local" } } }
  local saved, save_err = storage:save(value)
  t.assert_nil(save_err)
  t.assert_true(saved == true, "save should report success")

  local raw = t.read_file(path)
  t.assert_true(type(raw) == "string" and raw ~= "", "storage file should exist")
  local decoded = vim.json.decode(raw)
  t.assert_eq(decoded.projects[1].name, "Alpha")

  local reloaded = Storage.new({ path = path })
  local loaded, load_err = reloaded:load({ version = 1, projects = {} })
  t.assert_nil(load_err)
  t.assert_eq(loaded, value)
end)

t.test("storage atomic writes leave no temporary files behind", function()
  local base = vim.fn.tempname()
  vim.fn.mkdir(base, "p")
  local path = base .. "/projects.json"
  local storage = Storage.new({ path = path })
  for i = 1, 4 do
    local ok, err = storage:save({ version = 1, projects = {}, counter = i })
    t.assert_nil(err)
    t.assert_true(ok == true)
  end
  local entries = vim.fn.readdir(base)
  table.sort(entries)
  t.assert_eq(entries, { "projects.json" })
  local loaded = storage:load({})
  t.assert_eq(loaded.counter, 4)
end)

t.test("storage reports corrupt JSON without overwriting it", function()
  local base = vim.fn.tempname()
  vim.fn.mkdir(base, "p")
  local path = base .. "/projects.json"
  t.write_file(path, "{ broken json")
  local storage = Storage.new({ path = path })
  local value, err = storage:load({ version = 1, projects = {} })
  t.assert_true(value == nil)
  t.assert_error(err, "storage_corrupt", "not valid JSON")
  t.assert_eq(t.read_file(path), "{ broken json")
end)

t.test("storage reports save errors when parent is a file", function()
  local base = vim.fn.tempname()
  vim.fn.mkdir(base, "p")
  local blocker = base .. "/blocker"
  t.write_file(blocker, "not a directory")
  local storage = Storage.new({ path = blocker .. "/projects.json" })
  local ok, err = storage:save({ version = 1, projects = {} })
  t.assert_true(ok == nil)
  t.assert_error(err, "storage_error", "storage")
end)
