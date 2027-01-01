# herdrctl.nvim

A lightweight Herdr workspace for Neovim. Browse local and SSH machines,
register projects, launch or reconnect a manager, discover workers, review
project Inbox messages, open the Dashboard, inspect read-only PRs, and work in
persistent terminal tabs without leaving the editor.

- **GitHub repository:** [`farhanrbnn/herdctl.nvim`](https://github.com/farhanrbnn/herdctl.nvim)
- **Lua module:** `herdrctl` (`require("herdrctl")`, `:checkhealth herdrctl`)
- **Help:** [doc/herdrctl.nvim.txt](doc/herdrctl.nvim.txt) (`:help herdrctl`)
- **Full guide:** [docs/usage.md](docs/usage.md)

The repository slug uses `herdctl.nvim`; the Lua module and commands use
`herdrctl`. They are different names for the same plugin.

## Requirements

- Neovim >= 0.10 (developed and tested on 0.12).
- Herdr Core with the `hc` CLI on your `PATH` when the workspace loads data.
  Plain `nvim` startup never invokes `hc`.
- An authenticated GitHub CLI (`gh`) on the machine for the read-only PRs view
  (invoked only when PRs are opened or refreshed; never at startup).
- lazy.nvim / LazyVim for the setup shown below. No external Lua dependencies
  are required; the plugin ships its own UI and backend services.

The repository now includes the project-focused sidebar, Actions menu, local
and SSH machine registration, agent detection, project registry, manager
launch/reconnect, worker discovery by labels and roles, explicit
worker-workflow copy, the project Inbox (read receipts, replies, and plan
approve/revise/reject decisions with explicit confirmed previews), the
Dashboard, read-only GitHub PR list/detail views, persistent shell/worker tabs,
transient messages with full Status details, health checks, and documentation.
See [Project management views](#project-management-views).

## Install with LazyVim

1. Save this spec as `~/.config/nvim/lua/plugins/herdrctl.lua` (the LazyVim
   plugin spec location) or merge the table into an existing spec file. It is
   the same spec as [examples/lazyvim.lua](examples/lazyvim.lua):

```lua
return {
  {
    "farhanrbnn/herdctl.nvim",
    lazy = false, -- setup registers commands and checks HERDR_NVIM
    opts = {
      -- explorer_width = 40,
      -- notify_errors = true,
      -- auto_insert_terminal = true,
      -- transient_timeout_ms = 4000,
      -- inbox_refresh_ms = 30000, -- workspace-active inbox summary; 0 disables
      -- keys = {
      --   explorer = { actions = "p" },
      --   tabbar = { actions = "p" },
      --   terminal = { actions = "p" }, -- normal mode only
      -- },
      -- services = {
      --   machines = ..., projects = ..., agents = ..., sessions = ...,
      --   inbox = ..., dashboard = ..., pulls = ...,
      -- },
    },
    config = function(_, opts)
      require("herdrctl").setup(opts)
    end,
  },
}
```

2. Install it by running `:Lazy sync` in Neovim (or restart Neovim, which
   loads the new spec). With the default lazy root, the plugin is installed at
   `~/.local/share/nvim/lazy/herdctl.nvim`.

`setup()` only merges options, registers `:Herdr`, `:HerdrClose`,
`:HerdrInbox`, `:HerdrDashboard`, and `:HerdrPRs`, and installs the opt-in
hook. It makes no Herdr/hc/gh calls, starts no processes, and creates no
global mappings. Existing LazyVim and OpenCode mappings stay untouched;
workspace mappings are buffer-local.

For a local checkout, use `dir` and `name` instead of the GitHub string, then
restart Neovim (or run `:Lazy sync`) to load it:

```lua
{
  dir = vim.fn.expand("~/src/herdctl.nvim"),
  name = "herdctl.nvim",
  lazy = false,
  opts = {},
  config = function(_, opts)
    require("herdrctl").setup(opts)
  end,
}
```

### Launcher paths (`hnvim`)

`bin/hnvim` sets `HERDR_NVIM=1` and execs Neovim with your arguments. First
create the bin directory if needed, then link the launcher using **exactly one**
of the two options below (plugin-manager install or local checkout; they are
mutually exclusive):

```sh
mkdir -p ~/.local/bin
```

**Plugin-manager install (lazy.nvim default root, typically
`~/.local/share/nvim/lazy/herdctl.nvim`):**

```sh
ln -s ~/.local/share/nvim/lazy/herdctl.nvim/bin/hnvim ~/.local/bin/hnvim
```

**Local checkout (example path; use your actual checkout directory):**

```sh
ln -s ~/src/herdctl.nvim/bin/hnvim ~/.local/bin/hnvim
```

Make sure `~/.local/bin` is on `PATH`, or invoke the launcher by its full
path. `HNVIM_NVIM=/path/to/nvim` selects a different Neovim binary.

Run `:checkhealth herdrctl` after installation to verify `hc` and the bundled
services (the check is read-only, does not run `hc`, and checks `PATH` only;
`HERDRCTL_HC_PATH` is a backend-call override, not a health-check input).

## First session

1. Open a project with the launcher:

   ```sh
   cd ~/src/my-project
   hnvim .
   ```

   The workspace opens in its own tabpage and keeps your normal editor tab.
   The sidebar shows only the selected project, its machine label, and that
   project's manager/workers. If the directory is not registered yet, it shows
   `Not registered` and `Press a to register`; a transient message appears
   near the terminal area.

2. Register the project: press `a` in the sidebar (or `p` then **Register
   project**). The **Register project** dialog is prefilled with the folder
   name, absolute path, and selected machine. Press `s` to submit. The project
   is selected and its workers load.

3. Launch a manager: press `m`. The **Manager setup** dialog detects installed
   coding agents for the selected machine. Choose Agent, then press `<CR>` on
   **Model** to browse or filter its catalog (`j`/`k`, `/` filter, `r` retry);
   select a listed model ID or **Agent default** (which omits the model
   argument). Press `s` to launch or reconnect. The manager starts as a
   persistent, labelled Herdr terminal and its attach tab opens. The picker
   shows the catalog source/fallback and explains unavailable, empty, or
   failed discovery; Agent default always remains available, and arbitrary
   free text is never accepted. When a live manager already exists, the
   dialog shows a **Reconnect** notice explaining that reconnecting preserves
   the session and its existing instructions, does not restart the manager,
   and never auto-sends workflow text; close the dialog and use Actions →
   **Copy worker workflow** for manual paste.

4. Interact in the terminal. To return to the sidebar from terminal mode,
   press `<C-\><C-n>` (Neovim's terminal escape), then `<C-h>`. Press `t` to
   create another persistent shell tab. In terminal normal mode press `p` for
   the Actions menu (switch project/machine, attach a session, open a shell,
   copy worker workflow, status details, help); terminal input keys are
   untouched. For an existing manager, Actions → **Copy worker workflow**
   copies project-specific delegation instructions for manual paste (system
   clipboard, or unnamed Vim register with a warning and paste guidance when
   the clipboard is unavailable); it never reads clipboard contents, restarts
   a manager, or auto-sends into the manager.

5. Open project management views from the clickable top-right tab bar entries
   (`Inbox`, `Dashboard`, `PRs`), the compact Actions fallback (`p`), or
   `:HerdrInbox`, `:HerdrDashboard`, `:HerdrPRs`. The Inbox reads the selected
   project's `herdr-inbox` messages, lets you read details and send explicit
   confirmed replies or plan decisions, and blocks stale/decided/mismatched
   actions. The Dashboard shows manager/worker totals, roles, models, work
   states, and who needs approval, with Enter attaching by live address. PRs
   lists and inspects worker and non-worker PRs read-only via `gh`.

6. Close the workspace with `q` in the sidebar or `:HerdrClose`. You return
   to the editor tab, layout, and cursor state you had before. Closing tabs,
   closing the workspace, or quitting Neovim detaches attachments; it does not
   kill persistent Herdr sessions. Reopen and attach them from Actions (`p`)
   → **Attach session** or from the agent rows.

## `nvim` vs `hnvim`

| Invocation | Behavior |
| --- | --- |
| `nvim .` | Ordinary editor. No Herdr/`hc` calls at startup or while editing; no global mapping changes. `:Herdr` and `:HerdrClose` remain available if you opt in explicitly. |
| `hnvim .` | Sets `HERDR_NVIM=1`, opens Neovim, and auto-opens the workspace for the requested project directory (a file argument resolves to its parent directory). |
| `HERDR_NVIM=1 nvim ...` | Same opt-in as `hnvim`; uses the first file/directory argument or the current directory. |
| `:Herdr [path]` | Open or focus the singleton workspace tabpage for `path` or the current working directory. |
| `:HerdrClose` | Close the workspace, detach local attachments, and restore the previous editor tab/layout. |
| `:HerdrInbox` | Open or focus the workspace and open the selected project's Inbox. |
| `:HerdrDashboard` | Open or focus the workspace and open the selected project's Dashboard. |
| `:HerdrPRs` | Open or focus the workspace and open the selected project's read-only PRs view. |

`auto_open` in `setup()` can override the environment opt-in (`nil` follows
`HERDR_NVIM=1`, `true` forces auto-open, `false` disables it).

## Keyboard navigation

All workspace mappings are buffer-local and configurable through `opts.keys`.

| Buffer | Keys |
| --- | --- |
| Sidebar (explorer) | `<CR>` activate agent row (either line), `p` Actions menu, `A` add machine, `a` register project, `m` manager setup, `t` new shell tab, `x` close active terminal tab, `<Tab>`/`<S-Tab>` switch terminal tabs, `<C-l>` focus terminal, `r` refresh, `?` help, `q` close workspace |
| Tab bar | `<CR>` or click activates a tab/`[+]`/top-right `Inbox`/`Dashboard`/`PRs`/`Actions`, `p` Actions menu, `<Tab>`/`<S-Tab>` switch tabs, `<C-h>` sidebar, `<C-l>` terminal, `t` new shell, `x` close tab, `q` close workspace |
| Terminal (normal mode) | `<Tab>`/`<S-Tab>` switch terminal tabs, `<C-h>` sidebar, `p` Actions menu; use `<C-\><C-n>` from terminal mode to reach normal mode (input keys stay untouched) |
| Actions menu | `j`/`k` or arrows move, `<CR>` choose, `<Esc>`/`q` close and restore focus to the originating window |
| Dialogs | `j`/`k` or arrows/`Tab`/`S-Tab` move, `<CR>`/`e` edit text or cycle select, `s`/`<C-s>` submit, `q`/`<Esc>` cancel (Status details is read-only with a single `Close` action) |
| Inbox/Dashboard/PRs | `j`/`k` or arrows select, `<CR>` open/attach/confirm, `r` refresh/retry, `q`/`<Esc>` back or close; Inbox detail uses `a` approve, `v` request revision, `x` reject, `p` reply, and compose uses `e`/`<CR>` edit note, `s` preview, then `s`/`<CR>` explicit confirm |

### Project management views

- **Top-right entries and Actions fallback:** when width allows, the tab bar
  shows clickable `Inbox <unread>/<urgent>`, `Dashboard`, and `PRs` entries
  before `[+] Actions`. At narrow widths or when tabs need the room they
  collapse into the Actions menu (always appended after the existing entries);
  entries are disabled without a selected project. Existing sidebar, focus,
  and mappings are preserved.
- **Inbox (`:HerdrInbox`, Actions/Inbox):** reads the selected project's
  `herdr-inbox` messages (backend parses Git common dir Markdown and
  `HERDR_INBOX` headers, including linked worktrees) and shows unread/urgent
  counts and `plan`, `blocker`, and `report` rows. Details call `inbox.read`
  and show body, recipient, revision, state, and actions. Plans allow
  approve/request revision/reject with an optional note; non-plans allow reply
  with a required non-empty note. Every action opens an exact recipient/
  revision/message preview and sends only after explicit confirmation
  (`confirmed=true`). Stale, mismatched, already-decided, blank-reply, and
  repeated confirms are blocked; no automatic send, forced delivery, or
  silent retry occurs. `state_error` responses with `sent=true, delivered=true,
  uncertain=false, decision` display Delivered/Already delivered accurately,
  warn if persistence failed, and stay blocked without retry encouragement.
  Uncertain delivery (`uncertain_delivery` with `sent=false, uncertain=true`,
  timeouts) and malformed/missing success payloads block with manager-terminal
  check guidance and never claim nothing was sent; only explicit definitive
  failures report nothing sent and require refresh before a new preview.
  Backend guards duplicate/uncertain decisions across restarts, and read and
  decision state persist separately. Urgent counts cover urgent/critical/high
  priorities, distinct from routine action plans, and unread counts are
  independent.
- **Dashboard (`:HerdrDashboard`, Actions/Dashboard):** refreshes with
  `dashboard.get` and shows the manager, worker totals, roles, models, work
  states, and who needs approval (`blocked` maps to `needs approval` through
  the existing model). `available=false` shows unavailable, missing payloads
  show unknown data, and an available empty worker list shows zero workers.
  Enter attaches the selected manager/worker by live address without
  duplicate tabs; entries without a live address disable attach.
- **PRs (`:HerdrPRs`, Actions/PRs):** calls read-only `pulls.list`/`pulls.get`
  via the project repository's authenticated `gh`; lists worker PRs identified
  from Herdr markers (`worker`/`assignment` fields,
  `<!-- herdr-pr project=<id> worker=<role> assignment=<id> -->`, `HERDR_PR`
  JSON, or body/branch/title markers), and shows description, author,
  branches, state, draft/review, and checks when available, plus the full URL.
  GitHub operations stay read-only.
- **Refresh and lifecycle:** open dialogs refresh their service; project/
  machine changes close feature dialogs and refresh project context; manual
  `r` refreshes or retries; stale callbacks are ignored; loading, empty,
  failure, and retry states are shown. A lightweight inbox summary refresh
  runs via `inbox_refresh_ms` (default 30000; 0 disables) only while the
  workspace tab is open and active: switching to another tab suspends backend
  calls/timer, returning resumes, and close/tab close stops it fully. Normal
  `nvim` startup still makes no Herdr/hc/gh calls.

### Merged MVP notes and limits

- **Workers are discovered, not spawned.** There is no built-in worker
  launcher. Manager/worker discovery queries `hc ls --json --label
  herdr.project=<plugin registry project id>` plus exact `herdr.role=manager`
  or `herdr.role=worker`. When a returned row carries nonempty label metadata,
  the backend verifies both labels; compact rows with absent/empty labels
  returned by that filtered query are trusted. This does not adopt arbitrary
  unlabeled terminals; labelled rows with other project IDs or roles (such as
  backend, frontend, or qa) are rejected. Finished terminals are ignored.
  Live sessions for the selected machine (including unrelated roles such as
  shells) can be attached from Actions (`p`) → **Attach session**; attached
  sessions are marked `(attached)`, and offline/login-required machines show
  their state and reason when the list is empty.
- **Project paths and matching:** local project paths are stored as normalized
  absolute paths preserving symlinks; realpath is used for duplicate detection
  and UI matching, not for storage. Requested-path scoring is exact = 2,
  ancestor/prefix = 1, plus +2 when the project belongs to the currently
  selected machine; highest score wins and equal scores keep the first
  registry entry (no longest-prefix guarantee). For nested projects such as
  `/work/app` and `/work/app/packages/api`, switch to the intended project
  explicitly from Actions (`p`) → **Switch project** if the match is ambiguous.
- **SSH is owned by hc.** Local Add machine relabels the local machine and
  ignores SSH fields. SSH Add machine shows SSH target and an optional SSH
  port; a blank port leaves aliases, inline ports, and SSH config defaults
  unchanged. A decimal port 1–65535 is composed into the existing target
  argument (`dev@server` + `2222` → `dev@server:2222`); inline-port conflicts
  are rejected asking to enter the port once, and ambiguous unbracketed IPv6
  with a separate port is rejected with guidance to use an SSH config `Host`
  alias (`hc` 0.1.23 documents aliases and `user@host:port`, not IPv6 syntax).
  SSH profiles and terminals belong to Herdr Core (`hc`). SSH add does not
  pass `--install`. For interactive SSH login, run the `Run:`/`Hint:` command
  in an external terminal, then retry or refresh with `r`; form values stay
  intact and retry uses the same composed target once. Workspace errors appear
  as a transient message near the terminal; Actions (`p`) → **Status details**
  keeps the full error kind, message, context, field, hint, Run/Login and
  interactive guidance even when `notify_errors = false`.
- **Agent detection checks executables only** (`codex`, `claude`, `opencode`,
  `gemini`, `agy`, `aider` by default), not login, model availability, or
  runtime readiness. Candidate overrides use the backend service module's
  `configure()`, not top-level `setup()` keys. Manager setup uses
  `agents.models` catalogs: `configured` (`candidate.models` takes
  precedence), `opencode` (`opencode models`), `codex` (`codex debug models
  --bundled`, a shipped offline catalog), and `agy` (`agy models`).
  Unconfigured Claude/Gemini/Aider return an unavailable state with a reason
  and no CLI call; empty lists and normalized failures are shown separately.
  A catalog listing does not verify account access. Switching agents clears
  the previous model, stale model responses are ignored, and reconnect keeps
  the running manager's reported model.
- **Persistence:** `projects.json` (stored paths preserve symlinks) and
  `machines.json` live under `stdpath("data")/herdrctl` or
  `HERDRCTL_DATA_DIR`; corrupt JSON is preserved
  and reported as `storage_corrupt`. `setup()` has no `hc_path`, `candidates`,
  or `data_dir` keys and `:checkhealth herdrctl` checks `hc` on `PATH` only.
- **Refresh and polling limits:** press `r` or use each view's refresh key;
  terminal exit updates the active tab status. No background agent/status
  polling runs; only the lightweight Inbox summary refreshes while the
  workspace tab is active (`inbox_refresh_ms`; suspended on other tabs,
  stopped on close). Transient
  messages appear near the terminal and time out after
  `transient_timeout_ms`; **Status details** keeps selected project/machine,
  agents/status, separate active session/address/machine/project (with compact
  tab tags such as `@demo`, `@Local`, `@?` after context switches), and full
  errors. `<C-\><C-n>` is Neovim's terminal-normal escape, not hc detach;
  closing a tab/workspace only detaches the local client and never kills
  persistent sessions.
- **Worker terminals and delegation workflow:** new manager launches receive
  project-specific worker instructions from the backend; existing managers use
  Actions (`p`) → **Copy worker workflow**
  (`projects.worker_workflow({project_id})`) for explicit manual paste, with
  errors in the transient message/Status details and the item disabled without
  a selected project. Copy checks provider availability and the actual
  `setreg` result, preserves the unnamed register on clipboard success, and
  never reads clipboard contents. If the clipboard is unavailable or fails,
  the workflow goes to the unnamed Vim register with a warning and terminal
  paste guidance (`<C-\><C-n>""pi` in the manager terminal); if that fails too
  it reports `clipboard_failed`. The sidebar stays project-scoped and shows
  each manager/worker row as
  `status · role · agent [· model]` when available: role uses `worker_role` from
  `herdr.worker-role` (`backend`, `frontend`, `qa`, …) while discovery keeps
  `role = worker`; missing metadata is omitted cleanly. `r` refreshes roles and
  statuses. Enter attaches a worker by its distinct terminal **address**;
  different workers open distinct tabs, reopening focuses the existing tab, and
  closing only detaches. Agent workflow instructions cannot force a third-party
  agent to comply; verify real terminal identities through Herdr/`hc` and look
  for missing rows/labels when a worker is absent. There is no automatic
  migration of background jobs, service start, repository policy edit,
  deployment, or merge.
- **Ordinary request → Inbox approval → worker verification:** the manager
  workflow covers the interval between a normal user request and approval.
  Treat any implementation request, including a one-line change such as a font
  change, as a task to plan and delegate; the manager may inspect, plan, review
  and report, but must not edit project files or implement a fallback. Leave
  questions and ordinary chat alone. The manager publishes a scoped Inbox plan
  with Backend, Frontend and QA and waits for that exact revision's approval;
  approval authorizes dispatch without another request to “spawn a worker”.
  For a font change, Frontend implements, Backend reviews with evidence, and QA
  verifies. No worker starts on startup or before approval. After approval the
  manager reuses or launches separate persistent Herdr terminals, verifies
  live role addresses, assigned worktrees and project labels, reports
  addresses, and surfaces launch failures as blockers rather than falling back
  to manager edits or internal subagents; the six-worker cap and existing
  safeguards remain in force.
- **Failure recovery and limits:** if the plan is rejected, revised to a new
  revision, a launch fails, a worker is missing or blocked, labels/worktrees
  do not match, capacity is reached, or a remote/auth error occurs, stop and
  report the exact blocker with evidence, preserve existing sessions,
  worktrees, and changes, and ask the user; never silently replace, relabel,
  kill, duplicate, or fall back to manager edits or internal subagents. The
  manager workflow is delivered by the backend for new launches and copied
  manually for existing managers; the plugin never auto-sends it or restarts a
  manager. Third-party managers control their own tools: prompt instructions
  and fixture-based frontend tests cannot prove live agent compliance, so
  verify live identities and addresses through Herdr/`hc`.

The detailed guide covers dialog fields, SSH login handling, worker labels and
limitations, Inbox/Dashboard/PRs behavior and safety guards, configuration,
persistence, health, troubleshooting, and the service reference:
**[docs/usage.md](docs/usage.md)**.

## Development and tests

Run both suites directly with headless Neovim (isolated fixtures; no services
or SSH needed):

```sh
# Backend services (isolated fake hc/gh fixtures)
nvim --headless -u NONE -l tests/backend/run.lua

# Frontend workspace and project management views (injected fixtures; no real
# Inbox data, hc/gh, SSH, or clipboard access)
nvim --headless -u NONE -l tests/frontend/run.lua
```

Frontend tests run against injected services with isolated clipboard
stubs/fake providers, isolated fake `hc`/`gh` backend fixtures, and no real
Inbox data, live services, SSH, or GitHub access.

Useful syntax checks (both test directories):

```sh
find lua tests/backend tests/frontend examples -name '*.lua' -print0 | xargs -0 -n1 luajit -bl >/dev/null
sh -n bin/hnvim
sh -n tests/backend/fake_hc.sh
```

The backend service contract and method reference are in
[docs/usage.md#backend-service-reference](docs/usage.md#backend-service-reference)
and summarized by `:help herdrctl-backend`.

## Scope and limits

The plugin implements machines, agent detection, project registration, manager
launch/reconnect, worker discovery, persistent terminal interaction, Inbox
messages/decisions, Dashboard, and read-only GitHub PR inspection. Outside
this scope: spawning workers from the UI, editing/removing machines in the
UI, interactive SSH prompts inside Neovim, live background polling of agent
status, GitHub mutations (merge/review/comment), deployment, and merging.

## License

Apache-2.0. See [LICENSE](LICENSE).
