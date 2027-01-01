local M = {}

local function command_exists(name)
  return vim.fn.exists(":" .. name) == 2
end

local function normalize_arg(arg)
  if type(arg) ~= "string" or arg == "" then
    return vim.fn.getcwd()
  end
  local expanded = vim.fn.fnamemodify(arg, ":p")
  if #expanded > 1 then
    expanded = expanded:gsub("/+$", "")
  end
  return expanded
end

function M.register()
  if not command_exists("Herdr") then
    vim.api.nvim_create_user_command("Herdr", function(cmd)
      local path = normalize_arg(cmd and cmd.args or nil)
      require("herdrctl.ui.workspace").open({ path = path })
    end, {
      nargs = "?",
      complete = "dir",
      desc = "Open the Herdr workspace tabpage",
    })
  end
  if not command_exists("HerdrClose") then
    vim.api.nvim_create_user_command("HerdrClose", function()
      require("herdrctl.ui.workspace").close()
    end, {
      nargs = 0,
      desc = "Close the Herdr workspace and restore the editor",
    })
  end
  if not command_exists("HerdrInbox") then
    vim.api.nvim_create_user_command("HerdrInbox", function()
      require("herdrctl.ui.workspace").open_inbox()
    end, {
      nargs = 0,
      desc = "Open the selected project's Herdr Inbox",
    })
  end
  if not command_exists("HerdrDashboard") then
    vim.api.nvim_create_user_command("HerdrDashboard", function()
      require("herdrctl.ui.workspace").open_dashboard()
    end, {
      nargs = 0,
      desc = "Open the selected project's Herdr dashboard",
    })
  end
  if not command_exists("HerdrPRs") then
    vim.api.nvim_create_user_command("HerdrPRs", function()
      require("herdrctl.ui.workspace").open_pulls()
    end, {
      nargs = 0,
      desc = "Open the selected project's pull requests",
    })
  end
end

return M
