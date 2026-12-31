local config = require("herdrctl.config")

local M = {}

local AUTO_GROUP = "HerdrctlAutoOpen"

function M.resolve_launch_path(argv, cwd)
  local args = argv
  if args == nil then
    args = vim.fn.argv()
  end
  local base = cwd or vim.fn.getcwd()
  for _, arg in ipairs(args or {}) do
    if type(arg) == "string" and arg ~= "" and not arg:match("^[-+]") then
      local expanded = arg
      if not expanded:match("^/") and not expanded:match("^~") then
        expanded = base .. "/" .. expanded
      end
      expanded = vim.fn.fnamemodify(expanded, ":p")
      if #expanded > 1 then
        expanded = expanded:gsub("/+$", "")
      end
      local function canonical(path)
        local real = vim.uv and vim.uv.fs_realpath and vim.uv.fs_realpath(path) or nil
        if type(real) == "string" and real ~= "" then
          path = real
        end
        if #path > 1 then
          path = path:gsub("/+$", "")
        end
        return path
      end
      if vim.fn.isdirectory(expanded) == 1 then
        return canonical(expanded)
      end
      if vim.fn.filereadable(expanded) == 1 then
        local parent = vim.fn.fnamemodify(expanded, ":h")
        if #parent > 1 then
          parent = parent:gsub("/+$", "")
        end
        return canonical(parent)
      end
      return canonical(expanded)
    end
  end
  if #base > 1 then
    base = base:gsub("/+$", "")
  end
  local real = vim.uv and vim.uv.fs_realpath and vim.uv.fs_realpath(base) or nil
  if type(real) == "string" and real ~= "" then
    base = real
    if #base > 1 then
      base = base:gsub("/+$", "")
    end
  end
  return base
end

function M.open(opts)
  return require("herdrctl.ui.workspace").open(opts)
end

function M.close()
  return require("herdrctl.ui.workspace").close()
end

function M.is_opted_in(env)
  return config.is_opted_in(env)
end

function M.setup(opts)
  config.setup(opts)
  require("herdrctl.commands").register()
  local group = vim.api.nvim_create_augroup(AUTO_GROUP, { clear = true })
  if config.is_opted_in() then
    local function open_from_env()
      if not config.is_opted_in() then
        return
      end
      require("herdrctl.ui.workspace").open({ path = M.resolve_launch_path() })
    end
    if vim.v.vim_did_enter == 1 then
      vim.schedule(open_from_env)
    else
      vim.api.nvim_create_autocmd("VimEnter", {
        group = group,
        once = true,
        callback = function()
          vim.schedule(open_from_env)
        end,
      })
    end
  end
  return M
end

return M
