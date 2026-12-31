-- LazyVim / lazy.nvim plugin spec for herdrctl.nvim.
--
-- Save this file as ~/.config/nvim/lua/plugins/herdrctl.lua (or merge the
-- table into an existing spec file). Replace the checkout path below with
-- your herdrctl.nvim checkout; for a remote plugin use "owner/repo" instead
-- of dir.
--
-- Existing LazyVim and OpenCode mappings are untouched: herdrctl only creates
-- buffer-local mappings inside its own workspace buffers and never calls hc
-- during ordinary `nvim` startup.
local herdrctl_dir = vim.fn.expand("~/path/to/herdr-neovim")

return {
  {
    dir = herdrctl_dir,
    name = "herdrctl",
    lazy = false, -- setup registers :Herdr/:HerdrClose and checks HERDR_NVIM
    opts = {
      -- explorer_width = 40,
      -- notify_errors = true,
      -- auto_insert_terminal = true,
      -- services = { machines = ..., projects = ..., agents = ..., sessions = ... },
    },
    config = function(_, opts)
      require("herdrctl").setup(opts)
    end,
  },
}
