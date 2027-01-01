local M = {}

local api = vim.api
local model = require("herdrctl.ui.model")
local ns = api.nvim_create_namespace("herdrctl-dialog")

local function split_text_lines(value)
  local text = tostring(value or ""):gsub("\r\n", "\n"):gsub("\r", "\n")
  local parts = {}
  local start = 1
  while true do
    local idx = text:find("\n", start, true)
    if not idx then
      table.insert(parts, text:sub(start))
      break
    end
    table.insert(parts, text:sub(start, idx - 1))
    start = idx + 1
  end
  if #parts == 0 then
    parts = { "" }
  end
  return parts
end

function M.split_lines(value)
  return split_text_lines(value)
end

local function wrap_text_line(text, width)
  local value = tostring(text or "")
  if width == nil or width <= 0 or model.display_width(value) <= width then
    return { value }
  end
  return model.wrap_text(value, width, "")
end

function M.append_error_lines(lines, err, width)
  if type(err) ~= "table" then
    err = { kind = "error", message = tostring(err or "Unknown error") }
  end
  local kind = tostring(err.kind or "error")
  local message_parts = split_text_lines(err.message or "")
  local function append_parts(prefix, parts)
    for index, part in ipairs(parts) do
      local text = index == 1 and (prefix .. part) or part
      for _, wrapped in ipairs(wrap_text_line(text, width)) do
        table.insert(lines, wrapped)
      end
    end
  end
  append_parts("Error [" .. kind .. "]: ", message_parts)
  if type(err.hint) == "string" and err.hint ~= "" then
    append_parts("Hint: ", split_text_lines(err.hint))
  end
  local interactive = type(err.interactive) == "table" and err.interactive or {}
  local run = err.interactive_command
  if (type(run) ~= "string" or run == "") and type(interactive.command) == "string" then
    run = interactive.command
  end
  if type(run) == "string" and run ~= "" then
    append_parts("Run: ", split_text_lines(run))
  end
end

local function setup_highlights()
  api.nvim_set_hl(0, "HerdrDialogTitle", { link = "Title", default = true })
  api.nvim_set_hl(0, "HerdrDialogLabel", { link = "Identifier", default = true })
  api.nvim_set_hl(0, "HerdrDialogError", { link = "DiagnosticError", default = true })
  api.nvim_set_hl(0, "HerdrDialogWarn", { link = "DiagnosticWarn", default = true })
  api.nvim_set_hl(0, "HerdrDialogInfo", { link = "Comment", default = true })
end
setup_highlights()

local Dialog = {}
Dialog.__index = Dialog

local function normalize_error(err)
  if err == nil then
    return nil
  end
  if type(err) == "string" then
    return { kind = "error", message = err }
  end
  if type(err) == "table" then
    local copy = {}
    for key, value in pairs(err) do
      copy[key] = value
    end
    copy.kind = tostring(err.kind or err.code or "error")
    if err.message == nil and err.msg == nil then
      copy.message = tostring(err)
    else
      copy.message = tostring(err.message or err.msg)
    end
    return copy
  end
  return { kind = "error", message = tostring(err) }
end

local function trim(value)
  return (tostring(value or ""):gsub("^%s+", ""):gsub("%s+$", ""))
end

local function normalize_picker_options(options)
  local out = {}
  local seen = {}
  for _, option in ipairs(options or {}) do
    local id = nil
    local label = nil
    if type(option) == "table" then
      id = option.id
      if id == nil then id = option.value end
      if id == nil then id = option.model end
      if id == nil then id = option.name end
      label = option.label or option.name or id
    elseif option ~= nil then
      id = tostring(option)
      label = id
    end
    if type(id) == "string" and id ~= "" and not seen[id] then
      seen[id] = true
      if type(label) ~= "string" or label == "" then
        label = id
      end
      table.insert(out, { value = id, id = id, label = label })
    end
  end
  return out
end

local function picker_option_text(option)
  if option.label ~= "" and option.label ~= option.value then
    return option.value .. " — " .. option.label
  end
  return option.value
end

local function picker_source_text(field)
  local source = field.picker_source or ""
  if field.picker_fallback then
    if source == "" then
      source = "fallback"
    elseif not source:lower():find("fallback", 1, true) then
      source = source .. " (fallback)"
    end
  end
  return source
end

local function open_picker_field(dialog)
  for _, field in ipairs(dialog.fields or {}) do
    if field.type == "picker" and field.picker_open then
      return field
    end
  end
  return nil
end

function Dialog:_field_index(name)
  for index, field in ipairs(self.fields) do
    if field.name == name then
      return index
    end
  end
  return nil
end

function Dialog:_field_visible(field)
  if field.visible == nil then
    return true
  end
  if type(field.visible) == "function" then
    local ok, result = pcall(field.visible, self.values, self)
    if not ok then
      return false
    end
    return result ~= false
  end
  return field.visible ~= false
end

function Dialog:_line_for_field(field)
  local line_fields = self._line_fields or {}
  for line_number = 1, #line_fields do
    local candidate = line_fields[line_number]
    if type(candidate) == "table"
        and (candidate == field or (field.name ~= nil and candidate.name == field.name)) then
      return line_number
    end
  end
  return nil
end

function Dialog:_visible_index_of_field(field)
  for index, candidate in ipairs(self.visible_fields or {}) do
    if candidate == field or (field.name ~= nil and candidate.name == field.name) then
      return index
    end
  end
  return nil
end

function Dialog:_active_index()
  return self.active or 1
end

function Dialog:_selected_option(field)
  for _, option in ipairs(field.options) do
    if option.value == field.value then
      return option
    end
  end
  return nil
end

function Dialog:_picker_selected_text(field)
  if field.value == nil or field.value == "" then
    return "Agent default"
  end
  for _, option in ipairs(field.options or {}) do
    if option.value == field.value then
      return picker_option_text(option)
    end
  end
  return tostring(field.value)
end

function Dialog:_picker_status_text(field)
  local state = field.picker_state or "loading"
  local source = picker_source_text(field)
  local message = field.picker_message or ""
  if state == "loading" then
    return "Models: Loading..."
  elseif state == "ready" then
    local parts = { string.format("Models: %d listed", #(field.options or {})) }
    if source ~= "" then
      table.insert(parts, "Source: " .. source)
    end
    if message ~= "" then
      table.insert(parts, message)
    end
    return table.concat(parts, " · ")
  elseif state == "empty" then
    local parts = { "Models: none listed" }
    if source ~= "" then
      table.insert(parts, "Source: " .. source)
    end
    if message ~= "" then
      table.insert(parts, message)
    end
    return table.concat(parts, " · ")
  elseif state == "unsupported" then
    local parts = { "Models: unsupported" }
    if message == "" then
      message = "Model discovery is not supported for this agent"
    end
    table.insert(parts, message)
    if source ~= "" then
      table.insert(parts, "Source: " .. source)
    end
    return table.concat(parts, " · ")
  end
  local err = normalize_error(field.picker_error)
  if err then
    local parts = {
      string.format("Models: error [%s]: %s", tostring(err.kind or "error"), tostring(err.message or "")),
    }
    if type(err.hint) == "string" and err.hint ~= "" then
      table.insert(parts, "Hint: " .. err.hint)
    end
    local interactive_command = err.interactive_command
    if not interactive_command and type(err.interactive) == "table" then
      interactive_command = err.interactive.command
    end
    if type(interactive_command) == "string" and interactive_command ~= "" then
      table.insert(parts, "Run: " .. interactive_command)
    end
    return table.concat(parts, " · ")
  end
  if message ~= "" then
    return "Models: error · " .. message
  end
  return "Models: error"
end

function Dialog:_field_text(field)
  if field.type == "info" then
    local value = field.value
    if value == nil then
      value = ""
    end
    return tostring(field.label) .. ": " .. tostring(value)
  end
  if field.type == "select" then
    if #field.options == 0 then
      return tostring(field.label) .. ": (none)"
    end
    local selected = self:_selected_option(field)
    local text = selected and selected.label or tostring(field.value or "")
    return tostring(field.label) .. ": < " .. text .. " >"
  end
  if field.type == "picker" then
    return tostring(field.label) .. ": < " .. self:_picker_selected_text(field) .. " >"
  end
  local value = field.value ~= nil and tostring(field.value) or ""
  return tostring(field.label) .. ": " .. value
end

function Dialog:_render()
  if self.closed or not api.nvim_buf_is_valid(self.buf) then
    return
  end
  local lines = {}
  local visible_fields = {}
  local line_fields = {}
  local field_line_numbers = {}
  local line_groups = {}

  local function add_line(text, field)
    table.insert(lines, text)
    local line_number = #lines
    if field then
      line_fields[line_number] = field
      field_line_numbers[field.name] = line_number
    else
      line_fields[line_number] = false
    end
    return line_number
  end

  local function add_extra(text, group)
    local parts = split_text_lines(text)
    local first_line = nil
    for _, part in ipairs(parts) do
      local line_number = add_line(part, nil)
      if group then
        line_groups[line_number] = group
      end
      if not first_line then
        first_line = line_number
      end
    end
    return first_line
  end

  for _, field in ipairs(self.fields) do
    if self:_field_visible(field) then
      table.insert(visible_fields, field)
      local field_lines = split_text_lines(self:_field_text(field))
      add_line(field_lines[1], field)
      for index = 2, #field_lines do
        add_line(field_lines[index], nil)
      end
      if field.type == "picker" then
        field.picker_line_number = field_line_numbers[field.name]
        field.picker_highlight_line = nil
        field.picker_filter_line = nil
        local status_group = field.picker_state == "error" and "HerdrDialogError" or nil
        field.picker_status_line = add_extra(self:_picker_status_text(field), status_group)
        if field.picker_open then
          self:_picker_sync(field)
          local filter_text = "Filter: " .. ((field.picker_filter and field.picker_filter ~= "") and field.picker_filter or "(all)")
          field.picker_filter_line = add_extra(filter_text, "HerdrDialogInfo")
          for index, entry in ipairs(field.picker_entries or {}) do
            local selected = entry.selectable and index == field.picker_highlight
            local marker = selected and "▸ " or "  "
            local line_number = add_extra(marker .. entry.label)
            if selected then
              field.picker_highlight_line = line_number
            end
          end
          add_extra("j/k move · / filter · Enter choose · r retry · Esc close", "HerdrDialogInfo")
          add_extra("Catalog only; access is not verified.", "HerdrDialogInfo")
        end
      end
    end
  end
  self.visible_fields = visible_fields
  self._line_fields = line_fields
  self._field_line_numbers = field_line_numbers
  self._line_groups = line_groups
  table.insert(lines, "")
  line_fields[#lines] = false
  self.action_spans = {}
  local action_col = 0
  local action_line_parts = {}
  local actions = {
    { label = self.submit_label, action = "submit" },
  }
  if not self.hide_cancel then
    table.insert(actions, { label = self.cancel_label, action = "cancel" })
  end
  for _, action in ipairs(actions) do
    local text = "[ " .. action.label .. " ]"
    table.insert(action_line_parts, text)
    table.insert(self.action_spans, {
      start_col = action_col,
      finish_col = action_col + #text,
      action = action.action,
    })
    action_col = action_col + #text
    if action.action == "submit" and not self.hide_cancel then
      action_col = action_col + 2
      table.insert(action_line_parts, "  ")
    end
  end
  local action_line = table.concat(action_line_parts)
  table.insert(lines, action_line)
  local action_line_number = #lines
  line_fields[#lines] = false
  self.action_line_number = action_line_number

  local status_lines = {}
  if self.submitting then
    table.insert(status_lines, { text = "Working...", group = "HerdrDialogInfo" })
  elseif self.error then
    local kind = self.error.kind or "error"
    table.insert(status_lines, {
      text = "Error [" .. tostring(kind) .. "]: " .. tostring(self.error.message or ""),
      group = "HerdrDialogError",
    })
    if type(self.error.hint) == "string" and self.error.hint ~= "" then
      table.insert(status_lines, { text = "Hint: " .. self.error.hint, group = "HerdrDialogWarn" })
    end
    local interactive_command = self.error.interactive_command
    if not interactive_command and type(self.error.interactive) == "table" then
      interactive_command = self.error.interactive.command
    end
    if type(interactive_command) == "string" and interactive_command ~= "" then
      table.insert(status_lines, { text = "Run: " .. interactive_command, group = "HerdrDialogWarn" })
    end
  end
  local expanded_status_lines = {}
  for _, entry in ipairs(status_lines) do
    for _, part in ipairs(split_text_lines(entry.text)) do
      table.insert(expanded_status_lines, { text = part, group = entry.group })
    end
  end
  status_lines = expanded_status_lines
  for _, entry in ipairs(status_lines) do
    local line_number = add_extra(entry.text, entry.group)
    entry.line = line_number
  end

  local width = math.max(1, self.width or 20)
  local max_width = math.max(1, vim.o.columns - 2)
  if width > max_width then
    width = max_width
  end
  local extra = 0
  for _, line in ipairs(lines) do
    if #line > width then
      extra = extra + math.ceil(#line / width) - 1
    end
  end
  local height = math.max(1, #lines + extra)
  height = math.min(height, math.max(1, vim.o.lines - 2))

  api.nvim_buf_set_option(self.buf, "modifiable", true)
  api.nvim_buf_set_lines(self.buf, 0, -1, false, lines)
  api.nvim_buf_set_option(self.buf, "modifiable", false)
  api.nvim_buf_clear_namespace(self.buf, ns, 0, -1)

  for _, field in ipairs(visible_fields) do
    local line_number = field_line_numbers[field.name]
    if line_number then
      local prefix_len = #tostring(field.label) + 1
      local group = field.type == "info" and "HerdrDialogInfo" or "HerdrDialogLabel"
      api.nvim_buf_set_extmark(self.buf, ns, line_number - 1, 0, {
        end_col = math.min(prefix_len, #lines[line_number]),
        hl_group = group,
      })
    end
  end
  for _, entry in ipairs(status_lines) do
    if entry.line and #entry.text > 0 then
      api.nvim_buf_set_extmark(self.buf, ns, entry.line - 1, 0, {
        end_col = #entry.text,
        hl_group = entry.group,
      })
    end
  end
  for line_number, group in pairs(line_groups) do
    if lines[line_number] and #lines[line_number] > 0 then
      api.nvim_buf_set_extmark(self.buf, ns, line_number - 1, 0, {
        end_col = #lines[line_number],
        hl_group = group,
      })
    end
  end
  for _, field in ipairs(visible_fields) do
    if field.type == "picker" then
      if field.picker_open and field.picker_highlight_line and lines[field.picker_highlight_line] then
        api.nvim_buf_set_extmark(self.buf, ns, field.picker_highlight_line - 1, 0, {
          line_hl_group = "PmenuSel",
        })
      end
      if field.picker_open and field.picker_filter_line and lines[field.picker_filter_line] then
        api.nvim_buf_set_extmark(self.buf, ns, field.picker_filter_line - 1, 0, {
          end_col = #lines[field.picker_filter_line],
          hl_group = "HerdrDialogInfo",
        })
      end
    end
  end

  if api.nvim_win_is_valid(self.win) then
    local config = api.nvim_win_get_config(self.win)
    local outer_width = width + 2
    local outer_height = height + 2
    local max_row = math.max(0, vim.o.lines - outer_height)
    local max_col = math.max(0, vim.o.columns - outer_width)
    config.width = width
    config.height = height
    config.row = math.floor(max_row / 2)
    config.col = math.floor(max_col / 2)
    pcall(api.nvim_win_set_config, self.win, config)
    if api.nvim_get_current_win() == self.win then
      local picker = open_picker_field(self)
      if picker then
        if picker.picker_filter_editing and picker.picker_filter_line then
          local filter_line = lines[picker.picker_filter_line] or ""
          api.nvim_win_set_cursor(self.win, { picker.picker_filter_line, #filter_line })
        elseif picker.picker_highlight_line then
          api.nvim_win_set_cursor(self.win, { picker.picker_highlight_line, 0 })
        elseif picker.picker_line_number then
          api.nvim_win_set_cursor(self.win, { picker.picker_line_number, 0 })
        end
      else
        local total = #visible_fields + 1
        local active = math.min(math.max(1, self.active), total)
        self.active = active
        if active <= #visible_fields then
          local field = visible_fields[active]
          local line_number = field_line_numbers[field.name] or active
          api.nvim_win_set_cursor(self.win, { line_number, 0 })
        else
          local span = self.action_spans[1]
          api.nvim_win_set_cursor(self.win, { action_line_number, span and span.start_col or 0 })
        end
      end
    end
  end
end

function Dialog:move(delta)
  if self.closed or self.editing then
    return
  end
  local total = #(self.visible_fields or self.fields) + 1
  if total <= 0 then
    return
  end
  local active = self.active or 1
  active = ((active - 1 + delta) % total) + 1
  self.active = active
  self:_render()
end

function Dialog:_field_for_line(line_number)
  local field = (self._line_fields or {})[line_number]
  if type(field) == "table" then
    return field
  end
  return nil
end

function Dialog:_action_for_col(line_number, col)
  if line_number ~= self.action_line_number then
    return nil
  end
  for _, span in ipairs(self.action_spans) do
    if col >= span.start_col and col < span.finish_col then
      return span.action
    end
  end
  if #self.action_spans == 1 or col <= self.action_spans[1].start_col then
    return "submit"
  end
  return "cancel"
end

function Dialog:_begin_edit(field)
  if self.closed or self.submitting or field.type ~= "text" or field.readonly then
    return
  end
  if not self:_field_index(field.name) then
    return
  end
  local line_number = self:_line_for_field(field)
  if not line_number then
    return
  end
  self.active = self:_visible_index_of_field(field) or self.active
  self.editing = field
  self.edit_original = tostring(field.value or "")
  if not api.nvim_win_is_valid(self.win) then
    return
  end
  api.nvim_set_current_win(self.win)
  api.nvim_buf_set_option(self.buf, "modifiable", true)
  local line = api.nvim_buf_get_lines(self.buf, line_number - 1, line_number, false)[1] or ""
  local prefix = tostring(field.label) .. ": "
  if line:sub(1, #prefix) ~= prefix then
    line = prefix .. tostring(field.value or "")
    api.nvim_buf_set_lines(self.buf, line_number - 1, line_number, false, { line })
  end
  api.nvim_win_set_cursor(self.win, { line_number, #line })
  vim.cmd("startinsert!")
end

function Dialog:_finish_edit(commit)
  if not self.editing then
    return
  end
  local field = self.editing
  self.editing = nil
  local line_number = self:_line_for_field(field)
  if commit and line_number and api.nvim_buf_is_valid(self.buf) then
    local line = api.nvim_buf_get_lines(self.buf, line_number - 1, line_number, false)[1] or ""
    local prefix = tostring(field.label) .. ":"
    local value
    if line:sub(1, #prefix) == prefix then
      value = line:sub(#prefix + 1)
      if value:sub(1, 1) == " " then
        value = value:sub(2)
      end
    else
      value = line:match("^[^:]+:%s?(.*)$") or line
    end
    field.value = value
    self.values[field.name] = value
  elseif not commit then
    field.value = self.edit_original
    self.values[field.name] = self.edit_original
  end
  if api.nvim_buf_is_valid(self.buf) then
    pcall(api.nvim_buf_set_option, self.buf, "modifiable", false)
  end
  self:_render()
end

function Dialog:_cycle_select(field)
  if self.closed or self.submitting or field.type ~= "select" or #field.options == 0 then
    return
  end
  local current = 0
  for index, option in ipairs(field.options) do
    if option.value == field.value then
      current = index
      break
    end
  end
  local next_index = (current % #field.options) + 1
  local old_value = field.value
  field.value = field.options[next_index].value
  self.values[field.name] = field.value
  if field.value ~= old_value and type(field.on_change) == "function" then
    pcall(field.on_change, field.value, old_value, self)
  end
  self:_render()
end

function Dialog:_picker_entries(field)
  local entries = {
    {
      kind = "default",
      value = "",
      label = "Agent default — omit model argument",
      selectable = true,
    },
  }
  local state = field.picker_state or "loading"
  if state == "ready" then
    local filter = (field.picker_filter or ""):lower()
    local matched = false
    for _, option in ipairs(field.options or {}) do
      local text = picker_option_text(option)
      local haystack = (option.value .. " " .. option.label .. " " .. text):lower()
      if filter == "" or haystack:find(filter, 1, true) then
        matched = true
        table.insert(entries, {
          kind = "model",
          value = option.value,
          label = text,
          selectable = true,
        })
      end
    end
    if not matched and filter ~= "" then
      table.insert(entries, {
        kind = "status",
        label = 'No models match "' .. tostring(field.picker_filter or "") .. '"',
        selectable = false,
      })
    end
  elseif state == "empty" or state == "unsupported" or state == "error" then
    if field.picker_retryable then
      table.insert(entries, {
        kind = "retry",
        label = "Retry model discovery",
        selectable = true,
      })
    end
  end
  return entries
end

function Dialog:_picker_sync(field)
  local previous = (field.picker_entries or {})[field.picker_highlight or 0]
  local previous_key = nil
  if type(previous) == "table" and previous.selectable then
    previous_key = previous.kind == "model" and ("model:" .. previous.value) or previous.kind
  end
  local entries = self:_picker_entries(field)
  field.picker_entries = entries
  local target = nil
  if field.picker_highlight ~= nil and previous_key then
    for index, entry in ipairs(entries) do
      local key = entry.selectable
        and (entry.kind == "model" and ("model:" .. entry.value) or entry.kind)
        or nil
      if key == previous_key then
        target = index
        break
      end
    end
  end
  if not target then
    local filter = field.picker_filter or ""
    if field.picker_highlight == nil and filter ~= "" then
      for index, entry in ipairs(entries) do
        if entry.selectable and entry.kind == "model" then
          target = index
          break
        end
      end
    end
    if not target then
      for index, entry in ipairs(entries) do
        if entry.selectable
            and ((field.value == "" and entry.kind == "default")
              or (entry.kind == "model" and entry.value == field.value)) then
          target = index
          break
        end
      end
    end
  end
  if not target then
    for index, entry in ipairs(entries) do
      if entry.selectable then
        target = index
        break
      end
    end
  end
  field.picker_highlight = target or 1
end

function Dialog:_picker_open(field)
  if self.closed or self.submitting then
    return
  end
  local index = self:_visible_index_of_field(field)
  if index then
    self.active = index
  end
  field.picker_open = true
  field.picker_filter = ""
  field.picker_highlight = nil
  field.picker_filter_editing = false
  self:_picker_sync(field)
  self:_render()
end

function Dialog:_picker_close(field)
  if not field or not field.picker_open then
    return
  end
  field.picker_open = false
  field.picker_filter = ""
  field.picker_highlight = nil
  field.picker_entries = {}
  field.picker_filter_line = nil
  field.picker_highlight_line = nil
  field.picker_filter_editing = false
  if self.picker_editing_field == field then
    self.picker_editing_field = nil
  end
  self:_render()
end

function Dialog:_picker_move(field, delta)
  if self.closed or self.submitting or not field.picker_open then
    return
  end
  self:_picker_sync(field)
  local selectable = {}
  for index, entry in ipairs(field.picker_entries or {}) do
    if entry.selectable then
      table.insert(selectable, index)
    end
  end
  if #selectable == 0 then
    return
  end
  local position = 1
  for index, entry_index in ipairs(selectable) do
    if entry_index == field.picker_highlight then
      position = index
      break
    end
  end
  position = math.max(1, math.min(#selectable, position + delta))
  field.picker_highlight = selectable[position]
  self:_render()
end

function Dialog:_picker_retry(field)
  if self.closed or self.submitting then
    return
  end
  if field.picker_state == "loading" then
    return
  end
  if type(field.on_retry) == "function" then
    field.on_retry(self, field)
  end
end

function Dialog:_picker_activate(field)
  if self.closed or self.submitting or not field.picker_open then
    return
  end
  self:_picker_sync(field)
  local entry = (field.picker_entries or {})[field.picker_highlight or 0]
  if not entry or not entry.selectable then
    return
  end
  if entry.kind == "default" or entry.kind == "model" then
    field.value = entry.value or ""
    self.values[field.name] = field.value
    field.picker_open = false
    field.picker_filter = ""
    field.picker_highlight = nil
    field.picker_filter_line = nil
    field.picker_highlight_line = nil
    self:_render()
  elseif entry.kind == "retry" then
    self:_picker_retry(field)
  end
end

function Dialog:_picker_begin_filter(field)
  if self.closed or self.submitting or not field.picker_open or field.picker_filter_editing then
    return
  end
  if not api.nvim_win_is_valid(self.win) or api.nvim_get_current_win() ~= self.win then
    return
  end
  self:_picker_sync(field)
  local line_number = field.picker_filter_line
  if not line_number then
    return
  end
  field.picker_filter_editing = true
  field.picker_filter_original = field.picker_filter or ""
  self.picker_editing_field = field
  api.nvim_buf_set_option(self.buf, "modifiable", true)
  local line = "Filter: " .. tostring(field.picker_filter or "")
  api.nvim_buf_set_lines(self.buf, line_number - 1, line_number, false, { line })
  api.nvim_win_set_cursor(self.win, { line_number, #line })
  vim.cmd("startinsert!")
end

function Dialog:_finish_picker_filter(commit)
  local field = self.picker_editing_field
  if not field then
    return
  end
  self.picker_editing_field = nil
  field.picker_filter_editing = false
  if commit and field.picker_filter_line and api.nvim_buf_is_valid(self.buf) then
    local line = api.nvim_buf_get_lines(self.buf, field.picker_filter_line - 1, field.picker_filter_line, false)[1] or ""
    local prefix = "Filter:"
    local value = line
    if line:sub(1, #prefix) == prefix then
      value = line:sub(#prefix + 1)
      if value:sub(1, 1) == " " then
        value = value:sub(2)
      end
    end
    field.picker_filter = value:gsub("^%s+", ""):gsub("%s+$", "")
  else
    field.picker_filter = field.picker_filter_original or ""
  end
  field.picker_filter_original = nil
  field.picker_highlight = nil
  if api.nvim_buf_is_valid(self.buf) then
    pcall(api.nvim_buf_set_option, self.buf, "modifiable", false)
  end
  self:_render()
end

function Dialog:_activate()
  if self.closed or self.submitting or self.editing then
    return
  end
  if not api.nvim_win_is_valid(self.win) or api.nvim_get_current_win() ~= self.win then
    return
  end
  local cursor = api.nvim_win_get_cursor(self.win)
  local line_number = cursor[1]
  local col = cursor[2]
  local action = self:_action_for_col(line_number, col)
  if action == "submit" then
    self:submit()
    return
  elseif action == "cancel" then
    self:cancel()
    return
  end
  local field = self:_field_for_line(line_number)
  if not field then
    return
  end
  self.active = self:_visible_index_of_field(field) or self.active
  if field.type == "select" then
    self:_cycle_select(field)
  elseif field.type == "picker" then
    self:_picker_open(field)
  elseif field.type == "text" and not field.readonly then
    self:_begin_edit(field)
  end
end

function Dialog:set_value(name, value)
  if self.closed then
    return false
  end
  local field = self.fields[self:_field_index(name) or 0]
  if not field then
    return false
  end
  if field.type == "select" then
    local matched = nil
    for _, option in ipairs(field.options) do
      if option.value == value or option.label == value then
        matched = option.value
        break
      end
    end
    if matched == nil then
      return false
    end
    local old_value = field.value
    field.value = matched
    self.values[field.name] = matched
    if matched ~= old_value and type(field.on_change) == "function" then
      pcall(field.on_change, matched, old_value, self)
    end
  elseif field.type == "picker" then
    local chosen = nil
    if value == nil or value == "" or value == "Agent default" then
      chosen = ""
    else
      for _, option in ipairs(field.options or {}) do
        if option.value == value or option.label == value then
          chosen = option.value
          break
        end
      end
    end
    if chosen == nil then
      return false
    end
    field.value = chosen
    self.values[field.name] = chosen
    field.picker_highlight = nil
  else
    field.value = value ~= nil and tostring(value) or ""
    self.values[field.name] = field.value
  end
  self:_render()
  return true
end

function Dialog:set_picker(name, spec)
  if self.closed then
    return false
  end
  local index = self:_field_index(name)
  if not index then
    return false
  end
  local field = self.fields[index]
  if field.type ~= "picker" then
    return false
  end
  spec = spec or {}
  field.options = normalize_picker_options(spec.options or spec.models or {})
  field.picker_state = spec.state or (#field.options > 0 and "ready" or "empty")
  field.picker_source = spec.source ~= nil and tostring(spec.source) or ""
  field.picker_fallback = spec.fallback == true
  field.picker_message = spec.message ~= nil and tostring(spec.message) or ""
  field.picker_error = spec.error
  field.picker_retryable = spec.retryable == true
  if spec.clear_value then
    field.value = ""
    self.values[name] = ""
  end
  field.picker_highlight = nil
  if field.picker_open then
    self:_picker_sync(field)
  end
  self:_render()
  return true
end

function Dialog:set_options(name, options, selected_value)
  local index = self:_field_index(name)
  if not index then
    return false
  end
  local field = self.fields[index]
  field.options = {}
  for _, option in ipairs(options or {}) do
    if type(option) == "table" then
      table.insert(field.options, {
        label = tostring(option.label or option.value or option.name or ""),
        value = option.value ~= nil and option.value or option.label,
      })
    else
      table.insert(field.options, { label = tostring(option), value = option })
    end
  end
  local chosen = selected_value
  if chosen == nil then
    chosen = field.value
  end
  local matched = nil
  for _, option in ipairs(field.options) do
    if option.value == chosen then
      matched = option.value
      break
    end
  end
  if matched == nil and #field.options > 0 then
    matched = field.options[1].value
  end
  field.value = matched
  self.values[field.name] = matched
  self:_render()
  return true
end

function Dialog:set_field_label(name, label)
  local index = self:_field_index(name)
  if index then
    self.fields[index].label = label
    self:_render()
  end
end

function Dialog:set_error(err)
  if self.closed then
    return
  end
  self.submitting = false
  self.error = normalize_error(err)
  self:_render()
end

function Dialog:clear_error()
  if self.closed then
    return
  end
  self.error = nil
  self:_render()
end

function Dialog:set_submitting(submitting)
  if self.closed then
    return
  end
  self.submitting = submitting and true or false
  if self.submitting then
    self.error = nil
  end
  self:_render()
end

function Dialog:get_values()
  local copy = {}
  for key, value in pairs(self.values) do
    copy[key] = value
  end
  return copy
end

function Dialog:submit()
  if self.closed or self.submitting or open_picker_field(self) then
    return false
  end
  local values = self:get_values()
  if self.validate then
    local ok, err = pcall(self.validate, values, self)
    if not ok then
      self:set_error({ kind = "validation", message = tostring(err) })
      return false
    end
    if err ~= nil then
      if type(err) == "table" then
        self:set_error(err)
      else
        self:set_error({ kind = "validation", message = tostring(err) })
      end
      return false
    end
  end
  self.error = nil
  self.submitting = true
  self:_render()
  self.on_submit(self, values)
  return true
end

function Dialog:close()
  if self.closed then
    return
  end
  self.closed = true
  self.editing = nil
  self.picker_editing_field = nil
  for _, field in ipairs(self.fields or {}) do
    if field.type == "picker" then
      field.picker_filter_editing = false
      field.picker_open = false
    end
  end
  if self.augroup then
    pcall(api.nvim_del_augroup_by_id, self.augroup)
  end
  if api.nvim_win_is_valid(self.win) then
    pcall(api.nvim_win_close, self.win, true)
  end
  if api.nvim_buf_is_valid(self.buf) then
    pcall(api.nvim_buf_delete, self.buf, { force = true })
  end
  if self.on_close then
    pcall(self.on_close, self)
  end
  if api.nvim_win_is_valid(self.prev_win) then
    local prev_win = self.prev_win
    local ok = pcall(api.nvim_set_current_win, prev_win)
    if not ok then
      -- The previous window may have belonged to a workspace tab that closed.
    end
  end
end

function Dialog:cancel()
  if self.closed then
    return
  end
  if self.on_cancel then
    pcall(self.on_cancel, self)
  end
  self:close()
end

local function bind_keys(dialog)
  local opts_buffer = { buffer = dialog.buf, silent = true, nowait = true }
  local function map(mode, lhs, rhs)
    vim.keymap.set(mode, lhs, rhs, opts_buffer)
  end
  local function picker_move(delta)
    local picker = open_picker_field(dialog)
    if picker then
      dialog:_picker_move(picker, delta)
    else
      dialog:move(delta)
    end
  end
  map("n", "j", function() picker_move(1) end)
  map("n", "k", function() picker_move(-1) end)
  map("n", "<Down>", function() picker_move(1) end)
  map("n", "<Up>", function() picker_move(-1) end)
  map("n", "<Tab>", function() picker_move(1) end)
  map("n", "<S-Tab>", function() picker_move(-1) end)
  map("n", "<CR>", function()
    local picker = open_picker_field(dialog)
    if picker then
      dialog:_picker_activate(picker)
    else
      dialog:_activate()
    end
  end)
  map("n", "e", function()
    local picker = open_picker_field(dialog)
    if picker then
      dialog:_picker_activate(picker)
    else
      dialog:_activate()
    end
  end)
  map("n", "s", function()
    if not open_picker_field(dialog) then
      dialog:submit()
    end
  end)
  map("n", "<C-s>", function()
    if not open_picker_field(dialog) then
      dialog:submit()
    end
  end)
  map("n", "q", function()
    local picker = open_picker_field(dialog)
    if picker then
      dialog:_picker_close(picker)
    else
      dialog:cancel()
    end
  end)
  map("n", "<Esc>", function()
    local picker = open_picker_field(dialog)
    if picker then
      dialog:_picker_close(picker)
    else
      dialog:cancel()
    end
  end)
  map("n", "r", function()
    local picker = open_picker_field(dialog)
    if picker then
      dialog:_picker_retry(picker)
    end
  end)
  map("n", "/", function()
    local picker = open_picker_field(dialog)
    if picker then
      dialog:_picker_begin_filter(picker)
    end
  end)
  map("i", "<CR>", function() vim.cmd("stopinsert") end)
end

function M.open(opts)
  opts = opts or {}
  local dialog = setmetatable({}, Dialog)
  dialog.title = opts.title or "Herdr"
  dialog.fields = {}
  dialog.values = {}
  dialog.active = 1
  dialog.visible_fields = {}
  dialog._line_fields = {}
  dialog.action_spans = {}
  dialog.submitting = false
  dialog.error = nil
  dialog.closed = false
  dialog.width = opts.width or 64
  dialog.submit_label = opts.submit_label or "Save"
  dialog.cancel_label = opts.cancel_label or "Cancel"
  dialog.hide_cancel = opts.hide_cancel == true
  dialog.validate = opts.validate
  dialog.on_submit = opts.on_submit or function() end
  dialog.on_cancel = opts.on_cancel
  dialog.on_close = opts.on_close

  for index, spec in ipairs(opts.fields or {}) do
    local field = {
      name = spec.name or ("field" .. tostring(index)),
      label = spec.label or spec.name or ("Field " .. tostring(index)),
      type = spec.type or "text",
      placeholder = spec.placeholder or "",
      readonly = spec.readonly == true,
      visible = spec.visible,
      on_change = spec.on_change,
      on_retry = spec.on_retry,
      options = {},
      value = spec.value,
    }
    if field.type == "picker" then
      field.options = normalize_picker_options(spec.options or {})
      field.picker_state = spec.picker_state or (#field.options > 0 and "ready" or "empty")
      field.picker_source = spec.picker_source ~= nil and tostring(spec.picker_source) or ""
      field.picker_fallback = spec.picker_fallback == true
      field.picker_message = spec.picker_message ~= nil and tostring(spec.picker_message) or ""
      field.picker_error = spec.picker_error
      field.picker_retryable = spec.picker_retryable == true
      field.picker_open = false
      field.picker_filter = ""
      field.picker_highlight = nil
      field.picker_entries = {}
      field.picker_highlight_line = nil
      field.picker_filter_line = nil
      field.picker_status_line = nil
      field.picker_filter_editing = false
      field.value = field.value ~= nil and tostring(field.value) or ""
    else
      if type(spec.options) == "table" then
        for _, option in ipairs(spec.options) do
          if type(option) == "table" then
            table.insert(field.options, {
              label = tostring(option.label or option.value or option.name or ""),
              value = option.value ~= nil and option.value or option.label,
            })
          else
            table.insert(field.options, { label = tostring(option), value = option })
          end
        end
      end
      if field.type == "select" then
        if field.value == nil and #field.options > 0 then
          field.value = field.options[1].value
        end
      else
        field.value = field.value ~= nil and tostring(field.value) or ""
      end
    end
    table.insert(dialog.fields, field)
    dialog.values[field.name] = field.value
  end

  dialog.prev_win = api.nvim_get_current_win()
  local max_width = math.max(20, vim.o.columns - 4)
  local width = math.min(dialog.width, max_width, math.max(1, vim.o.columns - 2))
  dialog.width = width
  local visible_count = 0
  for _, field in ipairs(dialog.fields) do
    if dialog:_field_visible(field) then
      visible_count = visible_count + 1
    end
  end
  local content_height = math.min(
    math.max(1, visible_count + 2),
    math.max(1, vim.o.lines - 2)
  )
  local row = math.floor(math.max(0, vim.o.lines - (content_height + 2)) / 2)
  local col = math.floor(math.max(0, vim.o.columns - (width + 2)) / 2)
  dialog.buf = api.nvim_create_buf(false, true)
  vim.bo[dialog.buf].bufhidden = "wipe"
  vim.bo[dialog.buf].swapfile = false
  vim.bo[dialog.buf].filetype = "herdrctl-dialog"
  vim.bo[dialog.buf].modifiable = false
  local win_ok, win = pcall(api.nvim_open_win, dialog.buf, true, {
    relative = "editor",
    row = row,
    col = col,
    width = width,
    height = content_height,
    style = "minimal",
    border = "rounded",
    title = " " .. dialog.title .. " ",
    title_pos = "center",
  })
  if not win_ok then
    pcall(api.nvim_buf_delete, dialog.buf, { force = true })
    error("herdrctl: failed to open dialog: " .. tostring(win))
  end
  dialog.win = win
  vim.wo[win].wrap = true
  vim.wo[win].cursorline = true
  vim.wo[win].number = false
  vim.wo[win].relativenumber = false
  vim.wo[win].signcolumn = "no"
  vim.wo[win].foldcolumn = "0"
  vim.wo[win].winhl = "Normal:NormalFloat,FloatBorder:FloatBorder,FloatTitle:HerdrDialogTitle"

  local group = api.nvim_create_augroup("HerdrctlDialog" .. tostring(dialog.buf), { clear = true })
  dialog.augroup = group
  api.nvim_create_autocmd("InsertLeave", {
    group = group,
    buffer = dialog.buf,
    callback = function()
      if dialog.closed then
        return
      end
      if dialog.editing then
        dialog:_finish_edit(true)
      elseif dialog.picker_editing_field then
        dialog:_finish_picker_filter(true)
      end
    end,
  })

  bind_keys(dialog)
  dialog:_render()
  return dialog
end

function M.open_screen(opts)
  opts = opts or {}
  local screen = {
    closed = false,
    opts = opts,
    title = opts.title or "Herdr",
    configured_width = tonumber(opts.width) or 72,
    configured_height = tonumber(opts.height) or 20,
    width = 72,
    max_height = 18,
    lines = {},
    prev_win = api.nvim_get_current_win(),
    prev_tab = api.nvim_get_current_tabpage(),
  }
  screen.buf = api.nvim_create_buf(false, true)
  vim.bo[screen.buf].bufhidden = "wipe"
  vim.bo[screen.buf].swapfile = false
  vim.bo[screen.buf].buflisted = false
  vim.bo[screen.buf].filetype = opts.filetype or "herdrctl-dialog"
  vim.bo[screen.buf].modifiable = false
  local width = math.min(screen.configured_width, math.max(1, vim.o.columns - 2))
  local height = math.min(screen.configured_height, math.max(1, vim.o.lines - 2))
  local row = math.floor(math.max(0, vim.o.lines - (height + 2)) / 2)
  local col = math.floor(math.max(0, vim.o.columns - (width + 2)) / 2)
  local ok, win = pcall(api.nvim_open_win, screen.buf, true, {
    relative = "editor",
    row = row,
    col = col,
    width = width,
    height = height,
    style = "minimal",
    border = "rounded",
    title = " " .. tostring(screen.title) .. " ",
    title_pos = "center",
    zindex = 45,
  })
  if not ok then
    pcall(api.nvim_buf_delete, screen.buf, { force = true })
    error("herdrctl: failed to open screen: " .. tostring(win))
  end
  screen.win = win
  vim.wo[win].wrap = true
  vim.wo[win].cursorline = true
  vim.wo[win].number = false
  vim.wo[win].relativenumber = false
  vim.wo[win].signcolumn = "no"
  vim.wo[win].foldcolumn = "0"
  vim.wo[win].winhl = "Normal:NormalFloat,FloatBorder:FloatBorder,FloatTitle:HerdrDialogTitle"

  local group = api.nvim_create_augroup("HerdrctlScreen" .. tostring(screen.buf), { clear = true })
  screen.augroup = group
  api.nvim_create_autocmd("InsertLeave", {
    group = group,
    buffer = screen.buf,
    callback = function()
      if not screen.closed and type(opts.on_insert_leave) == "function" then
        pcall(opts.on_insert_leave, screen)
      end
    end,
  })

  function screen:map(mode, lhs, rhs)
    if not lhs or lhs == "" then
      return
    end
    vim.keymap.set(mode, lhs, rhs, {
      buffer = self.buf,
      silent = true,
      nowait = true,
    })
  end

  function screen:on_left_mouse(handler)
    self:map("n", "<LeftMouse>", function()
      local mouse = vim.fn.getmousepos()
      local line = type(mouse) == "table" and tonumber(mouse.line) or 1
      local col = math.max(0, ((type(mouse) == "table" and tonumber(mouse.column)) or 1) - 1)
      pcall(handler, self, line or 1, col)
    end)
  end

  function screen:render()
    if self.closed or not api.nvim_buf_is_valid(self.buf) then
      return nil
    end
    local max_width = math.max(1, vim.o.columns - 2)
    local width_now = math.min(self.configured_width, max_width)
    self.width = math.max(1, width_now)
    local max_height = math.max(1, vim.o.lines - 2)
    self.max_height = max_height
    local spec = type(self.opts.render) == "function" and self.opts.render(self) or self.spec or {}
    if type(spec) ~= "table" then
      spec = {}
    end
    local raw_lines = spec.lines or {}
    if type(raw_lines) ~= "table" then
      raw_lines = {}
    end
    local lines = {}
    local line_map = {}
    for raw_index, line in ipairs(raw_lines) do
      line_map[raw_index] = #lines + 1
      for _, part in ipairs(split_text_lines(line)) do
        table.insert(lines, part)
      end
    end
    if #lines == 0 then
      lines = { "" }
    end
    local height_now = math.min(#lines, self.configured_height, max_height)
    height_now = math.max(1, height_now)
    pcall(api.nvim_buf_set_option, self.buf, "modifiable", true)
    api.nvim_buf_set_lines(self.buf, 0, -1, false, lines)
    pcall(api.nvim_buf_set_option, self.buf, "modifiable", false)
    api.nvim_buf_clear_namespace(self.buf, ns, 0, -1)
    for _, hl in ipairs(spec.highlights or {}) do
      local raw_line = tonumber(hl.line) or 1
      local mapped_line = line_map[raw_line] or math.min(raw_line, #lines)
      local line_index = mapped_line - 1
      if line_index >= 0 and line_index < #lines then
        local line_text = lines[line_index + 1]
        if hl.line_hl_group then
          pcall(api.nvim_buf_set_extmark, self.buf, ns, line_index, 0, {
            line_hl_group = hl.line_hl_group,
          })
        end
        if hl.hl_group then
          local start_col = math.max(0, math.min(#line_text, tonumber(hl.start_col) or 0))
          local end_col = math.max(start_col, math.min(#line_text, tonumber(hl.end_col) or #line_text))
          if end_col > start_col then
            pcall(api.nvim_buf_set_extmark, self.buf, ns, line_index, start_col, {
              end_col = end_col,
              hl_group = hl.hl_group,
            })
          end
        end
      end
    end
    if api.nvim_win_is_valid(self.win) then
      local outer_width = self.width + 2
      local outer_height = height_now + 2
      local row_now = math.floor(math.max(0, vim.o.lines - outer_height) / 2)
      local col_now = math.floor(math.max(0, vim.o.columns - outer_width) / 2)
      pcall(api.nvim_win_set_config, self.win, {
        relative = "editor",
        row = row_now,
        col = col_now,
        width = self.width,
        height = height_now,
        style = "minimal",
        border = "rounded",
        title = " " .. tostring(self.title or "") .. " ",
        title_pos = "center",
        zindex = 45,
      })
      local cursor_line = tonumber(spec.cursor_line) or tonumber(self.cursor_line) or 1
      if line_map[cursor_line] then
        cursor_line = line_map[cursor_line]
      end
      cursor_line = math.max(1, math.min(#lines, cursor_line))
      local cursor_col = tonumber(spec.cursor_col) or tonumber(self.cursor_col) or 0
      cursor_col = math.max(0, math.min(#(lines[cursor_line] or ""), cursor_col))
      pcall(api.nvim_win_set_cursor, self.win, { cursor_line, cursor_col })
    end
    self.lines = lines
    self.spec = nil
    return lines
  end

  function screen:reflow()
    return self:render()
  end

  function screen:set_title(title)
    self.title = tostring(title or "Herdr")
    if not self.closed then
      self:render()
    end
  end

  function screen:close(restore)
    if self.closed then
      return
    end
    self.closed = true
    if self.augroup then
      pcall(api.nvim_del_augroup_by_id, self.augroup)
    end
    if self.win and api.nvim_win_is_valid(self.win) then
      pcall(api.nvim_win_close, self.win, true)
    end
    if self.buf and api.nvim_buf_is_valid(self.buf) then
      pcall(api.nvim_buf_delete, self.buf, { force = true })
    end
    if type(self.opts.on_close) == "function" then
      pcall(self.opts.on_close, self)
    end
    if restore ~= false and self.prev_win and api.nvim_win_is_valid(self.prev_win) then
      pcall(api.nvim_set_current_win, self.prev_win)
    end
  end

  function screen:cancel()
    if self.closed then
      return
    end
    if type(self.opts.on_cancel) == "function" then
      pcall(self.opts.on_cancel, self)
    end
    self:close()
  end

  function screen:submit()
    if self.closed then
      return false
    end
    if type(self.opts.on_submit) == "function" then
      return self.opts.on_submit(self)
    end
    return false
  end

  return screen
end

return M
