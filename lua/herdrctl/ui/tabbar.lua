local api = vim.api
local model = require("herdrctl.ui.model")

local M = {}

local ns = api.nvim_create_namespace("herdrctl-tabbar")

local VARIANTS = {
  { tab = "  ", before_plus = "  ", plus_actions = "  " },
  { tab = "  ", before_plus = "  ", plus_actions = " " },
  { tab = " ", before_plus = " ", plus_actions = " " },
  { tab = "", before_plus = " ", plus_actions = " " },
}

local function tab_tag_limit(width)
  return math.max(4, math.min(12, width - 17))
end

local function tab_token(desc, limit, tag_limit)
  local label = ""
  if limit > 0 then
    label = " " .. model.clip_text(desc.title, limit)
  end
  local token = "[" .. tostring(desc.index) .. "]" .. label .. (desc.active and "*" or "")
  if desc.active and desc.tag and desc.tag ~= "" then
    token = token .. " " .. model.clip_text(desc.tag, tag_limit)
  end
  return token
end

local function build_text(descs, limit, variant, tag_limit, entries, entry_sep)
  local tokens = {}
  for _, desc in ipairs(descs) do
    table.insert(tokens, tab_token(desc, limit, tag_limit))
  end
  local text = table.concat(tokens, variant.tab)
  if entries and #entries > 0 then
    local labels = {}
    for _, entry in ipairs(entries) do
      table.insert(labels, entry.label)
    end
    local entry_text = table.concat(labels, entry_sep or variant.tab)
    if text ~= "" then
      text = text .. variant.tab
    end
    text = text .. entry_text
  end
  if text ~= "" then
    text = text .. variant.before_plus
  end
  text = text .. "[+]" .. variant.plus_actions .. "Actions"
  return text
end

local function find_layout(descs, width, max_title, entries)
  local tag_limit = tab_tag_limit(width)
  for limit = max_title, 0, -1 do
    for _, variant in ipairs(VARIANTS) do
      local text = build_text(descs, limit, variant, tag_limit, nil, nil)
      if model.display_width(text) <= width then
        local layout = {
          descs = descs,
          entries = {},
          entry_sep = nil,
          limit = limit,
          variant = variant,
          tag_limit = tag_limit,
          text = text,
        }
        if entries and #entries > 0 then
          for _, sep in ipairs({ variant.tab, " " }) do
            local candidate = build_text(descs, limit, variant, tag_limit, entries, sep)
            if model.display_width(candidate) <= width then
              layout.entries = entries
              layout.entry_sep = sep
              layout.text = candidate
              break
            end
          end
        end
        return layout
      end
    end
  end
  return nil
end

function M.render(ws)
  local buf = ws.tabbar_buf
  if not buf or not api.nvim_buf_is_valid(buf) then
    return
  end
  local width = 39
  if ws.tabbar_win and api.nvim_win_is_valid(ws.tabbar_win) then
    width = api.nvim_win_get_width(ws.tabbar_win)
  elseif ws.explorer_win and api.nvim_win_is_valid(ws.explorer_win) then
    width = math.max(1, vim.o.columns - api.nvim_win_get_width(ws.explorer_win) - 1)
  end
  width = math.max(1, width)

  local descs = {}
  local max_title = 1
  for index, terminal in ipairs(ws.terminals or {}) do
    local title = tostring(terminal.title or terminal.id or "terminal")
    local title_width = model.clip_text(title, 18)
    local clipped_title = title_width
    local active = terminal.id == ws.active_terminal_id
    local tag = ""
    if active then
      tag = model.active_tab_tag(ws, terminal) or ""
    end
    table.insert(descs, {
      index = index,
      id = terminal.id,
      title = title,
      active = active,
      tag = tag,
    })
    max_title = math.max(max_title, model.display_width(clipped_title))
  end

  local entries = {}
  if ws.selected_project_id ~= nil and ws.selected_project_id ~= "" then
    entries = {
      {
        label = model.inbox_summary_label(ws.inbox, ws.selected_project_id),
        type = "inbox",
        group = "Title",
      },
      { label = "Dashboard", type = "dashboard", group = "Title" },
      { label = "PRs", type = "pulls", group = "Title" },
    }
  end

  local layout = find_layout(descs, width, max_title, entries)
  if not layout and #descs > 0 then
    local active = nil
    for _, desc in ipairs(descs) do
      if desc.active then
        active = desc
        break
      end
    end
    local subset = {}
    if active then
      table.insert(subset, active)
    else
      table.insert(subset, descs[1])
    end
    layout = find_layout(subset, width, max_title, entries)
    if layout then
      for _, desc in ipairs(descs) do
        if desc ~= active and (not active or desc ~= descs[1]) then
          local already = false
          for _, chosen in ipairs(subset) do
            if chosen == desc then
              already = true
              break
            end
          end
          if not already then
            local candidate = {}
            for _, chosen in ipairs(subset) do
              table.insert(candidate, chosen)
            end
            table.insert(candidate, desc)
            table.sort(candidate, function(a, b)
              return a.index < b.index
            end)
            local candidate_layout = find_layout(candidate, width, max_title, entries)
            if candidate_layout then
              subset = candidate
              layout = candidate_layout
            end
          end
        end
      end
      layout = find_layout(subset, width, max_title, entries)
    end
  end

  if not layout then
    layout = {
      descs = {},
      entries = {},
      entry_sep = nil,
      limit = 0,
      variant = VARIANTS[4],
      tag_limit = 0,
      fallback_text = model.clip_text("[+] Actions", width),
    }
  end

  local parts = {}
  local spans = {}
  local marks = {}
  local col = 0
  local function append(text, span, group)
    if text == "" then
      return
    end
    local start_col = col
    table.insert(parts, text)
    col = col + #text
    if span then
      span.start_col = start_col
      span.finish_col = col
      table.insert(spans, span)
    end
    if group then
      table.insert(marks, {
        start_col = start_col,
        finish_col = col,
        group = group,
      })
    end
  end

  local variant = layout.variant
  if layout.fallback_text then
    if width >= 10 then
      append("[+]", { type = "new_shell" }, "Function")
      if width >= 11 then
        append(" ", nil, nil)
      end
      append("Actions", { type = "actions" }, "Title")
    elseif width >= 7 then
      append("Actions", { type = "actions" }, "Title")
    else
      append(layout.fallback_text, { type = "actions" }, "Title")
    end
  else
    local layout_entries = layout.entries or {}
    local entry_sep = layout.entry_sep or variant.tab
    for position, desc in ipairs(layout.descs) do
      if position > 1 then
        append(variant.tab, nil, nil)
      end
      append(tab_token(desc, layout.limit, layout.tag_limit), {
        type = "terminal",
        id = desc.id,
      }, desc.active and "Visual" or "Comment")
    end
    if #layout_entries > 0 then
      if #layout.descs > 0 then
        append(variant.tab, nil, nil)
      end
      for position, entry in ipairs(layout_entries) do
        if position > 1 then
          append(entry_sep, nil, nil)
        end
        append(entry.label, {
          type = entry.type,
        }, entry.group or "Title")
      end
    end
    if #layout.descs > 0 or #layout_entries > 0 then
      append(variant.before_plus, nil, nil)
    end
    append("[+]", { type = "new_shell" }, "Function")
    append(variant.plus_actions, nil, nil)
    append("Actions", { type = "actions" }, "Title")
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
  ws.tabbar_hidden_tabs = math.max(0, #descs - #layout.descs)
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

function M.entry_span(ws, kind)
  for _, span in ipairs((ws and ws.tabbar_spans) or {}) do
    if span.type == kind then
      return span
    end
  end
  return nil
end

function M.actions_span(ws)
  return M.entry_span(ws, "actions")
end

return M
