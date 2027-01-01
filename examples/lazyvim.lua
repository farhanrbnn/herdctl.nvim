-- LazyVim / lazy.nvim plugin spec for herdrctl.nvim.
--
-- GitHub repository: farhanrbnn/herdctl.nvim
-- Lua module:        require("herdrctl")
--
-- Save this file as ~/.config/nvim/lua/plugins/herdrctl.lua (or merge the
-- table into an existing spec file), then run :Lazy sync or restart Neovim
-- to install/load it.
--
-- With this remote spec lazy.nvim installs the plugin under:
--   stdpath("data") .. "/lazy/herdctl.nvim"
-- typically ~/.local/share/nvim/lazy/herdctl.nvim. The launcher is then:
--   ~/.local/share/nvim/lazy/herdctl.nvim/bin/hnvim
--
-- For a local checkout, replace the GitHub string with:
--   dir = vim.fn.expand("~/src/herdctl.nvim"),
--   name = "herdctl.nvim",
-- and use the launcher at <checkout>/bin/hnvim.
--
-- Setup only registers commands (:Herdr/:HerdrClose/:HerdrInbox/
-- :HerdrDashboard/:HerdrPRs) and the opt-in HERDR_NVIM hook. Ordinary `nvim`
-- startup makes no Herdr/hc/gh calls and does not change existing LazyVim or
-- OpenCode mappings; all workspace mappings are buffer-local.
return {
  {
    "farhanrbnn/herdctl.nvim",
    lazy = false, -- setup must run so the commands and HERDR_NVIM hook work
    opts = {
      -- auto_open = nil,              -- nil follows HERDR_NVIM=1
      -- explorer_width = 40,
      -- notify_errors = true,
      -- auto_insert_terminal = true,
      -- transient_timeout_ms = 4000,
      -- inbox_refresh_ms = 30000,     -- workspace-active inbox summary; 0 disables
      -- keys = {
      --   explorer = { actions = "p" },
      --   tabbar = { actions = "p" },
      --   terminal = { actions = "p" }, -- normal mode only; input stays untouched
      -- },
      -- services = {
      --   machines = ..., projects = ..., agents = ..., sessions = ...,
      --   inbox = ..., dashboard = ..., pulls = ...,
      -- },
    },
    config = function(_, opts)
      require("herdrctl").setup(opts)
    end,
  },
}
