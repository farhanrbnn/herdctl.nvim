local dialog = require("herdrctl.ui.dialog")
local backend = require("herdrctl.ui.backend")
local model = require("herdrctl.ui.model")

local M = {}

local function trim(value)
  return (tostring(value or ""):gsub("^%s+", ""):gsub("%s+$", ""))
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
      { name = "target", label = "SSH target", type = "text", value = ctx.target or "" },
    },
    validate = function(values)
      if trim(values.label) == "" then
        return "Label is required"
      end
      if values.kind == "ssh" and trim(values.target) == "" then
        return "SSH target is required for an ssh machine"
      end
      return nil
    end,
    on_submit = function(form, values)
      local input = {
        label = trim(values.label),
        kind = values.kind,
      }
      local target = trim(values.target)
      if target ~= "" then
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

function M.open_manager_setup(ws, ctx)
  ctx = ctx or {}
  local project = ctx.project
  local existing_manager = ctx.manager
  local agent_options = M.agent_options(ctx.agents)
  local initial_agent = ctx.initial_agent
  if initial_agent == nil and #agent_options > 0 then
    initial_agent = agent_options[1].value
  end
  local default_model = ""
  if ctx.agents then
    for _, agent in ipairs(ctx.agents) do
      if agent.kind == initial_agent and agent.default_model then
        default_model = agent.default_model
        break
      end
    end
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
    table.insert(fields, {
      name = "manager",
      label = "Manager",
      type = "info",
      readonly = true,
      value = model.agent_display(existing_manager),
    })
  end
  table.insert(fields, {
    name = "agent",
    label = "Agent",
    type = "select",
    options = agent_options,
    value = initial_agent,
  })
  table.insert(fields, {
    name = "model",
    label = "Model",
    type = "text",
    value = ctx.model or default_model,
  })
  local d
  d = dialog.open({
    title = "Manager setup",
    width = 66,
    submit_label = "Launch / Reconnect",
    fields = fields,
    validate = function(values)
      if not project then
        return "Select a project first"
      end
      if values.agent == nil or values.agent == "" then
        return "No installed agent selected"
      end
      return nil
    end,
    on_submit = function(form, values)
      local input = {
        project_id = model.input_id(project),
        agent_kind = values.agent,
      }
      local selected_model = trim(values.model)
      if selected_model ~= "" then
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

function M.open_help(ctx)
  ctx = ctx or {}
  local d
  d = dialog.open({
    title = "Herdr workspace keys",
    width = 68,
    submit_label = "Close",
    cancel_label = "Dismiss",
    fields = {
      { name = "explorer", label = "Explorer", type = "info", readonly = true,
        value = "Enter activate  A add machine  a add project  m manager" },
      { name = "tabs", label = "Terminals", type = "info", readonly = true,
        value = "t new shell  x close tab  Tab/S-Tab switch  C-l focus" },
      { name = "general", label = "General", type = "info", readonly = true,
        value = "r refresh  ? help  q close workspace" },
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
