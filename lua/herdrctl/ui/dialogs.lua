local dialog = require("herdrctl.ui.dialog")
local backend = require("herdrctl.ui.backend")
local model = require("herdrctl.ui.model")

local M = {}

local function trim(value)
  return (tostring(value or ""):gsub("^%s+", ""):gsub("%s+$", ""))
end

local function normalize_ssh_port(value)
  local raw = trim(value)
  if raw == "" then
    return nil, nil
  end
  if not raw:match("^%d+$") then
    return nil, "SSH port must be a decimal number from 1 to 65535"
  end
  local digits = raw:gsub("^0+", "")
  if digits == "" or #digits > 5 then
    return nil, "SSH port must be a decimal number from 1 to 65535"
  end
  local number = tonumber(digits)
  if not number or number < 1 or number > 65535 then
    return nil, "SSH port must be a decimal number from 1 to 65535"
  end
  return tostring(number), nil
end

local function ssh_target_info(target)
  local host = target
  local _, after_at = target:match("^(.*)@(.*)$")
  if after_at ~= nil then
    host = after_at
  end
  if host:sub(1, 1) == "[" then
    local close = host:find("]", 2, true)
    if close then
      local suffix = host:sub(close + 1)
      return { has_port = suffix:sub(1, 1) == ":" }
    end
  end
  local _, colons = host:gsub(":", "")
  if colons == 0 then
    return { has_port = false }
  elseif colons == 1 then
    return { has_port = true }
  end
  return { has_port = false, unbracketed_ipv6 = true }
end

local function ssh_composed_target(values)
  local target = trim(values.target)
  if target == "" then
    return nil, "SSH target is required for an ssh machine"
  end
  local raw_port = trim(values.port)
  if raw_port == "" then
    return target, nil
  end
  local port, port_err = normalize_ssh_port(raw_port)
  if port_err then
    return nil, port_err
  end
  local info = ssh_target_info(target)
  if info.has_port then
    return nil, "SSH port is specified in both the SSH target and SSH port; enter the port once (in either field, not both)"
  end
  if info.unbracketed_ipv6 then
    return nil, "Unbracketed IPv6 target cannot be combined with a separate SSH port; use an SSH config alias (a Host entry in ~/.ssh/config) as the target instead, with the port set there or in the SSH port field"
  end
  return target .. ":" .. port, nil
end

local function wrap_close(d, ctx)
  local previous = d.on_close
  d.on_close = function(closed)
    if previous then
      previous(closed)
    end
    if ctx and ctx.on_close then
      ctx.on_close(closed)
    end
  end
  return d
end

function M.open_add_machine(ws, ctx)
  ctx = ctx or {}
  local function ssh_field_visible(values)
    return values.kind == "ssh"
  end
  local d
  d = dialog.open({
    title = "Add machine",
    width = 62,
    submit_label = "Add machine",
    fields = {
      { name = "label", label = "Label", type = "text", value = ctx.label or "" },
      {
        name = "kind",
        label = "Kind",
        type = "select",
        value = ctx.kind or "local",
        options = {
          { label = "local", value = "local" },
          { label = "ssh", value = "ssh" },
        },
      },
      {
        name = "target",
        label = "SSH target",
        type = "text",
        value = ctx.target or "",
        visible = ssh_field_visible,
      },
      {
        name = "port",
        label = "SSH port",
        type = "text",
        value = ctx.port or "",
        visible = ssh_field_visible,
      },
    },
    validate = function(values)
      if trim(values.label) == "" then
        return "Label is required"
      end
      if values.kind == "ssh" then
        local _, err = ssh_composed_target(values)
        if err then
          return err
        end
      end
      return nil
    end,
    on_submit = function(form, values)
      local input = {
        label = trim(values.label),
        kind = values.kind,
      }
      if values.kind == "ssh" then
        local target, err = ssh_composed_target(values)
        if err then
          form:set_error({ kind = "validation", message = err })
          return
        end
        input.target = target
      end
      backend.call("machines", "add", input, function(err, result)
        if form.closed then
          return
        end
        if err then
          form:set_error(err)
          if ctx.report_error then
            ctx.report_error(err, "machines.add")
          end
          return
        end
        local raw = backend.unwrap(result, "machine")
        if type(raw) ~= "table" then
          raw = { id = input.label, label = input.label, kind = input.kind, target = input.target }
        end
        local machine = model.machine(raw)
        form:close()
        if ctx.on_success then
          ctx.on_success(machine, result)
        end
      end)
    end,
    on_cancel = function()
      if ctx.on_cancel then
        ctx.on_cancel()
      end
    end,
  })
  wrap_close(d, ctx)
  return d
end

function M.open_add_project(ws, ctx)
  ctx = ctx or {}
  local machine_options = {}
  for _, machine in ipairs(ws.machines or {}) do
    table.insert(machine_options, {
      label = machine.label .. " (" .. machine.kind .. ")",
      value = model.input_id(machine),
    })
  end
  if #machine_options == 0 then
    table.insert(machine_options, { label = "local (local)", value = "local" })
  end
  local selected_machine = nil
  if ctx.machine_id ~= nil then
    selected_machine = ctx.machine_id
  elseif ws.selected_machine_id then
    local current = model.find_by_id(ws.machines or {}, ws.selected_machine_id)
    selected_machine = current and model.input_id(current) or nil
  end
  if selected_machine == nil then
    selected_machine = machine_options[1].value
  end
  local path = ctx.path
  if path == nil or path == "" then
    path = ws.requested_path or vim.fn.getcwd()
  end
  local name = ctx.name
  if name == nil or name == "" then
    name = model.basename(path)
  end
  local d
  d = dialog.open({
    title = "Register project",
    width = 64,
    submit_label = "Register",
    fields = {
      { name = "name", label = "Name", type = "text", value = name },
      { name = "path", label = "Path", type = "text", value = path },
      {
        name = "machine",
        label = "Machine",
        type = "select",
        options = machine_options,
        value = selected_machine,
      },
    },
    validate = function(values)
      if trim(values.name) == "" then
        return "Project name is required"
      end
      if trim(values.path) == "" then
        return "Project path is required"
      end
      if values.machine == nil or values.machine == "" then
        return "Select a machine"
      end
      return nil
    end,
    on_submit = function(form, values)
      local input = {
        name = trim(values.name),
        path = trim(values.path),
        machine_id = values.machine,
      }
      backend.call("projects", "add", input, function(err, result)
        if form.closed then
          return
        end
        if err then
          form:set_error(err)
          if ctx.report_error then
            ctx.report_error(err, "projects.add")
          end
          return
        end
        local raw = backend.unwrap(result, "project")
        if type(raw) ~= "table" then
          raw = { name = input.name, path = input.path, machine_id = input.machine_id }
        else
          raw = vim.tbl_extend("keep", vim.deepcopy(raw), {
            name = input.name,
            path = input.path,
            machine_id = input.machine_id,
          })
        end
        local project = model.project(raw)
        form:close()
        if ctx.on_success then
          ctx.on_success(project, result)
        end
      end)
    end,
    on_cancel = function()
      if ctx.on_cancel then
        ctx.on_cancel()
      end
    end,
  })
  wrap_close(d, ctx)
  return d
end

function M.agent_options(agents)
  local options = {}
  for _, agent in ipairs(agents or {}) do
    if agent.installed then
      local label = tostring(agent.name or agent.kind)
      if agent.name ~= agent.kind and agent.kind and agent.kind ~= "" then
        label = tostring(agent.kind) .. " (" .. tostring(agent.name) .. ")"
      end
      if agent.version and agent.version ~= "" then
        label = label .. " " .. tostring(agent.version)
      end
      table.insert(options, { label = label, value = agent.kind })
    end
  end
  return options
end

local function picker_model_is_listed(form, value)
  if value == nil or value == "" then
    return true
  end
  if type(value) ~= "string" then
    return false
  end
  local picker = nil
  if form and form.fields then
    for _, field in ipairs(form.fields) do
      if field.name == "model" then
        picker = field
        break
      end
    end
  end
  if not picker or picker.type ~= "picker" or picker.picker_state ~= "ready" then
    return false
  end
  for _, option in ipairs(picker.options or {}) do
    if option.value == value then
      return true
    end
  end
  return false
end

local function wrap_info_value(label, text, width)
  local prefix_width = model.display_width(tostring(label) .. ": ")
  local visible_width = math.max(8, width or 66)
  local output = {}
  local first_line = true
  for _, raw_line in ipairs(vim.split(tostring(text or ""), "\n", { plain = true })) do
    local limit = first_line and math.max(8, visible_width - prefix_width) or visible_width
    local current = ""
    for word in raw_line:gmatch("%S+") do
      local candidate = current == "" and word or (current .. " " .. word)
      if current ~= "" and model.display_width(candidate) > limit then
        table.insert(output, current)
        current = word
        first_line = false
        limit = visible_width
      else
        current = candidate
      end
    end
    table.insert(output, current)
    first_line = false
  end
  return table.concat(output, "\n")
end

function M.open_manager_setup(ws, ctx)
  ctx = ctx or {}
  local project = ctx.project
  local existing_manager = ctx.manager
  local agent_options = M.agent_options(ctx.agents)
  local initial_agent = ctx.initial_agent
  if initial_agent == nil and #agent_options > 0 then
    initial_agent = agent_options[1].value
  end
  local fields = {
    {
      name = "project",
      label = "Project",
      type = "info",
      readonly = true,
      value = project and (project.name .. " (" .. project.path .. ")") or "",
    },
    {
      name = "agents_status",
      label = "Agents",
      type = "info",
      readonly = true,
      value = ctx.agents_status or "Detecting...",
    },
  }
  if existing_manager then
    local modal_width = math.min(
      66,
      math.max(20, vim.o.columns - 4),
      math.max(1, vim.o.columns - 2)
    )
    table.insert(fields, {
      name = "manager",
      label = "Manager",
      type = "info",
      readonly = true,
      value = wrap_info_value("Manager", model.agent_display(existing_manager), modal_width),
    })
    local reconnect_guidance = table.concat({
      "Reconnect preserves this session and its existing instructions without restarting it; no workflow is auto-sent.",
      "Close this dialog, then use:",
      "Actions → Copy worker workflow",
      "to paste manually.",
    }, "\n")
    table.insert(fields, {
      name = "reconnect",
      label = "Reconnect",
      type = "info",
      readonly = true,
      value = wrap_info_value("Reconnect", reconnect_guidance, modal_width),
    })
  end
  table.insert(fields, {
    name = "agent",
    label = "Agent",
    type = "select",
    options = agent_options,
    value = initial_agent,
    on_change = function(new_agent, old_agent, form)
      if new_agent == old_agent then
        return
      end
      form:set_value("model", "")
      form:set_picker("model", {
        state = "loading",
        options = {},
        retryable = false,
      })
      if ctx.on_request_models then
        ctx.on_request_models(form, new_agent)
      end
    end,
  })
  table.insert(fields, {
    name = "model",
    label = "Model",
    type = "picker",
    value = "",
    picker_state = "loading",
    picker_retryable = false,
    on_retry = function(form, field)
      local agent_kind = form.values.agent
      if ctx.on_request_models and agent_kind ~= nil and agent_kind ~= "" then
        ctx.on_request_models(form, agent_kind)
      end
    end,
  })
  local d
  d = dialog.open({
    title = "Manager setup",
    width = 66,
    submit_label = "Launch / Reconnect",
    fields = fields,
    validate = function(values, form)
      if not project then
        return "Select a project first"
      end
      if values.agent == nil or values.agent == "" then
        return "No installed agent selected"
      end
      if not picker_model_is_listed(form, values.model) then
        return "Selected model is not available for this agent; choose a listed model or Agent default"
      end
      return nil
    end,
    on_submit = function(form, values)
      local input = {
        project_id = model.input_id(project),
        agent_kind = values.agent,
      }
      local selected_model = values.model
      if type(selected_model) == "string" and selected_model ~= "" then
        input.model = selected_model
      end
      backend.call("projects", "launch_manager", input, function(err, result)
        if form.closed then
          return
        end
        if err then
          form:set_error(err)
          if ctx.report_error then
            ctx.report_error(err, "projects.launch_manager")
          end
          return
        end
        local manager = nil
        if type(result) == "table" then
          manager = backend.unwrap(result, "manager")
          if manager == result then
            manager = result.session
          end
        end
        if type(manager) ~= "table" then
          manager = {
            name = input.agent_kind,
            kind = input.agent_kind,
            model = input.model,
            role = "manager",
            status = "working",
          }
        end
        form:close()
        if ctx.on_success then
          ctx.on_success(manager, result)
        end
      end)
    end,
    on_cancel = function()
      if ctx.on_cancel then
        ctx.on_cancel()
      end
    end,
  })
  wrap_close(d, ctx)
  return d
end

local function append_error_fields(fields, ws)
  local err = ws.last_error
  if type(err) ~= "table" then
    table.insert(fields, {
      name = "error",
      label = "Error",
      type = "info",
      readonly = true,
      value = "none",
    })
    return
  end
  local kind = tostring(err.kind or "error")
  local message = tostring(err.message or "")
  table.insert(fields, {
    name = "error",
    label = "Error",
    type = "info",
    readonly = true,
    value = "[" .. kind .. "] " .. message,
  })
  if type(err.context) == "string" and err.context ~= "" then
    table.insert(fields, {
      name = "error_context",
      label = "Context",
      type = "info",
      readonly = true,
      value = err.context,
    })
  end
  if err.field ~= nil and tostring(err.field) ~= "" then
    table.insert(fields, {
      name = "error_field",
      label = "Field",
      type = "info",
      readonly = true,
      value = tostring(err.field),
    })
  end
  if type(err.hint) == "string" and err.hint ~= "" then
    table.insert(fields, {
      name = "hint",
      label = "Hint",
      type = "info",
      readonly = true,
      value = err.hint,
    })
  end
  local interactive = type(err.interactive) == "table" and err.interactive or {}
  local run = err.interactive_command
  if (type(run) ~= "string" or run == "") and type(interactive.command) == "string" then
    run = interactive.command
  end
  if type(run) == "string" and run ~= "" then
    table.insert(fields, {
      name = "run",
      label = "Run",
      type = "info",
      readonly = true,
      value = run,
    })
  end
  local login = interactive.login_command
  if type(login) == "string" and login ~= "" and login ~= run then
    table.insert(fields, {
      name = "login",
      label = "Login",
      type = "info",
      readonly = true,
      value = login,
    })
  end
  if type(interactive.description) == "string" and interactive.description ~= "" then
    table.insert(fields, {
      name = "interactive",
      label = "Interactive",
      type = "info",
      readonly = true,
      value = interactive.description,
    })
  end
end

function M.open_status_details(ws, ctx)
  ctx = ctx or {}
  local project = model.find_by_id(ws.projects or {}, ws.selected_project_id)
  local machine = model.find_by_id(ws.machines or {}, ws.selected_machine_id)
  local fields = {}

  local project_value
  if project then
    project_value = project.name
    if project.path ~= "" then
      project_value = project_value .. " (" .. project.path .. ")"
    end
  elseif type(ws.unregistered_path) == "string" and ws.unregistered_path ~= "" then
    project_value = tostring(model.basename(ws.unregistered_path))
      .. " (unregistered: " .. ws.unregistered_path .. ")"
  else
    project_value = "No project"
  end
  table.insert(fields, {
    name = "selected_project",
    label = "Selected project",
    type = "info",
    readonly = true,
    value = project_value,
  })

  local machine_value
  if machine then
    local state = machine.status or "unknown"
    local raw = machine.raw or {}
    if type(raw.state) == "string" and raw.state ~= "" then
      state = raw.state
    end
    machine_value = model.machine_label(machine, ws.selected_machine_id)
      .. " (" .. tostring(machine.kind or "machine") .. ", " .. tostring(state) .. ")"
  else
    machine_value = model.machine_label(nil, ws.selected_machine_id)
  end
  table.insert(fields, {
    name = "selected_machine",
    label = "Selected machine",
    type = "info",
    readonly = true,
    value = machine_value,
  })

  if machine and type(machine.raw) == "table" then
    local raw = machine.raw
    if type(raw.why) == "string" and raw.why ~= "" then
      table.insert(fields, {
        name = "machine_reason",
        label = "Machine reason",
        type = "info",
        readonly = true,
        value = raw.why,
      })
    end
    local interactive = type(raw.interactive) == "table" and raw.interactive or {}
    local action = raw.interactive_command
    if (type(action) ~= "string" or action == "") and type(interactive.command) == "string" then
      action = interactive.command
    end
    if (type(action) ~= "string" or action == "") and type(interactive.login_command) == "string" then
      action = interactive.login_command
    end
    if type(action) == "string" and action ~= "" then
      table.insert(fields, {
        name = "machine_action",
        label = "Machine action",
        type = "info",
        readonly = true,
        value = action,
      })
    end
    if type(interactive.description) == "string" and interactive.description ~= "" then
      table.insert(fields, {
        name = "machine_help",
        label = "Machine help",
        type = "info",
        readonly = true,
        value = interactive.description,
      })
    end
  end

  local names = {}
  local manager_count = 0
  for _, agent in ipairs(ws.agents or {}) do
    table.insert(names, tostring(agent.name or agent.id))
    if agent.is_manager then
      manager_count = manager_count + 1
    end
  end
  local agents_value = tostring(#(ws.agents or {})) .. " agents"
  if manager_count > 0 then
    agents_value = agents_value .. " (" .. tostring(manager_count) .. " manager"
      .. (manager_count == 1 and "" or "s") .. ")"
  end
  if #names > 0 then
    agents_value = agents_value .. ": " .. table.concat(names, ", ")
  end
  if ws.loading and ws.loading.workers then
    agents_value = agents_value .. " (loading)"
  end
  table.insert(fields, {
    name = "agents",
    label = "Agents",
    type = "info",
    readonly = true,
    value = agents_value,
  })

  local loading = {}
  for _, name in ipairs({ "machines", "projects", "workers", "sessions", "agents" }) do
    if ws.loading and ws.loading[name] then
      table.insert(loading, name)
    end
  end
  local status_text
  if #loading > 0 then
    status_text = "Loading " .. table.concat(loading, ", ") .. "..."
  else
    local status = ws.status or {}
    status_text = "[" .. tostring(status.kind or "info") .. "] " .. tostring(status.message or "Ready")
  end
  table.insert(fields, {
    name = "status",
    label = "Status",
    type = "info",
    readonly = true,
    value = status_text,
  })

  local active_tab = model.active_terminal(ws)
  if active_tab then
    local context = model.active_tab_context(ws, active_tab)
    table.insert(fields, {
      name = "active_session",
      label = "Active session",
      type = "info",
      readonly = true,
      value = tostring(context.title or active_tab.title or active_tab.id)
        .. " (" .. tostring(active_tab.kind or "terminal") .. ", "
        .. tostring(active_tab.status or "running") .. ")",
    })
    table.insert(fields, {
      name = "active_address",
      label = "Active address",
      type = "info",
      readonly = true,
      value = tostring(context.address),
    })
    local active_machine = tostring(context.machine_label)
    if context.machine_id ~= nil and tostring(context.machine_id) ~= "" then
      active_machine = active_machine .. " [" .. tostring(context.machine_id) .. "]"
    end
    table.insert(fields, {
      name = "active_machine",
      label = "Active machine",
      type = "info",
      readonly = true,
      value = active_machine,
    })
    local active_project = context.project_label and tostring(context.project_label) or "unknown"
    if context.project_id ~= nil and tostring(context.project_id) ~= ""
        and active_project ~= "unknown" then
      active_project = active_project .. " [" .. tostring(context.project_id) .. "]"
    end
    table.insert(fields, {
      name = "active_project",
      label = "Active project",
      type = "info",
      readonly = true,
      value = active_project,
    })
  else
    table.insert(fields, {
      name = "active_session",
      label = "Active session",
      type = "info",
      readonly = true,
      value = "none",
    })
  end

  append_error_fields(fields, ws)

  local d
  d = dialog.open({
    title = "Status details",
    width = 76,
    submit_label = "Close",
    hide_cancel = true,
    fields = fields,
    on_submit = function(form)
      form:close()
    end,
  })
  wrap_close(d, ctx)
  return d
end

function M.open_help(ctx)
  ctx = ctx or {}
  local d
  d = dialog.open({
    title = "Herdr workspace keys",
    width = 70,
    submit_label = "Close",
    fields = {
      { name = "actions", label = "Actions", type = "info", readonly = true,
        value = "p opens menu: switch project/machine, register/add, manager, attach session, shell, details, help" },
      { name = "explorer", label = "Explorer", type = "info", readonly = true,
        value = "Enter attaches agent row  p Actions  A machine  a project  m manager  r refresh  q close" },
      { name = "tabs", label = "Tab bar", type = "info", readonly = true,
        value = "Enter open tab  Tab/S-Tab switch  C-h/C-l focus  t shell  x close  p Actions  q close" },
      { name = "terminal", label = "Terminal", type = "info", readonly = true,
        value = "Normal mode: Tab/S-Tab tabs  C-h explorer  p Actions. Input keys stay untouched." },
      { name = "general", label = "General", type = "info", readonly = true,
        value = "? help  transient messages appear near the terminal; full errors live in Status details" },
      { name = "detach", label = "Detach", type = "info", readonly = true,
        value = "Closing tabs or nvim never kills persistent Herdr sessions." },
    },
    on_submit = function(form)
      form:close()
    end,
  })
  wrap_close(d, ctx)
  return d
end

return M
