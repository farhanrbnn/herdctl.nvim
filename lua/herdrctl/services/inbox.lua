-- Repository inbox: bounded reads of herdr-inbox Markdown messages in the
-- Git common directory, persisted read/decision state, durable cross-process
-- send reservations, and explicitly confirmed Herdr actions with revision and
-- live-manager revalidation.

local E = require("herdrctl.core.errors")
local Storage = require("herdrctl.core.storage")
local U = require("herdrctl.core.util")
local Normalize = require("herdrctl.core.normalize")
local ProjectExec = require("herdrctl.core.project_exec")
local InboxCore = require("herdrctl.core.inbox")

local M = {}

local config = {}
local exec_obj
local state_storage
local operation_queues = {}

local DEFAULT_TIMEOUT_MS = 30000
local DEFAULT_LOCK_TIMEOUT_MS = 2000
local DEFAULT_LOCK_STALE_MS = 5000

local function positive_number(value, fallback)
  if type(value) == "number" and value > 0 then
    return value
  end
  return fallback
end

local function rebuild()
  exec_obj = ProjectExec.new(config)
  state_storage = Storage.new({
    path = config.inbox_state_path or Storage.default_inbox_state_path({ data_dir = config.data_dir }),
  })
end

function M.configure(input)
  config = vim.deepcopy(type(input) == "table" and input or {})
  operation_queues = {}
  rebuild()
  return M
end

rebuild()

local function enqueue(project_id, task)
  local queue = operation_queues[project_id]
  if not queue then
    queue = { tasks = {} }
    operation_queues[project_id] = queue
  end
  queue.tasks[#queue.tasks + 1] = task
  if #queue.tasks > 1 then
    return
  end
  local function run_next()
    local current = queue.tasks[1]
    if not current then
      operation_queues[project_id] = nil
      return
    end
    local released = false
    local function release()
      if released then
        return
      end
      released = true
      table.remove(queue.tasks, 1)
      if #queue.tasks > 0 then
        vim.schedule(run_next)
      else
        operation_queues[project_id] = nil
      end
    end
    local ok, thrown = xpcall(function()
      current.run(release)
    end, debug.traceback)
    if not ok then
      release()
      if type(current.on_error) == "function" then
        current.on_error(E.new("internal_error", tostring(thrown)))
      end
    end
  end
  run_next()
end

local function acquire_state_lock(cb)
  Storage.acquire_lock(state_storage.path .. ".lock", {
    timeout_ms = positive_number(config.state_lock_timeout_ms, DEFAULT_LOCK_TIMEOUT_MS),
    stale_ms = positive_number(config.state_lock_stale_ms, DEFAULT_LOCK_STALE_MS),
  }, cb)
end

local function load_state()
  local data, err = state_storage:load({ version = 1, repositories = {} })
  if err then
    return nil, err
  end
  if type(data) ~= "table" then
    return nil, E.new("storage_corrupt", "Inbox state storage must contain a JSON object: " .. tostring(state_storage.path), {
      path = state_storage.path,
    })
  end
  local repositories = data.repositories
  if repositories == nil then
    repositories = {}
  end
  if type(repositories) ~= "table" then
    return nil, E.new("storage_corrupt", "Inbox state storage has a malformed repositories map: " .. tostring(state_storage.path), {
      path = state_storage.path,
    })
  end
  return { version = 1, repositories = repositories }, nil
end

local function repo_state(state, key, create)
  local entry = state.repositories[key]
  if type(entry) ~= "table" then
    if not create then
      return nil, nil
    end
    entry = { reads = {}, decisions = {} }
    state.repositories[key] = entry
  end
  if entry.reads == nil then
    entry.reads = {}
  end
  if entry.decisions == nil then
    entry.decisions = {}
  end
  if type(entry.reads) ~= "table" or type(entry.decisions) ~= "table" then
    return nil, E.new("storage_corrupt", "Inbox state repository entry is malformed.", {
      path = state_storage.path,
    })
  end
  return entry, nil
end

local function repository_key(machine, common_dir)
  return U.file_sha256(tostring(machine) .. "\0" .. tostring(common_dir))
end

local function reservation_dir()
  return vim.fn.fnamemodify(state_storage.path, ":h") .. "/inbox-reservations"
end

local function reservation_path(repo_key, message_id)
  return reservation_dir() .. "/" .. tostring(repo_key) .. "-" .. U.file_sha256(tostring(message_id)):sub(1, 32) .. ".json"
end

local function load_reservation(path)
  local storage = Storage.new({ path = path })
  local data, err = storage:load(nil)
  if err then
    return nil, err
  end
  if data == nil then
    return nil, nil
  end
  if type(data) ~= "table" then
    return nil, E.new("storage_corrupt", "Inbox send reservation must contain a JSON object: " .. tostring(path), {
      path = path,
    })
  end
  return data, nil
end

local function read_existing_reservation(path)
  local stat, stat_err = vim.uv.fs_lstat(path)
  if not stat then
    local reason = tostring(stat_err or "")
    if reason:find("ENOENT", 1, true) or reason:lower():find("no such file", 1, true) then
      return nil, nil, false
    end
    return nil, E.new("storage_error", "Failed to inspect inbox send reservation: " .. path, {
      path = path,
      cause = reason,
    }), true
  end
  local record, err = load_reservation(path)
  if err then
    return nil, err, true
  end
  if record == nil then
    return nil, E.new("storage_corrupt", "Inbox send reservation is empty: " .. path, {
      path = path,
    }), true
  end
  return record, nil, true
end

local function save_reservation(path, record)
  local storage = Storage.new({ path = path })
  local ok, err = storage:save(record)
  if not ok then
    return nil, err
  end
  return true, nil
end

local function reservation_block_error(existing, message)
  local status = type(existing) == "table" and tostring(existing.status or "reserved") or "reserved"
  local id = existing and existing.message_id or (message and message.id)
  if status == "delivered" then
    return E.new("duplicate", string.format(
      "Decision for message '%s' was already delivered; duplicate sends are blocked.",
      tostring(id)), {
      field = "id",
      id = id,
      plan_id = existing and existing.plan_id or (message and message.planId) or nil,
      decision = existing and existing.action or nil,
      action = existing and existing.action or nil,
      revision_token = existing and existing.revision_token or (message and message.revision_token) or nil,
      delivered = true,
      sent = true,
      uncertain = false,
      reservation_status = "delivered",
    })
  end
  return E.new("uncertain_delivery", string.format(
    "A previous send attempt for message '%s' has uncertain delivery (reservation status=%s); verify the manager terminal before retrying.",
    tostring(id), status), {
    field = "id",
    id = id,
    plan_id = existing and existing.plan_id or (message and message.planId) or nil,
    action = existing and existing.action or nil,
    revision_token = existing and existing.revision_token or (message and message.revision_token) or nil,
    sent = false,
    delivered = false,
    uncertain = true,
    delivery_uncertain = true,
    reservation_status = status,
  })
end

local function make_reservation(repo_key, message, action, note)
  local now = U.iso8601()
  return {
    version = 1,
    repo_key = repo_key,
    message_id = message.id,
    plan_id = message.planId,
    manager_terminal = message.managerTerminal,
    revision_token = message.revision_token,
    action = action,
    note = note ~= "" and note or nil,
    status = "reserved",
    created_at = now,
    updated_at = now,
    pid = vim.fn.getpid(),
  }
end

local function snapshot_limits()
  local max_messages, max_message_bytes, max_total_bytes = InboxCore.snapshot_limits(config)
  return max_messages, max_message_bytes, max_total_bytes
end

local function read_snapshot(project, cb)
  local machine = ProjectExec.project_machine(project)
  local max_messages, max_message_bytes, max_total_bytes = snapshot_limits()
  local limits = {
    max_messages = max_messages,
    max_message_bytes = max_message_bytes,
    max_total_bytes = max_total_bytes,
  }
  local function finish_snapshot(common_dir, files, read_err)
    if read_err then
      return cb(read_err, nil)
    end
    local messages, by_id, parse_err = InboxCore.parse_messages(files)
    if parse_err then
      return cb(parse_err, nil)
    end
    InboxCore.annotate_revisions(messages)
    cb(nil, {
      common_dir = common_dir,
      messages = messages,
      by_id = by_id,
    })
  end

  if machine == "local" then
    exec_obj:resolve_local_common_dir(project.path, function(err, common_dir)
      if err then
        return cb(err, nil)
      end
      local files, read_err = InboxCore.read_local_inbox(common_dir, limits)
      finish_snapshot(common_dir, files, read_err)
    end)
    return
  end

  local args = {
    project.path,
    tostring(max_messages),
    tostring(max_message_bytes),
    tostring(max_total_bytes),
  }
  exec_obj:run_remote_script(machine, InboxCore.remote_snapshot_script(), args, {
    context = "Reading project inbox",
  }, function(err, out)
    if err then
      return cb(err, nil)
    end
    if out.code ~= 0 then
      local stderr = U.trim(out.stderr) or ""
      local message = string.format("Reading project inbox on machine '%s' failed with exit code %s", machine, tostring(out.code))
      if stderr ~= "" then
        message = message .. ": " .. stderr
      end
      return cb(E.new("hc_failed", message, {
        machine_id = machine,
        exit_code = out.code,
        stderr = stderr,
      }), nil)
    end
    local snapshot, parse_err = InboxCore.parse_snapshot_output(out.stdout)
    if parse_err then
      return cb(parse_err, nil)
    end
    finish_snapshot(snapshot.common_dir, snapshot.files, nil)
  end)
end

local function public_message(message, repo, repo_key)
  local read_entry = repo and type(repo.reads) == "table" and repo.reads[message.id] or nil
  local decision_entry = repo and type(repo.decisions) == "table" and repo.decisions[message.id] or nil
  if type(decision_entry) ~= "table" and type(repo_key) == "string" then
    local reserved = load_reservation(reservation_path(repo_key, message.id))
    if type(reserved) == "table" and reserved.status == "delivered" then
      decision_entry = {
        action = reserved.action,
        revision_token = reserved.revision_token,
      }
    end
  end
  local unread = true
  if type(read_entry) == "table" and read_entry.revision_token == message.revision_token then
    unread = false
  end
  local stale = message.superseded == true
  if type(decision_entry) == "table" and decision_entry.revision_token ~= message.revision_token then
    stale = true
  end
  local decision
  if type(decision_entry) == "table" and type(decision_entry.action) == "string" then
    decision = decision_entry.action
  end
  return {
    id = message.id,
    planId = message.planId,
    kind = message.kind,
    title = message.title,
    priority = message.priority,
    createdAt = message.createdAt,
    managerTerminal = message.managerTerminal,
    unread = unread,
    stale = stale,
    decision = decision,
    revision_token = message.revision_token,
  }
end

local function sort_messages(messages)
  table.sort(messages, function(a, b)
    local a_created = tostring(a.createdAt or "")
    local b_created = tostring(b.createdAt or "")
    if a_created ~= b_created then
      return a_created > b_created
    end
    return tostring(a.id or "") < tostring(b.id or "")
  end)
end

local function not_found_message(id)
  return E.new("not_found", "Inbox message not found: " .. tostring(id), {
    field = "id",
    id = id,
  })
end

local function mismatch_error(field, expected, actual, message)
  return E.new("mismatch", string.format("Message identity mismatch for %s: expected '%s', current message has '%s'.",
    field, tostring(expected), tostring(actual)), {
    field = field,
    expected = expected,
    actual = actual,
    message_id = message and message.id or nil,
  })
end

local function stale_revision_error(message, reason)
  return E.new("stale", string.format("Message '%s' is stale (%s); reopen the current revision and confirm again.",
    tostring(message.id), tostring(reason)), {
    field = "revision_token",
    id = message.id,
    plan_id = message.planId,
    revision_token = message.revision_token,
    reason = reason,
  })
end

local function duplicate_error(message, existing)
  return E.new("duplicate", string.format("Decision for message '%s' at this revision was already recorded (action=%s); duplicate decisions are blocked.",
    tostring(message.id), tostring(existing and existing.action or "")), {
    field = "id",
    id = message.id,
    plan_id = message.planId,
    decision = existing and existing.action or nil,
    revision_token = message.revision_token,
    delivered = true,
    uncertain = false,
  })
end

function M.list(input, cb)
  input, cb = U.normalize_args(input, cb)
  local finish = U.once(cb)
  U.spawn(function()
    if type(input) ~= "table" then
      return finish(E.new("invalid_input", "inbox.list input must be a table"))
    end
    local project_id = U.trim(input.project_id)
    if type(project_id) ~= "string" or project_id == "" then
      return finish(E.new("invalid_input", "project_id is required.", { field = "project_id" }))
    end
    local project, project_err = exec_obj:load_project(project_id)
    if not project then
      return finish(project_err)
    end
    read_snapshot(project, function(snapshot_err, snapshot)
      if snapshot_err then
        return finish(snapshot_err)
      end
      local state, state_err = load_state()
      if not state then
        return finish(state_err)
      end
      local machine = ProjectExec.project_machine(project)
      local key = repository_key(machine, snapshot.common_dir)
      local repo = repo_state(state, key, false)
      local messages = {}
      local unread_count = 0
      local urgent_count = 0
      for _, message in ipairs(snapshot.messages) do
        local public = public_message(message, repo, key)
        if public.unread then
          unread_count = unread_count + 1
        end
        if InboxCore.is_urgent_priority(message.priority) then
          urgent_count = urgent_count + 1
        end
        messages[#messages + 1] = public
      end
      sort_messages(messages)
      finish(nil, {
        messages = messages,
        unread_count = unread_count,
        urgent_count = urgent_count,
      })
    end)
  end, function(err) finish(err) end)
end

local function read_run(project_id, id, done)
  local project, project_err = exec_obj:load_project(project_id)
  if not project then
    return done(project_err)
  end
  read_snapshot(project, function(snapshot_err, snapshot)
    if snapshot_err then
      return done(snapshot_err)
    end
    local message = snapshot.by_id[id]
    if not message then
      return done(not_found_message(id))
    end
    local machine = ProjectExec.project_machine(project)
    local key = repository_key(machine, snapshot.common_dir)
    acquire_state_lock(function(lock_err, release_lock)
      if lock_err then
        return done(lock_err)
      end
      local lock_released = false
      local function release_once()
        if lock_released then
          return
        end
        lock_released = true
        release_lock()
      end
      local ok, thrown = xpcall(function()
        local state, state_err = load_state()
        if not state then
          release_once()
          return done(state_err)
        end
        local repo, repo_err = repo_state(state, key, true)
        if not repo then
          release_once()
          return done(repo_err)
        end
        -- Recover a delivered decision from durable reservations if a prior
        -- post-send state write failed.
        local res_path = reservation_path(key, id)
        local reserved = select(1, read_existing_reservation(res_path))
        if type(reserved) == "table" and reserved.status == "delivered" then
          local existing = repo.decisions[id]
          if type(existing) ~= "table" or existing.revision_token ~= reserved.revision_token then
            repo.decisions[id] = {
              action = reserved.action,
              note = reserved.note,
              revision_token = reserved.revision_token,
              plan_id = reserved.plan_id,
              manager_terminal = reserved.manager_terminal,
              decided_at = reserved.delivered_at or reserved.updated_at or U.iso8601(),
            }
          end
        end
        repo.reads[id] = {
          revision_token = message.revision_token,
          read_at = U.iso8601(),
        }
        local saved, save_err = state_storage:save(state)
        if not saved then
          release_once()
          return done(save_err)
        end
        release_once()
        local public = public_message(message, repo, key)
        public.body = message.body
        done(nil, { message = public })
      end, debug.traceback)
      if not ok then
        release_once()
        done(E.new("internal_error", tostring(thrown)))
      end
    end)
  end)
end

function M.read(input, cb)
  input, cb = U.normalize_args(input, cb)
  local finish = U.once(cb)
  U.spawn(function()
    if type(input) ~= "table" then
      return finish(E.new("invalid_input", "inbox.read input must be a table"))
    end
    local project_id = U.trim(input.project_id)
    if type(project_id) ~= "string" or project_id == "" then
      return finish(E.new("invalid_input", "project_id is required.", { field = "project_id" }))
    end
    local id, id_err = InboxCore.validate_id(input.id)
    if not id then
      return finish(E.new("invalid_input", "Invalid message id: " .. tostring(id_err), {
        field = "id",
      }))
    end
    enqueue("inbox-state", {
      run = function(release)
        local completed = false
        local function done(err, result)
          if completed then
            return
          end
          completed = true
          release()
          finish(err, result)
        end
        read_run(project_id, id, done)
      end,
      on_error = function(err) finish(err) end,
    })
  end, function(err) finish(err) end)
end

local function validate_manager_result(got, project, target)
  local result = got
  if type(result) ~= "table" then
    return nil, E.new("invalid_output", "hc get returned malformed manager terminal data.", {
      manager_terminal = target,
    })
  end
  local address = result.address or result.id
  if type(address) ~= "string" or address == "" or address ~= target then
    return nil, E.new("manager_mismatch", string.format("hc get returned manager address '%s' instead of '%s'; refusing to redirect to another manager.",
      tostring(address), tostring(target)), {
      field = "managerTerminal",
      project_id = project.id,
      expected_address = target,
      actual_address = address,
    })
  end
  if result.state ~= "live" then
    return nil, E.new("manager_unavailable", string.format("Project manager terminal '%s' is not live (state=%s).",
      tostring(target), tostring(result.state)), {
      project_id = project.id,
      manager_terminal = target,
      state = result.state,
    })
  end
  local labels = type(result.labels) == "table" and result.labels or nil
  if not labels or labels["herdr.project"] ~= project.id or labels["herdr.role"] ~= "manager" then
    return nil, E.new("manager_mismatch", string.format("Terminal '%s' is not labelled as the manager for project '%s'.",
      tostring(target), tostring(project.id)), {
      field = "labels",
      project_id = project.id,
      manager_terminal = target,
    })
  end
  local machine = Normalize.machine_id_from_address(address)
  local project_machine = ProjectExec.project_machine(project)
  if machine ~= project_machine then
    return nil, E.new("manager_mismatch", string.format("Manager terminal '%s' is on machine '%s', not project machine '%s'.",
      tostring(target), tostring(machine), tostring(project_machine)), {
      field = "machine_id",
      project_id = project.id,
      manager_terminal = target,
      expected_machine = project_machine,
      actual_machine = machine,
    })
  end
  if type(result.machine_id) == "string" and result.machine_id ~= "" and result.machine_id ~= machine then
    return nil, E.new("manager_mismatch", string.format("hc get reported machine '%s' for '%s', expected machine '%s'.",
      result.machine_id, tostring(target), tostring(machine)), {
      field = "machine_id",
      project_id = project.id,
      manager_terminal = target,
    })
  end
  return { address = target, raw = result, verified_by = "hc_get" }, nil
end

local function verify_live_manager(project, target, cb)
  local project_id = project.id
  local project_machine = ProjectExec.project_machine(project)
  exec_obj:list_labeled_terminals(project_id, "manager", function(err, raws)
    if err then
      return cb(err, nil)
    end
    local live_rows = {}
    for _, raw in ipairs(raws) do
      if type(raw) == "table" then
        local address = raw.address or raw.id
        if type(address) == "string" and address ~= "" then
          local state = raw.state
          if state == nil or state == "live" then
            local labels = type(raw.labels) == "table" and raw.labels or nil
            local has_labels = labels ~= nil and next(labels) ~= nil
            if not has_labels
              or (labels["herdr.project"] == project_id and labels["herdr.role"] == "manager")
            then
              live_rows[#live_rows + 1] = {
                raw = raw,
                address = address,
                labels = labels,
                has_labels = has_labels,
                machine = Normalize.machine_id_from_address(address),
              }
            end
          end
        end
      end
    end
    if #live_rows == 0 then
      return cb(E.new("manager_unavailable", string.format("No live project manager terminal was found for project '%s'.", tostring(project_id)), {
        project_id = project_id,
        manager_terminal = target,
      }), nil)
    end

    local target_rows = {}
    local other_addresses = {}
    for _, row in ipairs(live_rows) do
      if row.address == target then
        target_rows[#target_rows + 1] = row
      else
        other_addresses[#other_addresses + 1] = row.address
      end
    end
    if #target_rows == 0 then
      return cb(E.new("manager_mismatch", string.format("Recipient '%s' is not the live manager for project '%s' on machine '%s'%s.",
        tostring(target), tostring(project_id), tostring(project_machine),
        #other_addresses > 0 and ("; live manager terminal is " .. table.concat(other_addresses, ", ")) or ""), {
        field = "managerTerminal",
        project_id = project_id,
        manager_terminal = target,
        live_manager_addresses = other_addresses,
      }), nil)
    end

    local compact = false
    for _, row in ipairs(target_rows) do
      if row.machine ~= project_machine then
        return cb(E.new("manager_mismatch", string.format("Manager terminal '%s' is on machine '%s', not project machine '%s'.",
          tostring(target), tostring(row.machine), tostring(project_machine)), {
          field = "machine_id",
          project_id = project_id,
          manager_terminal = target,
          expected_machine = project_machine,
          actual_machine = row.machine,
        }), nil)
      end
      if row.has_labels then
        if row.labels["herdr.project"] ~= project_id or row.labels["herdr.role"] ~= "manager" then
          return cb(E.new("manager_mismatch", string.format("Terminal '%s' does not carry the exact project manager labels.",
            tostring(target)), {
            field = "labels",
            project_id = project_id,
            manager_terminal = target,
          }), nil)
        end
      else
        compact = true
      end
    end

    local ambiguous = #live_rows > 1 or #target_rows > 1
    if compact or ambiguous then
      exec_obj:get_terminal(target, function(get_err, got)
        if get_err then
          if get_err.kind == "not_found" then
            return cb(E.new("manager_unavailable", string.format("Live manager terminal '%s' could not be verified with hc get: %s",
              tostring(target), tostring(get_err.message)), {
              project_id = project_id,
              manager_terminal = target,
              cause_kind = get_err.kind,
            }), nil)
          end
          return cb(get_err, nil)
        end
        local verified, verify_err = validate_manager_result(got, project, target)
        if verify_err then
          return cb(verify_err, nil)
        end
        cb(nil, verified)
      end)
      return
    end

    cb(nil, { address = target, raw = target_rows[1].raw, verified_by = "ls_labels" })
  end)
end

local function check_existing_reservation(res_path, message)
  local existing, res_err, exists = read_existing_reservation(res_path)
  if res_err then
    return nil, E.new("uncertain_delivery", string.format(
      "A send reservation exists for message '%s' but could not be read; refusing to send. %s",
      tostring(message.id), tostring(res_err.message)), {
      field = "id",
      id = message.id,
      sent = false,
      delivered = false,
      uncertain = true,
      delivery_uncertain = true,
      reservation_corrupt = true,
      cause_kind = res_err.kind,
    })
  end
  if exists and existing ~= nil then
    return nil, reservation_block_error(existing, message)
  end
  return true, nil
end

local function respond_run(project_id, input, done)
  local project, project_err = exec_obj:load_project(project_id)
  if not project then
    return done(project_err)
  end
  local machine = ProjectExec.project_machine(project)
  read_snapshot(project, function(snapshot_err, snapshot)
    if snapshot_err then
      return done(snapshot_err)
    end
    local message = snapshot.by_id[input.id]
    if not message then
      return done(not_found_message(input.id))
    end
    if message.planId ~= input.planId then
      return done(mismatch_error("planId", input.planId, message.planId, message))
    end
    if message.managerTerminal ~= input.managerTerminal then
      return done(mismatch_error("managerTerminal", input.managerTerminal, message.managerTerminal, message))
    end
    if message.revision_token ~= input.revision_token then
      return done(stale_revision_error(message, "revision token does not match current content"))
    end
    local action, note, action_err = InboxCore.validate_action(message.kind, input.action, input.note)
    if action_err then
      return done(action_err)
    end
    if message.superseded then
      return done(stale_revision_error(message, "superseded plan revision"))
    end
    local key = repository_key(machine, snapshot.common_dir)
    local state, state_err = load_state()
    if not state then
      return done(state_err)
    end
    local repo, repo_err = repo_state(state, key, false)
    if repo_err then
      return done(repo_err)
    end
    local existing = repo and repo.decisions[message.id]
    if type(existing) == "table" and existing.revision_token == message.revision_token then
      return done(duplicate_error(message, existing))
    end
    local existing_res_ok, existing_res_err = check_existing_reservation(reservation_path(key, message.id), message)
    if not existing_res_ok then
      return done(existing_res_err)
    end

    verify_live_manager(project, input.managerTerminal, function(manager_err, manager)
      if manager_err then
        return done(manager_err)
      end
      if not manager or manager.address ~= input.managerTerminal then
        return done(E.new("manager_mismatch", "Live project manager identity could not be confirmed.", {
          field = "managerTerminal",
          project_id = project_id,
          manager_terminal = input.managerTerminal,
        }))
      end
      -- Re-read all messages for this plan before delivery to catch a newly
      -- superseded revision and any content or state change.
      read_snapshot(project, function(fresh_err, fresh)
        if fresh_err then
          return done(fresh_err)
        end
        local fresh_message = fresh.by_id[input.id]
        if not fresh_message then
          return done(not_found_message(input.id))
        end
        if fresh_message.planId ~= input.planId then
          return done(mismatch_error("planId", input.planId, fresh_message.planId, fresh_message))
        end
        if fresh_message.managerTerminal ~= input.managerTerminal then
          return done(mismatch_error("managerTerminal", input.managerTerminal, fresh_message.managerTerminal, fresh_message))
        end
        if fresh_message.revision_token ~= input.revision_token then
          return done(stale_revision_error(fresh_message, "revision token changed before send"))
        end
        if fresh_message.superseded then
          return done(stale_revision_error(fresh_message, "superseded plan revision"))
        end
        local fresh_action, fresh_note, fresh_action_err = InboxCore.validate_action(fresh_message.kind, action, input.note)
        if fresh_action_err then
          return done(fresh_action_err)
        end
        local fresh_key = repository_key(machine, fresh.common_dir)
        local res_path = reservation_path(fresh_key, fresh_message.id)

        acquire_state_lock(function(lock_err, release_lock)
          if lock_err then
            return done(E.copy(lock_err, {
              sent = false,
              message_id = fresh_message.id,
              action = fresh_action,
            }), nil)
          end
          local lock_released = false
          local function release_once()
            if lock_released then
              return
            end
            lock_released = true
            release_lock()
          end
          local lock_ok, lock_thrown = xpcall(function()
            local fresh_state, fresh_state_err = load_state()
            if not fresh_state then
              release_once()
              return done(fresh_state_err)
            end
            local fresh_repo, fresh_repo_err = repo_state(fresh_state, fresh_key, false)
            if fresh_repo_err then
              release_once()
              return done(fresh_repo_err)
            end
            local fresh_existing = fresh_repo and fresh_repo.decisions[fresh_message.id]
            if type(fresh_existing) == "table" and fresh_existing.revision_token == fresh_message.revision_token then
              release_once()
              return done(duplicate_error(fresh_message, fresh_existing))
            end
            local reservation = make_reservation(fresh_key, fresh_message, fresh_action, fresh_note)
            local created, create_err = Storage.create_exclusive(res_path, reservation)
            if not created then
              release_once()
              if create_err.exists or create_err.kind == "state_exists" then
                local block_ok, block_err = check_existing_reservation(res_path, fresh_message)
                if not block_ok then
                  return done(block_err)
                end
                return done(E.new("uncertain_delivery", string.format(
                  "A send reservation for message '%s' conflicted and could not be resolved; refusing to send.",
                  tostring(fresh_message.id)), {
                  field = "id",
                  id = fresh_message.id,
                  sent = false,
                  delivered = false,
                  uncertain = true,
                  delivery_uncertain = true,
                }), nil)
              end
              return done(E.copy(create_err, {
                sent = false,
                message_id = fresh_message.id,
                action = fresh_action,
              }), nil)
            end
            release_once()

            local wire = InboxCore.build_wire(fresh_message, fresh_action, fresh_note)
            local timeout_ms = positive_number(config.send_timeout_ms, positive_number(config.timeout_ms, DEFAULT_TIMEOUT_MS))
            exec_obj.cli:exec({ "send", input.managerTerminal, wire }, {
              timeout_ms = timeout_ms,
            }, function(send_err, out)
              if send_err then
                reservation.status = "uncertain"
                reservation.updated_at = U.iso8601()
                reservation.error_kind = send_err.kind
                reservation.error_message = send_err.message
                local updated, update_err = save_reservation(res_path, reservation)
                local extra = {
                  sent = false,
                  delivered = false,
                  uncertain = true,
                  delivery_uncertain = true,
                  reservation_status = "uncertain",
                  action = fresh_action,
                  message_id = fresh_message.id,
                  plan_id = fresh_message.planId,
                  revision_token = fresh_message.revision_token,
                }
                if not updated then
                  extra.reservation_saved = false
                  extra.reservation_error = update_err and update_err.message or "failed to update reservation"
                end
                return done(E.copy(send_err, extra), nil)
              end
              if type(out) == "table" and type(out.code) == "number" and out.code ~= 0 then
                reservation.status = "uncertain"
                reservation.updated_at = U.iso8601()
                reservation.error_kind = "send_failed"
                reservation.error_message = "hc send failed with exit code " .. tostring(out.code)
                save_reservation(res_path, reservation)
                return done(E.new("send_failed", string.format("hc send failed with exit code %s.", tostring(out.code)), {
                  sent = false,
                  delivered = false,
                  uncertain = true,
                  delivery_uncertain = true,
                  reservation_status = "uncertain",
                  exit_code = out.code,
                  action = fresh_action,
                  message_id = fresh_message.id,
                  plan_id = fresh_message.planId,
                  revision_token = fresh_message.revision_token,
                }), nil)
              end

              reservation.status = "delivered"
              reservation.updated_at = U.iso8601()
              reservation.delivered_at = U.iso8601()
              local reservation_saved, reservation_save_err = save_reservation(res_path, reservation)
              local function delivered_state_error(err, context)
                return E.new("state_error", string.format(
                  "Action was delivered but %s; do not retry automatically. %s",
                  context, tostring(err and err.message or "")), {
                  sent = true,
                  delivered = true,
                  uncertain = false,
                  decision = fresh_action,
                  action = fresh_action,
                  message_id = fresh_message.id,
                  plan_id = fresh_message.planId,
                  revision_token = fresh_message.revision_token,
                  reservation_saved = reservation_saved == true,
                  reservation_status = reservation_saved and "delivered" or "reserved",
                  cause_kind = err and err.kind or nil,
                })
              end

              acquire_state_lock(function(lock2_err, release_lock2)
                if lock2_err then
                  return done(delivered_state_error(lock2_err, "decision state could not be secured"), nil)
                end
                local released2 = false
                local function release2_once()
                  if released2 then
                    return
                  end
                  released2 = true
                  release_lock2()
                end
                local save_ok, save_thrown = xpcall(function()
                  local save_state, load_err = load_state()
                  if not save_state then
                    release2_once()
                    return done(delivered_state_error(load_err, "decision state could not be loaded"), nil)
                  end
                  local save_repo, save_repo_err = repo_state(save_state, fresh_key, true)
                  if not save_repo then
                    release2_once()
                    return done(delivered_state_error(save_repo_err, "decision state is malformed"), nil)
                  end
                  save_repo.decisions[fresh_message.id] = {
                    action = fresh_action,
                    note = fresh_note ~= "" and fresh_note or nil,
                    revision_token = fresh_message.revision_token,
                    plan_id = fresh_message.planId,
                    manager_terminal = fresh_message.managerTerminal,
                    decided_at = U.iso8601(),
                    delivered = true,
                  }
                  local saved, save_err = state_storage:save(save_state)
                  if not saved then
                    release2_once()
                    return done(delivered_state_error(save_err, "decision state could not be saved"), nil)
                  end
                  release2_once()
                  if not reservation_saved then
                    return done(delivered_state_error(reservation_save_err, "send reservation could not be marked delivered"), nil)
                  end
                  done(nil, {
                    sent = true,
                    decision = fresh_action,
                  })
                end, debug.traceback)
                if not save_ok then
                  release2_once()
                  done(E.new("internal_error", tostring(save_thrown)))
                end
              end)
            end)
          end, debug.traceback)
          if not lock_ok then
            release_once()
            done(E.new("internal_error", tostring(lock_thrown)))
          end
        end)
      end)
    end)
  end)
end

function M.respond(input, cb)
  input, cb = U.normalize_args(input, cb)
  local finish = U.once(cb)
  U.spawn(function()
    if type(input) ~= "table" then
      return finish(E.new("invalid_input", "inbox.respond input must be a table"))
    end
    local project_id = U.trim(input.project_id)
    if type(project_id) ~= "string" or project_id == "" then
      return finish(E.new("invalid_input", "project_id is required.", { field = "project_id" }))
    end
    local id, id_err = InboxCore.validate_id(input.id)
    if not id then
      return finish(E.new("invalid_input", "Invalid message id: " .. tostring(id_err), {
        field = "id",
      }))
    end
    local plan_id, plan_err = InboxCore.validate_wire_field(input.planId, "planId", 256)
    if not plan_id then
      return finish(E.new("invalid_input", tostring(plan_err), { field = "planId" }))
    end
    local manager_terminal, manager_err = InboxCore.validate_manager_terminal(input.managerTerminal)
    if not manager_terminal then
      return finish(E.new("invalid_input", tostring(manager_err), { field = "managerTerminal" }))
    end
    local revision_token, token_err = InboxCore.validate_wire_field(input.revision_token, "revision_token", 256)
    if not revision_token then
      return finish(E.new("invalid_input", tostring(token_err), { field = "revision_token" }))
    end
    if type(input.action) ~= "string" or input.action == "" then
      return finish(E.new("invalid_input", "action is required.", { field = "action" }))
    end
    if input.note ~= nil and type(input.note) ~= "string" then
      return finish(E.new("invalid_input", "note must be a string.", { field = "note" }))
    end
    if input.confirmed ~= true then
      return finish(E.new("invalid_input", "Explicit confirmation (confirmed=true) is required before sending an inbox action.", {
        field = "confirmed",
        confirmation_required = true,
      }))
    end
    local normalized_input = {
      id = id,
      planId = plan_id,
      managerTerminal = manager_terminal,
      revision_token = revision_token,
      action = input.action,
      note = input.note,
      confirmed = true,
    }
    enqueue("inbox-state", {
      run = function(release)
        local completed = false
        local function done(err, result)
          if completed then
            return
          end
          completed = true
          release()
          finish(err, result)
        end
        respond_run(project_id, normalized_input, done)
      end,
      on_error = function(err) finish(err) end,
    })
  end, function(err) finish(err) end)
end

return M
