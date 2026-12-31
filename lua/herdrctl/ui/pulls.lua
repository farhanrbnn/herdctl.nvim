local backend = require("herdrctl.ui.backend")
local model = require("herdrctl.ui.model")
local dialog = require("herdrctl.ui.dialog")

local M = {}

local function workspace()
  return require("herdrctl.ui.workspace")
end

local function append_error(lines, err)
  err = backend.normalize_error(err) or { kind = "error", message = "Unknown error" }
  table.insert(lines, string.format("Error [%s]: %s", tostring(err.kind or "error"), tostring(err.message or "")))
  if type(err.hint) == "string" and err.hint ~= "" then
    table.insert(lines, "Hint: " .. err.hint)
  end
  local interactive = type(err.interactive) == "table" and err.interactive or {}
  local run = err.interactive_command
  if (type(run) ~= "string" or run == "") and type(interactive.command) == "string" then
    run = interactive.command
  end
  if type(run) == "string" and run ~= "" then
    table.insert(lines, "Run: " .. run)
  end
end

local function checks_summary(checks)
  if #checks == 0 then
    return "none reported"
  end
  local counts = {}
  for _, check in ipairs(checks) do
    local key = check.conclusion ~= "" and check.conclusion or (check.status ~= "" and check.status or "unknown")
    counts[key] = (counts[key] or 0) + 1
  end
  local parts = {}
  for name, count in pairs(counts) do
    table.insert(parts, tostring(name) .. " " .. tostring(count))
  end
  table.sort(parts)
  return tostring(#checks) .. " (" .. table.concat(parts, " · ") .. ")"
end

function M.open(ws, project, opts)
  opts = opts or {}
  local state = {
    project_id = model.input_id(project),
    machine_id = ws.selected_machine_id,
    mode = "list",
    pulls = {},
    selected = 1,
    selected_id = nil,
    loading = true,
    error = nil,
    detail = nil,
    detail_loading = false,
    detail_error = nil,
    detail_token = 0,
    list_token = 0,
    row_lines = {},
    preferred_number = nil,
  }
  local screen
  local render_view
  local refresh_list
  local request_detail
  local open_selected
  local move_selection
  local handle_escape
  local handle_refresh

  local function is_current()
    if screen == nil or screen.closed then
      return false
    end
    local wsmod = workspace()
    local current = wsmod.get_state()
    if current ~= ws or not ws.open or not current.open or current.dialog ~= screen then
      return false
    end
    if tostring(ws.selected_project_id or "") ~= tostring(state.project_id) then
      return false
    end
    if tostring(ws.selected_machine_id or "") ~= tostring(state.machine_id or "") then
      return false
    end
    return true
  end

  refresh_list = function()
    state.list_token = state.list_token + 1
    local token = state.list_token
    local previous = state.pulls[state.selected]
    state.preferred_number = previous and previous.number or state.preferred_number
    state.mode = "list"
    state.loading = true
    state.error = nil
    state.detail = nil
    state.detail_loading = false
    state.detail_error = nil
    if not screen.closed then
      screen:render()
    end
    backend.call("pulls", "list", { project_id = state.project_id }, function(err, result)
      if token ~= state.list_token or not is_current() then
        return
      end
      state.loading = false
      if err then
        local normalized = backend.normalize_error(err) or { kind = "error", message = "Unknown error" }
        state.error = normalized
        state.pulls = {}
        state.selected = 1
        state.selected_id = nil
        workspace().report_error(ws, normalized, "pulls.list")
        if is_current() then
          screen:render()
        end
        return
      end
      state.pulls = model.pulls_list(result, state.project_id)
      state.error = nil
      local selected = 1
      if state.preferred_number ~= nil then
        for index, pull in ipairs(state.pulls) do
          if tostring(pull.number) == tostring(state.preferred_number) then
            selected = index
            break
          end
        end
      end
      if selected > #state.pulls then
        selected = math.max(1, #state.pulls)
      end
      state.selected = selected
      state.selected_id = state.pulls[selected] and state.pulls[selected].number or nil
      local wsmod = workspace()
      if type(wsmod.clear_error) == "function" then
        wsmod.clear_error(ws, "pulls.list", "PRs ready")
      end
      if is_current() then
        screen:render()
      end
    end)
  end

  request_detail = function(number)
    state.mode = "detail"
    state.selected_id = number
    state.preferred_number = number
    state.detail = nil
    state.detail_loading = true
    state.detail_error = nil
    state.detail_token = state.detail_token + 1
    local token = state.detail_token
    if not screen.closed then
      screen:render()
    end
    backend.call("pulls", "get", {
      project_id = state.project_id,
      number = number,
    }, function(err, result)
      if token ~= state.detail_token or not is_current() or state.mode ~= "detail"
          or tostring(state.selected_id) ~= tostring(number) then
        return
      end
      state.detail_loading = false
      if err then
        local normalized = backend.normalize_error(err) or { kind = "error", message = "Unknown error" }
        state.detail_error = normalized
        workspace().report_error(ws, normalized, "pulls.get")
        if is_current() then
          screen:render()
        end
        return
      end
      local raw = type(result) == "table" and result.pull or nil
      if type(raw) ~= "table" then
        raw = type(result) == "table" and result or nil
      end
      state.detail = model.pull(raw or { number = number }, nil, state.project_id)
      local wsmod = workspace()
      if type(wsmod.clear_error) == "function" then
        wsmod.clear_error(ws, "pulls.get", "PR loaded")
      end
      if is_current() then
        screen:render()
      end
    end)
  end

  open_selected = function()
    if state.mode ~= "list" or state.loading or state.error then
      return
    end
    local pull = state.pulls[state.selected]
    if not pull then
      return
    end
    request_detail(pull.number)
  end

  move_selection = function(delta)
    if state.mode ~= "list" or state.loading or state.error or #state.pulls == 0 then
      return
    end
    state.selected = math.max(1, math.min(#state.pulls, state.selected + delta))
    local pull = state.pulls[state.selected]
    state.selected_id = pull and pull.number or nil
    state.preferred_number = state.selected_id
    screen:render()
  end

  handle_escape = function()
    if state.mode == "detail" then
      if state.detail_loading then
        state.detail_token = state.detail_token + 1
      end
      state.mode = "list"
      state.detail = nil
      state.detail_loading = false
      state.detail_error = nil
      screen:render()
    else
      screen:close()
    end
  end

  handle_refresh = function()
    if state.mode == "detail" then
      local number = state.detail and state.detail.number or state.selected_id
      if number ~= nil then
        request_detail(number)
      end
    else
      refresh_list()
    end
  end

  render_view = function()
    local width = math.max(20, screen.width or 78)
    local lines = {}
    local highlights = {}
    local cursor_line = 1
    state.row_lines = {}
    local function add(text)
      table.insert(lines, text)
      return #lines
    end
    local function clip(text)
      return model.clip_text(text, width)
    end
    local machine = model.find_by_id(ws.machines or {}, state.machine_id)
    add(clip("Project: " .. tostring(project.name) .. " · Machine: "
      .. model.machine_label(machine, state.machine_id)))

    if state.mode == "list" then
      if state.loading then
        add("")
        add("Loading pull requests...")
        add("")
        add(clip("Esc/q close"))
      elseif state.error then
        add("")
        append_error(lines, state.error)
        add("")
        add(clip("r retry · Esc/q close"))
      elseif #state.pulls == 0 then
        add("")
        add("No pull requests.")
        add("")
        add(clip("Read-only GitHub view · r refresh · Esc/q close"))
      else
        add("")
        add(clip(string.format("Pull requests: %d (read-only)", #state.pulls)))
        add("")
        for index, pull in ipairs(state.pulls) do
          local marker = index == state.selected and "▸ " or "  "
          local parts = {}
          if pull.is_worker then
            local tag = "[worker]"
            if pull.worker ~= nil and pull.worker ~= "" and pull.worker ~= "worker" then
              tag = tag .. " " .. tostring(pull.worker)
            end
            table.insert(parts, tag)
            if pull.assignment ~= "" then
              table.insert(parts, pull.assignment)
            end
          end
          local prefix = marker .. "#" .. tostring(pull.number_text) .. " " .. pull.title
          if #parts > 0 then
            prefix = prefix .. " · " .. table.concat(parts, " · ")
          end
          if pull.state ~= "" then
            prefix = prefix .. " · " .. pull.state
          end
          if pull.isDraft then
            prefix = prefix .. " · draft"
          end
          if pull.headRefName ~= "" or pull.baseRefName ~= "" then
            prefix = prefix .. " · " .. pull.headRefName .. " → " .. pull.baseRefName
          end
          local line_number = add(clip(prefix))
          state.row_lines[line_number] = index
          if index == state.selected then
            cursor_line = line_number
            table.insert(highlights, { line = line_number, line_hl_group = "Visual" })
          end
        end
        add("")
        add(clip("j/k select · Enter details · r refresh · Esc/q close"))
      end
    elseif state.mode == "detail" then
      if state.detail_loading then
        add("")
        add("Loading pull request #" .. tostring(state.selected_id) .. "...")
        add("")
        add(clip("Esc/q back"))
      elseif state.detail_error then
        add("")
        append_error(lines, state.detail_error)
        add("")
        add(clip("r retry · Esc/q back"))
      elseif state.detail then
        local pull = state.detail
        cursor_line = add(clip("#" .. tostring(pull.number_text) .. " " .. pull.title))
        add("URL: " .. (pull.url ~= "" and pull.url or "(none)"))
        add(clip("State: " .. (pull.state ~= "" and pull.state or "(unknown)")
          .. " · Draft: " .. (pull.isDraft and "yes" or "no")
          .. " · Review: " .. (pull.reviewDecision ~= "" and pull.reviewDecision or "(none)")))
        add(clip("Author: " .. (pull.author ~= "" and pull.author or "(unknown)")))
        add(clip("Branches: " .. (pull.headRefName ~= "" and pull.headRefName or "(unknown)")
          .. " → " .. (pull.baseRefName ~= "" and pull.baseRefName or "(unknown)")))
        if pull.is_worker then
          local worker_text = "yes"
          if pull.worker ~= nil and pull.worker ~= "" then
            worker_text = tostring(pull.worker)
          end
          local suffix = pull.assignment ~= "" and (" · Assignment: " .. pull.assignment) or ""
          add(clip("Worker: " .. worker_text .. suffix))
        else
          add("Worker: no")
        end
        add(clip("Checks: " .. checks_summary(pull.checks)))
        for _, check in ipairs(pull.checks) do
          local details = {}
          if check.status ~= "" then
            table.insert(details, check.status)
          end
          if check.conclusion ~= "" then
            table.insert(details, check.conclusion)
          end
          local suffix = #details > 0 and (" — " .. table.concat(details, " / ")) or ""
          add(clip("  - " .. check.name .. suffix))
        end
        add("")
        add("Description:")
        if pull.body ~= "" then
          for _, wrapped in ipairs(model.wrap_text(pull.body, width, "  ")) do
            add(wrapped)
          end
        else
          add("  (none)")
        end
        add("")
        add(clip("Read-only GitHub view · r refresh · Esc/q back"))
      end
    end
    return {
      lines = lines,
      highlights = highlights,
      cursor_line = cursor_line,
    }
  end

  screen = dialog.open_screen({
    title = "PRs - " .. tostring(project.name),
    width = 78,
    height = 24,
    filetype = "herdrctl-pulls",
    render = function()
      return render_view()
    end,
    on_close = function()
      if ws.dialog == screen then
        ws.dialog = nil
      end
      if type(opts.on_close) == "function" then
        opts.on_close(screen)
      end
    end,
  })
  screen.feature = "pulls"
  screen.pulls = state
  screen.state = state

  screen:map("n", "j", function()
    move_selection(1)
  end)
  screen:map("n", "k", function()
    move_selection(-1)
  end)
  screen:map("n", "<Down>", function()
    move_selection(1)
  end)
  screen:map("n", "<Up>", function()
    move_selection(-1)
  end)
  screen:map("n", "<CR>", function()
    if state.mode == "list" then
      open_selected()
    end
  end)
  screen:map("n", "r", handle_refresh)
  screen:map("n", "q", handle_escape)
  screen:map("n", "<Esc>", handle_escape)
  screen:on_left_mouse(function(scr, line)
    if state.mode ~= "list" then
      return
    end
    local index = state.row_lines[line]
    if index then
      state.selected = index
      local pull = state.pulls[index]
      state.selected_id = pull and pull.number or nil
      state.preferred_number = state.selected_id
      scr:render()
    end
  end)

  screen.start = function()
    refresh_list()
  end
  screen.reload = function()
    handle_refresh()
  end

  if opts.defer_start ~= true then
    screen.start()
  end
  return screen
end

return M
