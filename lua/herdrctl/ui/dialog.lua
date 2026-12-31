local M = {}

local api = vim.api
local ns = api.nvim_create_namespace("herdrctl-dialog")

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
  for line_number, candidate in ipairs(self._line_fields or {}) do
    if candidate == field or (field.name ~= nil and candidate.name == field.name) then
      return line_number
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
  for _, field in ipairs(self.fields) do
    if self:_field_visible(field) then
      table.insert(visible_fields, field)
      table.insert(lines, self:_field_text(field))
      table.insert(line_fields, field)
    end
  end
  self.visible_fields = visible_fields
  self._line_fields = line_fields
  table.insert(lines, "")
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
  local status_start = #lines + 1
  for _, entry in ipairs(status_lines) do
    table.insert(lines, entry.text)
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

  for index, field in ipairs(visible_fields) do
    local prefix_len = #tostring(field.label) + 1
    local group = field.type == "info" and "HerdrDialogInfo" or "HerdrDialogLabel"
    api.nvim_buf_set_extmark(self.buf, ns, index - 1, 0, {
      end_col = math.min(prefix_len, #lines[index]),
      hl_group = group,
    })
  end
  for offset, entry in ipairs(status_lines) do
    local line_index = status_start + offset - 2
    api.nvim_buf_set_extmark(self.buf, ns, line_index, 0, {
      end_col = #entry.text,
      hl_group = entry.group,
    })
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
      local total = #visible_fields + 1
      local active = math.min(math.max(1, self.active), total)
      self.active = active
      if active <= #visible_fields then
        api.nvim_win_set_cursor(self.win, { active, 0 })
      else
        local span = self.action_spans[1]
        api.nvim_win_set_cursor(self.win, { action_line_number, span and span.start_col or 0 })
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
  return (self._line_fields or {})[line_number]
end

function Dialog:_action_for_col(line_number, col)
  if line_number ~= #(self.visible_fields or {}) + 2 then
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
  self.active = line_number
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
  field.value = field.options[next_index].value
  self.values[field.name] = field.value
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
  self.active = line_number
  if field.type == "select" then
    self:_cycle_select(field)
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
    field.value = matched
    self.values[field.name] = matched
  else
    field.value = value ~= nil and tostring(value) or ""
    self.values[field.name] = field.value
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
  if self.closed or self.submitting then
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
  map("n", "j", function() dialog:move(1) end)
  map("n", "k", function() dialog:move(-1) end)
  map("n", "<Down>", function() dialog:move(1) end)
  map("n", "<Up>", function() dialog:move(-1) end)
  map("n", "<Tab>", function() dialog:move(1) end)
  map("n", "<S-Tab>", function() dialog:move(-1) end)
  map("n", "<CR>", function() dialog:_activate() end)
  map("n", "e", function() dialog:_activate() end)
  map("n", "s", function() dialog:submit() end)
  map("n", "<C-s>", function() dialog:submit() end)
  map("n", "q", function() dialog:cancel() end)
  map("n", "<Esc>", function() dialog:cancel() end)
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
      options = {},
      value = spec.value,
    }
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
      if dialog.editing and not dialog.closed then
        dialog:_finish_edit(true)
      end
    end,
  })

  bind_keys(dialog)
  dialog:_render()
  return dialog
end

return M
