local script = debug.getinfo(1, "S").source:sub(2)
local tests_dir = vim.fn.fnamemodify(script, ":p:h")
local root = vim.fn.fnamemodify(tests_dir, ":h:h")

_G.HERDRCTL_ROOT = root
vim.opt.rtp:prepend(root)
package.path = tests_dir .. "/?.lua;" .. package.path

local harness = require("harness")
require("spec_startup")
require("spec_workspace")
require("spec_sidebar")
require("spec_actions")
require("spec_dialogs")
require("spec_inbox")
require("spec_dashboard")
require("spec_pulls")
require("spec_terminal_tabs")
require("spec_status_error")

local ok = harness.run()
if not ok then
  vim.cmd("cquit 1")
end
