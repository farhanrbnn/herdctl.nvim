-- Read-only GitHub pull request listing/inspection through the project
-- repository's authenticated gh CLI, with Herdr marker attribution filtering.

local E = require("herdrctl.core.errors")
local U = require("herdrctl.core.util")
local ProjectExec = require("herdrctl.core.project_exec")

local M = {}

local config = {}
local exec_obj

local DEFAULT_LIMIT = 50
local MAX_LIMIT = 100
local GH_FIELDS = table.concat({
  "number",
  "title",
  "url",
  "state",
  "isDraft",
  "author",
  "baseRefName",
  "headRefName",
  "reviewDecision",
  "body",
  "statusCheckRollup",
}, ",")

local REMOTE_GH_SCRIPT = [[
path=$1
shift
cd "$path" 2>/dev/null || { printf 'herdrctl: project path is not a directory: %s\n' "$path" >&2; exit 64; }
repo=$(git remote get-url origin 2>/dev/null) || repo=""
printf 'HERDR_REPO\t%s\n' "$(printf '%s' "$repo" | base64 | tr -d '\r\n')" >&2
exec gh "$@"
]]

local function positive_number(value, fallback)
  if type(value) == "number" and value > 0 then
    return value
  end
  return fallback
end

local function rebuild()
  exec_obj = ProjectExec.new(config)
end

function M.configure(input)
  config = vim.deepcopy(type(input) == "table" and input or {})
  rebuild()
  return M
end

rebuild()

local function decode_b64(value)
  if type(value) ~= "string" or value == "" then
    return ""
  end
  local ok, decoded = pcall(vim.base64.decode, value)
  if ok and type(decoded) == "string" then
    return decoded
  end
  return value
end

local function truncate(text, max_len)
  text = U.trim(text) or ""
  if #text > max_len then
    return text:sub(1, max_len - 3) .. "..."
  end
  return text
end

local function extract_remote_slug(stderr)
  if type(stderr) ~= "string" then
    return nil, ""
  end
  local slug
  local rest = {}
  local text = stderr .. "\n"
  for line in text:gmatch("(.-)\n") do
    local clean = line:gsub("\r$", "")
    if clean:sub(1, 11) == "HERDR_REPO\t" then
      local remote_url = decode_b64(clean:sub(12))
      slug = ProjectExec.github_slug_from_remote_url(remote_url)
    else
      rest[#rest + 1] = clean
    end
  end
  local cleaned = table.concat(rest, "\n")
  if cleaned:sub(-1) == "\n" then
    cleaned = cleaned:sub(1, -2)
  end
  return slug, cleaned
end

local function execute_gh(project, args, opts, cb)
  opts = type(opts) == "table" and opts or {}
  local machine = ProjectExec.project_machine(project)
  local timeout_ms = positive_number(opts.timeout_ms, positive_number(config.timeout_ms, exec_obj.timeout_ms))
  local max_output = positive_number(config.max_output_bytes, exec_obj.max_output_bytes)
  if machine == "local" then
    exec_obj:resolve_local_repo_slug(project.path, function(slug)
      local gh_command = type(config.gh_path) == "string" and config.gh_path ~= "" and config.gh_path or "gh"
      local argv = { gh_command }
      for _, value in ipairs(args) do
        argv[#argv + 1] = tostring(value)
      end
      exec_obj:run_local(argv, {
        cwd = project.path,
        env = config.env,
        timeout_ms = timeout_ms,
        max_output_bytes = max_output,
        context = opts.context or "GitHub CLI",
      }, function(err, out)
        if err then
          if err.kind == "cli_missing" then
            err = E.copy(err, {
              hint = "Install GitHub CLI (gh) and run `gh auth login` in an interactive terminal.",
              source = "gh",
            })
          end
          return cb(err, nil, slug)
        end
        cb(nil, out, slug)
      end)
    end)
    return
  end

  local script_args = { project.path }
  for _, value in ipairs(args) do
    script_args[#script_args + 1] = tostring(value)
  end
  local context = string.format("%s on machine '%s'", opts.context or "GitHub CLI", machine)
  exec_obj:run_remote_script(machine, REMOTE_GH_SCRIPT, script_args, {
    timeout_ms = timeout_ms,
    max_output_bytes = max_output,
    context = context,
  }, function(err, out)
    if err then
      return cb(err, nil, nil)
    end
    local slug, cleaned_stderr = extract_remote_slug(out.stderr or "")
    out.stderr = cleaned_stderr
    cb(nil, out, slug)
  end)
end

local function classify_gh_failure(out, context, opts)
  opts = type(opts) == "table" and opts or {}
  local stderr = truncate(out and out.stderr or "", 2000)
  local lower = stderr:lower()
  local code = out and out.code or -1
  local base = {
    exit_code = code,
    signal = out and out.signal or nil,
    stderr = stderr,
    source = "gh",
    machine_id = opts.machine_id,
  }
  if code == 127
    or lower:find("command not found", 1, true)
    or lower:find("executable file not found", 1, true)
  then
    local message = "GitHub CLI (gh) is not installed" .. (opts.machine_id and opts.machine_id ~= "local" and (" on machine '" .. opts.machine_id .. "'") or "") .. "."
    return E.new("cli_missing", message, {
      hint = "Install GitHub CLI (gh) and run `gh auth login` in an interactive terminal.",
      exit_code = code,
      signal = out and out.signal or nil,
      stderr = stderr,
      source = "gh",
      machine_id = opts.machine_id,
    })
  end
  if lower:find("gh auth login", 1, true)
    or lower:find("not logged in", 1, true)
    or lower:find("not logged into", 1, true)
    or lower:find("authentication", 1, true)
    or lower:find("bad credentials", 1, true)
    or lower:find("http 401", 1, true)
    or lower:find("http 403", 1, true)
    or lower:find("requires authentication", 1, true)
    or lower:find("auth token", 1, true)
    or lower:find("unauthorized", 1, true)
  then
    local where = opts.machine_id and opts.machine_id ~= "local" and (" on machine '" .. opts.machine_id .. "'") or ""
    local message = "GitHub CLI is not authenticated" .. where .. "."
    if stderr ~= "" then
      message = message .. " " .. stderr
    end
    return E.new("not_authenticated", message, {
      hint = "Run `gh auth login` in an interactive terminal" .. where .. ", then retry.",
      exit_code = code,
      signal = out and out.signal or nil,
      stderr = stderr,
      source = "gh",
      machine_id = opts.machine_id,
      needs_terminal = true,
    })
  end
  if lower:find("could not resolve host", 1, true)
    or lower:find("error connecting to api.github.com", 1, true)
    or lower:find("dial tcp", 1, true)
    or lower:find("connection refused", 1, true)
    or lower:find("connection reset", 1, true)
    or lower:find("network is unreachable", 1, true)
    or lower:find("no such host", 1, true)
    or lower:find("tls handshake", 1, true)
    or lower:find("i/o timeout", 1, true)
    or lower:find("request timeout", 1, true)
    or lower:find("temporarily unavailable", 1, true)
  then
    local where = opts.machine_id and opts.machine_id ~= "local" and (" on machine '" .. opts.machine_id .. "'") or ""
    local message = "GitHub CLI could not reach GitHub" .. where .. "."
    if stderr ~= "" then
      message = message .. " " .. stderr
    end
    return E.new("network_error", message, {
      hint = "Check the network connection and retry.",
      exit_code = code,
      signal = out and out.signal or nil,
      stderr = stderr,
      source = "gh",
      machine_id = opts.machine_id,
      offline = true,
    })
  end
  if opts.pull_number ~= nil
    and (lower:find("could not resolve to a pullrequest", 1, true)
      or lower:find("no pull requests found", 1, true)
      or lower:find("not found", 1, true))
  then
    local message = string.format("Pull request #%s was not found in this project repository.", tostring(opts.pull_number))
    if stderr ~= "" then
      message = message .. " " .. stderr
    end
    return E.new("not_found", message, {
      pull_number = opts.pull_number,
      exit_code = code,
      stderr = stderr,
      source = "gh",
      machine_id = opts.machine_id,
    })
  end
  if lower:find("not a git repository", 1, true) then
    return E.new("not_git_repo", "Project path is not a Git repository" .. (context and (" " .. context) or "") .. ".", base)
  end
  local message = "GitHub CLI failed" .. (context and (" " .. context) or "") .. " with exit code " .. tostring(code)
  if stderr ~= "" then
    message = message .. ": " .. stderr
  end
  return E.new("gh_failed", message, base)
end

local function normalize_key(key)
  return tostring(key or ""):lower():gsub("[_%.]", "-")
end

local MARKER_FIELD_KEYS = {
  project = {
    ["project"] = true,
    ["project-id"] = true,
    ["projectid"] = true,
    ["herdr-project"] = true,
  },
  worker_role = {
    ["worker-role"] = true,
    ["workerrole"] = true,
    ["herdr-worker-role"] = true,
    ["worker"] = true,
  },
  role = {
    ["role"] = true,
    ["herdr-role"] = true,
  },
  assignment = {
    ["assignment"] = true,
    ["assignment-id"] = true,
    ["assignmentid"] = true,
    ["herdr-assignment"] = true,
  },
  machine = {
    ["machine"] = true,
    ["machine-id"] = true,
    ["machineid"] = true,
    ["herdr-machine"] = true,
  },
}

local function marker_field_for_key(key)
  local normalized = normalize_key(key)
  for field, keys in pairs(MARKER_FIELD_KEYS) do
    if keys[normalized] then
      return field
    end
  end
  return nil
end

local function strip_quotes(value)
  local text = U.trim(tostring(value or "")) or ""
  if (#text >= 2) and ((text:sub(1, 1) == '"' and text:sub(-1) == '"')
    or (text:sub(1, 1) == "'" and text:sub(-1) == "'")) then
    text = text:sub(2, -2)
  end
  return text
end

local function marker_set(marker, key, value)
  local field = marker_field_for_key(key)
  if not field then
    return
  end
  local text = strip_quotes(value)
  if text == "" then
    return
  end
  marker.found = true
  if marker[field] ~= nil and marker[field] ~= text then
    marker.conflict = true
  else
    marker[field] = text
  end
end

local function parse_marker_payload(marker, payload)
  local text = U.trim(payload) or ""
  if text == "" then
    return true
  end
  if text:sub(1, 1) == "{" then
    local ok, data = pcall(vim.json.decode, text)
    if not ok or type(data) ~= "table" or data == vim.NIL then
      return false, "HERDR_PR marker JSON is malformed"
    end
    for key, value in pairs(data) do
      if type(value) == "string" or type(value) == "number" then
        marker_set(marker, key, value)
      end
    end
    return true
  end
  for token in text:gmatch("%S+") do
    local key, value = token:match("^([^=:]+)[=:](.+)$")
    if key then
      marker_set(marker, key, value)
    end
  end
  return true
end

local function extract_body_marker_value(body, key)
  local escaped = key:gsub("([^%w])", "%%%1")
  local pattern = escaped .. "%s*[=:]%s*([^%s`\"'<>,;%)%]]+)"
  local values = {}
  local start = 1
  while true do
    local first, last, value = body:find(pattern, start)
    if not first then
      break
    end
    values[#values + 1] = strip_quotes(value)
    start = last + 1
  end
  return values
end

local function parse_pr_markers(body, project_id)
  body = type(body) == "string" and body or ""
  local marker = { found = false, conflict = false }
  local position = 1
  while true do
    local open_start = body:find("<!--", position, true)
    if not open_start then
      break
    end
    local close_start = body:find("-->", open_start + 4, true)
    if not close_start then
      break
    end
    local block = body:sub(open_start + 4, close_start - 1)
    local trimmed = U.trim(block) or ""
    local lower = trimmed:lower()
    local marker_prefix = lower:sub(1, 8)
    if marker_prefix == "herdr_pr" or marker_prefix == "herdr-pr" then
      local rest = trimmed:sub(9)
      if rest:sub(1, 1) == ":" then
        rest = rest:sub(2)
      end
      local parsed, parse_err = parse_marker_payload(marker, rest)
      if not parsed then
        return nil, E.new("invalid_marker", parse_err, { reason = "invalid_marker" })
      end
    end
    position = close_start + 3
  end

  local body_keys = {
    { key = "herdr.project", field = "project" },
    { key = "herdr.role", field = "role" },
    { key = "herdr.worker-role", field = "worker_role" },
    { key = "herdr.worker_role", field = "worker_role" },
    { key = "herdr.assignment", field = "assignment" },
    { key = "herdr.machine", field = "machine" },
  }
  for _, item in ipairs(body_keys) do
    for _, value in ipairs(extract_body_marker_value(body, item.key)) do
      if value ~= "" then
        marker.found = true
        if marker[item.field] ~= nil and marker[item.field] ~= value then
          marker.conflict = true
        else
          marker[item.field] = value
        end
      end
    end
  end

  if marker.conflict then
    return nil, E.new("invalid_marker", "Pull request contains conflicting Herdr attribution markers.", {
      reason = "invalid_marker",
    })
  end
  if not marker.found then
    return { present = false }, nil
  end
  if type(marker.project) ~= "string" or marker.project == "" then
    return nil, E.new("invalid_marker", "Pull request Herdr marker is missing project attribution.", {
      reason = "invalid_marker",
    })
  end
  if marker.project ~= project_id then
    return {
      present = true,
      foreign = true,
      project = marker.project,
      worker = marker.worker_role or marker.role,
      assignment = marker.assignment,
      machine = marker.machine,
    }, nil
  end
  local worker = marker.worker_role
  if worker == nil or worker == "" then
    worker = marker.role
  end
  return {
    present = true,
    foreign = false,
    project = marker.project,
    worker = (type(worker) == "string" and worker ~= "") and worker or nil,
    assignment = (type(marker.assignment) == "string" and marker.assignment ~= "") and marker.assignment or nil,
    machine = marker.machine,
  }, nil
end

local function string_or_empty(value)
  if type(value) == "string" then
    return value
  end
  if type(value) == "number" or type(value) == "boolean" then
    return tostring(value)
  end
  return ""
end

local function normalize_author(raw)
  if type(raw) == "string" then
    return raw
  end
  if type(raw) == "table" and raw ~= vim.NIL then
    if type(raw.login) == "string" and raw.login ~= "" then
      return raw.login
    end
    if type(raw.name) == "string" and raw.name ~= "" then
      return raw.name
    end
  end
  return ""
end

local function normalize_checks(raw)
  local source = raw.checks
  if type(source) ~= "table" then
    source = raw.statusCheckRollup
  end
  local checks = {}
  if type(source) ~= "table" then
    return checks
  end
  for _, entry in ipairs(source) do
    if type(entry) == "table" then
      local name = entry.name or entry.context or entry.title or ""
      local status = entry.status
      local conclusion = entry.conclusion
      if status == nil and entry.state ~= nil then
        status = entry.state
      end
      if conclusion == nil and entry.state ~= nil then
        conclusion = entry.state
      end
      checks[#checks + 1] = {
        name = string_or_empty(name),
        status = string_or_empty(status),
        conclusion = string_or_empty(conclusion),
      }
    elseif type(entry) == "string" then
      checks[#checks + 1] = {
        name = entry,
        status = "",
        conclusion = "",
      }
    end
  end
  return checks
end

local function normalize_pull(raw, project_id, opts)
  opts = type(opts) == "table" and opts or {}
  if type(raw) ~= "table" or raw == vim.NIL then
    return nil, nil, E.new("invalid_output", "GitHub CLI returned a malformed pull request entry.")
  end
  local number = raw.number
  if type(number) == "string" then
    number = tonumber(number)
  end
  if type(number) ~= "number" or number ~= math.floor(number) or number <= 0 then
    return nil, nil, E.new("invalid_output", "GitHub CLI returned a pull request without a valid number.")
  end
  local url = string_or_empty(raw.url)
  local marker, marker_err = parse_pr_markers(raw.body, project_id)
  if marker_err then
    return nil, "invalid_marker", marker_err
  end
  if marker and marker.present and marker.foreign then
    return nil, "foreign_project", E.new("mismatch", string.format(
      "Pull request #%s is attributed to project '%s', not selected project '%s'.",
      tostring(number), tostring(marker.project), tostring(project_id)), {
      field = "project_id",
      pull_number = number,
      marker_project = marker.project,
      project_id = project_id,
    })
  end
  if marker and marker.present and not marker.foreign
    and type(marker.machine) == "string" and marker.machine ~= ""
    and opts.project_machine ~= nil and marker.machine ~= opts.project_machine
  then
    return nil, "machine_mismatch", E.new("mismatch", string.format(
      "Pull request #%s marker machine '%s' does not match project machine '%s'.",
      tostring(number), tostring(marker.machine), tostring(opts.project_machine)), {
      field = "machine",
      pull_number = number,
      marker_machine = marker.machine,
      project_machine = opts.project_machine,
    })
  end
  if opts.repo_slug ~= nil then
    local pr_repo = ProjectExec.github_repo_from_pr_url(url)
    if pr_repo ~= opts.repo_slug then
      return nil, "wrong_repository", E.new("wrong_repository", string.format(
        "Pull request #%s URL '%s' does not belong to project repository '%s'.",
        tostring(number), tostring(url), tostring(opts.repo_slug)), {
        field = "url",
        pull_number = number,
        expected_repository = opts.repo_slug,
        actual_repository = pr_repo,
      })
    end
  end

  local review_decision
  if type(raw.reviewDecision) == "string" and raw.reviewDecision ~= "" then
    review_decision = raw.reviewDecision
  end
  local pull = {
    number = number,
    title = string_or_empty(raw.title),
    url = url,
    state = string_or_empty(raw.state),
    isDraft = raw.isDraft == true or raw.draft == true,
    author = normalize_author(raw.author),
    baseRefName = string_or_empty(raw.baseRefName or raw.base_ref_name or raw.baseRef),
    headRefName = string_or_empty(raw.headRefName or raw.head_ref_name or raw.headRef),
    reviewDecision = review_decision,
    worker = marker and marker.present and not marker.foreign and marker.worker or nil,
    assignment = marker and marker.present and not marker.foreign and marker.assignment or nil,
    body = string_or_empty(raw.body),
    checks = normalize_checks(raw),
  }
  return pull, nil, nil
end

local function decode_json(stdout)
  if type(stdout) ~= "string" or (U.trim(stdout) or "") == "" then
    return nil, "empty output"
  end
  local ok, value = pcall(vim.json.decode, stdout)
  if not ok or value == nil then
    return nil, ok and "empty JSON value" or tostring(value)
  end
  return value, nil
end

local function gh_list_args(limit)
  return {
    "pr", "list",
    "--state", "all",
    "--limit", tostring(limit),
    "--json", GH_FIELDS,
  }
end

local function gh_view_args(number)
  return {
    "pr", "view", tostring(number),
    "--json", GH_FIELDS,
  }
end

function M.list(input, cb)
  input, cb = U.normalize_args(input, cb)
  local finish = U.once(cb)
  U.spawn(function()
    if type(input) ~= "table" then
      return finish(E.new("invalid_input", "pulls.list input must be a table"))
    end
    local project_id = U.trim(input.project_id)
    if type(project_id) ~= "string" or project_id == "" then
      return finish(E.new("invalid_input", "project_id is required.", { field = "project_id" }))
    end
    local limit = DEFAULT_LIMIT
    if input.limit ~= nil then
      if type(input.limit) ~= "number" or input.limit ~= math.floor(input.limit)
        or input.limit < 1 or input.limit > MAX_LIMIT
      then
        return finish(E.new("invalid_input", string.format("limit must be an integer between 1 and %d.", MAX_LIMIT), {
          field = "limit",
        }))
      end
      limit = input.limit
    elseif type(config.limit) == "number" and config.limit > 0 then
      limit = math.min(MAX_LIMIT, math.max(1, math.floor(config.limit)))
    end
    local project, project_err = exec_obj:load_project(project_id)
    if not project then
      return finish(project_err)
    end
    local machine = ProjectExec.project_machine(project)
    execute_gh(project, gh_list_args(limit), {
      context = "Listing pull requests",
    }, function(err, out, slug)
      if err then
        return finish(err)
      end
      if type(out) ~= "table" or type(out.code) ~= "number" then
        return finish(E.new("invalid_output", "GitHub CLI returned malformed process data while listing pull requests.", {
          machine_id = machine,
        }))
      end
      if out.code ~= 0 then
        return finish(classify_gh_failure(out, "while listing pull requests", {
          machine_id = machine,
        }))
      end
      local data, decode_err = decode_json(out.stdout)
      if type(data) ~= "table" or data == vim.NIL then
        return finish(E.new("invalid_output", "gh pr list returned malformed JSON: " .. tostring(decode_err), {
          machine_id = machine,
          source = "gh",
        }))
      end
      for key in pairs(data) do
        if type(key) ~= "number" then
          return finish(E.new("invalid_output", "gh pr list JSON must be a list of pull requests.", {
            machine_id = machine,
            source = "gh",
          }))
        end
      end
      local pulls = {}
      for _, raw in ipairs(data) do
        local pull, skip_reason, pull_err = normalize_pull(raw, project_id, {
          repo_slug = slug,
          project_machine = machine,
        })
        if not pull and skip_reason == nil then
          return finish(pull_err)
        end
        if pull and skip_reason == nil then
          pulls[#pulls + 1] = pull
        end
      end
      finish(nil, { pulls = pulls })
    end)
  end, function(err) finish(err) end)
end

function M.get(input, cb)
  input, cb = U.normalize_args(input, cb)
  local finish = U.once(cb)
  U.spawn(function()
    if type(input) ~= "table" then
      return finish(E.new("invalid_input", "pulls.get input must be a table"))
    end
    local project_id = U.trim(input.project_id)
    if type(project_id) ~= "string" or project_id == "" then
      return finish(E.new("invalid_input", "project_id is required.", { field = "project_id" }))
    end
    local number = input.number
    if type(number) == "string" and number:match("^%d+$") then
      number = tonumber(number)
    end
    if type(number) ~= "number" or number ~= math.floor(number) or number <= 0 then
      return finish(E.new("invalid_input", "Pull request number must be a positive integer.", {
        field = "number",
      }))
    end
    local project, project_err = exec_obj:load_project(project_id)
    if not project then
      return finish(project_err)
    end
    local machine = ProjectExec.project_machine(project)
    execute_gh(project, gh_view_args(number), {
      context = string.format("Inspecting pull request #%s", tostring(number)),
    }, function(err, out, slug)
      if err then
        return finish(err)
      end
      if type(out) ~= "table" or type(out.code) ~= "number" then
        return finish(E.new("invalid_output", "GitHub CLI returned malformed process data while inspecting a pull request.", {
          machine_id = machine,
        }))
      end
      if out.code ~= 0 then
        return finish(classify_gh_failure(out, string.format("while inspecting pull request #%s", tostring(number)), {
          machine_id = machine,
          pull_number = number,
        }))
      end
      local data, decode_err = decode_json(out.stdout)
      if type(data) ~= "table" or data == vim.NIL then
        return finish(E.new("invalid_output", "gh pr view returned malformed JSON: " .. tostring(decode_err), {
          machine_id = machine,
          source = "gh",
        }))
      end
      local pull, _, pull_err = normalize_pull(data, project_id, {
        repo_slug = slug,
        project_machine = machine,
      })
      if not pull then
        return finish(pull_err)
      end
      finish(nil, { pull = pull })
    end)
  end, function(err) finish(err) end)
end

return M
