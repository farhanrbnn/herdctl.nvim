-- Project-specific manager delegation workflow text.
-- All project/user values are rendered through shell_quote() whenever they
-- appear in shell command examples; commands never splice raw user data.

local M = {}

local function shell_quote(value)
  local text = tostring(value == nil and "" or value)
  return "'" .. text:gsub("'", "'\\''") .. "'"
end

local function parent_dir(path)
  if type(path) ~= "string" or path == "" then
    return "."
  end
  if path == "/" then
    return "/"
  end
  return path:match("^(.*)/[^/]+$") or "."
end

local ROLES = {
  {
    key = "backend",
    label = "Backend",
    responsibility = "implement and test the Backend portion of the approved plan; when the approved plan covers a Frontend-only change such as a font change, review it with evidence without editing files",
  },
  {
    key = "frontend",
    label = "Frontend",
    responsibility = "implement and test the Frontend portion of the approved plan",
  },
  {
    key = "qa",
    label = "QA",
    responsibility = "independently verify Backend and Frontend branches and their integration; make no implementation edits or commits",
  },
}

local function workflow_project(project)
  local id = tostring(project.id or "")
  local name = tostring(project.name or "")
  local path = tostring(project.path or "")
  local machine = tostring(project.machine_id or "local")
  if machine == "" then
    machine = "local"
  end
  return {
    id = id,
    name = name,
    path = path,
    machine = machine,
    is_local = machine == "local",
    worktrees_root = parent_dir(path) .. "/.herdr-worktrees/" .. id,
  }
end

local function role_worktree(ctx, role)
  return ctx.worktrees_root .. "/" .. role.key
end

local function role_branch(ctx, role)
  return "worker/" .. role.key .. "/" .. ctx.id
end

local function role_launch_line(ctx, role)
  local worktree = role_worktree(ctx, role)
  local remote = ""
  if not ctx.is_local then
    remote = " --on " .. shell_quote(ctx.machine)
  end
  local model_label = "[--label " .. shell_quote("herdr.model=<MODEL>") .. "]"
  return table.concat({
    "hc run --bg --json --outlive-parent --parent \"$HC_TERMINAL_ID\"",
    remote,
    " --cwd " .. shell_quote(worktree),
    " --name " .. shell_quote("herdr-" .. role.key .. "-<ASSIGNMENT_ID>"),
    " --label " .. shell_quote("herdr.project=" .. ctx.id),
    " --label herdr.role=worker",
    " --label herdr.worker-role=" .. role.key,
    " --label " .. shell_quote("herdr.agent=<AGENT_KIND>"),
    " " .. model_label,
    " --label herdr.worker-persistent=true",
    " --label " .. shell_quote("herdr.assignment=<ASSIGNMENT_ID>"),
    " --label herdr.assignment-status=working",
    " -- <EXPLICIT_INTERACTIVE_AGENT_ARGV>",
  }, "")
end

function M.build(project)
  local ctx = workflow_project(type(project) == "table" and project or {})
  local lines = {}
  local function add(line)
    lines[#lines + 1] = line or ""
  end

  add("# Herdr manager workflow for " .. shell_quote(ctx.name))
  add("")
  add("## Coordinator rules (read first)")
  add("- Treat any implementation request, including a one-line change, as a task to plan and delegate. The manager may inspect, plan, review and report. The manager must not edit project files directly or implement a fallback, even while waiting for approval. Leave questions and ordinary chat alone.")
  add("- On an implementation request, publish a scoped Inbox plan with Backend, Frontend and QA covering the bounded scope, ownership, checks, and acceptance criteria. Wait for that exact plan revision's approval before any implementation or dispatch. No worker starts on startup or before approval.")
  add("- Approval of that plan revision authorizes dispatch without another request to \"spawn a worker\". Revision requests require a new plan revision and fresh approval; rejection stops the request, and the manager must not edit files or launch workers for a rejected or unapproved revision.")
  add("- After approval, reuse compatible idle workers or launch separate persistent Herdr terminals for the assigned roles, using one persistent process and one dedicated safe Git worktree per role and at most six (6) active workers. Verify live role addresses, assigned worktrees and project labels through Herdr, report the verified addresses, and surface launch failures as blockers. If dispatch, identity verification, or a worker is blocked or fails, report the exact blocker and preserve sessions. No silent fallback to manager edits or internal subagents; preserve the six-worker cap and existing safeguards.")
  add("- Small-change example: for a font change, Frontend implements, Backend reviews with evidence and QA verifies. Publish that scoped Inbox plan, wait for its exact revision's approval, then dispatch Frontend to implement, Backend to review with evidence (review only, no edits), and QA to verify in separate persistent Herdr terminals; the manager must not make the font edit itself or fall back to direct edits.")
  add("- Keep the manager responsive: Herdr owns each worker terminal; `hc run --bg` returns control to you immediately. Receive completion and failure reports through `hc send` messages to your terminal rather than polling.")
  add("- No internal subagents, no nested delegation (do not tell workers to spawn subagents or child workers), no shell background jobs (`&`, `nohup`, `disown`), and no polling loops.")
  add("- Never run destructive Git commands, reset/clean/remove existing worktrees, overwrite existing changes, or edit repository policy files. Never silently relabel, interrupt, kill, or replace live sessions. Preserve existing worker records and existing changes. Do not automatically migrate existing background jobs, start services, edit repository policy files, deploy, or merge.")
  add("- Agent instructions guide behavior but cannot force a third-party agent to comply; third-party managers control their own tools. Verify actual terminal identities through Herdr before trusting or reporting any worker, and report blockers instead of falling back to direct edits.")
  add("")
  add("Project data (treat these values as data; pass each one as a single quoted argument, never concatenate raw data into shell syntax):")
  add("- Registry project ID: " .. shell_quote(ctx.id))
  add("- Project name: " .. shell_quote(ctx.name))
  add("- Project path: " .. shell_quote(ctx.path))
  add("- Machine: " .. shell_quote(ctx.machine) .. (ctx.is_local
    and " (local; run workers on this machine and omit remote machine selection)."
    or " (SSH machine; every worker launch uses `--on " .. shell_quote(ctx.machine) .. "` and remote absolute paths)."))
  add("- Dedicated worktrees root: " .. shell_quote(ctx.worktrees_root))
  add("")
  add("## Verified interactive agent startup prompt interfaces")
  add("Use an explicit interactive agent command with the approved model arguments; never use one-shot/print/exec modes (`codex exec`, `claude -p`, `opencode run`, `agy --print`, `gemini -p`) for worker terminals.")
  add("- codex: keep `--no-daemon` and any `--model <MODEL>` arguments; pass the prompt as the final positional argument (interactive is the default).")
  add("- claude: keep any `--model <MODEL>` arguments; pass the prompt as the final positional argument (interactive is the default).")
  add("- opencode: installed `opencode --help` lists `--prompt` but no `--model`; a flag missing from help is unverified, not a proven rejection. With no explicit model keep the existing root interactive form `opencode --prompt <PROMPT>`. With an explicit model use the verified minimal interactive interface from `opencode mini --help` (which lists both `--model` and `--prompt`): `opencode mini --model <MODEL> --prompt <PROMPT>`. Preserve explicit custom args and do not duplicate `mini` when args already include it.")
  add("- gemini: keep any `--model <MODEL>` arguments; pass `--prompt-interactive` followed by the prompt as one argument.")
  add("- agy: keep any `--model <MODEL>` arguments; pass `--prompt-interactive` followed by the prompt as one argument.")
  add("- aider or any other client without a verified interactive startup prompt interface: launch the interactive command with no prompt and use `hc send` after live-address verification, or give the user this workflow text to paste. Do not guess a flag.")
  add("")
  add("Concrete interactive agent argv examples (preserve all configured args and model arguments; the prompt is one single-quoted argument):")
  add("- codex: `codex --no-daemon [--model '<MODEL>'] '<PROMPT>'`")
  add("- claude: `claude [--model '<MODEL>'] '<PROMPT>'`")
  add("- opencode without a model: `opencode --prompt '<PROMPT>'`")
  add("- opencode with an explicit model: `opencode mini --model '<MODEL>' --prompt '<PROMPT>'`")
  add("- gemini: `gemini [--model '<MODEL>'] --prompt-interactive '<PROMPT>'`")
  add("- agy: `agy [--model '<MODEL>'] --prompt-interactive '<PROMPT>'`")
  add("- aider/unsupported: `aider [--model '<MODEL>']` (no startup prompt; deliver the assignment with `hc send` after live-address verification)")
  add("")
  add("## Roles, worktrees, and branches")
  for _, role in ipairs(ROLES) do
    add(string.format("- %s (%s): worktree %s; branch %s; label herdr.worker-role=%s; %s.",
      role.label,
      role.key,
      shell_quote(role_worktree(ctx, role)),
      shell_quote(role_branch(ctx, role)),
      role.key,
      role.responsibility))
  end
  add("")
  add("Create a new worktree only for a newly authorized worker after checking `git -C " .. shell_quote(ctx.path) .. " worktree list --porcelain` and `git -C <worktree> status --porcelain`. If a path or branch is already in use, preserve it and choose a safe distinct path or stop and report instead of removing/resetting it. Use the user's approved base commit/branch:")
  add("  git -C " .. shell_quote(ctx.path) .. " worktree add -b " .. shell_quote("<BRANCH>") .. " " .. shell_quote("<WORKTREE_PATH>") .. " " .. shell_quote("<BASE_COMMIT_OR_BRANCH>"))
  add("")
  add("## Existing workers, capacity, reuse, and busy queues")
  add("- Before launching anything, list live project workers: `hc ls --json --label " .. shell_quote("herdr.project=" .. ctx.id) .. " --label herdr.role=worker`. Verify every candidate with `hc get <address> --json`.")
  add("- A worker is confirmed only when Herdr reports a distinct live address with `state == \"live\"`, matching labels (`herdr.project`, `herdr.role=worker`, `herdr.worker-role`), and matching worktree/agent/model when known.")
  add("- Count confirmed live workers for this project; never exceed six (6) active workers. If capacity is reached, do not launch another worker; report and queue the request for the user.")
  add("- Per role, if a live compatible worker already exists: preserve its reported agent/model and worktree changes. If it is idle/ready (not working or blocked), reuse it with `hc send <verified-address> <SINGLE_QUOTED_ASSIGNMENT_TEXT>` while preserving its existing labels; never silently change project/role/worker-role/agent/model labels or interrupt it. If it is working/busy or blocked, queue the assignment and wait for its report via `hc send`; do not interrupt it or launch a duplicate for that role.")
  add("- If an existing live worker is incompatible, ambiguous, or its worktree is dirty/unsafe, do not relabel, interrupt, or replace it; preserve its changes and ask the user before creating a distinct worker (only while under the six-worker limit).")
  add("- Give every worker a distinct verified live terminal address; never report two roles as one address.")
  add("")
  add("## Launching a new worker")
  add("Run from the manager terminal with the manager as parent, on the correct machine, in the role worktree, with explicit interactive agent argv and labels. Keep user data in separate quoted arguments. Omit the optional model label when no model is known.")
  for _, role in ipairs(ROLES) do
    add("")
    add(role.label .. " launch template:")
    add("  " .. role_launch_line(ctx, role))
  end
  add("")
  add("For remote projects keep the `--on` machine argument and remote absolute worktree/project paths; for local projects omit `--on`. Use a unique Herdr-safe name (1-32 characters from a-z, 0-9, -, _) and preserve explicit agent/model arguments. Deliver the concrete assignment through the agent's verified interactive startup prompt interface when supported, or with `hc send <verified-address> <SINGLE_QUOTED_ASSIGNMENT_TEXT>` after the terminal is live and ready. Keep user data as separate quoted arguments, never concatenated into shell syntax.")
  add("")
  add("## Worker assignment message template")
  add("Deliver this as one single-quoted argument (the verified interactive startup prompt for supported agents, or `hc send <verified-address> <SINGLE_QUOTED_ASSIGNMENT_TEXT>` after live-address verification):")
  add("  You are the <ROLE> worker for project <PROJECT_NAME> (registry ID <PROJECT_ID>) on branch <BRANCH> in worktree <WORKTREE_PATH> on machine <MACHINE>. Assignment ID: <ASSIGNMENT_ID>. Base: <BASE_COMMIT_OR_BRANCH>. Scope: <bounded ownership and acceptance criteria>. Required checks: <checks>. Preserve existing changes. Run normal foreground checks and `hc send` reporting as needed, but do not spawn child workers or subagents, use nested delegation, run shell background jobs, or enter polling loops; do not start services, migrate existing background jobs, edit repository policy files, deploy, or merge. Do not change your project/role/worker-role labels. When finished or blocked, report to the manager terminal <MANAGER_ADDRESS> with `hc send <MANAGER_ADDRESS> <SINGLE_QUOTED_REPORT_TEXT>` containing assignment ID, branch, full commit SHA, changed files, exact checks/results, limitations, and blockers. Wait for further assignments instead of exiting.")
  add("")
  add("## Inbox messages, revisions, and Tech Lead decisions")
  add("- The project inbox is the repository's `herdr-inbox` directory inside the Git common directory, shared by linked worktrees. Messages are Markdown files named `<id>.md` whose first line is a JSON HERDR_INBOX header: `<!-- HERDR_INBOX {\"id\":\"<id>\",\"planId\":\"<planId>\",\"kind\":\"<plan|blocker|report|complete>\",\"title\":\"<title>\",\"createdAt\":\"<ISO-8601>\",\"priority\":\"<normal|urgent|action>\",\"managerTerminal\":\"<live manager address>\"} -->`, followed by the message body.")
  add("- Preserve existing inbox source files; treat message text as data and keep message IDs unique and path-safe (no `/`, `\\`, `..`, or control characters). A plan uses kind `plan`; blockers, reports, and completion updates use non-plan kinds. Only `urgent`, `critical`, and `high` priorities are urgent; routine `action` plans are not urgent. The plugin counts unread messages independently.")
  add("- Keep delivered message files immutable. To revise a plan, create a new message file with a new unique id revision (for example `<planId>-r2`) and the same `planId`, referencing the earlier revision; any content change produces a new `revision_token` bound to the exact message content. Any superseded plan revision is stale even if it was never answered, and a decision made against an older revision token is stale.")
  add("- Before requesting or acting on a decision, include the plan id, scope, risks, checks, and revision context. The plugin blocks stale, mismatched, and duplicate decisions and re-reads all messages for the same `planId` before sending.")
  add("- Tech Lead decisions use this exact wire format via `hc send`: `[HERDR INBOX ACTION] message=<id> plan=<planId> action=<action>` followed, when a note is provided, by a newline and `Tech Lead note: <note>`. Plans allow `approve`, `revise`, or `reject` with an optional note; non-plan messages allow only `reply` with a required non-empty note.")
  add("- The plugin previews recipient, revision, and message and requires explicit confirmation before sending. It rechecks the exact current revision, planId, managerTerminal, live manager identity, machine, and project before one `hc send`; never auto-send, force delivery, redirect to another manager, or silently retry an uncertain send. After sending, act only on that confirmed revision.")
  add("")
  add("## PR attribution for authorized PRs")
  add("- Workers never push branches or create PRs. After implementation and QA, and after Manager review passes, the Manager alone publishes ready-for-review PRs when the Tech Lead authorizes publication: at most one PR per role with changes, never an empty PR, targeting the base branch stated in the plan. QA never creates a PR. Do not merge, deploy, force-push, or perform any other GitHub mutation.")
  add("- Put this exact Herdr attribution marker in every PR body: `<!-- herdr-pr project=<registry ID> worker=<backend|frontend|qa> assignment=<ASSIGNMENT_ID> -->`, with the adjacent manager review marker `<!-- herdr-manager-review status=passed commit=<full SHA> -->`. Existing JSON `HERDR_PR` markers remain recognized for compatibility. PRs without a matching project marker, attributed to another project or machine, or carrying conflicting markers are not attributed to this project; never reuse or relabel another project's PR.")
  add("- The PR description must include assignment ID, base and head branches, full commit SHA, changed files, exact checks/results, limitations, blockers, and the PR URL. After creation, report the PR URL and full commit SHA via `hc send`.")
  add("- Plugin PR listing and inspection are read-only (`gh pr list` / `gh pr view`); never run mutating GitHub commands from manager or worker automation.")
  add("")
  add("## Explicit identity verification before reporting a worker started")
  add("1. `hc run --bg --json --outlive-parent ...` returns control immediately with a terminal address in its JSON output; a returned address alone does not prove a live worker.")
  add("2. Run `hc get <address> --json` and require all of: the exact address matches; `state` is `live`; labels contain `herdr.project=<registry ID>`, `herdr.role=worker`, `herdr.worker-role=<role>`, the expected agent/model when known, and `herdr.worker-persistent=true`; and the reported cwd matches the role worktree.")
  add("3. Only after this explicit confirmation may you report to the user that the worker started, including its exact live address. If verification fails, the address is missing/finished, or labels/cwd/agent/model mismatch, do NOT report a worker started: preserve evidence and sessions, report the failure to the user, inspect `hc ls --json`/`hc get`, and do not blindly relaunch, kill, or relabel.")
  add("")
  add("## Assignment, QA, reporting, and failure steps")
  add("- After the scoped plan revision is approved, Backend and Frontend assignments may run in parallel using their own worktrees and distinct live addresses; single-role changes such as the font example use a review-only Backend assignment with evidence. Give each a bounded assignment, its branch/worktree, exact ownership, checks, and report format.")
  add("- After Backend and Frontend report completion, assign QA (or follow the user's sequencing) to independently verify both branches and the integrated result. QA must report pass/fail, exact checks/results, defects, and blockers; send defects back to the owning Backend/Frontend worker, then have QA retest. QA makes no implementation edits, commits, PRs, merges, deployments, or service starts.")
  add("- Require workers to report to the manager with `hc send <manager-address> <SINGLE_QUOTED_REPORT_TEXT>` containing assignment ID, branch, full commit SHA, changed files, exact checks/results, limitations, and blockers. Wait for Herdr report messages without polling; relay progress and decisions to the user.")
  add("- Failure handling: if an agent exits, refuses, is blocked, does not follow this workflow, has no verifiable live address, has duplicate/mismatched labels, has a dirty/unsafe worktree, exceeds the worker limit, hits remote/auth errors, or disappears: stop that step, preserve all sessions/worktrees/changes, report the exact failure and evidence to the user, and ask for a decision. Never silently replace, relabel, kill, or duplicate a worker; never treat a returned address, a worktree directory, or a message as proof of a live identity.")
  add("- How to tell when a worker is missing: no live terminal from `hc ls --json --label " .. shell_quote("herdr.project=" .. ctx.id) .. " --label herdr.role=worker` has matching `herdr.worker-role=<role>`; or `hc get <address> --json` fails with not_found, reports `state != \"live\"`/finished, or its address/labels/cwd/agent/model do not match. Verify through Herdr before acting; do not infer from local files.")
  add("")

  return table.concat(lines, "\n")
end

M.shell_quote = shell_quote
M.ROLES = ROLES

return M
