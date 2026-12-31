-- Normalization of hc CLI JSON output into stable JSON-like service records.

local U = require("herdrctl.core.util")

local M = {}

function M.machine_id_from_address(address)
  if type(address) == "string" then
    local prefix = address:match("^([^/]+)/")
    if prefix and prefix ~= "" then
      return prefix
    end
  end
  return "local"
end

-- Accepts both `hc ls --json` compact summaries and full Terminal objects.
function M.session(raw, opts)
  opts = type(opts) == "table" and opts or {}
  raw = type(raw) == "table" and raw or {}
  local labels = U.normalize_labels(raw.labels)
  local address = raw.address or raw.id or opts.address or ""
  if type(address) ~= "string" then
    address = tostring(address)
  end

  local status_detail = type(raw.status) == "table" and raw.status or nil
  local status = type(raw.status) == "string" and raw.status
    or (status_detail and status_detail.state)
    or nil

  local foreground = type(raw.foreground) == "table" and raw.foreground or nil
  local name = raw.name
  if type(name) ~= "string" or name == "" then
    name = raw.title
  end
  if type(name) ~= "string" or name == "" then
    name = labels["herdr.title"]
  end
  if type(name) ~= "string" or name == "" then
    name = address
  end

  local agent = raw.agent
  if type(agent) ~= "string" or agent == "" then
    agent = labels["herdr.agent"] or labels["agent"]
  end
  if (type(agent) ~= "string" or agent == "") and status_detail then
    agent = status_detail.app
  end
  if (type(agent) ~= "string" or agent == "") and foreground then
    agent = foreground.name
  end

  local title = raw.title
  if type(title) ~= "string" or title == "" then
    title = labels["herdr.title"]
  end
  if type(title) ~= "string" or title == "" then
    title = name
  end

  local machine_id = raw.machine_id
  if type(machine_id) ~= "string" or machine_id == "" then
    machine_id = opts.machine_id or M.machine_id_from_address(address)
  end

  local role = labels["herdr.role"] or raw.role or opts.role
  local worker_role = labels["herdr.worker-role"] or raw.worker_role
  local project_id = labels["herdr.project"] or raw.project_id or opts.project_id
  local kind = labels["herdr.kind"] or raw.kind or opts.kind
  local agent_kind = labels["herdr.agent"] or raw.agent_kind or raw.agent
  local model = labels["herdr.model"] or raw.model or labels["model"]

  if opts.labels then
    for k, v in pairs(opts.labels) do
      labels[k] = tostring(v)
    end
    role = role or labels["herdr.role"]
    worker_role = worker_role or labels["herdr.worker-role"]
    project_id = project_id or labels["herdr.project"]
    kind = kind or labels["herdr.kind"]
    agent = agent or labels["herdr.agent"]
    agent_kind = agent_kind or labels["herdr.agent"]
    model = model or labels["herdr.model"]
  end

  if worker_role ~= nil then
    worker_role = tostring(worker_role)
  end

  local session = {
    id = address,
    address = address,
    machine_id = machine_id,
    name = name,
    title = title,
    agent = agent,
    agent_kind = agent_kind,
    model = model,
    role = role,
    worker_role = worker_role,
    kind = kind,
    cwd = raw.cwd,
    state = raw.state or "live",
    status = status,
    turn = raw.turn,
    where = raw.where or labels["where"],
    parent = raw.parent,
    project_id = project_id,
    persistent = true,
    labels = labels,
  }
  if status_detail then
    session.status_detail = {
      app = status_detail.app,
      state = status_detail.state,
      kind = status_detail.kind,
      msg = status_detail.msg,
      title = status_detail.title,
      progress = status_detail.progress,
    }
  end
  return session
end

function M.terminals_from_list(result)
  if type(result) ~= "table" or type(result.terminals) ~= "table" then
    return nil
  end
  return result.terminals
end

return M
