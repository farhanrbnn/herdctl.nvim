local api = vim.api
local model = require("herdrctl.ui.model")

local M = {}

local ns = api.nvim_create_namespace("herdrctl-actions")

local Menu = {}
Menu.__index = Menu

local function workspace()
  return require("herdrctl.ui.workspace")
end

local function menu_context(ws)
  local project = model.find_by_id(ws.projects or {}, ws.selected_project_id)
  local machine = model.find_by_id(ws.machines or {}, ws.selected_machine_id)
  local project_name = model.project_context_name(project, ws.unregistered_path) or "No project"
  local machine_name = model.machine_label(machine, ws.selected_machine_id)
  return project, machine, project_name, machine_name
end

local function machine_matches(session_machine, selected_machine, input_machine)
  if session_machine == nil or session_machine == "" then
    return true
  end
  local wanted = tostring(session_machine)
  if selected_machine then
    if wanted == tostring(selected_machine.id) or wanted == tostring(selected_machine.raw_id)
        or wanted == tostring(selected_machine.label) then
      return true
    end
  end
  return input_machine ~= nil and wanted == tostring(input_machine)
end

function Menu:_session_items(ws, machine)
  local items = {}
  local machine_input = self.session_machine_id
  for _, session in ipairs(self.session_items or {}) do
    if machine_matches(session.machine_id, machine, machine_input) then
      local label = tostring(session.title or session.id)
      if session.kind and session.kind ~= "" and session.kind ~= "session" then
        label = label .. " · " .. tostring(session.kind)
      end
      if session.status and session.status ~= "" and session.status ~= "unknown" then
        label = label .. " · " .. tostring(session.status)
      end
      local attached = false
      for _, tab in ipairs(ws.terminals or {}) do
        if tab.session_id and tostring(tab.session_id) == tostring(session.id)
            and machine_matches(tab.machine_id, machine, machine_input) then
          attached = true
          break
        end
      end
      if attached then
        label = label .. " (attached)"
      end
      table.insert(items, {
        label = label,
        action = function(menu)
          menu:run_external(function()
            workspace().open_session_tab(session, { focus = true, insert = true })
          end)
        end,
      })
    end
  end
  return items
end

function Menu:_compute()
  local ws = self.ws
  local project, machine, project_name, machine_name = menu_context(ws)
  if self.view == "project" then
    local items = {}
    for _, item in ipairs(ws.projects or {}) do
      if not machine or model.project_belongs_to_machine(item, machine) then
        local label = item.name
        if item.id == ws.selected_project_id then
          label = label .. " (current)"
        end
        table.insert(items, {
          label = label,
          value = item.id,
          action = function(menu)
            menu:run_external(function()
              if item.id ~= ws.selected_project_id then
                workspace().select_project(item.id)
              end
            end)
          end,
        })
      end
    end
    if #items == 0 then
      items = { { label = string.format("(no projects on %s)", machine_name), disabled = true } }
    end
    return string.format("Switch project - %s", machine_name), items
  end
  if self.view == "machine" then
    local items = {}
    for _, item in ipairs(ws.machines or {}) do
      local label = model.machine_label(item)
      if item.kind and item.kind ~= "" then
        label = label .. " · " .. tostring(item.kind)
      end
      if item.status and item.status ~= "" and item.status ~= "unknown" then
        label = label .. " · " .. tostring(item.status)
      end
      if item.id == ws.selected_machine_id then
        label = label .. " (current)"
      end
      table.insert(items, {
        label = label,
        value = item.id,
        action = function(menu)
          menu:run_external(function()
            if item.id ~= ws.selected_machine_id then
              workspace().select_machine(item.id)
            end
          end)
        end,
      })
    end
    if #items == 0 then
      items = { { label = "(no machines)", disabled = true } }
    end
    return "Switch machine", items
  end
  if self.view == "session" then
    local items = {}
    if self.session_loading then
      items = { { label = "Loading sessions...", disabled = true } }
    elseif self.session_error then
      local message = self.session_error.message or self.session_error.kind or "unknown error"
      items = { { label = "Sessions unavailable: " .. tostring(message), disabled = true } }
    else
      items = self:_session_items(ws, machine)
      if #items == 0 then
        local raw = machine and machine.raw or {}
        local state = raw.state or raw.status or (machine and machine.status) or ""
        local why = raw.why
        if (why == nil or why == "") and type(raw.interactive) == "table" then
          why = raw.interactive.description or raw.interactive.command
        end
        local suffix = ""
        if type(state) == "string" and state ~= "" and state ~= "connected"
            and state ~= "online" and state ~= "unknown" then
          suffix = " - " .. machine_name .. " " .. state
          if type(why) == "string" and why ~= "" then
            suffix = suffix .. ": " .. why
          end
        elseif type(why) == "string" and why ~= "" then
          suffix = " - " .. machine_name .. ": " .. why
        end
        items = { { label = "(no sessions on " .. machine_name .. suffix .. ")", disabled = true } }
      end
    end
    return string.format("Attach session - %s", machine_name), items
  end
  local items = {
    {
      label = "Switch project...",
      hint = "›",
      action = function(menu)
        menu:show_view("project")
      end,
    },
    {
      label = "Switch machine...",
      hint = "›",
      action = function(menu)
        menu:show_view("machine")
      end,
    },
    {
      label = "Register project...",
      hint = "a",
      action = function(menu)
        menu:run_external(function()
          workspace().open_project_dialog()
        end)
      end,
    },
    {
      label = "Add machine...",
      hint = "A",
      action = function(menu)
        menu:run_external(function()
          workspace().open_machine_dialog()
        end)
      end,
    },
    {
      label = "Manager setup...",
      hint = "m",
      action = function(menu)
        menu:run_external(function()
          workspace().open_manager_dialog()
        end)
      end,
    },
    {
      label = "Attach session...",
      hint = "›",
      action = function(menu)
        menu:show_view("session")
      end,
    },
    {
      label = "Open shell",
      hint = "t",
      action = function(menu)
        menu:run_external(function()
          workspace().new_shell_tab()
        end)
      end,
    },
    {
      label = "Status details",
      action = function(menu)
        menu:run_external(function()
          workspace().open_status_details()
        end)
      end,
    },
    {
      label = "Help",
      hint = "?",
      action = function(menu)
        menu:run_external(function()
          workspace().open_help_dialog()
        end)
      end,
    },
    {
      label = "Copy worker workflow",
      disabled = project == nil,
      action = function(menu)
        if not project then
          return
        end
        menu:run_external(function()
          workspace().copy_worker_workflow()
        end)
      end,
    },
    {
      label = project and model.inbox_summary_label(ws.inbox, ws.selected_project_id) or "Inbox",
      disabled = project == nil,
      action = function(menu)
        if not project then
          return
        end
        menu:run_external(function()
          workspace().open_inbox()
        end)
      end,
    },
    {
      label = "Dashboard",
      disabled = project == nil,
      action = function(menu)
        if not project then
          return
        end
        menu:run_external(function()
          workspace().open_dashboard()
        end)
      end,
    },
    {
      label = "PRs",
      disabled = project == nil,
      action = function(menu)
        if not project then
          return
        end
        menu:run_external(function()
          workspace().open_pulls()
        end)
      end,
    },
  }
  return string.format("Actions - %s on %s", project_name, machine_name), items
end

function Menu:_choose_active(items, previous, reset)
  local selectable = {}
  for index, item in ipairs(items) do
    if not item.disabled then
      table.insert(selectable, index)
    end
  end
  if #selectable == 0 then
    self.active = 0
    self.selectable = selectable
    return
  end
  if reset and self._preferred_value ~= nil then
    for _, index in ipairs(selectable) do
      if items[index].value ~= nil and tostring(items[index].value) == tostring(self._preferred_value) then
        self.active = index
        self.selectable = selectable
        return
      end
    end
  end
  if not reset and previous and previous > 0 then
    for _, index in ipairs(selectable) do
      if index == previous then
        self.active = previous
        self.selectable = selectable
        return
      end
    end
  end
  self.active = selectable[1]
  self.selectable = selectable
end

function Menu:_line_for(item, active, width)
  if item.disabled then
    return "  " .. model.clip_text(item.label, math.max(0, width - 2))
  end
  local marker = active and "▸ " or "  "
  local hint = item.hint or ""
  local hint_width = hint ~= "" and model.display_width(hint) or 0
  local available = width - 2 - (hint_width > 0 and (hint_width + 1) or 0)
  local label = model.clip_text(item.label, math.max(0, available))
  local line = marker .. label
  if hint_width > 0 then
    local pad = math.max(1, width - model.display_width(line) - hint_width)
    line = line .. string.rep(" ", pad) .. hint
  end
  return model.clip_text(line, width)
end

function Menu:render()
  if self.closed then
    return
  end
  local previous_active = self.active
  local title, items = self:_compute()
  self.title = title
  self.items = items
  self:_choose_active(items, previous_active, self._reset_active)
  self._reset_active = false
  self._preferred_value = nil

  local width = math.max(24, model.display_width(title) + 2)
  for _, item in ipairs(items) do
    local item_width = 2 + model.display_width(item.label)
    if not item.disabled and item.hint and item.hint ~= "" then
      item_width = item_width + 1 + model.display_width(item.hint)
    end
    width = math.max(width, item_width)
  end
  width = math.min(width, math.max(12, vim.o.columns - 4))
  local lines = {}
  for index, item in ipairs(items) do
    table.insert(lines, self:_line_for(item, index == self.active, width))
  end
  if #lines == 0 then
    lines = { "" }
  end

  if not self.buf or not api.nvim_buf_is_valid(self.buf) then
    return
  end
  pcall(api.nvim_buf_set_option, self.buf, "modifiable", true)
  api.nvim_buf_set_lines(self.buf, 0, -1, false, lines)
  pcall(api.nvim_buf_set_option, self.buf, "modifiable", false)
  api.nvim_buf_clear_namespace(self.buf, ns, 0, -1)
  if self.active > 0 and lines[self.active] then
    pcall(api.nvim_buf_set_extmark, self.buf, ns, self.active - 1, 0, {
      line_hl_group = "PmenuSel",
    })
  end

  local title_text = model.clip_text(title, math.max(4, width - 2))
  local height = math.min(#lines, math.max(1, vim.o.lines - 4))
  local row = math.max(1, math.floor((vim.o.lines - height) / 2) - 1)
  local col = math.max(0, math.floor((vim.o.columns - width) / 2))
  if self.win and api.nvim_win_is_valid(self.win) then
    pcall(api.nvim_win_set_config, self.win, {
      relative = "editor",
      row = row,
      col = col,
      width = width,
      height = height,
      title = " " .. title_text .. " ",
      title_pos = "center",
    })
    if api.nvim_get_current_win() == self.win and self.active > 0 then
      pcall(api.nvim_win_set_cursor, self.win, { self.active, 0 })
    end
  end
  self.width = width
  self.lines = lines
end

function Menu:reset_active()
  self._reset_active = true
end

function Menu:show_view(view)
  self.view = view
  self.session_loading = false
  self.session_error = nil
  self.session_items = {}
  self.session_machine_id = nil
  self.first_machine_id = nil
  self:reset_active()
  if view == "session" then
    local ws = self.ws
    local machine = model.find_by_id(ws.machines or {}, ws.selected_machine_id)
    self.session_machine_id = machine and model.input_id(machine) or ws.selected_machine_id
    self.session_loading = true
    self:render()
    workspace().fetch_sessions(function(err, sessions)
      if self.closed or self.view ~= "session" then
        return
      end
      local current = workspace().get_state()
      if current ~= self.ws or not current or not current.open then
        return
      end
      local current_machine = model.find_by_id(current.machines or {}, current.selected_machine_id)
      local current_input = current_machine and model.input_id(current_machine) or current.selected_machine_id
      if tostring(current_input) ~= tostring(self.session_machine_id) then
        return
      end
      self.session_loading = false
      if err then
        self.session_error = err
        self.session_items = {}
      else
        self.session_items = sessions or {}
      end
      self:reset_active()
      self:render()
    end)
    return
  end
  if view == "project" then
    self._preferred_value = self.ws.selected_project_id
  elseif view == "machine" then
    self._preferred_value = self.ws.selected_machine_id
  end
  self:render()
end

function Menu:move(delta)
  if self.closed then
    return
  end
  local count = #(self.selectable or {})
  if count == 0 then
    return
  end
  local position = 1
  for index, item_index in ipairs(self.selectable) do
    if item_index == self.active then
      position = index
      break
    end
  end
  position = math.max(1, math.min(count, position + delta))
  self.active = self.selectable[position]
  self:render()
end

function Menu:activate()
  if self.closed or not self.active or self.active == 0 then
    return false
  end
  local item = (self.items or {})[self.active]
  if not item or item.disabled or not item.action then
    return false
  end
  item.action(self)
  return true
end

function Menu:run_external(fn)
  if self.closed then
    return
  end
  self:close()
  fn()
end

function Menu:close(restore)
  if self.closed then
    return
  end
  self.closed = true
  local ws = self.ws
  if ws and ws.actions_menu == self then
    ws.actions_menu = nil
  end
  if self.win and api.nvim_win_is_valid(self.win) then
    pcall(api.nvim_win_close, self.win, true)
  end
  if self.buf and api.nvim_buf_is_valid(self.buf) then
    pcall(api.nvim_buf_delete, self.buf, { force = true })
  end
  if restore ~= false and self.prev_win and api.nvim_win_is_valid(self.prev_win) then
    pcall(api.nvim_set_current_win, self.prev_win)
  end
end

local function bind_keys(menu)
  local opts = { buffer = menu.buf, silent = true, nowait = true }
  local function map(lhs, fn)
    vim.keymap.set("n", lhs, fn, opts)
  end
  map("j", function()
    menu:move(1)
  end)
  map("k", function()
    menu:move(-1)
  end)
  map("<Down>", function()
    menu:move(1)
  end)
  map("<Up>", function()
    menu:move(-1)
  end)
  map("<CR>", function()
    menu:activate()
  end)
  map("<Esc>", function()
    menu:close()
  end)
  map("q", function()
    menu:close()
  end)
end

function M.open(ws)
  if not ws or not ws.open then
    return nil
  end
  if ws.actions_menu and not ws.actions_menu.closed then
    ws.actions_menu:close(false)
  end
  local menu = setmetatable({
    ws = ws,
    view = "root",
    active = 0,
    selectable = {},
    items = {},
    lines = {},
    session_items = {},
    closed = false,
    prev_win = api.nvim_get_current_win(),
    prev_tab = api.nvim_get_current_tabpage(),
  }, Menu)
  menu.buf = api.nvim_create_buf(false, true)
  vim.bo[menu.buf].bufhidden = "wipe"
  vim.bo[menu.buf].swapfile = false
  vim.bo[menu.buf].buflisted = false
  vim.bo[menu.buf].filetype = "herdrctl-actions"
  vim.bo[menu.buf].modifiable = false
  local ok, win = pcall(api.nvim_open_win, menu.buf, true, {
    relative = "editor",
    row = 1,
    col = 1,
    width = 30,
    height = 1,
    style = "minimal",
    border = "rounded",
    title = " Actions ",
    title_pos = "center",
    zindex = 50,
  })
  if not ok then
    pcall(api.nvim_buf_delete, menu.buf, { force = true })
    return nil
  end
  menu.win = win
  vim.wo[win].wrap = false
  vim.wo[win].number = false
  vim.wo[win].relativenumber = false
  vim.wo[win].signcolumn = "no"
  vim.wo[win].foldcolumn = "0"
  vim.wo[win].cursorline = false
  vim.wo[win].winhl = "Normal:NormalFloat,FloatBorder:FloatBorder,FloatTitle:Title,CursorLine:PmenuSel"
  ws.actions_menu = menu
  bind_keys(menu)
  menu:render()
  return menu
end

function M.close(ws, opts)
  opts = opts or {}
  local menu = (ws and ws.actions_menu) or nil
  if menu and not menu.closed then
    menu:close(opts.restore)
  end
end

function M.is_open(ws)
  return ws ~= nil and ws.actions_menu ~= nil and not ws.actions_menu.closed
end

function M.refresh(ws)
  if M.is_open(ws) then
    ws.actions_menu:render()
  end
end

function M.get(ws)
  return ws and ws.actions_menu or nil
end

return M
