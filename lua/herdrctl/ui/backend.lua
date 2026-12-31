local config = require("herdrctl.config")

local M = {}

local MODULES = {
  machines = "herdrctl.services.machines",
  projects = "herdrctl.services.projects",
  agents = "herdrctl.services.agents",
  sessions = "herdrctl.services.sessions",
  inbox = "herdrctl.services.inbox",
  dashboard = "herdrctl.services.dashboard",
  pulls = "herdrctl.services.pulls",
}

M.MODULES = MODULES

local function copy_error(err)
  local normalized = {
    kind = err.kind or err.code or err.type or "error",
    message = err.message or err.msg or err.detail,
  }
  for key, value in pairs(err) do
    if normalized[key] == nil then
      normalized[key] = value
    end
  end
  if type(normalized.kind) ~= "string" or normalized.kind == "" then
    normalized.kind = "error"
  end
  if type(normalized.message) ~= "string" or normalized.message == "" then
    normalized.message = tostring(err)
  end
  return normalized
end

function M.normalize_error(err)
  if err == nil then
    return nil
  end
  if type(err) == "string" then
    return { kind = "error", message = err }
  end
  if type(err) == "table" then
    return copy_error(err)
  end
  return { kind = "error", message = tostring(err) }
end

function M.load_service(name)
  local injected = config.get().services
  if type(injected) == "table" and injected[name] ~= nil then
    return injected[name]
  end
  local module_name = MODULES[name]
  if not module_name then
    return nil
  end
  local ok, service = pcall(require, module_name)
  if ok and type(service) == "table" then
    return service
  end
  return nil
end

local function deliver(callback, err, result)
  if err ~= nil then
    callback(M.normalize_error(err), nil)
  else
    callback(nil, result)
  end
end

function M.call(service_name, method, input, callback)
  if type(input) == "function" and callback == nil then
    callback = input
    input = nil
  end
  callback = callback or function() end
  local service = M.load_service(service_name)
  if not service then
    vim.schedule(function()
      callback({
        kind = "backend_unavailable",
        message = string.format("Backend service '%s' is not available (%s)", service_name, MODULES[service_name] or service_name),
      }, nil)
    end)
    return
  end
  local fn = service[method]
  if type(fn) ~= "function" then
    vim.schedule(function()
      callback({
        kind = "backend_unavailable",
        message = string.format("Backend service '%s' does not implement '%s()'", service_name, method),
      }, nil)
    end)
    return
  end
  if input == nil then
    input = {}
  end
  local finished = false
  local function finish(err, result)
    if finished then
      return
    end
    finished = true
    deliver(callback, err, result)
  end
  local ok, thrown = xpcall(function()
    fn(input, finish)
  end, debug.traceback)
  if not ok and not finished then
    vim.schedule(function()
      finish({
        kind = "backend_error",
        message = string.format("Backend service '%s.%s()' failed: %s", service_name, method, tostring(thrown)),
      }, nil)
    end)
  end
end

-- Extract an array from the common JSON-like result shapes services use.
function M.list(result, keys)
  if type(result) ~= "table" then
    return {}
  end
  if keys then
    for _, key in ipairs(keys) do
      if type(result[key]) == "table" then
        return result[key]
      end
    end
  end
  if #result > 0 then
    return result
  end
  if type(result.items) == "table" then
    return result.items
  end
  if type(result.data) == "table" then
    if #result.data > 0 then
      return result.data
    end
    if keys then
      for _, key in ipairs(keys) do
        if type(result.data[key]) == "table" then
          return result.data[key]
        end
      end
    end
  end
  return {}
end

function M.unwrap(result, key)
  if type(result) == "table" and type(result[key]) == "table" then
    return result[key]
  end
  return result
end

return M
