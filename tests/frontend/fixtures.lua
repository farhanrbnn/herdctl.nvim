local M = {}

local function deep(value)
  if value == nil then
    return nil
  end
  return vim.deepcopy(value)
end

function M.make(opts)
  opts = opts or {}
  local calls = {}
  local state = {
    errors = opts.errors or {},
  }

  local function record(service, method, input)
    table.insert(calls, {
      service = service,
      method = method,
      input = deep(input or {}),
    })
  end

  local function respond(cb, err, result, key)
    local deliver = function()
      cb(deep(err), deep(result))
    end
    if opts.sync then
      deliver()
    else
      vim.schedule(deliver)
    end
  end

  local function maybe_error(service, method, cb)
    local err = state.errors[service .. "." .. method]
    if err then
      respond(cb, err, nil)
      return true
    end
    return false
  end

  state.machines = deep(opts.machines or {
    {
      id = "local",
      label = "Local",
      name = "test-host",
      kind = "local",
      target = "local",
      state = "connected",
      status = "connected",
      online = true,
    },
    {
      id = "prod",
      label = "prod",
      name = "prod",
      kind = "ssh",
      target = "me@prod",
      state = "offline",
      status = "offline",
      online = false,
    },
  })

  state.projects = deep(opts.projects or {
    { id = "p-demo", name = "demo", path = "/tmp/herdr-demo", machine_id = "local" },
    { id = "p-other", name = "other", path = "/tmp/herdr-other", machine_id = "local" },
    { id = "p-remote", name = "remote", path = "/srv/remote", machine_id = "prod" },
  })

  state.workers = deep(opts.workers or {
    {
      id = "t-worker-1",
      address = "t-worker-1",
      name = "worker-1",
      title = "worker-1",
      kind = "worker",
      role = "worker",
      worker_role = "backend",
      agent_kind = "codex",
      agent = "codex",
      model = "gpt-5",
      status = "working",
      project_id = "p-demo",
      machine_id = "local",
      labels = {
        ["herdr.project"] = "p-demo",
        ["herdr.role"] = "worker",
        ["herdr.worker-role"] = "backend",
        ["herdr.agent"] = "codex",
        ["herdr.model"] = "gpt-5",
      },
    },
    {
      id = "t-worker-2",
      address = "t-worker-2",
      name = "worker-2",
      title = "worker-2",
      kind = "worker",
      role = "worker",
      agent_kind = "opencode",
      agent = "opencode",
      model = "deepseek",
      status = "blocked",
      project_id = "p-demo",
      machine_id = "local",
      labels = {
        ["herdr.project"] = "p-demo",
        ["herdr.role"] = "worker",
        ["herdr.worker-role"] = "frontend",
        ["herdr.agent"] = "opencode",
        ["herdr.model"] = "deepseek",
      },
    },
    {
      id = "t-worker-3",
      address = "t-worker-3",
      name = "worker-3",
      title = "worker-3",
      kind = "worker",
      role = "worker",
      worker_role = "qa",
      agent_kind = "agy",
      agent = "agy",
      model = "gemini",
      status = "done",
      project_id = "p-other",
      machine_id = "local",
      labels = {
        ["herdr.project"] = "p-other",
        ["herdr.role"] = "worker",
        ["herdr.worker-role"] = "qa",
        ["herdr.agent"] = "agy",
        ["herdr.model"] = "gemini",
      },
    },
  })

  state.sessions = deep(opts.sessions or {
    {
      id = "t-manager",
      address = "t-manager",
      name = "demo manager",
      title = "demo manager",
      kind = "manager",
      role = "manager",
      agent_kind = "codex",
      agent = "codex",
      model = "gpt-5",
      status = "working",
      project_id = "p-demo",
      machine_id = "local",
      persistent = true,
      labels = {
        ["herdr.project"] = "p-demo",
        ["herdr.role"] = "manager",
        ["herdr.kind"] = "manager",
        ["herdr.agent"] = "codex",
        ["herdr.model"] = "gpt-5",
      },
    },
    {
      id = "t-worker-1",
      address = "t-worker-1",
      name = "worker-1",
      title = "worker-1",
      kind = "worker",
      role = "worker",
      worker_role = "backend",
      agent_kind = "codex",
      agent = "codex",
      model = "gpt-5",
      status = "working",
      project_id = "p-demo",
      machine_id = "local",
      persistent = true,
      labels = {
        ["herdr.project"] = "p-demo",
        ["herdr.role"] = "worker",
        ["herdr.worker-role"] = "backend",
        ["herdr.agent"] = "codex",
      },
    },
    {
      id = "t-old-shell",
      address = "t-old-shell",
      name = "old shell",
      title = "old shell",
      kind = "shell",
      role = "shell",
      status = "idle",
      machine_id = "local",
      persistent = true,
      labels = { ["herdr.kind"] = "shell" },
    },
  })

  state.detected_agents = deep(opts.agents or {
    {
      id = "codex",
      kind = "codex",
      name = "Codex",
      command = "codex",
      installed = true,
      available = true,
      models = { "gpt-5-codex" },
    },
    {
      id = "opencode",
      kind = "opencode",
      name = "OpenCode",
      command = "opencode",
      installed = true,
      available = true,
      models = { "deepseek-v4.1-flash" },
    },
  })

  state.worker_workflow = opts.worker_workflow or table.concat({
    "Worker workflow for delegated terminals (manual copy).",
    "1. Only delegate when the user authorizes worker terminals.",
    "2. Launch Backend, Frontend and QA in separate interactive Herdr terminals.",
    "3. Verify each live terminal address before assigning work.",
    "4. Report completion via hc send; never use nested delegation or polling.",
  }, "\n")

  state.inbox = deep(opts.inbox or {
    messages = {},
    unread_count = 0,
    urgent_count = 0,
  })
  state.dashboard = deep(opts.dashboard)
  state.pulls = deep(opts.pulls or {})

  state.models = deep(opts.models or {
    codex = {
      models = {
        { id = "gpt-5-codex", label = "GPT-5 Codex" },
        { id = "gpt-5-codex-mini", label = "GPT-5 Codex Mini" },
        { id = "openai/gpt-5.1-codex", label = "OpenAI GPT-5.1 Codex" },
      },
      source = "codex",
      available = true,
    },
    opencode = {
      models = {
        { id = "deepseek-v4.1-flash", label = "DeepSeek V4.1 Flash" },
        { id = "openai/gpt-5", label = "GPT-5" },
        { id = "anthropic/claude-sonnet-4", label = "Claude Sonnet 4" },
      },
      source = "opencode",
      available = true,
    },
    agy = {
      models = {
        { id = "gemini-2.5-pro", label = "Gemini 2.5 Pro" },
        { id = "gemini-2.5-flash", label = "Gemini 2.5 Flash" },
      },
      source = "agy",
      available = true,
    },
  })

  local shell_counter = 0
  local manager_counter = 0

  local services = {}

  services.machines = {
    list = function(input, cb)
      record("machines", "list", input)
      if maybe_error("machines", "list", cb) then
        return
      end
      respond(cb, nil, { machines = deep(state.machines) })
    end,
    status = function(input, cb)
      record("machines", "status", input)
      if maybe_error("machines", "status", cb) then
        return
      end
      local wanted = input and input.id
      for _, machine in ipairs(state.machines) do
        if machine.id == wanted or machine.label == wanted then
          respond(cb, nil, deep(machine))
          return
        end
      end
      respond(cb, { kind = "machine_unknown", message = "Machine not found: " .. tostring(wanted) })
    end,
    add = function(input, cb)
      record("machines", "add", input)
      if maybe_error("machines", "add", cb) then
        return
      end
      local label = type(input) == "table" and input.label or ""
      if type(label) ~= "string" or label == "" then
        respond(cb, { kind = "invalid_input", message = "Machine label is required.", field = "label" })
        return
      end
      local kind = input.kind or "local"
      if kind == "local" then
        local machine = nil
        for _, item in ipairs(state.machines) do
          if item.id == "local" then
            item.label = label
            machine = item
            break
          end
        end
        if not machine then
          machine = {
            id = "local",
            label = label,
            name = "test-host",
            kind = "local",
            target = "local",
            state = "connected",
            status = "connected",
          }
          table.insert(state.machines, 1, machine)
        end
        respond(cb, nil, deep(machine))
        return
      end
      if type(input.target) ~= "string" or input.target == "" then
        respond(cb, { kind = "invalid_input", message = "SSH target is required for an SSH machine.", field = "target" })
        return
      end
      local machine = {
        id = label,
        label = label,
        name = label,
        kind = "ssh",
        target = input.target,
        state = "connected",
        status = "connected",
        online = true,
      }
      table.insert(state.machines, machine)
      respond(cb, nil, deep(machine))
    end,
  }

  services.projects = {
    list = function(input, cb)
      record("projects", "list", input)
      if maybe_error("projects", "list", cb) then
        return
      end
      local machine_id = type(input) == "table" and input.machine_id or nil
      local projects = {}
      for _, project in ipairs(state.projects) do
        local project_machine = project.machine_id or "local"
        if machine_id == nil or machine_id == "" or project_machine == machine_id then
          table.insert(projects, deep(project))
        end
      end
      respond(cb, nil, { projects = projects })
    end,
    add = function(input, cb)
      record("projects", "add", input)
      if maybe_error("projects", "add", cb) then
        return
      end
      local name = type(input) == "table" and input.name or ""
      local path = type(input) == "table" and input.path or ""
      if name == "" or path == "" then
        respond(cb, { kind = "invalid_input", message = "Project name and path are required." })
        return
      end
      local project = {
        id = "p-new-" .. tostring(#state.projects + 1),
        name = name,
        path = path,
        machine_id = (type(input) == "table" and input.machine_id) or "local",
      }
      table.insert(state.projects, project)
      respond(cb, nil, deep(project))
    end,
    launch_manager = function(input, cb)
      record("projects", "launch_manager", input)
      if maybe_error("projects", "launch_manager", cb) then
        return
      end
      local project = nil
      for _, item in ipairs(state.projects) do
        if item.id == input.project_id then
          project = item
          break
        end
      end
      if not project then
        respond(cb, { kind = "not_found", message = "Project not found: " .. tostring(input.project_id) })
        return
      end
      local existing = nil
      for _, session in ipairs(state.sessions) do
        if session.role == "manager" and session.project_id == project.id then
          existing = session
          break
        end
      end
      if existing then
        respond(cb, nil, {
          manager = deep(existing),
          launched = false,
          reconnected = true,
        })
        return
      end
      local agent_kind = input.agent_kind or "codex"
      local model = input.model
      if model == nil or model == "" then
        model = agent_kind == "codex" and "gpt-5-codex" or "deepseek-v4.1-flash"
      end
      manager_counter = manager_counter + 1
      local id = "t-manager-" .. tostring(manager_counter)
      local manager = {
        id = id,
        address = id,
        name = "herdr-mgr-" .. project.id,
        title = project.name .. " manager",
        kind = "manager",
        role = "manager",
        agent_kind = agent_kind,
        agent = agent_kind,
        model = model,
        status = "working",
        project_id = project.id,
        machine_id = project.machine_id or "local",
        persistent = true,
        cwd = project.path,
        labels = {
          ["herdr.project"] = project.id,
          ["herdr.role"] = "manager",
          ["herdr.kind"] = "manager",
          ["herdr.agent"] = agent_kind,
          ["herdr.model"] = model,
        },
      }
      table.insert(state.sessions, manager)
      respond(cb, nil, {
        manager = deep(manager),
        launched = true,
        reconnected = false,
      })
    end,
    workers = function(input, cb)
      record("projects", "workers", input)
      if maybe_error("projects", "workers", cb) then
        return
      end
      local found = false
      for _, project in ipairs(state.projects) do
        if project.id == input.project_id then
          found = true
          break
        end
      end
      if not found then
        respond(cb, { kind = "not_found", message = "Project not found: " .. tostring(input.project_id) })
        return
      end
      local workers = {}
      for _, worker in ipairs(state.workers) do
        if worker.project_id == input.project_id then
          table.insert(workers, deep(worker))
        end
      end
      respond(cb, nil, { workers = workers })
    end,
    worker_workflow = function(input, cb)
      record("projects", "worker_workflow", input)
      if maybe_error("projects", "worker_workflow", cb) then
        return
      end
      local found = false
      for _, project in ipairs(state.projects) do
        if project.id == input.project_id then
          found = true
          break
        end
      end
      if not found then
        respond(cb, {
          kind = "not_found",
          message = "Project not found: " .. tostring(input.project_id),
          field = "project_id",
        }, nil)
        return
      end
      if type(state.worker_workflow) == "table" then
        respond(cb, nil, state.worker_workflow)
        return
      end
      respond(cb, nil, { text = tostring(state.worker_workflow or "") })
    end,
  }

  services.agents = {
    detect = function(input, cb)
      record("agents", "detect", input)
      if maybe_error("agents", "detect", cb) then
        return
      end
      local machine_id = (type(input) == "table" and input.machine_id) or "local"
      local agents = {}
      for _, agent in ipairs(state.detected_agents) do
        local copy = deep(agent)
        copy.machine_id = machine_id
        table.insert(agents, copy)
      end
      respond(cb, nil, { agents = agents })
    end,
    models = function(input, cb)
      record("agents", "models", input)
      if maybe_error("agents", "models", cb) then
        return
      end
      local kind = type(input) == "table" and input.agent_kind or nil
      local machine_id = type(input) == "table" and input.machine_id or nil
      local entry = kind and state.models and state.models[kind] or nil
      if entry == nil then
        respond(cb, nil, {
          models = {},
          source = "unavailable",
          available = false,
          reason = "Model discovery is not configured for " .. tostring(kind),
          agent_kind = kind,
          machine_id = machine_id,
        })
        return
      end
      if type(entry) == "table" and entry.error ~= nil then
        respond(cb, entry.error, nil)
        return
      end
      if type(entry) ~= "table" then
        respond(cb, nil, {
          models = {},
          source = "unavailable",
          available = false,
          reason = "Model discovery is not configured for " .. tostring(kind),
          agent_kind = kind,
          machine_id = machine_id,
        })
        return
      end
      local response = deep(entry)
      if response.agent_kind == nil then
        response.agent_kind = kind
      end
      if response.machine_id == nil then
        response.machine_id = machine_id
      end
      if response.available == nil then
        response.available = true
      end
      respond(cb, nil, response)
    end,
  }

  services.sessions = {
    list = function(input, cb)
      record("sessions", "list", input)
      if maybe_error("sessions", "list", cb) then
        return
      end
      local machine_id = type(input) == "table" and input.machine_id or nil
      local sessions = {}
      for _, session in ipairs(state.sessions) do
        if machine_id == nil or machine_id == "" or machine_id == "all"
            or session.machine_id == machine_id then
          table.insert(sessions, deep(session))
        end
      end
      respond(cb, nil, { sessions = sessions })
    end,
    create = function(input, cb)
      record("sessions", "create", input)
      if maybe_error("sessions", "create", cb) then
        return
      end
      shell_counter = shell_counter + 1
      local id = "t-shell-" .. tostring(shell_counter)
      local session = {
        id = id,
        address = id,
        name = "herdr-shell-" .. tostring(shell_counter),
        title = (type(input) == "table" and input.title) or "shell",
        kind = "shell",
        role = "shell",
        status = "idle",
        machine_id = (type(input) == "table" and input.machine_id) or "local",
        cwd = type(input) == "table" and input.cwd or nil,
        persistent = true,
        labels = {
          ["herdr.kind"] = "shell",
          ["herdr.title"] = (type(input) == "table" and input.title) or "shell",
        },
      }
      table.insert(state.sessions, session)
      respond(cb, nil, deep(session))
    end,
    attach_info = function(input, cb)
      record("sessions", "attach_info", input)
      if maybe_error("sessions", "attach_info", cb) then
        return
      end
      local session = nil
      for _, item in ipairs(state.sessions) do
        if item.id == input.id or item.address == input.id then
          session = item
          break
        end
      end
      if not session then
        respond(cb, { kind = "not_found", message = "Session not found: " .. tostring(input.id) })
        return
      end
      local attach = {
        argv = { "sh", "-c", "printf 'herdr-ready'; sleep 5" },
        command = "sh -c \"printf 'herdr-ready'; sleep 5\"",
        detach_key = "ctrl+\\",
        persistent = true,
        id = session.address or session.id,
      }
      respond(cb, nil, { session = deep(session), attach = attach })
    end,
    close = function(input, cb)
      record("sessions", "close", input)
      if maybe_error("sessions", "close", cb) then
        return
      end
      respond(cb, nil, {
        id = input and input.id or nil,
        closed = true,
        detached = true,
        killed = false,
        persistent = true,
      })
    end,
    detach = function(input, cb)
      record("sessions", "detach", input)
      if maybe_error("sessions", "detach", cb) then
        return
      end
      respond(cb, nil, {
        id = input and input.id or nil,
        detached = true,
        killed = false,
        persistent = true,
      })
    end,
  }

  local function project_exists(project_id)
    for _, project in ipairs(state.projects) do
      if project.id == project_id then
        return true
      end
    end
    return false
  end

  local function inbox_counts(data)
    local unread = data.unread_count
    if type(unread) ~= "number" then
      unread = 0
      for _, message in ipairs(data.messages or {}) do
        if message.unread == true then
          unread = unread + 1
        end
      end
    end
    local urgent = data.urgent_count
    if type(urgent) ~= "number" then
      urgent = 0
      for _, message in ipairs(data.messages or {}) do
        local priority = tostring(message.priority or ""):lower()
        if priority == "urgent" or priority == "critical" or priority == "high" then
          urgent = urgent + 1
        end
      end
    end
    return unread, urgent
  end

  services.inbox = {
    list = function(input, cb)
      record("inbox", "list", input)
      if maybe_error("inbox", "list", cb) then
        return
      end
      if type(input) ~= "table" or input.project_id == nil or input.project_id == "" then
        respond(cb, { kind = "invalid_input", message = "project_id is required", field = "project_id" })
        return
      end
      if not project_exists(input.project_id) then
        respond(cb, { kind = "not_found", message = "Project not found: " .. tostring(input.project_id) })
        return
      end
      local data = state.inbox or { messages = {}, unread_count = 0, urgent_count = 0 }
      local messages = {}
      for _, message in ipairs(data.messages or {}) do
        local copy = deep(message)
        copy.body = nil
        table.insert(messages, copy)
      end
      local unread, urgent = inbox_counts(data)
      respond(cb, nil, {
        messages = messages,
        unread_count = unread,
        urgent_count = urgent,
      })
    end,
    read = function(input, cb)
      record("inbox", "read", input)
      if maybe_error("inbox", "read", cb) then
        return
      end
      if type(input) ~= "table" or input.project_id == nil or input.id == nil then
        respond(cb, { kind = "invalid_input", message = "project_id and id are required" })
        return
      end
      if not project_exists(input.project_id) then
        respond(cb, { kind = "not_found", message = "Project not found: " .. tostring(input.project_id) })
        return
      end
      local data = state.inbox or { messages = {}, unread_count = 0, urgent_count = 0 }
      local found = nil
      for _, message in ipairs(data.messages or {}) do
        if message.id == input.id then
          found = message
          break
        end
      end
      if not found then
        respond(cb, { kind = "not_found", message = "Message not found: " .. tostring(input.id) })
        return
      end
      if found.unread == true then
        found.unread = false
        if type(data.unread_count) == "number" and data.unread_count > 0 then
          data.unread_count = data.unread_count - 1
        end
      end
      respond(cb, nil, { message = deep(found) })
    end,
    respond = function(input, cb)
      record("inbox", "respond", input)
      if maybe_error("inbox", "respond", cb) then
        return
      end
      if type(input) ~= "table" then
        respond(cb, { kind = "invalid_input", message = "respond input must be a table" })
        return
      end
      if input.confirmed ~= true then
        respond(cb, { kind = "confirmation_required", message = "Explicit confirmation is required" })
        return
      end
      if input.project_id == nil or input.project_id == "" then
        respond(cb, { kind = "invalid_input", message = "project_id is required", field = "project_id" })
        return
      end
      if not project_exists(input.project_id) then
        respond(cb, { kind = "not_found", message = "Project not found: " .. tostring(input.project_id) })
        return
      end
      local data = state.inbox or { messages = {}, unread_count = 0, urgent_count = 0 }
      local found = nil
      for _, message in ipairs(data.messages or {}) do
        if message.id == input.id then
          found = message
          break
        end
      end
      if not found then
        respond(cb, { kind = "not_found", message = "Message not found: " .. tostring(input.id) })
        return
      end
      if found.stale == true then
        respond(cb, { kind = "stale", message = "Message is stale" })
        return
      end
      if found.decision ~= nil and found.decision ~= "" then
        respond(cb, { kind = "duplicate_decision", message = "Decision already recorded: " .. tostring(found.decision) })
        return
      end
      if input.planId ~= nil and found.planId ~= nil and input.planId ~= found.planId then
        respond(cb, { kind = "mismatch", message = "Plan mismatch", field = "planId" })
        return
      end
      if input.managerTerminal ~= nil and found.managerTerminal ~= nil
          and input.managerTerminal ~= found.managerTerminal then
        respond(cb, { kind = "mismatch", message = "Recipient mismatch", field = "managerTerminal" })
        return
      end
      if input.revision_token ~= nil and found.revision_token ~= nil
          and input.revision_token ~= found.revision_token then
        respond(cb, { kind = "stale", message = "Message revision changed", field = "revision_token" })
        return
      end
      local kind = tostring(found.kind or "message"):lower()
      local valid_actions = kind == "plan" and { approve = true, revise = true, reject = true }
        or { reply = true }
      if not valid_actions[input.action] then
        respond(cb, { kind = "invalid_action", message = "Action not allowed for this message" })
        return
      end
      if input.action == "reply" and tostring(input.note or ""):match("^%s*$") then
        respond(cb, { kind = "validation", message = "Reply note is required", field = "note" })
        return
      end
      local decision = input.action
      found.decision = decision
      if found.unread == true then
        found.unread = false
        if type(data.unread_count) == "number" and data.unread_count > 0 then
          data.unread_count = data.unread_count - 1
        end
      end
      respond(cb, nil, { sent = true, decision = decision })
    end,
  }

  services.dashboard = {
    get = function(input, cb)
      record("dashboard", "get", input)
      if maybe_error("dashboard", "get", cb) then
        return
      end
      if type(input) ~= "table" or input.project_id == nil or input.project_id == "" then
        respond(cb, { kind = "invalid_input", message = "project_id is required", field = "project_id" })
        return
      end
      if not project_exists(input.project_id) then
        respond(cb, { kind = "not_found", message = "Project not found: " .. tostring(input.project_id) })
        return
      end
      if type(state.dashboard) == "table" then
        respond(cb, nil, deep(state.dashboard))
        return
      end
      local manager = nil
      for _, session in ipairs(state.sessions) do
        if session.role == "manager" and session.project_id == input.project_id then
          manager = deep(session)
          break
        end
      end
      local workers = {}
      local needs_approval = 0
      for _, worker in ipairs(state.workers) do
        if worker.project_id == input.project_id then
          table.insert(workers, deep(worker))
          local status = tostring(worker.status or ""):lower()
          if status == "blocked" or status == "needs approval" then
            needs_approval = needs_approval + 1
          end
        end
      end
      respond(cb, nil, {
        available = true,
        manager = manager,
        workers = workers,
        counts = {
          total = #workers,
          needs_approval = needs_approval,
        },
      })
    end,
  }

  services.pulls = {
    list = function(input, cb)
      record("pulls", "list", input)
      if maybe_error("pulls", "list", cb) then
        return
      end
      if type(input) ~= "table" or input.project_id == nil or input.project_id == "" then
        respond(cb, { kind = "invalid_input", message = "project_id is required", field = "project_id" })
        return
      end
      if not project_exists(input.project_id) then
        respond(cb, { kind = "not_found", message = "Project not found: " .. tostring(input.project_id) })
        return
      end
      respond(cb, nil, { pulls = deep(state.pulls or {}) })
    end,
    get = function(input, cb)
      record("pulls", "get", input)
      if maybe_error("pulls", "get", cb) then
        return
      end
      if type(input) ~= "table" or input.project_id == nil or input.number == nil then
        respond(cb, { kind = "invalid_input", message = "project_id and number are required" })
        return
      end
      if not project_exists(input.project_id) then
        respond(cb, { kind = "not_found", message = "Project not found: " .. tostring(input.project_id) })
        return
      end
      local found = nil
      for _, pull in ipairs(state.pulls or {}) do
        if tostring(pull.number) == tostring(input.number) then
          found = pull
          break
        end
      end
      if not found then
        respond(cb, { kind = "not_found", message = "Pull request not found: " .. tostring(input.number) })
        return
      end
      respond(cb, nil, { pull = deep(found) })
    end,
  }

  return services, state, calls
end

function M.calls_for(calls, service, method)
  local out = {}
  for _, call in ipairs(calls) do
    if call.service == service and call.method == method then
      table.insert(out, call)
    end
  end
  return out
end

function M.count_calls(calls, service, method)
  return #M.calls_for(calls, service, method)
end

return M
