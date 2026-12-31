local api = vim.api

local M = {}

local ns = api.nvim_create_namespace("herdrctl-tabbar")

local function setup_highlights()
  api.nvim_set_hl(0, "HerdrTabActive", { link = "Visual", default = true })
  api.nvim_set_hl(0, "HerdrTabText", { link = "Comment", default = true })
  api.nvim_set_hl(0, "HerdrTabPlus", { link = "Function", default = true })
end
setup_highlights()

function M.render(ws)
  local buf = ws.tabbar_buf
  if not buf or not api.nvim_buf_is_valid(buf) then
    return
  end
  local parts = {}
  local col = 0
  local spans = {}
  local marks = {}
  local function append(text, group)
    table.insert(parts, text)
    marks[#marks + 1] = {
      start_col = col,
      finish_col = col + #text,
      group = group or "HerdrTabText",
    }
    col = col + #text
  end
  if #ws.terminals == 0 then
    local text = "[+] New shell tab"
    spans[#spans + 1] = {
      type = "new_shell",
      start_col = col,
      finish_col = col + #text,
    }
    append(text, "HerdrTabPlus")
  else
    for index, terminal in ipairs(ws.terminals) do
      if index > 1 then
        append("  ", "HerdrTabText")
      end
      local active = terminal.id == ws.active_terminal_id
      local title = tostring(terminal.title or terminal.id)
      if #title > 18 then
        title = title:sub(1, 17) .. "~"
      end
      local text = "[" .. tostring(index) .. "] " .. title .. (active and "*" or "")
      spans[#spans + 1] = {
        type = "terminal",
        id = terminal.id,
        start_col = col,
        finish_col = col + #text,
      }
      append(text, active and "HerdrTabActive" or "HerdrTabText")
    end
    append("  ", "HerdrTabText")
    local plus = "[+]"
    spans[#spans + 1] = {
      type = "new_shell",
      start_col = col,
      finish_col = col + #plus,
    }
    append(plus, "HerdrTabPlus")
  end
  local line = table.concat(parts)
  pcall(api.nvim_buf_set_option, buf, "modifiable", true)
  api.nvim_buf_set_lines(buf, 0, -1, false, { line })
  pcall(api.nvim_buf_set_option, buf, "modifiable", false)
  api.nvim_buf_clear_namespace(buf, ns, 0, -1)
  for _, mark in ipairs(marks) do
    if mark.finish_col > mark.start_col then
      api.nvim_buf_set_extmark(buf, ns, 0, mark.start_col, {
        end_col = mark.finish_col,
        hl_group = mark.group,
      })
    end
  end
  ws.tabbar_spans = spans
  ws.tabbar_line = line
end

function M.span_at_cursor(ws)
  if not ws.tabbar_win or not api.nvim_win_is_valid(ws.tabbar_win) then
    return nil
  end
  local cursor = api.nvim_win_get_cursor(ws.tabbar_win)
  local col = cursor[2]
  local spans = ws.tabbar_spans or {}
  for _, span in ipairs(spans) do
    if col >= span.start_col and col < span.finish_col then
      return span
    end
  end
  return spans[#spans]
end

return M
