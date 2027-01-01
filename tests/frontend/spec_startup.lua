local h = require("harness")
local fixtures = require("fixtures")
local api = vim.api
local test = h.test

test("setup registers commands and makes no Herdr calls without opt-in", function()
  local services, _, calls = fixtures.make()
  vim.env.HERDR_NVIM = nil
  local maps_before = h.global_map_signature()
  require("herdrctl").setup({ services = services, notify_errors = false })
  h.assert_equals(vim.fn.exists(":Herdr"), 2)
  h.assert_equals(vim.fn.exists(":HerdrClose"), 2)
  h.assert_equals(vim.fn.exists(":HerdrInbox"), 2)
  h.assert_equals(vim.fn.exists(":HerdrDashboard"), 2)
  h.assert_equals(vim.fn.exists(":HerdrPRs"), 2)
  h.assert_false(require("herdrctl.ui.workspace").is_open())
  h.wait_pending(120)
  h.assert_equals(#calls, 0, "setup must not call backend or hc")
  h.assert_equals(h.global_map_signature(), maps_before, "setup must not create global mappings")
  h.assert_false(require("herdrctl.config").is_opted_in())

  local config = require("herdrctl.config")
  h.assert_true(config.is_opted_in({ HERDR_NVIM = "1" }))
  h.assert_false(config.is_opted_in({ HERDR_NVIM = "0" }))
  config.setup({ auto_open = false })
  h.assert_false(config.is_opted_in({ HERDR_NVIM = "1" }))
  config.setup({ auto_open = true })
  h.assert_true(config.is_opted_in({}))
end)

test("workspace preserves LazyVim/OpenCode mappings and editor buffers", function()
  local services = fixtures.make()
  local original_buf = api.nvim_get_current_buf()
  api.nvim_buf_set_lines(original_buf, 0, -1, false, {
    "-- editor buffer",
    "local mapping = true",
  })
  vim.keymap.set("n", "<C-.>", function()
    return "opencode"
  end, { desc = "OpenCode toggle" })
  vim.keymap.set("n", "<leader>oc", ":echo 'opencode'<CR>", { desc = "OpenCode command" })
  vim.keymap.set("n", "<leader>ff", ":echo 'telescope'<CR>", { desc = "LazyVim find files" })
  vim.keymap.set("n", "gd", function()
    return "lsp definition"
  end, { buffer = original_buf, desc = "LSP definition" })
  local global_before = h.global_map_signature()
  local buffer_before = vim.inspect(api.nvim_buf_get_keymap(original_buf, "n"))

  local ws = h.open_workspace(services, "/tmp/herdr-demo")
  h.assert_true(h.has_buffer_map(ws.explorer_buf, "n", "<CR>"), "explorer mappings must be buffer-local")
  h.assert_true(api.nvim_buf_is_valid(original_buf))
  h.assert_true(h.has_buffer_map(ws.explorer_buf, "n", "q"))
  h.assert_true(h.has_buffer_map(ws.tabbar_buf, "n", "<CR>"))
  h.assert_false(h.has_buffer_map(original_buf, "n", "<CR>"))
  h.assert_equals(h.global_map_signature(), global_before, "opening workspace must not alter global mappings")
  h.assert_equals(api.nvim_buf_get_lines(original_buf, 0, -1, false)[1], "-- editor buffer")

  vim.cmd("HerdrClose")
  h.assert_false(require("herdrctl.ui.workspace").is_open())
  h.assert_equals(api.nvim_get_current_buf(), original_buf)
  h.assert_equals(h.global_map_signature(), global_before, "closing workspace must not alter global mappings")
  h.assert_equals(vim.inspect(api.nvim_buf_get_keymap(original_buf, "n")), buffer_before)
end)

test("HERDR_NVIM=1 auto-opens the workspace on setup", function()
  local services, _, calls = fixtures.make()
  vim.env.HERDR_NVIM = "1"
  local original_tab = api.nvim_get_current_tabpage()
  require("herdrctl").setup({
    services = services,
    notify_errors = false,
    auto_insert_terminal = false,
  })
  local workspace = require("herdrctl.ui.workspace")
  h.wait_for(2000, function()
    local ws = workspace.get_state()
    return ws ~= nil and ws.open and not ws.loading.machines and not ws.loading.projects
  end, "workspace auto-open")
  local ws = workspace.get_state()
  h.assert_true(workspace.is_open())
  h.assert_true(api.nvim_get_current_tabpage() == ws.tabpage)
  h.assert_true(ws.tabpage ~= original_tab)
  h.assert_equals(ws.requested_path, vim.fn.fnamemodify(vim.fn.getcwd(), ":p"):gsub("/+$", ""))
  h.assert_true(fixtures.count_calls(calls, "machines", "list") >= 1)
  workspace.close()
  h.assert_true(api.nvim_get_current_tabpage() == original_tab)
end)

test("resolve_launch_path handles directory, file, options, and fallback cwd", function()
  local herdrctl = require("herdrctl")
  local tmp = vim.fn.tempname()
  vim.fn.mkdir(tmp, "p")
  local file = tmp .. "/note.txt"
  local handle = assert(io.open(file, "w"))
  handle:write("hello")
  handle:close()
  local raw_dir = vim.fn.fnamemodify(tmp, ":p"):gsub("/+$", "")
  local dir = vim.uv.fs_realpath(raw_dir)
  h.assert_equals(herdrctl.resolve_launch_path({ "." }, dir), dir)
  h.assert_equals(herdrctl.resolve_launch_path({ "note.txt" }, dir), dir)
  h.assert_equals(herdrctl.resolve_launch_path({ file }, dir), dir)
  h.assert_equals(herdrctl.resolve_launch_path({}, dir), dir)
  h.assert_equals(herdrctl.resolve_launch_path({ "--clean" }, dir), dir)
  h.assert_equals(herdrctl.resolve_launch_path({ "--clean", file }, dir), dir)
  vim.fn.delete(tmp, "rf")
end)

test("hnvim launcher opts in and forwards arguments", function()
  local root = _G.HERDRCTL_ROOT
  local launcher = root .. "/bin/hnvim"
  h.assert_equals(vim.fn.executable(launcher), 1, "bin/hnvim must be executable")
  local tmp = vim.fn.tempname()
  vim.fn.mkdir(tmp .. "/bin", "p")
  local fake_nvim = tmp .. "/bin/nvim"
  local out = tmp .. "/out.txt"
  local handle = assert(io.open(fake_nvim, "w"))
  handle:write([[
#!/bin/sh
{
  printf 'env=%s\n' "${HERDR_NVIM:-}"
  printf 'cwd=%s\n' "$(pwd -P)"
  for arg in "$@"; do
    printf 'arg=%s\n' "$arg"
  done
} > "$HN_TEST_OUT"
]])
  handle:close()
  vim.uv.fs_chmod(fake_nvim, 493)
  local env_prefix = tmp .. "/bin:" .. (vim.env.PATH or "")
  local result = vim.system({
    "/usr/bin/env",
    "PATH=" .. env_prefix,
    "HN_TEST_OUT=" .. out,
    "HERDR_NVIM=0",
    launcher,
    "--clean",
    "sample.txt",
  }, { cwd = tmp, text = true }):wait()
  h.assert_equals(result.code, 0, "hnvim should exit cleanly: " .. tostring(result.stderr))
  local handle_out = assert(io.open(out, "r"))
  local content = handle_out:read("*a")
  handle_out:close()
  h.assert_contains(content, "env=1")
  h.assert_contains(content, "cwd=" .. vim.uv.fs_realpath(tmp))
  h.assert_contains(content, "arg=--clean")
  h.assert_contains(content, "arg=sample.txt")
  vim.fn.delete(tmp, "rf")
end)

test("health check reports activation, hc, and backend services", function()
  local services = fixtures.make()
  h.setup(services, { auto_open = false })
  local function new_events()
    return { starts = {}, ok = {}, warn = {}, error = {}, info = {} }
  end
  local function stub(events)
    return {
      start = function(name) table.insert(events.starts, name) end,
      ok = function(message) table.insert(events.ok, message) end,
      warn = function(message) table.insert(events.warn, message) end,
      error = function(message) table.insert(events.error, message) end,
      info = function(message) table.insert(events.info, message) end,
    }
  end
  local function find_any(list, needle)
    for _, value in ipairs(list) do
      if tostring(value):find(needle, 1, true) then
        return true
      end
    end
    return false
  end

  local health = require("herdrctl.health")
  local events = new_events()
  health.check({
    health = stub(events),
    executable = function(name) return name == "hc" and 1 or 0 end,
    exepath = function() return "/fake/bin/hc" end,
  })
  h.assert_equals(events.starts[1], "herdrctl")
  h.assert_true(find_any(events.ok, "Neovim"))
  h.assert_true(find_any(events.info, "opt-in"))
  h.assert_true(find_any(events.ok, "/fake/bin/hc"))
  for _, name in ipairs({ "machines", "agents", "projects", "sessions", "inbox", "dashboard", "pulls" }) do
    h.assert_true(find_any(events.ok, "'" .. name .. "'"), "health should report service " .. name)
  end
  h.assert_equals(#events.error, 0)

  events = new_events()
  health.check({
    health = stub(events),
    executable = function() return 0 end,
    exepath = function() return "" end,
  })
  h.assert_true(find_any(events.error, "hc executable not found"))

  require("herdrctl.config").setup({
    auto_open = false,
    services = {
      machines = false,
      agents = false,
      projects = false,
      sessions = false,
      inbox = false,
      dashboard = false,
      pulls = false,
    },
  })
  events = new_events()
  health.check({
    health = stub(events),
    executable = function() return 1 end,
    exepath = function() return "/fake/hc" end,
  })
  h.assert_equals(#events.error, 7)
  h.assert_true(find_any(events.error, "machines"))
  h.assert_true(find_any(events.error, "inbox"))
  h.assert_true(find_any(events.error, "dashboard"))
  h.assert_true(find_any(events.error, "pulls"))

  require("herdrctl.config").setup({
    auto_open = false,
    services = {
      machines = { list = function() end },
      agents = { detect = function() end },
      projects = {},
      sessions = {},
      inbox = { list = function() end },
      dashboard = {},
      pulls = {},
    },
  })
  events = new_events()
  health.check({
    health = stub(events),
    executable = function() return 1 end,
    exepath = function() return "/fake/hc" end,
  })
  h.assert_true(find_any(events.warn, "machines"))
  h.assert_true(find_any(events.warn, "projects"))
  h.assert_true(find_any(events.warn, "inbox"))
  h.assert_true(find_any(events.warn, "dashboard"))
  h.assert_true(find_any(events.warn, "pulls"))
  h.assert_equals(#events.error, 0)
end)
