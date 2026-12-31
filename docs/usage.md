# herdrctl.nvim usage guide

This guide covers installation, the first session, every merged MVP feature,
configuration, persistence, troubleshooting, and the backend service
reference. For a quick overview, see [README](../README.md); for Vim help, see
[doc/herdrctl.nvim.txt](../doc/herdrctl.nvim.txt) (`:help herdrctl`).

The GitHub repository is `farhanrbnn/herdctl.nvim`; the Lua module is
`herdrctl` (`require("herdrctl")`, `:checkhealth herdrctl`). The names differ:
the repository uses `herdctl.nvim`, while the module and commands use
`herdrctl`.

## Requirements

- Neovim >= 0.10 (developed and tested on 0.12).
- Herdr Core with `hc` on `PATH` when the workspace loads backend data. Plain
  `nvim` startup never invokes `hc`.
- lazy.nvim / LazyVim for the setup below. The plugin has no external Lua
  dependencies; UI and backend services are bundled in this repository.

The installed `hc` must support the JSON commands used by the backend adapter
(`server status --json`, `machine ls/add`, `ls --json` with `--label`,
`get`, `run --bg --json --no-parent --outlive-parent` with `--label`,
`--cwd`, `--on`, `exec --on --json`, and `attach`). If your `hc` produces
different output, the workspace shows an actionable error in the explorer
rather than blocking Neovim.

## Install and activate

### LazyVim / lazy.nvim spec

Copy [examples/lazyvim.lua](../examples/lazyvim.lua) to
`~/.config/nvim/lua/plugins/herdrctl.lua` (LazyVim's plugin spec location) or
merge the table into an existing spec file, then run `:Lazy sync` in Neovim
(or restart Neovim) to install it:

```lua
return {
  {
    "farhanrbnn/herdctl.nvim",
    lazy = false, -- setup registers :Herdr/:HerdrClose and checks HERDR_NVIM
    opts = {
      -- explorer_width = 40,
      -- notify_errors = true,
      -- auto_insert_terminal = true,
    },
    config = function(_, opts)
      require("herdrctl").setup(opts)
    end,
  },
}
```

With the default Lazy root, lazy.nvim installs this under
`~/.local/share/nvim/lazy/herdctl.nvim` (`stdpath("data")/lazy/herdctl.nvim`).

For a local checkout, replace the GitHub string with `dir` and `name`, then
restart Neovim (or run `:Lazy sync`) to load it:

```lua
return {
  {
    dir = vim.fn.expand("~/src/herdctl.nvim"),
    name = "herdctl.nvim",
    lazy = false,
    opts = {},
    config = function(_, opts)
      require("herdrctl").setup(opts)
    end,
  },
}
```

`setup()` only merges options, registers `:Herdr` and `:HerdrClose`, and
installs the opt-in auto-open hook. It does not call `hc`, start processes,
create global mappings, or alter existing LazyVim/OpenCode mappings. All
workspace mappings are buffer-local to plugin buffers.

Lazy.nvim generates help tags for installed plugins; if `:help herdrctl` is
not found in a manual checkout, run `:helptags <plugin-dir>/doc`.

### Launcher (`hnvim`) paths

`bin/hnvim` is a small POSIX shell script that sets `HERDR_NVIM=1` and execs
Neovim with your arguments. It is executable in the repository. First create
`~/.local/bin` if needed:

```sh
mkdir -p ~/.local/bin
```

Then choose **exactly one** launcher source path — plugin-manager install or
local checkout; the two `ln -s` commands are mutually exclusive:

**Plugin-manager install** with lazy.nvim (default Lazy root is
`stdpath("data") .. "/lazy"`, usually `~/.local/share/nvim/lazy`):

```sh
ln -s ~/.local/share/nvim/lazy/herdctl.nvim/bin/hnvim ~/.local/bin/hnvim
```

**Local checkout** (use your actual checkout directory):

```sh
ln -s ~/src/herdctl.nvim/bin/hnvim ~/.local/bin/hnvim
```

Ensure `~/.local/bin` is on `PATH`, or call the full path. If your `lazy.nvim`
uses a custom root, use that root's `herdctl.nvim/bin/hnvim`. `HNVIM_NVIM`
overrides the Neovim executable:

```sh
HNVIM_NVIM=/opt/homebrew/bin/nvim hnvim .
```

### `nvim` vs `hnvim` and commands

| Invocation | Behavior |
| --- | --- |
| `nvim .` | Ordinary editor. No Herdr or `hc` calls during startup/editing; mappings and editor state untouched. Commands `:Herdr`/`:HerdrClose` exist as explicit opt-ins. |
| `hnvim .` | Sets `HERDR_NVIM=1`; the plugin auto-opens the workspace after startup for the requested project path. A file argument resolves to its parent directory; relative paths resolve from Neovim's cwd; existing requested paths are resolved to real paths for matching. No argument uses cwd. |
| `HERDR_NVIM=1 nvim ...` | Same opt-in behavior without the wrapper script, using `vim.fn.argv()`. |
| `:Herdr [path]` | Open or focus the singleton workspace tabpage for `path` (default cwd). Reuses an existing workspace tabpage. |
| `:HerdrClose` | Close the workspace and restore the editor tabpage, window layout, buffers, and cursors. Detaches open terminal attachments; never kills persistent Herdr sessions. |

`auto_open` overrides the environment check: `nil` follows `HERDR_NVIM=1`,
`true` forces auto-open, and `false` disables environment auto-open.

## First session

1. Verify the setup: `hnvim .` in a project directory. If the folder is not
   registered, the workspace opens, the explorer shows the path as
   `unregistered: ...`, and the status line says
   `Project not registered: ... (press a to add)`. The original editor tab
   remains open in the background.
2. Register the project: press `a` in the explorer. In the **Register project**
   dialog, confirm Name, Path, and Machine (prefilled from the requested path
   and selected machine), then press `s` to submit. On success the dialog
   closes, the project is selected, and workers for the project load.
3. Set up the manager: press `m`. The **Manager setup** dialog calls
   `agents.detect` for the selected project's machine and lists installed
   agents. Pick Agent and optionally enter Model, then press `s`
   (`Launch / Reconnect`). The manager starts as a persistent Herdr terminal
   with `herdr.project`, `herdr.role=manager`, and agent/model labels; its
   terminal attachment opens. If a live manager for the project already
   exists, the backend reconnects to it instead of spawning another.
4. Work in terminals: type in the manager terminal. To return to the explorer
   from terminal mode, press `<C-\><C-n>` then `<C-h>`. Press `t` to create a
   persistent shell tab; use `<Tab>`/`<S-Tab>` in normal mode or on the tab bar
   to switch tabs. Press `x` to close the active tab attachment (the Herdr
   session remains).
5. Return to editing: press `q` in the explorer or run `:HerdrClose`. The
   workspace tabpage closes and the original editor tab, layout, and cursor
   state return. Re-run `hnvim .`/`:Herdr` later; persistent sessions are still
   discoverable in the explorer's **Sessions** section and can be reattached.

## Workspace layout and navigation

The workspace is one dedicated Neovim tabpage:

- **Explorer (left):** Machines, Projects (for the selected machine), Agents
  (manager and workers for the selected project), Terminals (open attachment
  tabs), Sessions (live terminals discovered on the selected machine), and a
  status/error footer.
- **Tab bar (right, top):** one-line list of open terminal tabs with the
  active tab marked `*` and a `[+]` new-shell action.
- **Terminal area (right, bottom):** the active native terminal buffer
  attached with `hc attach`, or a placeholder when no tab is open.

Agent rows show a kind badge such as `[codex]`, `[opencode]`, or `[agent]`
(for a worker without agent metadata), name, model (when known), status, and
role. Display statuses normalize backend lifecycle
values: `done` → `complete`, `blocked` → `needs approval`, `working`, `idle`,
`exited`, and other values are shown as `needs approval`/`complete`/etc. as
applicable. Data refreshes on open, on machine/project selection, after
actions, and when you press `r`; there is no background poller.

### Explorer keys (buffer-local)

| Key | Action |
| --- | --- |
| `j` / `k` | Standard cursor movement |
| `<CR>` | Activate the item or action row under the cursor: machine, project, agent/session, terminal tab, add/register/manager action |
| `A` | Open the Add machine dialog |
| `a` | Open the Register project dialog (prefilled with requested/unregistered path) |
| `m` | Open the Manager setup dialog for the selected project |
| `t` | Create a new shell terminal tab via `sessions.create` and attach it |
| `x` | Close the active terminal tab attachment |
| `<Tab>` / `<S-Tab>` | Switch active terminal tab |
| `<C-l>` | Focus the terminal area; with an active tab, enters terminal mode when `auto_insert_terminal = true` |
| `r` | Refresh machines, projects, sessions, and workers from the backend |
| `?` | Open the key help dialog |
| `q` | Close the workspace (`:HerdrClose`) |

### Tab bar keys (buffer-local)

| Key | Action |
| --- | --- |
| `<CR>` | Open the tab under the cursor, or `[+]`/new-shell action |
| `<Tab>` / `<S-Tab>` | Switch active terminal tab |
| `<C-h>` | Focus explorer |
| `<C-l>` | Focus terminal |
| `t` | Create a new shell tab |
| `x` | Close the active terminal tab attachment |
| `q` | Close the workspace |

### Terminal keys (buffer-local normal mode)

Terminal insert mode sends keys to the program (including Tab and Ctrl-H).
Press `<C-\><C-n>` (Neovim's native terminal escape) to reach terminal normal
mode, where these buffer-local mappings apply:

| Key | Action |
| --- | --- |
| `<Tab>` / `<S-Tab>` | Switch to next/previous terminal tab |
| `<C-h>` | Focus the explorer |

### Dialogs

Dialogs are native floating form windows with buffer-local keys:

- `j`/`k`, arrow keys, `<Tab>`/`<S-Tab>`: move between fields and the action
  row.
- `<CR>` or `e` on a text field: start inline editing at the end of the value.
  While editing, `<CR>` or `<Esc>` ends editing and commits the value.
- `<CR>` or `e` on a select field: cycle options.
- `<CR>` on the action row: activate Save/Register/Launch or Cancel;
  `s`/`<C-s>` submits from anywhere in normal mode; `q`/`<Esc>` cancels the
  dialog in normal mode.

Dialogs:

- **Add machine** (`A`): Label, Kind (`local` or `ssh`), SSH target (required
  for `ssh`). Local validation runs before any backend call. Backend errors
  stay in the dialog with entered values preserved and appear in the explorer
  footer.
- **Register project** (`a`): Name, Path, Machine. Backend validates path
  existence/type, duplicate name/path, and remote access. Errors keep the
  dialog open; success selects the project and loads its workers.
- **Manager setup** (`m`): shows Project, agent detection status (`Agents`),
  optional existing Manager, Agent select (installed agents only), and Model
  text. Submit calls `projects.launch_manager`. Detection failures, empty
  agent lists, and launch errors stay in the dialog with Hint/Run lines when
  supplied; success opens or focuses the manager terminal.
- **Help** (`?`): key reference and persistence reminder.

### Status and error display

The explorer footer shows `Status: ...` including loading states for pending
requests. The last error is shown as `Error [kind]: message`, plus `Hint: ...`
and `Run: ...` when supplied by the backend. Errors also call `vim.notify` at
ERROR level unless `notify_errors = false`. An error never closes the
workspace; fix the cause and press `r` or retry the action.

## Machines: local and SSH

`machines.list` runs `hc server status --json` (local machine record) and
`hc machine ls --json` (saved SSH profiles). The local machine is always
listed first; SSH entries come from saved Herdr Core profiles, not arbitrary
hostnames. The explorer shows machine label, kind, SSH target (for SSH), and
state/status when available.

### Add or update a machine

Press `A` in the explorer:

- **Local:** label-only. Calls `machines.add({ label, kind = "local" })`,
  which verifies `hc server status --json` and persists the local label in
  `machines.json`. The local machine `id` stays `local`.
- **SSH:** label and target (for example `user@host`) are required. The
  backend runs `hc machine add --json --name <label> <target>`. On success the
  machine is added to the list and selected; its projects load (normally none
  yet).

If `hc` needs an interactive login during SSH add (password, passphrase, host
key, or `needs_login`), the backend returns a normalized `needs_login` error
asynchronously. The dialog stays open and displays `Error [needs_login]`,
`Hint:`, and `Run:` with the exact command (for example
`hc machine add --name prod user@host`, and a `hc machine login prod` repair
command in the error payload). Run that command in an interactive terminal,
finish authentication, then submit the dialog again or press `r`. Neovim is
never blocked waiting for SSH input.

Existing SSH profiles showing `needs_login` in the machine list can be
reconnected with `hc machine login <label>` in an interactive terminal, then
refreshed with `r`. The Add machine dialog does not pass `--install`; it does
not request automatic installation of Herdr on the remote machine. SSH
profiles and terminals are owned by Herdr Core (`hc machine`/`hc`); the plugin
only stores the local machine label in `machines.json`.

Limitations: this MVP adds and lists machines; editing/removing SSH profiles
and disabling machines are not exposed in the UI (use `hc` outside the plugin
if needed). `machines.status` is available in the backend service API, while
the explorer displays the state returned by `machines.list`.

### Select a machine

Move the cursor to a machine row and press `<CR>`. The workspace reloads
projects and sessions for that machine, shows `Machine: <label>`, and selects
the first project for the machine (or shows no project). For an SSH machine,
project registration/validation, agent detection, manager launch, and shell
creation use `hc ... --on <machine>` where supported; failures are reported
with their backend `kind`, `message`, `hint`, and interactive command when
available.

## Projects

### Register and validate

Press `a` (or `:Herdr <path>` from an unregistered directory, then `a`). The
dialog prefills Name (basename), Path (requested path or cwd), and selected
Machine.

- **Local projects:** relative paths and `~` are accepted, resolved to a
  normalized absolute POSIX path, and the directory must exist. The stored
  `path` preserves symlink components; realpath (`fs_realpath`) is used for
  duplicate detection (and UI matching), not for storage.
- **SSH projects:** remote paths must be absolute POSIX paths starting with
  `/`; `.` and `..` segments are normalized. The backend validates the path
  over a POSIX `sh` on the remote machine using
  `hc exec --on <machine_id> --json -- sh -c ...` and reports `needs_login`
  with the interactive login command if authentication is required. The
  stored remote `path` is the normalized absolute POSIX path.
- **Duplicates:** project names are unique case-insensitively across the
  registry. A path duplicate is rejected on the same machine: local paths are
  compared by realpath (so a symlinked duplicate is rejected), and remote
  paths are compared by normalized absolute path. Errors are `duplicate_name`,
  `duplicate_path`, `invalid_path`, or `invalid_input`.

Project records are stored locally with `id`, `name`, `path`, `machine_id`,
and `created_at`. The generated `id` has the form `project-<12 hex>` and is
what worker labels must use (see [Worker discovery and label limitations](#worker-discovery-and-label-limitations)).

### Select and match by path

Select a project row in the explorer with `<CR>`; the status line shows
`Project: <name>` and its workers load. `hnvim <path>` and `:Herdr <path>`
score registered projects against the requested path (UI normalization uses
realpath for both requested and stored project paths when they exist):

- each project's score is exact match = 2, ancestor/prefix match = 1, plus +2
  if the project belongs to the currently selected machine;
- the highest score wins; equal scores keep the **first** project in registry
  order (there is no longest/deepest ancestor guarantee). On the same machine
  exact beats ancestor; the selected-machine bonus also applies before the
  comparison;
- for example, if both `/work/app` and `/work/app/packages/api` are registered
  on the selected machine and you open `/work/app/packages/api/web`, both are
  ancestor matches with the same score (1 + 2 = 3) and the first registry
  entry wins. Opening `/work/app/packages/api` gives that project an exact
  match (2 + 2 = 4) over `/work/app` (1 + 2 = 3). When nested projects are
  ambiguous, select the intended project row explicitly in the explorer.

If no project scores above zero, the path is marked `unregistered` and the
registration dialog is prefilled with it. Matching is local-path based; select
the machine first for remote projects.

## Agents, manager setup, and reconnect

### Installed-agent detection

The Manager setup dialog calls `agents.detect({ machine_id })`:

- **Local:** checks configured candidate commands on PATH (or the backend's
  configured `path`/`env`).
- **SSH:** runs `command -v` over `hc exec --on <machine>`, returning only
  installed candidates.

Detection checks executable presence only. It does not verify agent login,
authentication, model availability, or runtime readiness; launching a manager
can still fail later at runtime and the error is shown in the dialog/explorer.

Default candidates are `codex` (command `codex`, args `--no-daemon`), `claude`
(`claude`), `opencode` (`opencode`), `gemini` (`gemini`), `agy` (`agy`), and
`aider` (`aider`). Model args default to `--model {model}` unless disabled or
overridden. Candidate detection is configurable through the backend module
before launching (this is backend service configuration, not a top-level
`require("herdrctl").setup()` key), for example in your plugin `config`:

```lua
require("herdrctl").setup(opts)
require("herdrctl.services.agents").configure({
  -- path = "/custom/bin", -- optional local PATH override for detection
  candidates = {
    { id = "codex", kind = "codex", name = "Codex", command = "codex", args = { "--no-daemon" } },
    { id = "opencode", kind = "opencode", name = "OpenCode", command = "opencode", models = { "default-model" } },
  },
})
```

`configure` replaces the candidate list; include every agent you want to
detect and launch. `models` is optional metadata used to suggest a default
model in the dialog; `args` are prepended and `model_args` defaults to
`--model {model}`. The dialog only lists installed candidates. If none are
found, it shows `No installed agents` and refuses to submit; install a
candidate or configure one.

### Launch or reconnect a manager

The Manager setup dialog calls
`projects.launch_manager({ project_id, agent_kind?, model? })`. The backend:

1. Looks for a live (non-finished) manager terminal for the project using
   `hc ls --json --label herdr.project=<project_id> --label herdr.role=manager`.
   If found, it returns `{ manager, launched = false, reconnected = true }`
   without spawning anything and without killing/removing sessions.
2. Otherwise verifies the chosen agent is installed, builds the agent argv
   (candidate command + `args` + model args when a model is supplied), and
   launches a persistent background terminal:

   ```sh
   hc run --bg --json --no-parent --outlive-parent \
     --name herdr-mgr-<project-id> \
     --cwd <project-path> [--on <machine-id>] \
     --label herdr.project=<project-id> \
     --label herdr.role=manager \
     --label herdr.kind=manager \
     --label herdr.agent=<agent-id> \
     [--label herdr.model=<model>] \
     -- <agent-command> <agent-args...>
   ```

   It returns `{ manager, launched = true, reconnected = false }`. Launches
   for the same project are serialized; a `name_taken` race re-checks for an
   existing manager and reconnects instead of failing or duplicating.

On success the frontend opens or focuses the manager terminal: it resolves
`hc get <address> --json` and attaches with `hc attach <address>` in a native
terminal buffer, and refreshes workers/sessions. The manager terminal is
labelled so the explorer and reconnect logic find it later, including after
Neovim restarts. Errors (`agent_not_installed`, `no_agent_installed`,
`unknown_agent`, `needs_login`, `not_found`, `hc_failed`, etc.) stay in the
dialog and explorer footer.

Label requirement: manager/worker discovery queries `hc ls --json --label
herdr.project=<plugin registry project id>` plus exact `herdr.role=manager` or
`herdr.role=worker`. For each returned row, if label metadata is present and
nonempty, the backend verifies both labels and rejects rows with another
project ID or role (such as `backend`, `frontend`, or `qa`). Compact rows with
absent/empty labels returned by that filtered query are trusted on the
strength of the `hc ls --label` filter; this does not mean arbitrary unlabeled
terminals are adopted. Finished terminals are ignored. Label every manager and
worker for reliability. Background status polling is not implemented: press
`r` to refresh manager/worker state.

## Worker discovery and label limitations

The plugin **discovers** workers; it does not spawn workers (no built-in
worker launcher). Launch workers from your manager or with `hc run` using
labels that match the project record:

- Required labels: `herdr.project=<project-id>` and exactly
  `herdr.role=worker`. When returned label metadata is present and nonempty,
  both are verified; rows with another project ID or role (such as `backend`,
  `frontend`, or `qa`) are rejected. Compact rows with absent/empty labels
  returned by the filtered `hc ls` query are trusted, which does not promise
  adoption of arbitrary unlabeled terminals.
- Optional display labels: `herdr.agent=<agent-id>`, `herdr.model=<model>`.
  In the explorer, a worker without agent metadata shows the `[agent]` badge
  with role `worker`; with `agent_kind` = `opencode` it shows `[opencode]`.
  The backend service field `worker.kind` falls back to `worker`, distinct
  from the rendered badge, and `herdr.kind` does not control the badge.
- The terminal must be live (state not `finished`); finished terminals are
  excluded.
- `<project-id>` is the generated `project-...` id stored in `projects.json`,
  not the project name. The explorer does not display this id; read it from
  the projects storage file or `projects.list` (see
  [Persistence and storage](#persistence-and-storage)).

Example (`hc` command shape; adjust agent args and project values):

```sh
hc run --bg --name worker-1 \
  --cwd /path/to/project \
  --label herdr.project=project-0123456789ab \
  --label herdr.role=worker \
  --label herdr.agent=codex \
  --label herdr.model=gpt-5-codex \
  -- codex --no-daemon
```

How discovery works:

- `projects.workers({ project_id })` runs `hc ls --json --label
  herdr.project=<id> --label herdr.role=worker`, filters live entries, and
  normalizes them (`agent_kind`/`agent`/`kind`, `model`, `status`, address,
  labels). It also queries live managers for the project and returns
  `{ workers = {...}, manager = <optional manager> }`; the frontend merges
  manager/worker rows into the Agents section and also reads manager sessions
  from `sessions.list`.
- Label handling: the query requests exact `herdr.project=<plugin registry
  project id>` and `herdr.role=manager` or `worker`. When a returned row has
  nonempty label metadata, the backend verifies both; mismatched project IDs
  or roles (such as `backend`, `frontend`, or `qa`) are skipped. Rows returned
  as compact data with absent/empty labels by that filtered query are trusted
  rather than re-verified, so label every manager, worker, and shell you
  expect to manage. This trust applies only to filtered results, not to
  arbitrary unlabeled terminals.
- Discovery uses the backend's local `hc ls --json` invocation with label
  filters (no per-machine `--machine` flag on `ls`); session entries with a
  machine-prefixed address such as `prod/t7` normalize to `machine_id = prod`
  and the frontend filters sessions/agents by the selected machine. Entries
  not returned by `hc ls --json` cannot be discovered.
- Sessions listed for the selected machine in the **Sessions** section can be
  attached directly, including manager/worker/shell sessions created outside
  this Neovim instance. Selecting a worker, manager, or session row attaches
  its terminal when a session id is available; if no terminal session is
  associated, an error is shown. Attaching uses `sessions.attach_info`, which
  runs `hc get <id> --json` and `hc attach <address>`; existing tabs are
  focused instead of duplicated.
- Worker/agent statuses come from the `hc` listing at load/refresh time.
  There is no watcher/poller; press `r` or reselect the project/machine to
  refresh status.

## Shells, terminal tabs, and persistence

Press `t` in the explorer or tab bar to create a shell tab. The frontend calls
`sessions.create({ machine_id = selected_machine, cwd = selected_project.path
or requested/cwd, title = "shell" })`. The backend runs:

```sh
hc run --bg --json --no-parent --outlive-parent --name herdr-shell-<token> \
  [--cwd <cwd>] [--on <machine-id>] \
  --label herdr.kind=shell --label herdr.title=shell
```

The new terminal is persistent and outlives the editor. The frontend then
calls `sessions.attach_info` and runs the returned `attach.argv`
(`hc attach <address>`) in a native Neovim terminal buffer. The tab bar shows
numbered tabs `[1] shell`, `[2] shell`, etc., with the active tab marked `*`.
`t`/`[+]` creates more; `x` closes the active attachment; `<Tab>`/`<S-Tab>`
switches; `<C-h>`/`<C-l>` focus explorer/terminal. Selecting a worker,
manager, or session row opens (or focuses) its attachment tab. A process that
exits leaves an `[exited]` tab; close it with `x`.

Closing a tab deletes the local terminal buffer and sends a best-effort
`sessions.detach`; closing the workspace detaches all open tabs. The backend
`close`/`detach` implementations do not call `hc kill` or `hc rm` (they return
`{ detached = true, killed = false, persistent = true }` and work even without
`hc`), and the frontend never uses `close` for persistent sessions. Closing
`:HerdrClose` or quitting Neovim therefore leaves manager, worker, and shell
terminals alive in Herdr (Herdr owns those terminals). Reopen the workspace
and select a session from the **Sessions** section (or the agent row) to
reattach. `<C-\><C-n>` is Neovim's terminal-normal mode escape inside the
local buffer; it is distinct from hc attach's own detach key
(`attach.detach_key = "ctrl+\\"`). The plugin-managed detach happens when the
local attachment tab/buffer or workspace is closed, and it never kills the
persistent terminal.

`:HerdrClose` also restores the editor: the workspace tabpage is closed, the
original tabpage/window layout/buffers/cursors return, and no editor buffer or
mapping is modified. Persistent backend sessions remain listed in a fresh
workspace, and their tabs are recreated only when attached again.

## Configuration

```lua
require("herdrctl").setup({
  auto_open = nil,              -- nil: HERDR_NVIM=1; true/false override
  explorer_width = 40,          -- clamped to keep the terminal area usable
  notify_errors = true,         -- vim.notify at ERROR level on errors
  auto_insert_terminal = true,  -- enter terminal mode when focusing a tab
  services = nil,               -- inject { machines, projects, agents, sessions }
  keys = {                      -- deep-merged into defaults; buffer-local
    explorer = { new_shell = "t" },
    -- tabbar = {...}, terminal = {...}
  },
})
```

Defaults for `keys`:

- `explorer`: `<CR>` activate, `A` add machine, `a` add project, `m` manager
  setup, `t` new shell, `x` close terminal tab, `<Tab>`/`<S-Tab>` next/prev
  terminal, `<C-l>` focus terminal, `r` refresh, `q` close workspace, `?` help.
- `tabbar`: `<CR>` open, `<Tab>`/`<S-Tab>` next/prev terminal, `<C-h>` focus
  explorer, `<C-l>` focus terminal, `t` new shell, `x` close terminal tab,
  `q` close workspace.
- `terminal` (normal mode): `<Tab>`/`<S-Tab>` next/prev terminal, `<C-h>`
  focus explorer.

Environment variables:

| Variable | Effect |
| --- | --- |
| `HERDR_NVIM=1` | Opt-in auto-open of the workspace on startup (set by `hnvim`). |
| `HNVIM_NVIM` | Neovim executable used by `bin/hnvim` (default `nvim`). |
| `HERDRCTL_DATA_DIR` | Override storage directory (default `stdpath("data") .. "/herdrctl"`). |
| `HERDRCTL_HC_PATH` | Override the `hc` executable used by backend services (default `hc`). |

`services` lets tests or embedders inject mocked service tables; normal users
do not need it. All behavior remains async via `(err, result)` callbacks.

There are no top-level `setup()` keys named `hc_path`, `candidates`, or
`data_dir`: backend overrides use `HERDRCTL_HC_PATH`,
`HERDRCTL_DATA_DIR`, or the service modules' `configure()` (see
[Backend service reference](#backend-service-reference)). `:checkhealth herdrctl`
checks for `hc` on `PATH`; it does not inspect `HERDRCTL_HC_PATH`, so a custom
backend path may work while the health check reports `hc` missing from PATH
(or vice versa).

## Persistence and storage

Local plugin data lives in `stdpath("data") .. "/herdrctl"` (or
`HERDRCTL_DATA_DIR`), using two JSON files written atomically (temp file,
fsync, rename, mode `0600`):

- `projects.json`: `{ version = 1, projects = { { id, name, path,
  machine_id, created_at }, ... } }`. Project records survive Neovim restarts;
  duplicates are checked on every add. Local project `path` values are stored
  as normalized absolute paths preserving symlinks; realpath is used for
  duplicate detection and UI matching, not to rewrite storage. Remote paths
  are stored as normalized absolute POSIX paths.
- `machines.json`: `{ version = 1, local = { label = "..." } }`. Only the
  local machine label is stored locally; SSH profiles are owned by Herdr Core
  (`hc machine`).
- Corrupt JSON is not overwritten or silently discarded: loads return a
  `storage_corrupt` error naming the file, and the existing file is preserved
  for inspection/repair. Back up or fix/remove it manually before retrying.

Persistent terminals are owned by Herdr, not Neovim: manager, worker, and
shell sessions are created with background/outlive flags and labels. Neovim
only runs attachment clients (`hc attach`) in terminal buffers. Closing tabs,
`:HerdrClose`, errors, or quitting Neovim detaches/kills only the local client
buffer and never invokes Herdr kill/remove operations. Shells and managers
remain alive after closing local views/tabs/workspace/Neovim. Existing
sessions are re-discovered from `sessions.list`/`projects.workers` on
reopen/refresh.

Example to find a project id from storage on Unix-like systems:

```sh
# Adjust the path if HERDRCTL_DATA_DIR or stdpath("data") is customized.
sed -n '1,80p' "${XDG_DATA_HOME:-$HOME/.local/share}/nvim/herdrctl/projects.json"
```

## Health and troubleshooting

Run `:checkhealth herdrctl` (read-only; does not invoke `hc` or start
services). It reports:

- Neovim version (`>= 0.10` recommendation).
- Whether `HERDR_NVIM=1` opt-in activation is on.
- Whether `hc` is on `PATH` and its resolved path. This check uses `PATH`
  only; it does not read `HERDRCTL_HC_PATH`.
- Whether each bundled backend service module exists and exposes its expected
  methods (`machines`, `agents`, `projects`, `sessions`).
- Whether the workspace is currently open.

Common issues:

| Symptom / error kind | What to check and do |
| --- | --- |
| `hc executable not found in PATH` or `cli_missing` | Install Herdr Core so `hc` is executable on `PATH`, verify with `:checkhealth herdrctl`, then press `r`. Backend calls can use `HERDRCTL_HC_PATH` instead, but health checks PATH only. Plain `nvim` startup is unaffected. |
| `storage_corrupt` | `projects.json` or `machines.json` is not valid JSON; the file is preserved untouched and the error names its path. Back up/inspect/repair or remove it manually, then refresh. |
| `backend_unavailable` / "Backend service ... is unavailable" | Ensure the plugin was installed from the full repository (frontend `lua/herdrctl/ui/**` and backend `lua/herdrctl/services/**`, `lua/herdrctl/core/**`). Reinstall/sync the plugin, then run `:checkhealth herdrctl`. |
| `needs_login` / interactive SSH message | Run the exact command shown after `Run:` (or `Hint:`) in a normal interactive terminal, complete host-key/password/login prompts, then retry the dialog action or press `r`. The plugin never blocks Neovim waiting for SSH input. Existing machines can use `hc machine login <label>`. |
| `invalid_path`, `duplicate_name`, `duplicate_path` | Project names are unique case-insensitively; local paths must exist and be directories (symlinked duplicates rejected); remote paths must be absolute starting `/` and exist on the remote machine. Edit the dialog values and resubmit; errors preserve input. |
| No agents listed / `No installed agents` / `no_agent_installed` | Install a supported coding agent executable on the selected machine or configure candidates with `require("herdrctl.services.agents").configure({ candidates = ... })`. Detection checks executable presence only—not login, authentication, or model readiness. Check PATH in the environment Neovim/hc uses (remote detection runs over `hc exec --on`). |
| `agent_not_installed`, `unknown_agent` | Pick an agent shown in the dialog (only installed candidates are listed) or add it to the configured candidates; reset/refresh after changing configuration. |
| SSH project/manager/shell failures | Ensure the machine is listed and connected; run `hc machine login <label>` after a `needs_login` error; check `hc` version supports `--on` and JSON output. Errors show `kind`, `message`, and hint/run details in the explorer footer and dialog. |
| Manager not found / duplicate manager concern | Ensure the manager terminal is live and labelled `herdr.project=<plugin registry project-id>` plus exact `herdr.role=manager` (and optional kind/agent labels). Discovery queries those exact labels: when returned label metadata is present/nonempty, both are verified and other project IDs/roles are skipped; compact rows with absent/empty labels from that filtered query are trusted. Finished terminals are ignored. `projects.launch_manager` reconnects to a matching live manager; relaunch/refresh with `r`. Live sessions for the selected machine can always be attached directly from **Sessions**. |
| Worker missing from Agents | Confirm the worker is live (not finished) and labelled `herdr.project=<project-id>` plus exact `herdr.role=worker`; project id is the generated id in `projects.json`, not the name. When returned label metadata is nonempty the backend verifies both and rejects other project IDs or roles (such as `backend`/`frontend`/`qa`); compact rows with absent/empty labels from the filtered query are trusted. A worker without agent metadata still renders as `[agent]` with role `worker`; see [Worker discovery and label limitations](#worker-discovery-and-label-limitations). Discovery only sees what `hc ls --json` returns; press `r` or reselect the project. The plugin does not spawn workers itself. |
| Status looks stale | The workspace does not poll; press `r` (refresh) or reselect machine/project. Terminal exit updates its tab status automatically. SSH login completions require retry/refresh. |
| Terminal tab shows `[exited]` / attachment lost | The local `hc attach` client or command ended. Close with `x` and create a new shell (`t`), or reattach the persistent session from **Sessions**; the Herdr session itself is not killed by the plugin. |
| Malformed JSON / `invalid_output`, `hc_failed`, `timeout` | Check `hc --help`/version and run the failing `hc` command manually; ensure the installed `hc` supports the flags/json used by backend services. Retry with `r`; errors never crash the workspace. |
| `:help herdrctl` not found | The repository is `herdctl.nvim` but the help tag is `herdrctl`; ensure the plugin `doc/` directory is on `runtimepath`, or run `:helptags <plugin-dir>/doc`. |
| Need to return to editing | Press `q` in the explorer or run `:HerdrClose`. The original tabpage/layout/cursors are restored; persistent sessions remain alive for reattachment. |

## Backend service reference

The frontend talks to services through
`lua/herdrctl/ui/backend.lua`, which default-loads
`lua/herdrctl/services/{machines,projects,agents,sessions}.lua` (with shared
helpers in `lua/herdrctl/core/**`) or uses `opts.services` injection.

Contract:

- Methods accept an input Lua table where shown and a callback
  `(err, result)`; input may be omitted when a method takes only a callback.
- Success calls `cb(nil, result)`; failure calls `cb(err, nil)` where `err`
  is a table `{ kind = string, message = string, ... }` with optional
  `hint`, `interactive`, `interactive_command`, `field`, etc. Expected
  failures never throw.
- Service data is JSON-like Lua tables (string keys or arrays, no functions /
  userdata / `vim.NIL`). Errors are delivered asynchronously.

| Service method | Input | Success result |
| --- | --- | --- |
| `machines.list` | `{}` | `{ machines = { machine, ... } }` — local first (id `local`), then saved SSH profiles, normalized state/status. |
| `machines.add` | `{ label, kind = "local"\|"ssh", target? }` | `machine` record. Local updates/persists local label; SSH runs `hc machine add`. |
| `machines.status` | `{ id? }` | `machine_status` record; missing id/local checks local, SSH name/id looks up `hc machine ls`. |
| `agents.detect` | `{ machine_id?, path?, candidates? }` | `{ agents = { { id, kind, name, command, path, installed = true, machine_id, models? }, ... } }` (installed only). |
| `projects.list` | `{ machine_id? }` | `{ projects = { { id, name, path, machine_id, created_at }, ... } }`, optionally filtered by machine. |
| `projects.add` | `{ name, path, machine_id }` | `project` record; validates/normalizes path (stored local path is normalized absolute preserving symlinks; realpath is used for duplicate detection, not storage), rejects duplicate name/path, persists atomically. |
| `projects.launch_manager` | `{ project_id, agent_kind?, model? }` | `{ manager = session, launched = boolean, reconnected = boolean }`; reconnects if a live manager matches the exact project/role label query. |
| `projects.workers` | `{ project_id }` | `{ workers = { session, ... }, manager? = session }`; live workers from `hc ls --json --label herdr.project=<id> --label herdr.role=worker` plus optional live manager. Present/nonempty returned labels must match exactly; compact rows with absent/empty labels from the filtered query are trusted. Worker records carry `kind` (fallback `worker`), separate from the explorer badge (see below). |
| `sessions.list` | `{ machine_id? }` | `{ sessions = { session, ... } }`; live (non-finished) terminals normalized, optionally filtered by `machine_id` (parsed from address prefix when needed). Directly attachable from the explorer Sessions section for the selected machine. |
| `sessions.create` | `{ machine_id?, cwd?, title? }` | `session` record for a new persistent shell terminal (labels `herdr.kind=shell`, `herdr.title=<title>`; uses `--on` for non-local). |
| `sessions.attach_info` | `{ id }` | `{ session = session, attach = { argv, command, detach_key = "ctrl+\\", persistent = true, id } }` from `hc get`. |
| `sessions.close` | `{ id }` | `{ id, closed = true, detached = true, killed = false, persistent = true }`; no `hc` CLI call, never kills. |
| `sessions.detach` | `{ id }` | `{ id, detached = true, killed = false, persistent = true }`; no `hc` CLI call, never kills. |

Session records normalize `id`/`address`, `machine_id`, `name`, `title`,
`agent`, `agent_kind`, `model`, `role`, `kind`, `cwd`, `state`, `status`,
`status_detail`, `turn`, `where`, `parent`, `project_id`, `persistent`, and
`labels`. Labels used by manager/worker discovery: `herdr.project=<project-id>`,
`herdr.role=manager|worker|shell`, `herdr.kind=manager|shell`, `herdr.agent`,
`herdr.model`, `herdr.title` (shells). Discovery queries exact project/role
labels; when returned label metadata is present/nonempty, project and role are
verified (other project IDs/roles skipped); compact rows with absent/empty
labels from those filtered queries are trusted. Backend `worker.kind` falls
back to `worker`, distinct from the explorer badge: a worker without agent
metadata renders `[agent]` with role `worker`, and `agent_kind` = `opencode`
renders `[opencode]`. `herdr.kind` does not control the badge.

Service modules expose `configure(input)` for advanced/test configuration
(`hc_path`, `data_dir`, `machines_path`, `projects_path`, `timeout_ms`, `env`,
`cwd`; `agents` additionally supports `candidates`, `path`, `env`). These are
backend module configuration, not `require("herdrctl").setup()` keys: there is
no top-level `hc_path`, `candidates`, or `data_dir` option. Environment
fallbacks include `HERDRCTL_HC_PATH` (backend CLI override) and
`HERDRCTL_DATA_DIR` (storage directory). `projects.workers` returns
`{ workers, manager? }`; `sessions.close`/`detach` never invoke `hc kill`/`rm`;
corrupt registry JSON remains preserved and reported as `storage_corrupt`.

Backend service implementations and tests live in
`lua/herdrctl/services/**`, `lua/herdrctl/core/**`, and `tests/backend/**`.
Frontend mocks live in `tests/frontend/**`.

## Tests and checks

Both suites run headless with isolated fixtures and do not call live Herdr
services or SSH:

```sh
nvim --headless -u NONE -l tests/backend/run.lua
nvim --headless -u NONE -l tests/frontend/run.lua
```

Syntax checks:

```sh
find lua tests/backend tests/frontend examples -name '*.lua' -print0 | xargs -0 -n1 luajit -bl >/dev/null
sh -n bin/hnvim
sh -n tests/backend/fake_hc.sh
```

Backend tests cover the `hc` adapter, machines, agents, projects, sessions,
storage, and the shared service contract; frontend tests cover opt-in
startup/no-Herdr startup, mapping/editor preservation, workspace layout and
close/restore, dialogs/validation/errors, manager launch/reconnect, terminal
tabs/detach/reopen, errors, and health.

## Merged MVP features and future work

Implemented in the merged MVP (phases 1–3 Must priorities):

- Opt-in lazy.nvim plugin setup, `hnvim` launcher, `:Herdr`/`:HerdrClose`.
- Dedicated workspace tabpage with machine/project/agent explorer, floating
  dialogs, status/error footer, and help dialog.
- Local and SSH machine listing/registration (including interactive-login
  error guidance), configurable agent detection.
- Local/SSH project registration with path validation, duplicate prevention,
  normalized absolute path storage (local symlinks preserved; realpath used
  for duplicate detection/UI matching), and restart persistence.
- Manager launch/reconnect without duplicates; worker discovery by labels;
  persistent shell tabs; attach/detach lifecycle that never kills sessions.
- Health check, Vim help, examples, and backend/frontend test suites.

Not in this MVP (future/out-of-scope work):

- **Dashboard**, **Inbox** messaging/approval UI, and **GitHub PR**
  list/review integration from the PRD's Should-priority features.
- Spawning workers from the UI, editing/removing/disabling machines in the UI,
  interactive SSH prompts inside Neovim, and background status polling.
- Deployment, merging, changing Herdr App internals, and remote execution
  beyond the backend's `hc` forwarding support.

See [README](../README.md) for installation and the first-session quickstart,
and [doc/herdrctl.nvim.txt](../doc/herdrctl.nvim.txt) for the Neovim help
reference.
