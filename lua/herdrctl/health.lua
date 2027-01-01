local config = require("herdrctl.config")
local backend = require("herdrctl.ui.backend")

local M = {}

local EXPECTED = {
  machines = { "list", "add", "status" },
  agents = { "detect", "models" },
  projects = { "list", "add", "launch_manager", "workers", "worker_workflow" },
  sessions = { "list", "create", "attach_info", "close", "detach" },
  inbox = { "list", "read", "respond" },
  dashboard = { "get" },
  pulls = { "list", "get" },
}

M.EXPECTED = EXPECTED

local function get_health(opts)
  if opts.health then
    return opts.health
  end
  if vim.health then
    return vim.health
  end
  local ok, module = pcall(require, "vim.health")
  if ok then
    return module
  end
  return require("health")
end

local function executable(name, opts)
  if opts.executable then
    return opts.executable(name)
  end
  return vim.fn.executable(name)
end

local function exepath(name, opts)
  if opts.exepath then
    return opts.exepath(name)
  end
  return vim.fn.exepath(name)
end

local function service_for(name, opts)
  if opts.services and opts.services[name] ~= nil then
    return opts.services[name]
  end
  return backend.load_service(name)
end

function M.check(opts)
  opts = opts or {}
  local health = get_health(opts)
  health.start("herdrctl")

  if vim.fn.has("nvim-0.10") == 1 then
    health.ok("Neovim >= 0.10")
  else
    health.warn("Neovim >= 0.10 is recommended for the native UI and terminal APIs used by herdrctl")
  end

  if config.is_opted_in() then
    health.ok("Herdr activation is on (HERDR_NVIM=1): hnvim opens the workspace automatically")
  else
    health.info("Herdr activation is opt-in: run hnvim (sets HERDR_NVIM=1) or invoke :Herdr explicitly")
  end

  if executable("hc", opts) == 1 then
    local path = exepath("hc", opts)
    if path and path ~= "" then
      health.ok("hc executable found: " .. tostring(path))
    else
      health.ok("hc executable found in PATH")
    end
  else
    health.error("hc executable not found in PATH", {
      "Install Herdr Core and make sure the 'hc' binary is on PATH.",
      "Normal nvim startup does not invoke hc; backend services need it when the workspace loads.",
    })
  end

  for _, name in ipairs({ "machines", "agents", "projects", "sessions", "inbox", "dashboard", "pulls" }) do
    local service = service_for(name, opts)
    if type(service) ~= "table" then
      health.error(string.format("Backend service '%s' is unavailable (%s)", name, backend.MODULES[name] or name), {
        "Ensure the herdrctl backend modules are installed alongside the frontend plugin.",
      })
    else
      local missing = {}
      for _, method in ipairs(EXPECTED[name]) do
        if type(service[method]) ~= "function" then
          table.insert(missing, method)
        end
      end
      if #missing == 0 then
        health.ok(string.format("Backend service '%s' exposes %s", name, table.concat(EXPECTED[name], ", ")))
      else
        health.warn(string.format("Backend service '%s' is missing: %s", name, table.concat(missing, ", ")))
      end
    end
  end

  local ok, workspace = pcall(require, "herdrctl.ui.workspace")
  if ok and type(workspace) == "table" and type(workspace.is_open) == "function" then
    if workspace.is_open() then
      health.info("Herdr workspace is currently open")
    else
      health.info("Herdr workspace is closed")
    end
  end
end

return M
