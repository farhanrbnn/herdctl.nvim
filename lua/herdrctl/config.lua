local M = {}

M.defaults = {
  -- nil means opt in only when HERDR_NVIM=1. Set true/false to override.
  auto_open = nil,
  explorer_width = 40,
  notify_errors = true,
  auto_insert_terminal = true,
  transient_timeout_ms = 4000,
  inbox_refresh_ms = 30000,
  services = nil,
  keys = {
    explorer = {
      activate = "<CR>",
      actions = "p",
      add_project = "a",
      add_machine = "A",
      manager_setup = "m",
      new_shell = "t",
      close_terminal = "x",
      next_terminal = "<Tab>",
      prev_terminal = "<S-Tab>",
      focus_terminal = "<C-l>",
      refresh = "r",
      close = "q",
      help = "?",
    },
    tabbar = {
      activate = "<CR>",
      actions = "p",
      next_terminal = "<Tab>",
      prev_terminal = "<S-Tab>",
      focus_explorer = "<C-h>",
      focus_terminal = "<C-l>",
      new_shell = "t",
      close_terminal = "x",
      close = "q",
    },
    terminal = {
      actions = "p",
      next_terminal = "<Tab>",
      prev_terminal = "<S-Tab>",
      focus_explorer = "<C-h>",
    },
  },
}

local current = vim.deepcopy(M.defaults)

function M.setup(opts)
  if opts ~= nil and type(opts) ~= "table" then
    error("herdrctl.setup: opts must be a table", 2)
  end
  local next_config = vim.deepcopy(M.defaults)
  if opts then
    for key, value in pairs(opts) do
      if key == "services" or type(value) ~= "table" or type(next_config[key]) ~= "table" then
        next_config[key] = value
      else
        next_config[key] = vim.tbl_deep_extend("force", next_config[key], value)
      end
    end
  end
  current = next_config
  return current
end

function M.get()
  return current
end

function M.reset()
  current = vim.deepcopy(M.defaults)
  return current
end

function M.is_opted_in(env)
  if type(current.auto_open) == "boolean" then
    return current.auto_open
  end
  local environment = env or vim.env or {}
  return environment.HERDR_NVIM == "1"
end

return M
