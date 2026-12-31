local api = vim.api
local backend = require("herdrctl.ui.backend")
local model = require("herdrctl.ui.model")
local dialog = require("herdrctl.ui.dialog")

local M = {}

local function workspace()
  return require("herdrctl.ui.workspace")
end

local function trim(value)
  return (tostring(value or ""):gsub("^%s+", ""):gsub("%s+$", ""))
end

local function contains(list, value)
  for _, item in ipairs(list or {}) do
    if item == value then
      return true
    end
  end
  return false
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

local function delivery_outcome(err, result, fallback_decision)
  local payload = nil
  if type(err) == "table" then
    payload = err
  elseif type(result) == "table" then
    payload = result
  end
  local has_error = err ~= nil
  local kind = payload and tostring(payload.kind or ""):lower() or ""
  local message = payload and tostring(payload.message or "") or ""
  local message_lower = message:lower()
  local sent = nil
  local delivered = nil
  local uncertain_flag = nil
  if payload ~= nil then
    sent = payload.sent
    delivered = payload.delivered
    uncertain_flag = payload.uncertain
  end
  local delivery = payload and tostring(payload.delivery or payload.send_status or ""):lower() or ""
  local decision = payload and payload.decision or nil
  if type(decision) ~= "string" or decision == "" then
    decision = fallback_decision
  end
  local already = payload ~= nil and (
    payload.duplicate == true or payload.already_delivered == true
    or payload.alreadyDelivered == true or payload.already_recorded == true
    or payload.already_decided == true or payload.already_processed == true
    or payload.already_handled == true or payload.redelivered == true
    or payload.idempotent == true or payload.duplicate_decision == true
    or payload.existing_decision ~= nil
  )
  if not already and message ~= "" then
    for _, phrase in ipairs({
      "already delivered",
      "already recorded",
      "already sent",
      "already decided",
      "already processed",
      "already handled",
      "duplicate",
    }) do
      if message_lower:find(phrase, 1, true) then
        already = true
        break
      end
    end
  end
  local persistence_failed = payload ~= nil and (
    payload.persistence_failed == true
    or payload.persistenceFailed == true
    or payload.persisted == false
    or payload.state_persisted == false
    or payload.statePersisted == false
    or payload.persistence_error ~= nil
    or message_lower:find("persist", 1, true) ~= nil
    or message_lower:find("could not save", 1, true) ~= nil
    or message_lower:find("failed to save", 1, true) ~= nil
    or message_lower:find("could not write", 1, true) ~= nil
    or message_lower:find("failed to write", 1, true) ~= nil
    or kind == "state_error"
  )
  if kind == "state_error" and payload ~= nil then
    local explicit_flag = payload.persistence_failed ~= nil or payload.persistenceFailed ~= nil
      or payload.persisted ~= nil or payload.state_persisted ~= nil or payload.statePersisted ~= nil
    local explicit_failed = payload.persistence_failed == true or payload.persistenceFailed == true
      or payload.persisted == false or payload.state_persisted == false
      or payload.statePersisted == false
    local msg_mentions = message_lower:find("persist", 1, true) ~= nil
      or message_lower:find("save", 1, true) ~= nil
      or message_lower:find("write", 1, true) ~= nil
    if explicit_flag then
      persistence_failed = explicit_failed or msg_mentions
    elseif msg_mentions then
      persistence_failed = true
    elseif already then
      persistence_failed = false
    else
      persistence_failed = true
    end
  end
  local uncertain = false
  if uncertain_flag == true or delivery == "uncertain" or delivery == "unknown"
      or delivery == "unconfirmed" or kind == "uncertain_delivery"
      or kind:find("uncertain", 1, true) or kind:find("unconfirmed", 1, true)
      or kind:find("not_confirmed", 1, true) then
    uncertain = true
  elseif sent ~= false and (kind == "timeout" or kind == "send_timeout" or kind == "hc_timeout") then
    uncertain = true
  end
  local is_delivered = false
  if delivered == true then
    is_delivered = true
  elseif delivered == false then
    is_delivered = false
  elseif sent == true and uncertain_flag ~= true and delivery ~= "uncertain"
      and delivery ~= "unknown" and delivery ~= "unconfirmed"
      and kind ~= "uncertain_delivery" then
    is_delivered = true
  end
  if uncertain_flag == true and delivered ~= true then
    is_delivered = false
  end
  local definitive_failure = false
  if not is_delivered and not uncertain then
    if (sent == false or delivered == false) and uncertain_flag ~= true then
      definitive_failure = true
    elseif has_error and (kind == "send_failed" or kind == "not_sent" or kind == "validation"
        or kind == "stale" or kind == "mismatch" or kind == "duplicate_decision"
        or kind == "blocked" or kind == "invalid_action") then
      definitive_failure = true
    end
  end
  local outcome
  local unknown = false
  if is_delivered then
    outcome = "delivered"
  elseif uncertain then
    outcome = "uncertain"
  elseif definitive_failure then
    outcome = "failed"
  else
    outcome = "uncertain"
    unknown = true
  end
  return {
    outcome = outcome,
    already = already,
    persistence_failed = persistence_failed,
    decision = decision,
    unknown = unknown,
    kind = kind,
    message = message,
  }
end

function M.open(ws, project, opts)
  opts = opts or {}
  local state = {
    project_id = model.input_id(project),
    machine_id = ws.selected_machine_id,
    mode = "list",
    messages = {},
    unread_count = 0,
    urgent_count = 0,
    selected = 1,
    selected_id = nil,
    loading = true,
    error = nil,
    detail = nil,
    detail_loading = false,
    detail_error = nil,
    detail_token = 0,
    list_token = 0,
    response_token = 0,
    action = nil,
    note = "",
    note_line = nil,
    note_prefix = "Note (optional): ",
    compose_error = nil,
    preview_snapshot = nil,
    preview_wire = nil,
    respond_error = nil,
    respond_blocked = false,
    blocked_after_error = false,
    send_error_class = nil,
    send_error_unknown = false,
    uncertain_sends = {},
    delivered_sends = {},
    submitting = false,
    editing = false,
  }
  local screen
  local refresh_list
  local request_detail
  local open_detail
  local start_action
  local preview_action
  local confirm_send
  local commit_note
  local start_note_edit
  local back_to_list
  local render_view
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

  local function sync_summary()
    local wsmod = workspace()
    if type(wsmod.update_inbox_summary) == "function" then
      wsmod.update_inbox_summary(ws, state.project_id, {
        messages = state.messages,
        unread_count = state.unread_count,
        urgent_count = state.urgent_count,
      }, true)
    end
  end

  local function selected_message()
    return state.messages[state.selected]
  end

  local function find_message(id)
    for _, message in ipairs(state.messages) do
      if message.id == id then
        return message
      end
    end
    return nil
  end

  back_to_list = function()
    state.mode = "list"
    state.detail = nil
    state.detail_loading = false
    state.detail_error = nil
    state.compose_error = nil
    state.respond_error = nil
    state.editing = false
    if not screen.closed then
      screen:render()
    end
  end

  refresh_list = function()
    state.list_token = state.list_token + 1
    local token = state.list_token
    local previous = state.messages[state.selected]
    state.preferred_id = previous and previous.id or state.selected_id
    state.mode = "list"
    state.loading = true
    state.error = nil
    state.detail = nil
    state.detail_loading = false
    state.detail_error = nil
    state.compose_error = nil
    state.respond_error = nil
    state.respond_blocked = false
    state.blocked_after_error = false
    state.editing = false
    if not screen.closed then
      screen:render()
    end
    backend.call("inbox", "list", { project_id = state.project_id }, function(err, result)
      if token ~= state.list_token or not is_current() then
        return
      end
      state.loading = false
      if err then
        local normalized = backend.normalize_error(err) or { kind = "error", message = "Unknown error" }
        state.error = normalized
        state.messages = {}
        state.unread_count = 0
        state.urgent_count = 0
        state.selected = 1
        state.selected_id = nil
        workspace().report_error(ws, normalized, "inbox.list")
        if is_current() then
          screen:render()
        end
        return
      end
      local summary = model.inbox_summary(result)
      state.messages = summary.messages
      state.unread_count = summary.unread_count
      state.urgent_count = summary.urgent_count
      state.error = nil
      local selected = 1
      if state.preferred_id then
        for index, message in ipairs(state.messages) do
          if message.id == state.preferred_id then
            selected = index
            break
          end
        end
      end
      if selected > #state.messages then
        selected = math.max(1, #state.messages)
      end
      state.selected = selected
      state.selected_id = state.messages[selected] and state.messages[selected].id or nil
      sync_summary()
      local wsmod = workspace()
      if type(wsmod.clear_error) == "function" then
        wsmod.clear_error(ws, "inbox.list", "Inbox ready")
      end
      if is_current() then
        screen:render()
      end
    end)
  end

  request_detail = function(id)
    state.mode = "detail"
    state.selected_id = id
    state.detail = nil
    state.detail_loading = true
    state.detail_error = nil
    state.compose_error = nil
    state.respond_error = nil
    state.respond_blocked = false
    state.blocked_after_error = false
    state.editing = false
    state.detail_token = state.detail_token + 1
    local token = state.detail_token
    if not screen.closed then
      screen:render()
    end
    backend.call("inbox", "read", { project_id = state.project_id, id = id }, function(err, result)
      if token ~= state.detail_token or not is_current() or state.mode ~= "detail"
          or state.selected_id ~= id then
        return
      end
      state.detail_loading = false
      if err then
        local normalized = backend.normalize_error(err) or { kind = "error", message = "Unknown error" }
        state.detail_error = normalized
        workspace().report_error(ws, normalized, "inbox.read")
        if is_current() then
          screen:render()
        end
        return
      end
      local list_index = nil
      local list_message = nil
      for index, message in ipairs(state.messages) do
        if message.id == id then
          list_index = index
          list_message = message
          break
        end
      end
      local raw_message = type(result) == "table" and result.message or nil
      if type(raw_message) ~= "table" then
        raw_message = type(result) == "table" and result or nil
      end
      local merged = {}
      if list_message and type(list_message.raw) == "table" then
        merged = vim.deepcopy(list_message.raw)
      end
      if type(raw_message) == "table" then
        for key, value in pairs(raw_message) do
          merged[key] = value
        end
      end
      if merged.id == nil and list_message then
        merged.id = list_message.id
      end
      if merged.managerTerminal == nil and list_message then
        merged.managerTerminal = list_message.managerTerminal
      end
      if merged.revision_token == nil and list_message then
        merged.revision_token = list_message.revision_token
      end
      local detail = model.inbox_message(merged)
      if type(raw_message) == "table" and raw_message.unread == nil then
        detail.unread = false
      end
      local was_unread = list_message and list_message.unread == true or false
      if was_unread and not detail.unread then
        state.unread_count = math.max(0, state.unread_count - 1)
      end
      state.detail = detail
      if list_index then
        detail.index = list_index
        state.messages[list_index] = detail
      end
      sync_summary()
      local wsmod = workspace()
      if type(wsmod.clear_error) == "function" then
        wsmod.clear_error(ws, "inbox.read", "Message loaded")
      end
      if is_current() then
        screen:render()
      end
    end)
  end

  open_detail = function()
    if state.mode ~= "list" or state.loading or state.error then
      return
    end
    local message = selected_message()
    if not message or message.id == "" then
      return
    end
    request_detail(message.id)
  end

  start_action = function(action)
    if state.mode ~= "detail" or state.detail_loading or state.detail_error or not state.detail then
      return false
    end
    if state.blocked_after_error or state.uncertain_sends[state.detail.id]
        or state.delivered_sends[state.detail.id] then
      return false
    end
    local actions = model.inbox_actions(state.detail)
    if not contains(actions, action) then
      return false
    end
    state.action = action
    state.note = ""
    state.compose_error = nil
    state.respond_error = nil
    state.respond_blocked = false
    state.preview_snapshot = nil
    state.preview_wire = nil
    state.mode = "compose"
    screen:render()
    return true
  end

  preview_action = function()
    if state.mode ~= "compose" or state.editing then
      return false
    end
    local message = state.detail
    if not message then
      return false
    end
    local actions = model.inbox_actions(message)
    if not contains(actions, state.action) then
      state.compose_error = { kind = "blocked", message = "Action is no longer available; refresh the message" }
      screen:render()
      return false
    end
    local note = trim(state.note)
    if state.action == "reply" and note == "" then
      state.compose_error = { kind = "validation", message = "Reply note is required" }
      screen:render()
      return false
    end
    state.note = note
    state.compose_error = nil
    state.respond_error = nil
    state.respond_blocked = false
    state.preview_snapshot = {
      id = message.id,
      planId = message.planId,
      managerTerminal = message.managerTerminal,
      revision_token = message.revision_token,
      action = state.action,
      note = note,
    }
    state.preview_wire = model.inbox_wire_text(message, state.action, note)
    state.mode = "preview"
    screen:render()
    return true
  end

  local function validate_send()
    local snapshot = state.preview_snapshot
    local detail = state.detail
    if type(snapshot) ~= "table" or type(detail) ~= "table" then
      return { kind = "mismatch", message = "Message changed; refresh and preview again" }
    end
    if detail.id ~= snapshot.id then
      return { kind = "mismatch", message = "Message identity changed; preview again" }
    end
    if detail.stale then
      return { kind = "stale", message = "Message is stale (superseded or updated); refresh before sending" }
    end
    if detail.decision ~= nil then
      return { kind = "duplicate_decision", message = "Decision already recorded: " .. tostring(detail.decision) }
    end
    if detail.managerTerminal ~= snapshot.managerTerminal
        or detail.revision_token ~= snapshot.revision_token
        or detail.planId ~= snapshot.planId then
      return { kind = "mismatch", message = "Message recipient, revision, or plan changed; preview again" }
    end
    local listed = find_message(snapshot.id)
    if listed then
      if listed.stale then
        return { kind = "stale", message = "Message is stale (superseded or updated); refresh before sending" }
      end
      if listed.decision ~= nil then
        return { kind = "duplicate_decision", message = "Decision already recorded: " .. tostring(listed.decision) }
      end
      if listed.revision_token ~= "" and listed.revision_token ~= snapshot.revision_token then
        return { kind = "mismatch", message = "Message revision changed; preview again" }
      end
      if listed.managerTerminal ~= "" and listed.managerTerminal ~= snapshot.managerTerminal then
        return { kind = "mismatch", message = "Message recipient changed; preview again" }
      end
      if listed.planId ~= "" and listed.planId ~= snapshot.planId then
        return { kind = "mismatch", message = "Message plan changed; preview again" }
      end
    end
    local actions = model.inbox_actions(detail)
    if not contains(actions, snapshot.action) then
      return { kind = "blocked", message = "Action is no longer available; refresh before sending" }
    end
    if snapshot.action == "reply" and trim(state.note) == "" then
      return { kind = "validation", message = "Reply note is required" }
    end
    return nil
  end

  confirm_send = function()
    if state.mode ~= "preview" or state.submitting or state.respond_blocked then
      return false
    end
    local validation = validate_send()
    if validation then
      state.respond_error = validation
      state.respond_blocked = true
      state.blocked_after_error = true
      state.send_error_class = "blocked"
      screen:render()
      return false
    end
    local snapshot = state.preview_snapshot
    local input = {
      project_id = state.project_id,
      id = snapshot.id,
      planId = snapshot.planId,
      managerTerminal = snapshot.managerTerminal,
      revision_token = snapshot.revision_token,
      action = snapshot.action,
      note = state.note,
      confirmed = true,
    }
    state.submitting = true
    state.respond_error = nil
    state.response_token = state.response_token + 1
    local token = state.response_token
    screen:render()
    backend.call("inbox", "respond", input, function(err, result)
      if token ~= state.response_token or not is_current() then
        return
      end
      state.submitting = false
      local outcome = delivery_outcome(err, result, snapshot.action)
      local normalized = err ~= nil
        and (backend.normalize_error(err) or { kind = "error", message = "Unknown error" })
        or nil
      if outcome.outcome == "delivered" then
        local decision = type(outcome.decision) == "string" and outcome.decision ~= ""
          and outcome.decision or snapshot.action
        local block = {
          decision = decision,
          already = outcome.already == true,
          persistence_failed = outcome.persistence_failed == true,
          message = outcome.message,
        }
        state.delivered_sends[snapshot.id] = block
        if state.detail then
          state.detail.decision = decision
        end
        for _, message in ipairs(state.messages) do
          if message.id == snapshot.id then
            message.decision = decision
            break
          end
        end
        sync_summary()
        if err ~= nil or block.already or block.persistence_failed then
          state.respond_error = normalized
          state.respond_blocked = true
          state.blocked_after_error = true
          state.send_error_class = block.already and "already_delivered" or "delivered"
          state.send_error_unknown = false
          if normalized ~= nil then
            workspace().report_error(ws, normalized, "inbox.respond")
          end
          if is_current() then
            screen:render()
          end
          return
        end
        local action = snapshot.action
        local recipient = snapshot.managerTerminal
        screen:close()
        local wsmod = workspace()
        if type(wsmod.set_status_message) == "function" then
          wsmod.set_status_message(ws, "success",
            "Inbox " .. action .. " sent to " .. recipient .. " (" .. decision .. ")")
        end
        return
      end
      if outcome.outcome == "failed" then
        local failure = normalized or {
          kind = "send_failed",
          message = "Send failed and nothing was sent; refresh before trying again",
        }
        state.respond_error = failure
        state.respond_blocked = true
        state.blocked_after_error = true
        state.send_error_class = "failed"
        state.send_error_unknown = false
        if normalized ~= nil then
          workspace().report_error(ws, normalized, "inbox.respond")
        end
        if is_current() then
          screen:render()
        end
        return
      end
      local uncertain_error = normalized or {
        kind = outcome.kind ~= "" and outcome.kind or "uncertain_delivery",
        message = outcome.message ~= "" and outcome.message
          or "Delivery outcome was not confirmed by the response",
      }
      state.respond_error = uncertain_error
      state.respond_blocked = true
      state.blocked_after_error = true
      state.send_error_class = "uncertain"
      state.send_error_unknown = outcome.unknown == true
      state.uncertain_sends[snapshot.id] = true
      if normalized ~= nil then
        workspace().report_error(ws, normalized, "inbox.respond")
      end
      if is_current() then
        screen:render()
      end
    end)
    return true
  end

  commit_note = function()
    if not state.editing then
      return
    end
    state.editing = false
    if screen.closed or not api.nvim_buf_is_valid(screen.buf) then
      return
    end
    local line_number = state.note_line
    if line_number then
      local line = api.nvim_buf_get_lines(screen.buf, line_number - 1, line_number, false)[1] or ""
      local prefix = state.note_prefix
      if line:sub(1, #prefix) == prefix then
        state.note = line:sub(#prefix + 1)
      else
        state.note = line:match("^[^:]+:%s?(.*)$") or line
      end
    end
    pcall(api.nvim_buf_set_option, screen.buf, "modifiable", false)
    if is_current() then
      screen:render()
    end
  end

  start_note_edit = function()
    if state.mode ~= "compose" or state.editing then
      return false
    end
    if not screen.win or not api.nvim_win_is_valid(screen.win) or not state.note_line then
      return false
    end
    state.editing = true
    api.nvim_set_current_win(screen.win)
    pcall(api.nvim_buf_set_option, screen.buf, "modifiable", true)
    local line = api.nvim_buf_get_lines(screen.buf, state.note_line - 1, state.note_line, false)[1] or ""
    api.nvim_win_set_cursor(screen.win, { state.note_line, #line })
    vim.cmd("startinsert!")
    return true
  end

  render_view = function()
    local width = math.max(20, screen.width or 78)
    local lines = {}
    local highlights = {}
    local cursor_line = 1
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
        add("Loading inbox...")
        add("")
        add(clip("Esc/q close"))
      elseif state.error then
        add("")
        append_error(lines, state.error)
        add("")
        add(clip("r retry · Esc/q close"))
      else
        add(clip(string.format("Unread: %d · Urgent: %d", state.unread_count, state.urgent_count)))
        add("")
        if #state.messages == 0 then
          add("Inbox is empty.")
          add("")
          add(clip("r refresh · Esc/q close"))
        else
          for index, message in ipairs(state.messages) do
            local marker = index == state.selected and "▸ " or "  "
            local flags = {}
            if message.unread then
              table.insert(flags, "unread")
            end
            if message.urgent then
              table.insert(flags, "urgent")
            end
            if message.priority ~= "" then
              table.insert(flags, "priority:" .. message.priority)
            end
            if message.stale then
              table.insert(flags, "stale")
            end
            if message.decision then
              table.insert(flags, "decision:" .. message.decision)
            end
            if message.planId ~= "" then
              table.insert(flags, "plan:" .. message.planId)
            end
            local row = marker .. "[" .. tostring(message.kind) .. "] " .. tostring(message.title)
            if #flags > 0 then
              row = row .. " · " .. table.concat(flags, " · ")
            end
            local line_number = add(clip(row))
            if index == state.selected then
              cursor_line = line_number
              table.insert(highlights, { line = line_number, line_hl_group = "Visual" })
            end
          end
          add("")
          add(clip("j/k select · Enter details · r refresh · Esc/q close"))
        end
      end
    elseif state.mode == "detail" then
      if state.detail_loading then
        add("")
        add("Loading message...")
        add("")
        add(clip("Esc/q back"))
      elseif state.detail_error then
        add("")
        append_error(lines, state.detail_error)
        add("")
        add(clip("r retry · Esc/q back"))
      elseif state.detail then
        local message = state.detail
        cursor_line = add(clip("Title: " .. tostring(message.title)))
        add(clip("ID: " .. tostring(message.id) .. " · Kind: " .. tostring(message.kind)
          .. (message.planId ~= "" and (" · Plan: " .. message.planId) or "")))
        local priority = message.priority ~= "" and message.priority or "(none)"
        add(clip("Priority: " .. priority .. " · Urgent: " .. (message.urgent and "yes" or "no")))
        add(clip("State: " .. (message.unread and "unread" or "read")
          .. " · Stale: " .. (message.stale and "yes" or "no")
          .. " · Decision: " .. (message.decision or "none")))
        add("Recipient: " .. (message.managerTerminal ~= "" and message.managerTerminal or "(none)"))
        add("Revision: " .. (message.revision_token ~= "" and message.revision_token or "(none)"))
        add("")
        add("Body:")
        if message.body ~= "" then
          for _, wrapped in ipairs(model.wrap_text(message.body, width, "  ")) do
            add(wrapped)
          end
        else
          add("  (empty)")
        end
        add("")
        local actions = model.inbox_actions(message)
        if state.delivered_sends[message.id] then
          local block = state.delivered_sends[message.id]
          local target = message.managerTerminal ~= "" and (" to " .. message.managerTerminal) or ""
          local label = block.already and "already delivered" or "delivered"
          add("Actions disabled: " .. label .. target .. " (decision: "
            .. tostring(block.decision or message.decision or "unknown") .. ").")
          add("Do not send again; this action stays blocked.")
          if block.persistence_failed then
            add("Warning: inbox state persistence failed; do not retry.")
          end
        elseif message.stale then
          add("Actions disabled: message is stale.")
        elseif message.decision then
          add("Actions disabled: decision already recorded (" .. tostring(message.decision) .. ").")
        elseif state.uncertain_sends[message.id] then
          add("Actions disabled: delivery outcome is uncertain.")
          add(clip("Check the manager terminal"
            .. (message.managerTerminal ~= "" and (" (" .. message.managerTerminal .. ")") or "")
            .. " before any further action."))
        elseif state.blocked_after_error then
          if state.send_error_class == "failed" then
            add("Send failed and nothing was sent; press r to refresh before trying again.")
          else
            add("Action not sent; press r to refresh the message before trying again.")
          end
        elseif #actions == 0 then
          if message.managerTerminal == "" then
            add("Actions disabled: no manager terminal recipient.")
          elseif message.revision_token == "" then
            add("Actions disabled: missing revision token.")
          else
            add("Actions disabled.")
          end
        elseif message.is_plan then
          add("Actions: approve (a) · request revision (v) · reject (x)")
        else
          add("Actions: reply (p)")
        end
        add("")
        add(clip("Esc/q back · r refresh message"))
      end
    elseif state.mode == "compose" then
      local message = state.detail
      add("")
      add(clip("Action: " .. tostring(state.action)))
      add(clip("Message: " .. (message and message.title or "") .. " ("
        .. (message and message.id or "") .. ")"))
      add("Recipient: " .. (message and message.managerTerminal or ""))
      add("Revision: " .. (message and message.revision_token or ""))
      local prefix = state.action == "reply" and "Note (required): " or "Note (optional): "
      state.note_prefix = prefix
      local note_line = add(prefix .. tostring(state.note or ""))
      state.note_line = note_line
      cursor_line = note_line
      if state.compose_error then
        add("")
        append_error(lines, state.compose_error)
      end
      add("")
      add(clip("e/Enter edit note · s preview · Esc/q cancel"))
    elseif state.mode == "preview" then
      local snapshot = state.preview_snapshot or {}
      add("")
      add(clip("Confirm " .. tostring(snapshot.action) .. " for message " .. tostring(snapshot.id)))
      add("ID: " .. tostring(snapshot.id) .. " · Plan: " .. tostring(snapshot.planId))
      add("Recipient: " .. tostring(snapshot.managerTerminal))
      add("Revision: " .. tostring(snapshot.revision_token))
      add("")
      add("Message:")
      for _, wire_line in ipairs(vim.split(tostring(state.preview_wire or ""), "\n", { plain = true })) do
        add(wire_line)
      end
      if state.respond_error then
        add("")
        append_error(lines, state.respond_error)
      end
      add("")
      if state.submitting then
        add("Sending...")
      elseif state.send_error_class == "delivered" or state.send_error_class == "already_delivered" then
        local block = state.delivered_sends[snapshot.id] or {}
        local recipient = tostring(snapshot.managerTerminal or "")
        local target = recipient ~= "" and (" to " .. recipient) or ""
        local decision = tostring(block.decision or snapshot.action or "unknown")
        if state.send_error_class == "already_delivered" then
          add("Already delivered" .. target .. " (decision: " .. decision .. ").")
        else
          add("Delivered" .. target .. " (decision: " .. decision .. ").")
        end
        add("Do not send again; this action stays blocked.")
        if block.persistence_failed then
          add("Warning: inbox state persistence failed; do not retry.")
        end
        add(clip("Esc/q back · delivered; do not retry"))
      elseif state.send_error_class == "uncertain" then
        if state.send_error_unknown then
          add("Delivery outcome uncertain; response did not confirm whether the message was sent.")
          add("Check the manager terminal before any further action.")
        else
          add("Delivery outcome uncertain; check the manager terminal before any further action.")
        end
        add(clip("Esc/q back · no automatic retry"))
      elseif state.respond_blocked then
        if state.send_error_class == "failed" then
          add("Send failed and nothing was sent; refresh (r) before trying again.")
        else
          add("Action not sent; refresh (r) before trying again.")
        end
        add(clip("Esc/q back · refresh required before another attempt"))
      else
        add(clip("s/Enter confirm send · Esc/q cancel"))
      end
    end
    return {
      lines = lines,
      highlights = highlights,
      cursor_line = cursor_line,
    }
  end

  screen = dialog.open_screen({
    title = "Inbox - " .. tostring(project.name),
    width = 78,
    height = 23,
    filetype = "herdrctl-inbox",
    render = function()
      return render_view()
    end,
    on_insert_leave = function()
      if commit_note then
        commit_note()
      end
    end,
    on_close = function()
      state.editing = false
      if ws.dialog == screen then
        ws.dialog = nil
      end
      if type(opts.on_close) == "function" then
        opts.on_close(screen)
      end
    end,
  })
  screen.feature = "inbox"
  screen.inbox = state
  screen.state = state

  move_selection = function(delta)
    if state.mode == "list" then
      if state.loading or state.error or #state.messages == 0 then
        return
      end
      state.selected = math.max(1, math.min(#state.messages, state.selected + delta))
      local message = state.messages[state.selected]
      state.selected_id = message and message.id or nil
      screen:render()
    elseif state.mode == "detail" and not state.detail_loading and not state.detail_error then
      if screen.win and api.nvim_win_is_valid(screen.win) then
        local cursor = api.nvim_win_get_cursor(screen.win)
        local target = math.max(1, math.min(#(screen.lines or {}), cursor[1] + delta))
        api.nvim_win_set_cursor(screen.win, { target, 0 })
      end
    end
  end

  handle_escape = function()
    if state.editing or state.submitting then
      return
    end
    if state.mode == "list" then
      screen:close()
    elseif state.mode == "detail" then
      if state.detail_loading then
        state.detail_token = state.detail_token + 1
      end
      back_to_list()
    elseif state.mode == "compose" then
      state.mode = "detail"
      state.compose_error = nil
      state.editing = false
      screen:render()
    elseif state.mode == "preview" then
      state.mode = "detail"
      state.preview_wire = nil
      state.preview_snapshot = nil
      state.respond_error = nil
      screen:render()
    end
  end

  handle_refresh = function()
    if state.mode == "list" then
      refresh_list()
    elseif state.mode == "detail" then
      local message = state.detail or selected_message()
      if message and message.id ~= "" then
        request_detail(message.id)
      end
    end
  end

  local function handle_enter()
    if state.mode == "list" then
      open_detail()
    elseif state.mode == "compose" then
      start_note_edit()
    elseif state.mode == "preview" then
      confirm_send()
    end
  end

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
  screen:map("n", "<CR>", handle_enter)
  screen:map("n", "e", function()
    if state.mode == "compose" then
      start_note_edit()
    end
  end)
  screen:map("n", "s", function()
    if state.mode == "compose" then
      preview_action()
    elseif state.mode == "preview" then
      confirm_send()
    end
  end)
  screen:map("n", "<C-s>", function()
    if state.mode == "compose" then
      preview_action()
    elseif state.mode == "preview" then
      confirm_send()
    end
  end)
  screen:map("n", "q", handle_escape)
  screen:map("n", "<Esc>", handle_escape)
  screen:map("n", "r", handle_refresh)
  screen:map("n", "a", function()
    start_action("approve")
  end)
  screen:map("n", "v", function()
    start_action("revise")
  end)
  screen:map("n", "x", function()
    start_action("reject")
  end)
  screen:map("n", "p", function()
    start_action("reply")
  end)
  screen:on_left_mouse(function(scr, line)
    if state.mode ~= "list" or state.loading or state.error then
      return
    end
    for index, _ in ipairs(state.messages) do
      local message_line = 3 + index
      if line == message_line then
        state.selected = index
        state.selected_id = state.messages[index].id
        open_detail()
        return
      end
    end
    scr:render()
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
