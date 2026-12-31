-- Run backend unit tests headlessly:
--   nvim --headless -u NONE -l tests/backend/run.lua

local source = debug.getinfo(1, "S").source:sub(2)
local root = vim.fn.fnamemodify(source, ":p:h:h:h")
package.path = table.concat({
  root .. "/?.lua",
  root .. "/lua/?.lua",
  root .. "/lua/?/init.lua",
}, ";") .. ";" .. (package.path or "")

local support = require("tests.backend.support")
local files = vim.fn.glob(root .. "/tests/backend/test_*.lua", false, true)
table.sort(files)

local total_passed, total_failed = 0, 0
for _, path in ipairs(files) do
  local passed, failed = support.run_file(path)
  total_passed = total_passed + passed
  total_failed = total_failed + failed
end

io.stdout:write(string.format("\nbackend tests: %d passed, %d failed, %d files\n", total_passed, total_failed, #files))
io.stdout:flush()
os.exit(total_failed == 0 and 0 or 1)
