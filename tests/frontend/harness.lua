local api = vim.api

local M = {}

local tests = {}
local original_notify = vim.notify
local original_env = vim.env.HERDR_NVIM
local original_columns = vim.o.columns
local original_lines = vim.o.lines

local original_setreg = vim.fn.setreg
local original_getreg = vim.fn.getreg
local original_has = vim.fn.has
local clipboard = {
  provider_available = true,
  failures = {},
  copies = {},
  calls = {},
  reads = {},
  fake_paste = "herdrctl isolated clipboard",
}

local function install_clipboard_isolation()
  vim.g.clipboard = {
    name = "herdrctl-spec-clipboard",
    copy = {
      ["+"] = function(lines, regtype)
        table.insert(clipboard.copies, {
          register = "+",
          lines = vim.deepcopy(lines),
          value = table.concat(lines, "\n"),
          regtype = regtype,
        })
      end,
      ["*"] = function(lines, regtype)
        table.insert(clipboard.copies, {
          register = "*",
          lines = vim.deepcopy(lines),
          value = table.concat(lines, "\n"),
          regtype = regtype,
        })
      end,
    },
    paste = {
      ["+"] = function()
        return { clipboard.fake_paste }, "v"
      end,
      ["*"] = function()
        return { clipboard.fake_paste }, "v"
      end,
    },
    cache_enabled = 0,
  }

  vim.fn.has = function(feature)
    if feature == "clipboard" then
      return clipboard.provider_available and 1 or 0
    end
    return original_has(feature)
  end

  vim.fn.getreg = function(register, ...)
    if register == "+" or register == "*" then
      table.insert(clipboard.reads, {
        register = register,
        fake = true,
      })
      return clipboard.fake_paste
    end
    return original_getreg(register, ...)
  end

  vim.fn.setreg = function(register, value, options)
    local failure = clipboard.failures[register]
    local result
    if failure == "error" then
      table.insert(clipboard.calls, {
        register = register,
        value = value,
        options = options,
        result = "error",
      })
      error("isolated clipboard failure for register " .. tostring(register))
    elseif failure ~= nil then
      result = type(failure) == "number" and failure or 1
    elseif register == "+" or register == "*" then
      if not clipboard.provider_available then
        result = 1
      else
        result = 0
        table.insert(clipboard.copies, {
          register = register,
          value = value,
          options = options,
        })
      end
    else
      result = original_setreg(register, value, options)
    end
    table.insert(clipboard.calls, {
      register = register,
      value = value,
      options = options,
      result = result,
    })
    return result
  end
end

install_clipboard_isolation()

function M.clipboard_reset()
  clipboard.provider_available = true
  clipboard.failures = {}
  clipboard.copies = {}
  clipboard.calls = {}
  clipboard.reads = {}
end

function M.clipboard_set_provider(available)
  clipboard.provider_available = available ~= false
end

function M.clipboard_fail_registers(failures)
  clipboard.failures = vim.deepcopy(failures or {})
end

function M.clipboard_copies()
  return vim.deepcopy(clipboard.copies)
end

function M.clipboard_calls()
  return vim.deepcopy(clipboard.calls)
end

function M.clipboard_reads()
  return vim.deepcopy(clipboard.reads)
end

function M.test(name, fn)
  table.insert(tests, { name = name, fn = fn })
end

function M.fail(message)
  error(message, 2)
end

function M.assert_true(value, message)
  if not value then
    M.fail(message or "expected truthy value")
  end
end

function M.assert_false(value, message)
  if value then
    M.fail(message or "expected falsy value")
  end
end

function M.assert_equals(actual, expected, message)
  if not vim.deep_equal(actual, expected) then
    M.fail((message or "values differ") .. "\n  expected: " .. vim.inspect(expected) .. "\n  actual:   " .. vim.inspect(actual))
  end
end

function M.assert_contains(haystack, needle, message)
  if type(haystack) ~= "string" or not haystack:find(needle, 1, true) then
    M.fail((message or "missing substring") .. ": expected to find " .. vim.inspect(needle) .. " in " .. vim.inspect(haystack))
  end
end

function M.assert_match(value, pattern, message)
  if type(value) ~= "string" or not value:match(pattern) then
    M.fail((message or "pattern mismatch") .. ": " .. vim.inspect(value) .. " did not match " .. vim.inspect(pattern))
  end
end

function M.wait_for(timeout_ms, predicate, message)
  local ok = vim.wait(timeout_ms or 2000, function()
    local success, result = pcall(predicate)
    return success and result == true
  end, 10)
  if not ok then
    M.fail("timed out waiting: " .. tostring(message or "condition"))
  end
end

function M.wait_pending(timeout_ms)
  vim.wait(timeout_ms or 80, function()
    return false
  end, 10)
end

function M.sleep(ms)
  vim.wait(ms or 20, function()
    return false
  end, 5)
end

function M.feed(keys)
  api.nvim_feedkeys(api.nvim_replace_termcodes(keys, true, false, true), "x", false)
end

function M.focus_win(win)
  if api.nvim_win_is_valid(win) then
    api.nvim_set_current_win(win)
  end
end

function M.focus_explorer()
  local workspace = require("herdrctl.ui.workspace")
  local ws = workspace.get_state()
  M.assert_true(ws ~= nil, "workspace is not open")
  M.focus_win(ws.explorer_win)
  return ws
end

function M.find_explorer_line(ws, needle)
  for index, line in ipairs(ws.explorer_lines or {}) do
    if line:find(needle, 1, true) then
      return index, line
    end
  end
  return nil
end

function M.move_explorer_cursor(ws, needle)
  local line_number = M.find_explorer_line(ws, needle)
  M.assert_true(line_number ~= nil, "explorer line not found: " .. tostring(needle))
  M.focus_explorer()
  api.nvim_win_set_cursor(ws.explorer_win, { line_number, 0 })
  return line_number
end

function M.activate_explorer_line(ws, needle)
  M.move_explorer_cursor(ws, needle)
  M.feed("<CR>")
end

function M.explorer_text(ws)
  return table.concat(ws.explorer_lines or {}, "\n")
end

function M.transient_text(ws)
  if ws and ws.transient_buf and api.nvim_buf_is_valid(ws.transient_buf) then
    return table.concat(api.nvim_buf_get_lines(ws.transient_buf, 0, -1, false), "\n")
  end
  return ""
end

function M.menu_lines(ws)
  local menu = ws and ws.actions_menu
  if menu and menu.buf and api.nvim_buf_is_valid(menu.buf) then
    return api.nvim_buf_get_lines(menu.buf, 0, -1, false)
  end
  return {}
end

function M.menu_text(ws)
  return table.concat(M.menu_lines(ws), "\n")
end

function M.wait_menu(ws, timeout)
  M.wait_for(timeout or 1000, function()
    return ws ~= nil and ws.actions_menu ~= nil and not ws.actions_menu.closed
      and ws.actions_menu.win ~= nil and api.nvim_win_is_valid(ws.actions_menu.win)
  end, "actions menu opens")
  return ws.actions_menu
end

function M.open_actions_from(win)
  if win and api.nvim_win_is_valid(win) then
    api.nvim_set_current_win(win)
  end
  M.feed("p")
end

function M.has_buffer_map(buf, mode, lhs)
  for _, mapping in ipairs(api.nvim_buf_get_keymap(buf, mode)) do
    if mapping.lhs == lhs then
      return true, mapping
    end
  end
  return false, nil
end

function M.global_map_signature()
  local entries = {}
  for _, mode in ipairs({ "n", "x", "s", "o", "i", "l", "t", "c" }) do
    for _, mapping in ipairs(api.nvim_get_keymap(mode)) do
      table.insert(entries, table.concat({
        mode,
        mapping.lhs,
        mapping.rhs or "",
        mapping.callback and tostring(mapping.callback) or "",
        tostring(mapping.noremap),
      }, "|"))
    end
  end
  table.sort(entries)
  return table.concat(entries, "\n")
end

function M.capture_notify()
  local captured = {}
  vim.notify = function(message, level, opts)
    table.insert(captured, { message = message, level = level, opts = opts })
  end
  return captured
end

function M.setup(services, opts)
  opts = opts or {}
  local merged = vim.tbl_deep_extend("force", {
    services = services,
    auto_open = false,
    notify_errors = false,
    auto_insert_terminal = false,
  }, opts)
  require("herdrctl").setup(merged)
  return merged
end

function M.wait_loaded(ws, opts)
  opts = opts or {}
  M.wait_for(opts.timeout or 2500, function()
    if not ws or not ws.open then
      return false
    end
    return not ws.loading.machines
      and not ws.loading.projects
      and not ws.loading.workers
      and not ws.loading.sessions
      and (not opts.agents or not ws.loading.agents)
  end, opts.message or "workspace loads")
end

function M.open_workspace(services, path, opts)
  opts = opts or {}
  M.setup(services, opts)
  if path and path ~= "" then
    vim.cmd("Herdr " .. vim.fn.fnameescape(path))
  else
    vim.cmd("Herdr")
  end
  local workspace = require("herdrctl.ui.workspace")
  M.wait_for(1500, function()
    return workspace.get_state() ~= nil
  end, "workspace state")
  local ws = workspace.get_state()
  M.wait_loaded(ws)
  return ws
end

function M.reset_editor()
  local ok, workspace = pcall(require, "herdrctl.ui.workspace")
  if ok and type(workspace) == "table" and workspace.is_open and workspace.is_open() then
    pcall(workspace.close)
  end
  for _, win in ipairs(api.nvim_list_wins()) do
    if api.nvim_win_is_valid(win) then
      local config = api.nvim_win_get_config(win)
      if config.relative ~= "" then
        pcall(api.nvim_win_close, win, true)
      end
    end
  end
  for _, buf in ipairs(api.nvim_list_bufs()) do
    if api.nvim_buf_is_valid(buf) then
      local filetype = vim.bo[buf].filetype
      local buftype = vim.bo[buf].buftype
      if filetype:match("^herdrctl") or buftype == "terminal" then
        pcall(api.nvim_buf_delete, buf, { force = true })
      end
    end
  end
  if #api.nvim_list_tabpages() > 1 then
    pcall(vim.cmd, "silent! tabonly!")
  end
  pcall(vim.cmd, "silent! only!")
  if api.nvim_buf_is_valid(api.nvim_get_current_buf()) then
    local filetype = vim.bo[api.nvim_get_current_buf()].filetype
    if filetype:match("^herdrctl") then
      pcall(vim.cmd, "enew")
    end
  end
  vim.notify = original_notify
  vim.env.HERDR_NVIM = original_env
  pcall(api.nvim_del_augroup_by_name, "HerdrctlAutoOpen")
  local ok_config, config = pcall(require, "herdrctl.config")
  if ok_config and config.reset then
    config.reset()
  end
  vim.o.columns = original_columns
  vim.o.lines = original_lines
  M.clipboard_reset()
end

function M.run()
  local passed = 0
  local failures = {}
  local function write_line(text)
    io.stdout:write(text .. "\n")
    io.stdout:flush()
  end
  for _, test in ipairs(tests) do
    M.reset_editor()
    local ok, err = xpcall(test.fn, debug.traceback)
    if ok then
      passed = passed + 1
      write_line("ok - " .. test.name)
    else
      table.insert(failures, { name = test.name, err = err })
      write_line("not ok - " .. test.name)
      write_line(tostring(err))
    end
    M.reset_editor()
  end
  write_line(string.format("%d tests, %d passed, %d failed", #tests, passed, #failures))
  return #failures == 0, failures
end

return M
