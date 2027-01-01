-- Selected project dashboard: live manager/worker records, worker-only
-- totals and approval counts, and explicit availability for offline machines.

local E = require("herdrctl.core.errors")
local U = require("herdrctl.core.util")
local Normalize = require("herdrctl.core.normalize")
local ProjectExec = require("herdrctl.core.project_exec")

local M = {}

local config = {}
local exec_obj

local function rebuild()
  exec_obj = ProjectExec.new(config)
end

function M.configure(input)
  config = vim.deepcopy(type(input) == "table" and input or {})
  rebuild()
  return M
end

rebuild()

local function find_machine_entry(machine, ls_result)
  if type(ls_result) ~= "table" or type(ls_result.machines) ~= "table" then
    return nil
  end
  for _, raw in ipairs(ls_result.machines) do
    if type(raw) == "table"
      and (raw.name == machine or raw.id == machine or raw.label == machine)
    then
      return raw
    end
  end
  return nil
end

local function machine_entry_from_results(machine, worker_result, manager_result)
  return find_machine_entry(machine, worker_result) or find_machine_entry(machine, manager_result)
end

local function normalize_worker(raw, project_id)
  local worker = Normalize.session(raw, {
    role = "worker",
    kind = "worker",
    project_id = project_id,
  })
  worker.role = "worker"
  worker.kind = worker.agent_kind or worker.agent or "worker"
  worker.project_id = project_id
  worker.persistent = true
  return worker
end

local function normalize_manager(raw, project)
  local manager = Normalize.session(raw, {
    role = "manager",
    kind = "manager",
    project_id = project.id,
  })
  manager.role = "manager"
  manager.kind = manager.agent_kind or manager.agent or "manager"
  manager.project_id = project.id
  manager.persistent = true
  if type(project.name) == "string" and project.name ~= "" then
    manager.name = project.name .. " manager"
    manager.title = project.name .. " manager"
  end
  return manager
end

local function unavailable_result(reason, machine_state)
  local result = {
    manager = nil,
    workers = {},
    counts = {
      total = 0,
      needs_approval = 0,
    },
    available = false,
    reason = reason,
  }
  if machine_state ~= nil then
    result.machine_state = machine_state
  end
  return result
end

function M.get(input, cb)
  input, cb = U.normalize_args(input, cb)
  local finish = U.once(cb)
  U.spawn(function()
    if type(input) ~= "table" then
      return finish(E.new("invalid_input", "dashboard.get input must be a table"))
    end
    local project_id = U.trim(input.project_id)
    if type(project_id) ~= "string" or project_id == "" then
      return finish(E.new("invalid_input", "project_id is required.", { field = "project_id" }))
    end
    local project, project_err = exec_obj:load_project(project_id)
    if not project then
      return finish(project_err)
    end
    local project_machine = ProjectExec.project_machine(project)

    exec_obj:list_labeled_terminals(project_id, "worker", function(worker_err, worker_raws, worker_result)
      if worker_err then
        return finish(worker_err)
      end
      exec_obj:list_labeled_terminals(project_id, "manager", function(manager_err, manager_raws, manager_result)
        if manager_err then
          return finish(manager_err)
        end

        local workers = {}
        for _, raw in ipairs(worker_raws or {}) do
          if type(raw) == "table" then
            local address = raw.address or raw.id
            if type(address) == "string" and address ~= "" then
              local worker = normalize_worker(raw, project_id)
              if worker.machine_id == project_machine then
                workers[#workers + 1] = worker
              end
            end
          end
        end

        local manager
        for _, raw in ipairs(manager_raws or {}) do
          if type(raw) == "table" then
            local address = raw.address or raw.id
            if type(address) == "string" and address ~= "" then
              local candidate = normalize_manager(raw, project)
              if candidate.machine_id == project_machine then
                manager = candidate
                break
              end
            end
          end
        end

        if project_machine ~= "local" then
          local entry = machine_entry_from_results(project_machine, worker_result, manager_result)
          if entry ~= nil then
            local state = type(entry.state) == "string" and entry.state or "unknown"
            if state ~= "connected" then
              return finish(nil, unavailable_result(
                string.format("Machine '%s' is not connected (state=%s).", project_machine, state),
                state
              ))
            end
          elseif #workers == 0 and manager == nil then
            -- An offline remote machine can return an empty hc ls result with
            -- no terminals; do not present that as a confirmed zero workforce.
            return finish(nil, unavailable_result(
              string.format("Machine '%s' is not connected or has no live Herdr data.", project_machine),
              "unknown"
            ))
          end
        end

        local needs_approval = 0
        for _, worker in ipairs(workers) do
          if worker.needs_approval == true then
            needs_approval = needs_approval + 1
          end
        end

        finish(nil, {
          manager = manager,
          workers = workers,
          counts = {
            total = #workers,
            needs_approval = needs_approval,
          },
          available = true,
        })
      end)
    end)
  end, function(err) finish(err) end)
end

return M
