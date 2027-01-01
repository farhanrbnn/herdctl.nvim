# herdrctl.nvim usage guide

This guide covers installation, the first session, every implemented feature
(including project Inbox, Dashboard, and PRs), configuration, persistence,
troubleshooting, and the backend service reference. For a quick overview, see [README](../README.md); for Vim help, see
[doc/herdrctl.nvim.txt](../doc/herdrctl.nvim.txt) (`:help herdrctl`).

The GitHub repository is `farhanrbnn/herdctl.nvim`; the Lua module is
`herdrctl` (`require("herdrctl")`, `:checkhealth herdrctl`). The names differ:
the repository uses `herdctl.nvim`, while the module and commands use
`herdrctl`.

## Requirements

- Neovim >= 0.10 (developed and tested on 0.12).
- Herdr Core with `hc` on `PATH` when the workspace loads backend data. Plain
  `nvim` startup never invokes `hc`.
- An authenticated GitHub CLI (`gh`) on the machine for the read-only PRs view
  (the project repository's authenticated `gh` is used only when you open or
  refresh PRs). Plain `nvim` startup never invokes `gh`.
- lazy.nvim / LazyVim for the setup below. The plugin has no external Lua
  dependencies; UI and backend services are bundled in this repository.

The installed `hc` must support the JSON commands used by the backend adapter
(`server status --json`, `machine ls/add`, `ls --json` with `--label`,
`get`, `run --bg --json --no-parent --outlive-parent` with `--label`,
`--cwd`, `--on`, `exec --on --json`, and `attach`). If your `hc` produces
different output, the workspace shows a brief transient message near the
terminal and keeps the full actionable error (with hint/recovery commands) in
Actions → **Status details** rather than blocking Neovim.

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

`setup()` only merges options, registers `:Herdr`, `:HerdrClose`,
`:HerdrInbox`, `:HerdrDashboard`, and `:HerdrPRs`, and installs the opt-in
auto-open hook. It does not call `hc`/`gh`, start processes, create global
mappings, or alter existing LazyVim/OpenCode mappings. All workspace mappings
are buffer-local to plugin buffers.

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
| `nvim .` | Ordinary editor. No Herdr/`hc`/`gh` calls during startup/editing; mappings and editor state untouched. Commands `:Herdr`, `:HerdrClose`, `:HerdrInbox`, `:HerdrDashboard`, and `:HerdrPRs` exist as explicit opt-ins. |
| `hnvim .` | Sets `HERDR_NVIM=1`; the plugin auto-opens the workspace after startup for the requested project path. A file argument resolves to its parent directory; relative paths resolve from Neovim's cwd; existing requested paths are resolved to real paths for matching. No argument uses cwd. |
| `HERDR_NVIM=1 nvim ...` | Same opt-in behavior without the wrapper script, using `vim.fn.argv()`. |
| `:Herdr [path]` | Open or focus the singleton workspace tabpage for `path` (default cwd). Reuses an existing workspace tabpage. |
| `:HerdrClose` | Close the workspace and restore the editor tabpage, window layout, buffers, and cursors. Detaches open terminal attachments; never kills persistent Herdr sessions. |
| `:HerdrInbox` | Open or focus the workspace and open the selected project's Inbox. |
| `:HerdrDashboard` | Open or focus the workspace and open the selected project's Dashboard. |
| `:HerdrPRs` | Open or focus the workspace and open the selected project's read-only PRs view. |

`auto_open` overrides the environment check: `nil` follows `HERDR_NVIM=1`,
`true` forces auto-open, and `false` disables environment auto-open.

## First session

1. Verify the setup: `hnvim .` in a project directory. The workspace opens in
   its own tabpage and your original editor tab stays open in the background.
   The sidebar shows only the selected project, its machine label, and that
   project's manager/workers. If the folder is not registered, the sidebar
   shows the folder basename, machine, `Not registered`, and
   `Press a to register`; a transient message near the terminal area says
   `Project not registered: ... (press a to add)`.
2. Register the project: press `a` in the sidebar (or `p` then **Register
   project**). In the **Register project** dialog, confirm Name, Path, and
   Machine (prefilled from the requested path and selected machine), then press
   `s` to submit. On success the dialog closes, the project is selected, and
   workers for the project load.
3. Set up the manager: press `m` (or Actions → **Manager setup**). The
   **Manager setup** dialog calls `agents.detect` for the selected project's
   machine and lists installed agents. Pick Agent, then press `<CR>` on
   **Model** to open the keyboard picker; browse with `j`/`k`, filter with `/`,
   and choose a listed model ID or **Agent default** (which omits the model
   argument). Press `s` (`Launch / Reconnect`). The manager starts as a
   persistent Herdr terminal with `herdr.project`, `herdr.role=manager`, and
   agent/model labels; its terminal attachment opens. If a live manager for
   the project already exists, the backend reconnects to it instead of spawning
   another and preserves its reported model. The dialog shows a **Reconnect**
   notice explaining that reconnecting preserves the session and its existing
   instructions, does not restart the manager, and never auto-sends workflow
   text; close the dialog and use Actions → **Copy worker workflow** for manual
   paste.
4. Work in terminals: type in the manager terminal. To return to the sidebar
   from terminal mode, press `<C-\><C-n>` then `<C-h>`. Press `t` to create a
   persistent shell tab; use `<Tab>`/`<S-Tab>` in normal mode or on the tab bar
   to switch tabs. Press `x` to close the active tab attachment (the Herdr
   session remains). In terminal normal mode press `p` for Actions (attach
   session, status details, switch context, copy worker workflow, and so on);
   terminal input keys are untouched. Actions → **Copy worker workflow** only
   copies text for manual paste into an existing manager; it never restarts a
   manager or auto-sends.
5. Review project management views: activate the top-right `Inbox`,
   `Dashboard`, or `PRs` entries when they fit, use the compact Actions (`p`)
   fallback, or run `:HerdrInbox`, `:HerdrDashboard`, `:HerdrPRs`. Inbox shows
   unread/urgent counts, opens message details, and sends explicit confirmed
   replies/plan decisions; Dashboard shows manager/workers and attaches by
   live address; PRs lists/inspects worker and non-worker PRs read-only. See
   [Inbox, Dashboard, and PRs](#inbox-dashboard-and-prs).
6. Return to editing: press `q` in the sidebar or run `:HerdrClose`. The
   workspace tabpage closes and the original editor tab, layout, and cursor
   state return. Re-run `hnvim .`/`:Herdr` later; persistent sessions remain
   available from Actions (`p`) → **Attach session** (all machine sessions,
   with `(attached)` markers) and from the project's agent rows.

## Workspace layout and navigation

The workspace is one dedicated Neovim tabpage with three regions plus
transient/action overlays:

- **Sidebar (left, configured `explorer_width`, default 40):** selected
  project name (`Title`), muted machine label (`Comment`), then only the
  selected project's manager/workers. Full paths, separate Machines/Projects/
  Agents/Terminals/Sessions headings, setup rows, tab/session lists, and a
  permanent status/error section are gone. Every row is either the project
  title, the machine label, or a two-line agent row.
- **Tab bar (right, top, one line):** open terminal tabs `[n] title`, active
  tab marked `*`, clickable top-right project entries (`Inbox <unread>/<urgent>`,
  `Dashboard`, `PRs`) when a project is selected and space allows, `[+]`, and a
  visible `Actions` entry. It adapts to width: `[+]` and `Actions` always stay
  visible (with `Actions` last), the active tab is prioritized, titles/tabs
  clip/hide first, and top-right entries collapse into the compact Actions
  menu fallback when they do not fit. `Inbox ?` indicates unavailable/failed
  summary counts; `Inbox ...` indicates loading. Entries are clickable with
  the mouse or cursor + `<CR>`.
- **Terminal area (right, bottom):** the active native terminal buffer
  attached with `hc attach`, or a placeholder when no tab is open.
- **Transient toast:** a single-line, non-focusable rounded float anchored to
  the bottom-right of the terminal area using native diagnostic highlights.
  It hides after `transient_timeout_ms` (default 4000) or when replaced.
- **Actions menu:** a floating keyboard menu opened by `p` in the sidebar, tab
  bar, or terminal normal mode (or by activating the tab bar `Actions` span).

### Sidebar rows and empty states

Agent rows show agent name on the first line and `status · role · agent [·
model]` on the second line when those fields are available. Statuses normalize
backend lifecycle values: `done` → `complete`, `blocked` → `needs approval`,
`working`, `idle`, `exited`, etc. `role` is the worker's `worker_role` from
`herdr.worker-role` (for example `backend`, `frontend`, or `qa`) when present,
otherwise the manager/worker role; `agent` is the agent kind (for example
`codex`); `model` appears when reported. Missing role/agent/model metadata is
omitted cleanly (for example a sparse worker can show `unknown · worker`)
rather than inventing values or duplicating role/agent. The row whose session
is the active terminal is focused:

- Focus marker `▸` uses `Special`, name uses `Title`, and the whole first line
  uses the `Visual` line highlight.
- Status uses native `DiagnosticInfo` (working), `DiagnosticOk` (complete),
  `DiagnosticWarn` (needs approval), or `DiagnosticError` (exited); role,
  agent, and model use `Comment` (`Identifier` on unfocused names).
- Both lines of an agent row activate the same worker/manager session by its
  terminal address; opening different workers creates distinct tabs, reopening
  an already attached worker focuses its existing tab, and closing a tab only
  detaches the local attachment. `r` refreshes roles, agent, model, status,
  and workers from the backend without adding setup actions to the sidebar.

Empty states are short and specific:

- Unregistered folder: basename, machine label, `Not registered`,
  `Press a to register`.
- Project with no agents: project, machine, `No agents yet`,
  `Press m for manager` (during load: `Loading agents...`).
- No selected project: `No project selected`, machine label,
  `Press p for Actions`.

Data refreshes on open, machine/project selection, actions, and `r`; there is
no background agent/status poller (only the lightweight Inbox summary refresh
runs while the workspace tab is active: suspended on other tabs, stopped on
close). Switching
project/machine clears old rows immediately and ignores delayed responses from
the previous context.

### Tab bar and active context tags

The tab bar keeps `Actions` visible at narrow widths by shortening or dropping
tab titles first and preserving the active tab. With room (for example no
tabs at 80 columns, or at wider layouts), it shows clickable top-right
`Inbox <unread>/<urgent>`, `Dashboard`, and `PRs` entries before `[+] Actions`;
when space is insufficient those entries move to the Actions menu fallback.
The active attachment displays one compact context tag when it differs from
the current selection:

- `@<machine label>` when attached on a different machine than the selected
  machine (for example `@prod` or `@Local`).
- `@<project name>` when on the selected machine but known to belong to a
  different project than the selected project (for example `@demo`).
- `@?` when the session has no project identity while a project is selected.

Unknown sessions are never attributed to the selected project. Switching
project/machine keeps existing attachments alive and updates the compact tag;
**Status details** always shows the full active session address/machine/project
separately from the selected project/machine.

### Rendered examples (80 and 120 columns)

Populated workspace with selected project `demo` on `Local`, manager focused,
three terminal tabs (`worker-1`, `old shell`, `demo manager` active), and the
`Opened terminal tab: demo manager` transient toast (terminal rows abbreviated
after the populated rows; sidebar is 40 columns at both widths):

```text
80 columns (sidebar 40, terminal area 39, tab bar 39)
demo                                    │[1] wor~ [2] old~ [3] dem~* [+] Actions
Local                                   │
                                        │
▸ demo manager                          │
  working · manager · codex · gpt-5     │
  worker-1                              │
  working · backend · codex · gpt-5     │
  worker-2                              │
  needs approval · frontend · opencode ~│
                                        │
                                        │      Opened terminal tab: demo manager
```

```text
120 columns (sidebar 40, terminal area 79, tab bar 79)
demo                                    │[1] worker-1  [2] old shell  [3] demo manager*  [+]  Actions
Local                                   │
                                        │
▸ demo manager                          │
  working · manager · codex · gpt-5     │
  worker-1                              │
  working · backend · codex · gpt-5     │
  worker-2                              │
  needs approval · frontend · opencode ~│
                                        │
                                        │                                              Opened terminal tab: demo manager
```

Actions menu at either width (floating rounded window, title
`Actions - demo on Local`, width 25):

```text
▸ Switch project...     ›
  Switch machine...     ›
  Register project...   a
  Add machine...        A
  Manager setup...      m
  Attach session...     ›
  Open shell            t
  Status details
  Help                  ?
  Copy worker workflow
  Inbox
  Dashboard
  PRs
```

### Actions menu

Press `p` in the sidebar, tab bar, or terminal normal mode (configurable via
`keys.<surface>.actions`), or move the tab bar cursor onto `Actions` and press
`<CR>`. Use `j`/`k` or `<Down>`/`<Up>` to move, `<CR>` to choose, and
`<Esc>`/`q` to close. Closing or choosing restores focus to the originating
window. Terminal input mode keys are untouched; `p` is mapped only in normal
mode.

Root entries:

- **Switch project...** — projects belonging to the selected machine, with the
  current project marked `(current)`.
- **Switch machine...** — all machines with kind and status, current marked
  `(current)`.
- **Register project...**, **Add machine...**, **Manager setup...** — open the
  corresponding dialogs.
- **Attach session...** — calls a fresh `sessions.list({ machine_id =
  selected_machine.id })` for all sessions on the selected machine, including
  unrelated roles such as shells. Existing attachments are marked
  `(attached)`. If the list is empty, an offline/login-required machine shows
  its state and reason (`why` or interactive help) in the warning item.
- **Open shell** — creates and attaches a persistent shell tab.
- **Status details** — opens the read-only Close-only details dialog.
- **Help** — opens the key reference.
- **Inbox**, **Dashboard**, **PRs** — compact fallback entries for the
  top-right views; disabled without a selected project. The Inbox label shows
  `unread/urgent` counts when a summary is loaded. See
  [Inbox, Dashboard, and PRs](#inbox-dashboard-and-prs).
- **Copy worker workflow** — requires a selected project (disabled otherwise).
  Calls `projects.worker_workflow({ project_id })` and copies the returned
  workflow text after checking clipboard provider availability and the actual
  `setreg` return code. A working clipboard (`+`, then `*`) shows a success
  toast and preserves the unnamed Vim register. If the provider is missing or
  clipboard writes fail (nonzero return or error), it falls back to the
  unnamed Vim register and warns with terminal paste guidance
  (`<C-\><C-n>""pi` in the manager terminal); if every write fails it reports
  `clipboard_failed`. Clipboard contents are never read. It never opens a
  terminal, launches/restarts/messages a manager, or pastes automatically:
  paste it manually into an existing manager terminal. Success and fallback
  confirmations state that nothing was sent automatically. Backend errors
  (including a missing service) appear transiently and in Actions → **Status
  details**; focus returns to the originating window.

### Sidebar keys (buffer-local)

| Key | Action |
| --- | --- |
| `j` / `k` | Standard cursor movement |
| `<CR>` | Activate an agent row (either line) under the cursor |
| `p` | Open the Actions menu |
| `A` | Open the Add machine dialog |
| `a` | Open the Register project dialog (prefilled with requested/unregistered path) |
| `m` | Open the Manager setup dialog for the selected project |
| `t` | Create a new shell terminal tab via `sessions.create` and attach it |
| `x` | Close the active terminal tab attachment |
| `<Tab>` / `<S-Tab>` | Switch active terminal tab |
| `<C-l>` | Focus the terminal area; with an active tab, enters terminal mode when `auto_insert_terminal = true` |
| `r` | Refresh machines, projects, sessions, workers (including `worker_role`, agent, model, and status), and context from the backend |
| `?` | Open the key help dialog |
| `q` | Close the workspace (`:HerdrClose`) |

### Tab bar keys (buffer-local)

| Key | Action |
| --- | --- |
| `<CR>` | Open the tab/entry under the cursor: terminal tab, `[+]` new shell, `Inbox`, `Dashboard`, `PRs`, or `Actions` |
| `p` | Open the Actions menu |
| `<Tab>` / `<S-Tab>` | Switch active terminal tab |
| `<C-h>` | Focus sidebar |
| `<C-l>` | Focus terminal |
| `t` | Create a new shell tab |
| `x` | Close the active terminal tab attachment |
| `q` | Close the workspace |

### Terminal keys (buffer-local normal mode)

Terminal insert mode sends keys to the program (including Tab, Ctrl-H, and
`p`). Press `<C-\><C-n>` (Neovim's native terminal escape) to reach terminal
normal mode, where these buffer-local mappings apply:

| Key | Action |
| --- | --- |
| `<Tab>` / `<S-Tab>` | Switch to next/previous terminal tab |
| `<C-h>` | Focus the sidebar |
| `p` | Open the Actions menu |

### Dialogs

Dialogs are native floating form windows with buffer-local keys:

- `j`/`k`, arrow keys, `<Tab>`/`<S-Tab>`: move between fields and the action
  row.
- `<CR>` or `e` on a text field: start inline editing at the end of the value.
  While editing, `<CR>` or `<Esc>` ends editing and commits the value.
- `<CR>` or `e` on a select field: cycle options.
- `<CR>` or `e` on a picker field (Model): open the keyboard picker. Inside
  the picker, `j`/`k` (or arrows/`Tab`/`S-Tab`) move the highlight, `/` starts
  an inline filter (type, then `<CR>`/`<Esc>` to apply it), `<CR>`/`e`
  chooses the highlighted **Agent default** or listed model, `r` retries
  discovery, and `<Esc>`/`q` closes the picker without changing the current
  selection. `s`/`<C-s>` is ignored while the picker is open; close the picker
  (or choose an item) before submitting. A second `<Esc>`/`q` cancels the
  dialog. Filter text is only a search filter and can never be submitted as a
  model ID.
- `<CR>` on the action row: activate Save/Register/Launch or Cancel;
  `s`/`<C-s>` submits from anywhere in normal mode; `q`/`<Esc>` cancels the
  dialog in normal mode (or closes an open picker first).

Dialogs:

- **Add machine** (`A`): Label, Kind (`local` or `ssh`). Choosing `ssh` reveals
  SSH target (required) and optional SSH port fields; they are hidden for
  `local`, and local submissions ignore any SSH fields. Local validation runs
  before any backend call (decimal ports 1–65535, no inline-port conflict, no
  ambiguous unbracketed IPv6 with a separate port). Backend errors stay in the
  dialog with entered values preserved; they are also shown transiently and
  kept in Status details.
- **Register project** (`a`): Name, Path, Machine. Backend validates path
  existence/type, duplicate name/path, and remote access. Errors keep the
  dialog open; success selects the project and loads its workers.
- **Manager setup** (`m`): shows Project, agent detection status (`Agents`),
  optional existing Manager, Agent select (installed agents only), and a
  keyboard **Model** picker with an inline catalog status/source line.
  Choose a listed model ID or **Agent default** (omit the model argument).
  Submit calls `projects.launch_manager`; selected IDs are validated against
  the current catalog options and free text is never accepted. Loading,
  retry, empty, unavailable/unsupported, and failure states keep Agent default
  available. Detection failures, empty agent lists, catalog errors, and launch
  errors stay in the dialog with Hint/Run lines when supplied; success opens
  or focuses the manager terminal. Switching Agent immediately clears the
  previous model choice, and late catalog responses are ignored after agent,
  machine, project, or dialog changes.
- **Status details**: read-only Close-only float listing Selected project,
  Selected machine (kind/state), Machine reason/action/help when supplied,
  Agents, Status, separate Active session/address/machine/project, and the
  last error's kind/message/context/field/hint plus Run/Login/Interactive
  guidance. It works even when `notify_errors = false`; `q`/`<Esc>`/`s` or the
  `Close` action closes it.
- **Help** (`?`): key reference and persistence reminder.

### Status and error display

Loading and action feedback appear as transient messages near the terminal
(for example `Loading machines...`, `Project: demo`, `Machine: prod`,
`Project registered: ...`, `Opened terminal tab: ...`) and disappear after
`transient_timeout_ms`. Errors also appear transiently as
`Error [kind]: message` even when `notify_errors = false`; `vim.notify` at
ERROR level is additionally called unless `notify_errors = false`. Full errors
(including hint, field, context, Run/Login/Interactive commands) remain in
Actions → **Status details** alongside machine guidance and active attachment
context. An error never closes the workspace; fix the cause and press `r` or
retry the action.

## Machines: local and SSH

`machines.list` runs `hc server status --json` (local machine record) and
`hc machine ls --json` (saved SSH profiles). The local machine is always
listed first; SSH entries come from saved Herdr Core profiles, not arbitrary
hostnames. The sidebar shows only the selected machine label; Actions →
**Switch machine** lists every machine with kind and status, and Actions →
**Status details** shows the selected machine's kind/state plus any reason,
action, and interactive help returned by the backend.

### Add or update a machine

Press `A` in the sidebar (or Actions → **Add machine**):

- **Local:** label-only. The SSH target and port fields are hidden, and local
  submission ignores them even if they were filled before switching Kind to
  `local`. Calls `machines.add({ label, kind = "local" })`, which verifies
  `hc server status --json` and persists the local label in `machines.json`.
  The local machine `id` stays `local`.
- **SSH:** Label, SSH target (required) and an optional SSH port are shown. The
  target can be an SSH config alias (`prod`), `user@host` (`dev@server`),
  `user@IPv4`, or an inline port (`dev@server:2200`). The backend runs
  `hc machine add --json --name <label> <target>`; the frontend reuses that
  single existing `target` argument and never sends a separate port field.
  On success the machine is added to the list and selected; its projects load
  (normally none yet).

**Separate and inline SSH ports:**

- **Blank SSH port leaves the target unchanged.** This covers SSH aliases
  (`prod`), inline ports (`dev@server:2200`), and SSH config defaults (the
  plugin never appends a default `:22`).
- **A separate port is composed only at SSH submission.** Enter a decimal port
  1–65535; leading/trailing spaces are trimmed. Examples:
  - `dev@server` + port `2222` → `target = "dev@server:2222"`
  - `prod` + port `2222` → `target = "prod:2222"`
  - `dev@192.0.2.10` + port `2222` → `target = "dev@192.0.2.10:2222"`
  - `192.0.2.10` + port `2222` → `target = "192.0.2.10:2222"`
  - `dev@server` + blank port → `target = "dev@server"`
  - `dev@server:2200` + blank port → `target = "dev@server:2200"`
- **Enter a port once.** If the target already specifies an inline port and
  the SSH port field is also filled (even with the same number), validation
  rejects the form with a message asking for the port once in either field;
  no `machines.add` call is made.
- **Invalid ports are rejected locally.** Non-decimal text, `0`, and values
  above `65535` fail validation before any backend call; `1` and `65535` are
  accepted. Form values remain in place on validation and backend errors.
- **Unbracketed IPv6 needs an SSH config alias.** `hc` 0.1.23 documents SSH
  config aliases and `user@host:port` targets, not IPv6 target syntax. An
  unbracketed IPv6 target such as `dev@2001:db8::1` with a separate SSH port is
  rejected as ambiguous; the error explains how to add an SSH config alias (a
  `Host` entry in `~/.ssh/config` with `HostName`/`Port`) and use that alias as
  the target. With a blank SSH port, the target is left unchanged.

If `hc` needs an interactive login during SSH add (password, passphrase, host
key, or `needs_login`), the backend returns a normalized `needs_login` error
asynchronously using the same composed target once. The dialog stays open and
displays `Error [needs_login]`, `Hint:`, and `Run:` with the exact command (for
example `hc machine add --name prod dev@server:2222`, and a
`hc machine login prod` repair command in the error payload), while retaining
the raw SSH target and port form values. The same error also appears
transiently near the terminal and remains in Actions → **Status details** with
hint and Run/Login/Interactive fields. Run that command in an interactive
terminal, finish authentication, then submit the dialog again or press `r`.
Retry composes the same target once (no duplicated port suffix). Neovim is
never blocked waiting for SSH input.

Existing SSH profiles showing `needs_login` can be reconnected with
`hc machine login <label>` in an interactive terminal, then refreshed with
`r`. The Add machine dialog does not pass `--install`; it does not request
automatic installation of Herdr on the remote machine. SSH profiles and
terminals are owned by Herdr Core (`hc machine`/`hc`); the plugin only stores
the local machine label in `machines.json`.

Limitations: this MVP adds and lists machines; editing/removing SSH profiles
and disabling machines are not exposed in the UI (use `hc` outside the plugin
if needed). `machines.status` is available in the backend service API, while
Actions → **Switch machine** and **Status details** display the state returned
by `machines.list`.

### Select a machine

Open Actions with `p` and choose **Switch machine...** (all machines with
kind/status, current marked `(current)`). The workspace clears stale rows,
invalidates pending requests, reloads projects and sessions for that machine,
shows `Machine: <label>` transiently, and selects the first project for the
machine (or shows `Loading...` / no-project state). Existing terminal
attachments stay alive and keep their real machine/project context in the tab
bar tag (`@<machine>`, `@<project>`, `@?`) and in Status details. For an SSH
machine, project registration/validation, agent detection, manager launch,
and shell creation use `hc ... --on <machine>` where supported; failures are
reported with their backend `kind`, `message`, `hint`, and interactive command
when available (transiently and in Status details, and in open dialogs).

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

Open Actions with `p` and choose **Switch project...**; the submenu lists only
projects on the selected machine with the current one marked `(current)`.
Choosing another project clears old rows immediately, invalidates pending
worker requests so late responses are ignored, shows `Project: <name>`
transiently, and reloads the sidebar with only that project's manager/workers.
`hnvim <path>` and `:Herdr <path>` score registered projects against the
requested path (UI normalization uses realpath for both requested and stored
project paths when they exist):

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
  ambiguous, switch to the intended project explicitly from Actions →
  **Switch project**.

If no project scores above zero, the path is marked `unregistered`; the
sidebar shows the basename with `Not registered` / `Press a to register`, and
the registration dialog is prefilled with it. Matching is local-path based;
select the machine first for remote projects.

## Agents, manager setup, and reconnect

### Installed-agent detection

The Manager setup dialog calls `agents.detect({ machine_id })`:

- **Local:** checks configured candidate commands on PATH (or the backend's
  configured `path`/`env`).
- **SSH:** runs `command -v` over `hc exec --on <machine>`, returning only
  installed candidates.

Detection checks executable presence only. It does not verify agent login,
authentication, model availability, or runtime readiness; launching a manager
can still fail later at runtime and the error is shown in the dialog, as a
transient message near the terminal, and in Actions → **Status details**.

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
detect and launch. `models` is optional configured metadata used as the
`configured` model catalog (and takes precedence when present); `args` are
prepended and `model_args` defaults to `--model {model}`. The dialog only
lists installed candidates. If none are found, it shows `No installed agents`
and refuses to submit; install a candidate or configure one.

### Model picker and catalogs

Manager setup replaces the old Model text box with a keyboard picker driven by
`agents.models({ machine_id, agent_kind }, cb)`. The picker starts on
**Agent default** and shows `Agent default — omit model argument` plus catalog
entries as `id — label` (exact provider/model ID first). Submitting with Agent
default omits the `model` argument; choosing a listed model sends its exact ID.
A selected ID is validated against the current ready options at submission;
free text and stale IDs are rejected before any launch call.

Catalog `source` values reported by the backend:

- `configured` — configured `candidate.models` (takes precedence over CLI
  discovery);
- `opencode` — `opencode models`;
- `codex` — `codex debug models --bundled` (shipped offline catalog; listing
  does not guarantee account availability);
- `agy` — `agy models`.

Successful responses look like `{ models = { { id, label }, ... }, source,
available = true, agent_kind = canonical_id, machine_id }`; if a fallback is
reported (`fallback = true` or source text), the status line marks
`(fallback)`. Unconfigured `claude`, `gemini`, and `aider` return success with
`{ models = {}, source = "unavailable", available = false, reason,
agent_kind, machine_id }` without running a CLI; the picker shows an
unavailable/unsupported state with the reason and `Source: unavailable`. This
is distinct from an available empty catalog (`available = true`, `models = {}`),
shown as `Models: none listed · Source: <source>`.

Normalized failures via `cb(err, nil)` — `timeout`, `output_too_large`,
`invalid_output`, `agent_models_failed`, `agent_not_installed`, and `hc`
`needs_login` with interactive command, plus missing service
`backend_unavailable` — display `Models: error [kind]: message` with `Hint:`
and `Run:` when supplied. Loading (`Models: Loading...`), empty, unavailable,
and failure states all keep **Agent default** selectable; empty, unavailable,
and failure states show a **Retry model discovery** action (or press `r` in
the picker), and retry shows loading again. The picker panel always notes
`Catalog only; access is not verified.` Catalog listings can include models the
account cannot access; listing is not an availability guarantee.

Changing Agent in the dialog immediately clears the previous model choice,
starts a fresh request for the newly selected agent, and ignores late
responses from older requests. Late results are also ignored after machine or
project changes and after dialog close. Selecting a running worker in the
sidebar still attaches to that worker's terminal and preserves its reported
model; this feature adds no worker launcher and does not modify running
sessions.

### Launch or reconnect a manager

The Manager setup dialog calls
`projects.launch_manager({ project_id, agent_kind?, model? })`. **Agent
default** omits `model`; a chosen catalog model supplies its exact listed ID.
The backend:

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
terminal buffer, and refreshes workers/sessions. Existing-manager reconnect
does not spawn, restart, or replace anything: it preserves the session, its
existing instructions, and its reported model; only a new launch uses the
picker's chosen model or Agent default omission. The Manager setup dialog for
an existing manager displays a **Reconnect** notice explaining that reconnect
preserves the session and its instructions, never auto-sends workflow text,
and pointing to Actions → **Copy worker workflow** for manual paste after
closing the dialog. The manager terminal is labelled so the sidebar and
reconnect logic find it later, including after Neovim restarts. Errors
(`agent_not_installed`,
`no_agent_installed`, `unknown_agent`, `needs_login`, `not_found`,
`hc_failed`, etc.) stay in the dialog and are also shown transiently and in
Actions → **Status details**.
`projects.workers` result.manager is authoritative for the sidebar manager row
even when `sessions.list` also returns compact manager records; compact
project records are trusted only when their explicit project id/label does not
conflict with the selected project.

Label requirement: manager/worker discovery queries `hc ls --json --label
herdr.project=<plugin registry project id>` plus exact `herdr.role=manager` or
`herdr.role=worker`. For each returned row, if label metadata is present and
nonempty, the backend verifies both labels and rejects rows with another
project ID or role (such as `backend`, `frontend`, or `qa`). Compact rows with
absent/empty labels returned by that filtered query are trusted on the
strength of the `hc ls --label` filter; this does not mean arbitrary unlabeled
terminals are adopted. Finished terminals are ignored. Label every manager and
worker for reliability. Background agent/status polling is not implemented
(only the active-workspace Inbox summary uses `inbox_refresh_ms`): press
`r` to refresh manager/worker state.

## Worker discovery and label limitations

The plugin **discovers** workers; it does not spawn workers (no built-in
worker launcher). Launch workers from your manager or with `hc run` using
labels that match the project record:

- Required labels: `herdr.project=<project-id>` and exactly
  `herdr.role=worker`. When returned label metadata is present and nonempty,
  both are verified; rows with another project ID or role are rejected.
  Compact rows with absent/empty labels returned by the filtered `hc ls` query
  are trusted, which does not promise adoption of arbitrary unlabeled
  terminals.
- Optional worker role label: `herdr.worker-role=backend|frontend|qa` (or
  another workflow role). The backend keeps `role = "worker"` for discovery
  and exposes `worker_role` separately from this label; existing worker
  records and live sessions are never silently relabelled, interrupted, or
  replaced.
- Optional display labels: `herdr.agent=<agent-id>`, `herdr.model=<model>`.
  The sidebar's second agent line is `status · role · agent [· model]` (for
  example `working · backend · codex · gpt-5`, or `working · manager · codex ·
  gpt-5` for a manager). Role uses `worker_role` when available, otherwise the
  manager/worker role; agent uses agent kind metadata; model and status appear
  when available. Missing metadata is omitted cleanly (a sparse worker can
  show `unknown · worker`) rather than inventing values or duplicating role and
  agent.
- The terminal must be live (state not `finished`); finished terminals are
  excluded.
- `<project-id>` is the generated `project-...` id stored in `projects.json`,
  not the project name. The sidebar does not display this id; read it from the
  projects storage file or `projects.list` (see
  [Persistence and storage](#persistence-and-storage)).

Example (`hc` command shape; adjust agent args and project values):

```sh
hc run --bg --json --outlive-parent --name worker-backend-1 \
  --cwd /path/to/worktree \
  --label herdr.project=project-0123456789ab \
  --label herdr.role=worker \
  --label herdr.worker-role=backend \
  --label herdr.agent=codex \
  --label herdr.model=gpt-5-codex \
  -- codex --no-daemon
```

How discovery works:

- `projects.workers({ project_id })` runs `hc ls --json --label
  herdr.project=<id> --label herdr.role=worker`, filters live entries, and
  normalizes them (`agent_kind`/`agent`/`kind`, `model`, `status`, address,
  `worker_role` from `herdr.worker-role` when available, labels). It also
  queries live managers for the project and returns `{ workers = {...},
  manager = <optional manager> }`; the frontend uses `result.manager` as the
  authoritative manager row when present, otherwise falls back to a compact
  manager record from `sessions.list` for the selected project/machine, and
  discards project-filtered records whose explicit project id or label
  conflicts with the selected project. Sidebar rows remain strictly limited to
  the selected project's manager/workers; setup actions stay out of the
  sidebar and live in Actions.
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
  and the frontend filters agents by the selected project/machine; session
  rows with no machine id fall back to the requested machine id. Entries not
  returned by `hc ls --json` cannot be discovered.
- Actions (`p`) → **Attach session** calls a fresh
  `sessions.list({ machine_id = selected_machine.id })` and lists every
  session on the selected machine, including unrelated roles such as shells
  and sessions created outside this Neovim instance. Existing attachments are
  marked `(attached)`; an empty list on an offline/login-required machine
  shows its state and reason (`why` or interactive help). Activating an agent
  row (either line) in the sidebar or an item in Attach session attaches via
  `sessions.attach_info` (`hc get <id> --json` and `hc attach <address>`)
  using the worker's terminal **address** (not an internal record id). Opening
  different workers creates distinct terminal tabs; reopening an attached
  worker focuses its existing tab without reattaching/duplicating it. Closing a
  worker tab sends `sessions.detach` only (never `sessions.close`/kill), and
  attachments/workers persist across project switches and workspace reopen.
  Unknown sessions are never attributed to the selected project. Stale
  responses from earlier project or machine switches are ignored.
- Worker/agent statuses, roles, agents, and models come from the `hc` listing
  at load/refresh time. There is no watcher/poller; press `r` or reselect the
  project/machine to refresh status/roles.

### Worker delegation workflow for existing managers

Newly launched managers receive the project-specific delegation workflow from
the backend automatically. Reconnected existing managers are never auto-sent
new instructions and are never restarted or replaced. The Manager setup
dialog for an existing manager shows a **Reconnect** notice explaining that
reconnecting preserves the session and its existing instructions, does not
restart it, and sends nothing automatically; it points to Actions →
**Copy worker workflow** for manual paste after closing the dialog.

Actions (`p`) → **Copy worker workflow** calls
`projects.worker_workflow({ project_id })` and copies the returned workflow
text for explicit manual paste into an existing manager terminal. The action
checks clipboard provider availability (`has("clipboard")`) and the actual
`setreg` return code rather than trusting `pcall`; it never reads clipboard
contents. On clipboard success (`+`, then `*`) it preserves the unnamed Vim
register and shows a transient confirmation stating that nothing was sent
automatically. When the clipboard provider is missing or clipboard writes
return nonzero/fail, it falls back to the unnamed Vim register and shows a
warning with actionable terminal paste guidance: press
`<C-\><C-n>""pi` in the manager terminal to paste manually; nothing is sent
automatically. If all writes fail, it reports `clipboard_failed`. The action
never opens, launches, restarts, connects, or messages terminals by itself;
errors remain in the transient message and Actions → **Status details**. It is
disabled when no project is selected. If the backend service does not
implement `worker_workflow`, the action reports `backend_unavailable`. Stale
responses from before a project/machine switch or refresh are ignored.

#### Ordinary request → Inbox approval → worker verification

The workflow covers the interval between a normal request and explicit
delegation approval:

- Treat **any implementation request, including a one-line change** (for
  example a requested font change), as a task to plan and delegate. The
  manager may inspect, plan, review, and report, but must not edit project
  files or implement a fallback while waiting for delegation authorization.
  Leave questions and ordinary chat alone.
- Publish a scoped Inbox plan with Backend, Frontend, and QA roles, then wait
  for that exact revision's approval. Approval authorizes dispatch without
  another user request to “spawn a worker”. For a font change, Frontend
  implements, Backend reviews with evidence, and QA verifies the result. No
  worker starts on startup or before approval.
- After approval, reuse or launch separate persistent Herdr terminals
  (`hc run --bg --json --outlive-parent`) with one process and a dedicated safe
  Git worktree per role, explicit interactive agent argv, correct machine and
  labels, and at most six active workers. Verify live role addresses, assigned
  worktrees, and project labels through Herdr/`hc` before reporting a worker
  started; report exact addresses and surface launch failures as blockers.
  Never fall back silently to manager edits or internal subagents. Preserve the
  six-worker cap and existing safeguards: idle-compatible reuse, busy queuing,
  preserving existing changes, distinct live terminal addresses per worker, no
  nested delegation, shell background jobs, or polling, and completion reports
  via `hc send`.
- If an implementation request is already approved, act only on that confirmed
  Inbox revision; if the plan is rejected or revised, publish/update the plan
  and wait for the new exact revision rather than dispatching.

Failure recovery: if a plan is rejected, revised to a new revision, a worker
launch fails, live-address verification fails, the manager/worker is blocked or
missing, labels/worktrees do not match, a worktree is dirty or unsafe, the
worker cap is reached, or a remote/auth error occurs, stop that step, preserve
all sessions, worktrees, and existing changes, report the exact failure and
evidence to the user, and ask for a decision. Never silently replace, relabel,
kill, duplicate, or interrupt sessions, and never fall back to manager edits or
internal subagents. There is no automatic migration of existing background
jobs, service start, repository policy-file edit, deployment, or merge.

A worker is missing when its row is absent after `r`/project refresh and
`hc ls --json --label herdr.project=<project-id> --label herdr.role=worker`
does not show a live (non-finished) terminal with the expected
`herdr.worker-role`, agent/model labels, and distinct address. The sidebar can
show `No agents yet` or omit a role while other workers render; do not relabel,
interrupt, or replace a live session to fix discovery.

These workflow instructions guide manager behavior, but third-party managers
control their own tools and choices: prompt instructions and fixture-based
frontend tests cannot prove live agent compliance. Verify actual terminal
identities, labels, worktrees, and addresses through Herdr/`hc` rather than
trusting reported status.

## Inbox, Dashboard, and PRs

The project management views open from the clickable top-right tab bar
entries, the compact Actions (`p`) fallback entries, or `:HerdrInbox`,
`:HerdrDashboard`, and `:HerdrPRs`. Each is a floating keyboard-first view
that reflects the currently selected project (local or SSH); project/machine
changes close the view and refresh context, while stale callbacks are ignored.
Opening refreshes data, manual `r` refreshes or retries, and loading, empty,
failure, and retry states are shown explicitly. Unavailable actions are
disabled. Focus returns to the originating window on close, and resizing
keeps the floating window within editor bounds.

### Inbox

`Inbox` reads the selected repository's Git common directory `herdr-inbox`
Markdown messages (including linked worktrees and existing `HERDR_INBOX`
headers; implemented by the backend service contract) via
`inbox.list({ project_id })`. The list shows `Unread: N · Urgent: M` counts
and each message's kind (`plan`, `blocker`, `report`, ...), title, priority,
unread/urgent/stale/decision flags, and plan ID when present. Urgent counts
cover `urgent`/`critical`/`high` priority messages, distinct from routine
`action` plans; unread counts are independent. The top entry shows
`Inbox <unread>/<urgent>` while the workspace tab is active.

Keys in the list: `j`/`k` (or arrows) move, `<CR>` opens details, `r`
refreshes, `q`/`<Esc>` closes. Details call `inbox.read({ project_id, id })`
and show title, id, kind, plan, priority/urgent, read/stale/decision state,
recipient (`managerTerminal`), revision token, and body. Reading updates the
local unread count; read and decision state are persisted separately by the
backend.

Details keys: `r` re-reads the current message; `q`/`<Esc>` returns to the
list; for available plan messages `a` approves, `v` requests revision, and `x`
rejects; for non-plan messages `p` replies. Actions are disabled for stale
messages (including superseded plans), messages with an existing decision,
missing recipient/revision identity, or after a failed send until refreshed.
Plans accept an optional note; replies require a non-empty note (blank
replies are rejected before preview/send).

Compose keys: `e` or `<CR>` edits the note inline (`<Esc>` commits);
`s`/`<C-s>` builds the preview. Preview shows the exact message id, plan,
recipient, revision token, and response text:

```text
[HERDR INBOX ACTION] message=<id> plan=<planId> action=<action>
Tech Lead note: <note>
```

(The `Tech Lead note:` line is omitted when a plan action's optional note is
blank.) No backend call is made until you explicitly confirm with `s`/`<C-s>`
or `<CR>` in the preview; `q`/`<Esc>` cancels back to details without sending.
Confirmation calls
`inbox.respond({ project_id, id, planId, managerTerminal, revision_token,
action, note, confirmed = true })`; the backend revalidates the current
revision and live project manager before sending the exact Herdr action via
`hc send`. Before sending, the frontend rechecks message id/plan/recipient/
revision, stale/decision flags, and reply note. Stale, mismatched, already
decided, or repeated confirms are blocked with an error; failures never
auto-send, force delivery, or silently retry. Delivery outcomes are
distinguished accurately:

- **Delivered / already delivered with `state_error`:** if the backend returns
  `err.kind = "state_error"` after delivery or a duplicate with
  `sent = true`, `delivered = true`, `uncertain = false`, and `decision`, the
  view reports `Delivered to <recipient> (decision: ...)` or `Already
  delivered to <recipient> (decision: ...)`, keeps the action blocked, and
  never encourages retry. If inbox state persistence failed (explicit
  `persistence_failed`/`persisted` fields, persistence message, or a
  non-duplicate `state_error`), a warning states the persistence failure and
  says not to retry. The delivered/already block remains across details and
  `r` re-reads.
- **Uncertain delivery:** `uncertain = true` (including
  `uncertain_delivery` with `sent = false, uncertain = true`), uncertain send
  kinds, or timeouts without a definitive failure block actions and instruct
  checking the manager terminal (`managerTerminal`) before any further action;
  there is no automatic retry and no retry encouragement.
- **Malformed or missing success payload:** responses without a confirmed
  success or a definitive failure never claim that nothing was sent; they are
  treated as uncertain, keep actions blocked, and instruct checking the
  manager terminal before any further action.
- **Definitive failed send:** only explicit failure (`sent = false`,
  `uncertain = false`/definitive failure, or a definitive error such as
  `send_failed`) reports `Send failed and nothing was sent; refresh (r) before
  trying again.` and requires a manual refresh before a new explicit
  preview+confirm.

Backend guards duplicate and uncertain decisions across restarts; successful
sends close the view and show a transient confirmation.

### Dashboard

`Dashboard` calls `dashboard.get({ project_id })` and shows the selected
project's manager, worker totals (`counts.total`), needs-approval count
(`counts.needs_approval`, counting workers only), aggregated roles and models,
each agent's normalized work state (for example `blocked` displays as
`needs approval` through `ui/model.lua`), live address, and who needs
approval. Unavailable data (`available = false`) shows `Dashboard unavailable`
with its reason; missing payloads show `Dashboard data unknown`; an available
empty worker list shows zero workers (`Workers: 0 total · 0 needs approval`,
`No workers`) rather than unavailable/unknown.

Keys: `j`/`k` (or arrows) select the manager/worker, `<CR>` attaches the
selected agent by its live terminal address through the existing
address/dedupe path (reopening focuses an existing tab instead of duplicating;
entries without an address disable attach and show why), `r` refreshes, and
`q`/`<Esc>` closes.

### PRs

`PRs` uses the project repository's authenticated GitHub CLI through
`pulls.list({ project_id })` and `pulls.get({ project_id, number })`; all
GitHub operations are read-only (no review/comment/merge mutations). The list
identifies worker PRs from Herdr markers (`worker`/`assignment` fields, the
established `<!-- herdr-pr project=<registry-id> worker=<role>
assignment=<id> -->` marker, `HERDR_PR` JSON markers, or body/branch/title
`herdr.worker-role=...` / `herdr.assignment=...` text) and shows number,
title, worker/assignment marker, state, draft flag, and branches. `<CR>` inspects a PR: description, author,
branches, state/draft, review decision, worker/assignment, checks
(`name`, `status`, `conclusion`), and the full URL.

Keys: `j`/`k` (or arrows) select, `<CR>` opens details, `r` refreshes/retries,
`q`/`<Esc>` backs out of details or closes the list.

### Watcher and startup behavior

A lightweight inbox summary watcher calls `inbox.list({ project_id })` on
`inbox_refresh_ms` (default 30000; `0` disables) to update top-right/Actions
counts only while the workspace tab is open, active (foreground), and a
project is selected. Switching to an editor or other tab suspends periodic
backend calls and its timer; returning to the workspace tab resumes the timer
and refresh. It stops and closes its timer fully on `:HerdrClose`, workspace
close, or external tab close. It never runs in a plain `nvim` session.
Settings/features do not start services, launch agents, send messages, or run
GitHub mutations.

## Shells, terminal tabs, and persistence

Press `t` in the sidebar or tab bar (or Actions → **Open shell**) to create a
shell tab. The frontend calls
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
numbered tabs `[1] shell`, `[2] shell`, etc., with the active tab marked `*`,
followed by `[+]` and `Actions`; responsive rendering keeps those two visible
and prioritizes the active tab. `t`/`[+]`/Actions → **Open shell** creates
more; `x` closes the active attachment; `<Tab>`/`<S-Tab>` switches;
`<C-h>`/`<C-l>` focus sidebar/terminal. Activating either line of an agent row
opens (or focuses) its attachment tab; Actions → **Attach session** opens any
session on the selected machine. A process that exits keeps its tab open with
status shown as the active session status in **Status details**; close it
with `x`. Active tabs on a different machine/project show a compact context
tag (`@<machine>`, `@<project>`, or `@?`) without changing the real session
identity.

Closing a tab deletes the local terminal buffer and sends a best-effort
`sessions.detach`; closing the workspace detaches all open tabs. The backend
`close`/`detach` implementations do not call `hc kill` or `hc rm` (they return
`{ detached = true, killed = false, persistent = true }` and work even without
`hc`), and the frontend never uses `close` for persistent sessions. Closing
`:HerdrClose` or quitting Neovim therefore leaves manager, worker, and shell
terminals alive in Herdr (Herdr owns those terminals). Reopen the workspace
and use Actions (`p`) → **Attach session** (all machine sessions) or activate
an agent row to reattach. Switching project/machine never detaches or kills
attachments; their context tags and Status details update instead.
`<C-\><C-n>` is Neovim's terminal-normal mode escape inside the local buffer;
it is distinct from hc attach's own detach key (`attach.detach_key =
"ctrl+\\"`). The plugin-managed detach happens when the local attachment
tab/buffer or workspace is closed, and it never kills the persistent terminal.

`:HerdrClose` also restores the editor: the workspace tabpage is closed, the
original tabpage/window layout/buffers/cursors return, and no editor buffer or
mapping is modified. Persistent backend sessions remain discoverable in a
fresh workspace through Actions → **Attach session**, and their tabs are
recreated only when attached again.

## Configuration

```lua
require("herdrctl").setup({
  auto_open = nil,              -- nil: HERDR_NVIM=1; true/false override
  explorer_width = 40,          -- clamped to keep the terminal area usable
  notify_errors = true,         -- vim.notify at ERROR level on errors
  auto_insert_terminal = true,  -- enter terminal mode when focusing a tab
  transient_timeout_ms = 4000,  -- transient toast duration near terminal (0 = stay)
  inbox_refresh_ms = 30000,     -- workspace-active inbox summary refresh (0 disables)
  services = nil,               -- inject { machines, projects, agents, sessions,
                                --          inbox, dashboard, pulls }
  keys = {                      -- deep-merged into defaults; buffer-local
    explorer = { actions = "p", new_shell = "t" },
    -- tabbar = {...}, terminal = {...}
  },
})
```

Defaults for `keys`:

- `explorer`: `<CR>` activate agent row, `p` Actions menu, `A` add machine,
  `a` add project, `m` manager setup, `t` new shell, `x` close terminal tab,
  `<Tab>`/`<S-Tab>` next/prev terminal, `<C-l>` focus terminal, `r` refresh,
  `q` close workspace, `?` help.
- `tabbar`: `<CR>` open tab/`[+]`/Actions, `p` Actions menu, `<Tab>`/`<S-Tab>`
  next/prev terminal, `<C-h>` focus sidebar, `<C-l>` focus terminal, `t` new
  shell, `x` close terminal tab, `q` close workspace.
- `terminal` (normal mode): `<Tab>`/`<S-Tab>` next/prev terminal, `<C-h>`
  focus sidebar, `p` Actions menu. Terminal input mode keys remain untouched.

Existing direct shortcuts (`A`, `a`, `m`, `t`, `x`, `<Tab>`/`<S-Tab>`,
`<C-h>`, `<C-l>`, `r`, `?`, `q`) and configured `explorer_width` behavior are
preserved; `p` and `transient_timeout_ms` were added as new defaults.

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

Inbox read state and decision state are persisted separately by the Inbox
backend (the frontend never treats one as the other; `inbox.read` and
`inbox.respond` update their own state). No Inbox message or decision is sent
automatically; responses use explicit confirmed `inbox.respond` calls and the
backend revalidates the revision and live project manager before `hc send`.
The backend also guards duplicate and uncertain decisions across restarts;
`state_error` after delivery/duplicate (`sent=true, delivered=true,
uncertain=false, decision`) is displayed as delivered or already delivered
(including a warning if persistence failed) and stays blocked; uncertain
delivery instructs checking the manager terminal before any further action,
and only definitive failures report nothing sent. Dashboard and PRs views do
not write state; GitHub operations are read-only.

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
  methods (`machines`, `agents`, `projects`, `sessions`, `inbox`, `dashboard`,
  `pulls`).
- Whether the workspace is currently open.

Common issues:

| Symptom / error kind | What to check and do |
| --- | --- |
| `hc executable not found in PATH` or `cli_missing` | Install Herdr Core so `hc` is executable on `PATH`, verify with `:checkhealth herdrctl`, then press `r`. Backend calls can use `HERDRCTL_HC_PATH` instead, but health checks PATH only. Plain `nvim` startup is unaffected. |
| `storage_corrupt` | `projects.json` or `machines.json` is not valid JSON; the file is preserved untouched and the error names its path. Back up/inspect/repair or remove it manually, then refresh. |
| `backend_unavailable` / "Backend service ... is unavailable" | Ensure the plugin was installed from the full repository (frontend `lua/herdrctl/ui/**` and backend `lua/herdrctl/services/**`, `lua/herdrctl/core/**`). Reinstall/sync the plugin, then run `:checkhealth herdrctl`. |
| `needs_login` / interactive SSH message | Run the exact command shown after `Run:` (or `Hint:`) in a normal interactive terminal, complete host-key/password/login prompts, then retry the dialog action or press `r`. Form values (including SSH target and port) stay intact and retry uses the same composed target once. The plugin never blocks Neovim waiting for SSH input. Existing machines can use `hc machine login <label>`. |
| Model picker empty/unavailable/failed | An available empty catalog shows `Models: none listed · Source: ...`; an unconfigured Claude/Gemini/Aider source shows `Models: unsupported` with the backend reason and `Source: unavailable`; failures show `Models: error [kind]: ...` with Hint/Run when supplied. Agent default always remains selectable (and omits the model argument); open the picker and choose Retry or press `r` to request the catalog again. Listing a model does not verify account access. |
| `invalid_path`, `duplicate_name`, `duplicate_path` | Project names are unique case-insensitively; local paths must exist and be directories (symlinked duplicates rejected); remote paths must be absolute starting `/` and exist on the remote machine. Edit the dialog values and resubmit; errors preserve input. |
| No agents listed / `No installed agents` / `no_agent_installed` | Install a supported coding agent executable on the selected machine or configure candidates with `require("herdrctl.services.agents").configure({ candidates = ... })`. Detection checks executable presence only—not login, authentication, or model readiness. Check PATH in the environment Neovim/hc uses (remote detection runs over `hc exec --on`). |
| `agent_not_installed`, `unknown_agent` | Pick an agent shown in the dialog (only installed candidates are listed) or add it to the configured candidates; reset/refresh after changing configuration. |
| SSH project/manager/shell failures | Ensure the machine is listed and connected; run `hc machine login <label>` after a `needs_login` error; check `hc` version supports `--on` and JSON output. Errors show transiently near the terminal with `kind`, `message`, hint/run details and remain in Actions → **Status details** (plus any open dialog). |
| Manager not found / duplicate manager concern | Ensure the manager terminal is live and labelled `herdr.project=<plugin registry project-id>` plus exact `herdr.role=manager` (and optional kind/agent labels). Discovery queries those exact labels: when returned label metadata is present/nonempty, both are verified and other project IDs/roles are skipped; compact rows with absent/empty labels from that filtered query are trusted. Finished terminals are ignored. `projects.workers` result `manager` is authoritative in the sidebar; compact manager sessions are a fallback. `projects.launch_manager` reconnects to a matching live manager; relaunch/refresh with `r`. Live sessions for the selected machine can always be attached directly from Actions → **Attach session**. |
| Worker missing from Agents | Confirm the worker is live (not finished) and labelled `herdr.project=<project-id>` plus exact `herdr.role=worker` (and optional `herdr.worker-role=backend|frontend|qa`); project id is the generated id in `projects.json`, not the name. When returned label metadata is nonempty the backend verifies it and rejects conflicting project IDs/roles; compact rows with absent/empty labels from the filtered query are trusted, while sidebar records with conflicting explicit project IDs are discarded. The second agent line shows `status · role · agent [· model]` when available (missing metadata is omitted); see [Worker discovery and label limitations](#worker-discovery-and-label-limitations). Missing row means Herdr/hc is not returning a live terminal with the expected labels/address after `r`; verify with `hc ls --json --label herdr.project=<id> --label herdr.role=worker`, then press `r` or reselect the project. Do not relabel or replace live sessions; the plugin does not spawn workers itself. |
| Copy worker workflow unavailable / failed | Ensure a project is selected (the Actions entry is disabled without one) and that the backend implements `projects.worker_workflow({ project_id })`; a missing method reports `backend_unavailable`. If `has("clipboard")` is 0 or clipboard writes fail, the workflow is placed in the unnamed Vim register with a warning; paste it in the manager terminal with `<C-\><C-n>""pi`. If every write fails, the error kind is `clipboard_failed`. Errors stay transient and in Actions → **Status details**. The action only copies text for explicit manual paste into an existing manager; it never reads clipboard contents, auto-sends into reconnected sessions, or restarts a manager. Reconnecting an existing manager preserves its session and instructions; the Manager setup dialog points to Actions → **Copy worker workflow** for manual paste. |
| Inbox unavailable / stale / decided / delivered / uncertain / send failed | Inbox requires a selected project and backend `inbox` methods (`list`, `read`, `respond`); missing methods show `backend_unavailable` with retry (`r`). Stale/superseded messages, existing decisions, mismatched revision/recipient/plan, blank replies, and repeated confirms are blocked. `err.kind=state_error` with `sent=true, delivered=true, uncertain=false, decision` shows Delivered or Already delivered + decision, warns if inbox state persistence failed, and stays blocked without retry encouragement. Uncertain delivery (`uncertain_delivery` with `sent=false, uncertain=true`, timeouts, malformed/missing success payloads) blocks and instructs checking the manager terminal before any further action; malformed payloads never claim nothing was sent. Only explicit definitive failures report nothing was sent and require refresh (`r`) before a new preview+confirm. Backend revalidates the live manager/revision and guards duplicate/uncertain decisions across restarts; no auto-retry. The watcher runs only while the workspace tab is active (`inbox_refresh_ms`; 0 disables), suspends outside the workspace tab, resumes on re-entry, and stops on close. |
| Dashboard unavailable / unknown / zero / attach unavailable | `Dashboard unavailable` means backend `available = false` (often offline/unsupported project) and is distinct from `Dashboard data unknown` (missing payload) and an available `Workers: 0 total · 0 needs approval` list. Attach requires the selected manager/worker to have a live terminal address; otherwise attach is disabled. Press `r` to refresh. |
| PRs failed / empty / not worker-marked | PRs require the authenticated GitHub CLI (`gh`) for the project repository and backend `pulls.list`/`pulls.get`; it is read-only and never mutates PRs. `gh` auth/offline errors show kind/message/Hint/Run with `r` retry. A PR is flagged `[worker]` only from Herdr markers (`worker`/`assignment` fields, `<!-- herdr-pr project=<id> worker=<role> assignment=<id> -->`, `HERDR_PR` JSON, or body/branch/title `herdr.worker-role`/`herdr.assignment` markers); worker detection does not change GitHub data. |
| Status looks stale | The workspace does not poll agent status; press `r` (refresh) or switch project/machine. Only the lightweight Inbox summary refreshes while the workspace tab is active (suspended on other tabs, stopped on close). Terminal exit updates the active tab status automatically. SSH login completions require retry/refresh. |
| Terminal tab exited / attachment lost | The local `hc attach` client or command ended; Status details shows the active tab status (`exited` / `exit N`). Close with `x` and create a new shell (`t`), or reattach the persistent session from Actions → **Attach session**; the Herdr session itself is not killed by the plugin. |
| Malformed JSON / `invalid_output`, `hc_failed`, `timeout` | Check `hc --help`/version and run the failing `hc` command manually; ensure the installed `hc` supports the flags/json used by backend services. Retry with `r`; errors never crash the workspace and full details stay in Actions → **Status details**. |
| `:help herdrctl` not found | The repository is `herdctl.nvim` but the help tag is `herdrctl`; ensure the plugin `doc/` directory is on `runtimepath`, or run `:helptags <plugin-dir>/doc`. |
| Need to return to editing | Press `q` in the sidebar or run `:HerdrClose`. The original tabpage/layout/cursors are restored; persistent sessions remain alive for reattachment. |

## Backend service reference

The frontend talks to services through
`lua/herdrctl/ui/backend.lua`, which default-loads
`lua/herdrctl/services/{machines,projects,agents,sessions,inbox,dashboard,pulls}.lua`
(with shared helpers in `lua/herdrctl/core/**`) or uses `opts.services`
injection.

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
| `machines.add` | `{ label, kind = "local"\|"ssh", target? }` | `machine` record. Local updates/persists local label and ignores `target`; SSH runs `hc machine add` with the single `target` argument, which the dialog composes as `target:port` when an optional SSH port is provided (no separate `port` API field; interactive retry reuses the same target). |
| `machines.status` | `{ id? }` | `machine_status` record; missing id/local checks local, SSH name/id looks up `hc machine ls`. |
| `agents.detect` | `{ machine_id?, path?, candidates? }` | `{ agents = { { id, kind, name, command, path, installed = true, machine_id, models? }, ... } }` (installed only). |
| `agents.models` | `{ machine_id?, agent_kind }` | Success `{ models = { { id, label }, ... }, source, available, agent_kind, machine_id }` with sources `configured` (candidate.models precedence), `opencode`, `codex` (`codex debug models --bundled` offline catalog), `agy`; unconfigured Claude/Gemini/Aider return `{ models = {}, source = "unavailable", available = false, reason, ... }` without a CLI call. Failures via `cb(err, nil)` include `timeout`, `output_too_large`, `invalid_output`, `agent_models_failed`, `agent_not_installed`, `needs_login` (interactive command), and `backend_unavailable`. |
| `projects.list` | `{ machine_id? }` | `{ projects = { { id, name, path, machine_id, created_at }, ... } }`, optionally filtered by machine. |
| `projects.add` | `{ name, path, machine_id }` | `project` record; validates/normalizes path (stored local path is normalized absolute preserving symlinks; realpath is used for duplicate detection, not storage), rejects duplicate name/path, persists atomically. |
| `projects.launch_manager` | `{ project_id, agent_kind?, model? }` | `{ manager = session, launched = boolean, reconnected = boolean }`; reconnects if a live manager matches the exact project/role label query. |
| `projects.workers` | `{ project_id }` | `{ workers = { session, ... }, manager? = session }`; live workers from `hc ls --json --label herdr.project=<id> --label herdr.role=worker` plus optional live manager. Present/nonempty returned labels must match exactly; compact rows with absent/empty labels from the filtered query are trusted. `manager` is authoritative for the sidebar manager row; compact manager sessions are a fallback. Workers keep `role = "worker"` and may include `worker_role` from `herdr.worker-role`; the sidebar second line shows `status · role · agent [· model]` using available metadata (missing values omitted). |
| `projects.worker_workflow` | `{ project_id }` | `{ text = string }` project-specific delegation instructions for manual copying/submission to existing managers (fresh manager launches receive the workflow directly from the backend). The workflow covers the normal request → Inbox plan approval → worker verification flow, including the rule that managers plan/delegate rather than edit project files while awaiting approval, scoped Backend/Frontend/QA roles, reuse/launch verification, blockers, and failure recovery. Errors use normalized `cb(err, nil)`; missing method is `backend_unavailable`. Frontend copy action never reads clipboard contents, auto-pastes, restarts a manager, or messages sessions. |
| `sessions.list` | `{ machine_id? }` | `{ sessions = { session, ... } }`; live (non-finished) terminals normalized, optionally filtered by `machine_id` (parsed from address prefix when needed). Actions → **Attach session** calls this fresh for the selected machine and lists all roles, including unrelated shells. |
| `sessions.create` | `{ machine_id?, cwd?, title? }` | `session` record for a new persistent shell terminal (labels `herdr.kind=shell`, `herdr.title=<title>`; uses `--on` for non-local). |
| `sessions.attach_info` | `{ id }` | `{ session = session, attach = { argv, command, detach_key = "ctrl+\\", persistent = true, id } }` from `hc get`. |
| `sessions.close` | `{ id }` | `{ id, closed = true, detached = true, killed = false, persistent = true }`; no `hc` CLI call, never kills. |
| `sessions.detach` | `{ id }` | `{ id, detached = true, killed = false, persistent = true }`; no `hc` CLI call, never kills. |
| `inbox.list` | `{ project_id }` | `{ messages, unread_count, urgent_count }` from the selected repository's Git common dir `herdr-inbox` Markdown messages (including linked worktrees and `HERDR_INBOX` headers). Message fields: `id, planId, kind, title, priority, createdAt, managerTerminal, unread, stale, decision, revision_token` (list omits body). `urgent_count` counts urgent/critical/high priority messages (not routine action plans); `unread_count` is independent. Backend persists read and decision state separately. |
| `inbox.read` | `{ project_id, id }` | `{ message }` including `body` and current opaque `revision_token`; marks/records read state separately from decisions. |
| `inbox.respond` | `{ project_id, id, planId, managerTerminal, revision_token, action, note, confirmed = true }` | `{ sent = true, decision }` after revalidating live project manager identity, revision/content, stale/decided flags, and action validity. Plans allow `approve`/`revise`/`reject` with optional note; non-plans allow `reply` with required non-empty note. Wire text: `[HERDR INBOX ACTION] message=<id> plan=<planId> action=<action>` plus optional newline `Tech Lead note: <note>`, sent to the exact manager via `hc send`. Bad state errors may return `cb(err, nil)` with `kind=state_error` and `sent=true, delivered=true, uncertain=false, decision` after delivery or duplicate (optional duplicate/persistence flags), which the frontend shows as Delivered/Already delivered, warns on persistence failure, and keeps blocked without encouraging retry. Uncertain delivery uses `uncertain=true` (including `kind=uncertain_delivery, sent=false, uncertain=true`) or timeouts; malformed/missing success payloads are treated as uncertain, never as "nothing sent"; only explicit definitive failures report nothing sent. Backend guards duplicate/uncertain decisions across restarts; no forced delivery or silent retries. `decision` is nil or an action string; `stale` also covers superseded plans. |
| `dashboard.get` | `{ project_id }` | `{ manager?, workers, counts, available }` using existing agent/session records. `counts.total` and `counts.needs_approval` count workers only. `available = false` reports unavailable (distinct from `available = true` with zero workers); missing/unknown payloads are reported as unknown by the frontend. |
| `pulls.list` | `{ project_id }` | `{ pulls }` read-only via authenticated `gh` in the project repository. Pull fields: `number, title, url, state, isDraft, author` (string), `baseRefName, headRefName, reviewDecision, worker, assignment, body, checks` (`{ name, status, conclusion }`). Backend recognizes `<!-- herdr-pr project=<registry-id> worker=<role> assignment=<id> -->` markers and `HERDR_PR` JSON in addition to raw `worker`/`assignment`; frontend parses the same markers as fallback. |
| `pulls.get` | `{ project_id, number }` | `{ pull }` read-only detail for one PR; same fields as list. |

Session records normalize `id`/`address`, `machine_id`, `name`, `title`,
`agent`, `agent_kind`, `model`, `role`, `worker_role` (workers, from
`herdr.worker-role`), `kind`, `cwd`, `state`, `status`, `status_detail`, `turn`,
`where`, `parent`, `project_id`, `persistent`, and `labels`. Labels used by
manager/worker discovery: `herdr.project=<project-id>`,
`herdr.role=manager|worker|shell`, `herdr.worker-role=backend|frontend|qa`
(workers), `herdr.kind=manager|shell`, `herdr.agent`, `herdr.model`,
`herdr.title` (shells). Discovery queries exact project/role labels; when
returned label metadata is present/nonempty, project and role are verified
(other project IDs/roles skipped); compact rows with absent/empty labels from
those filtered queries are trusted. `role` remains `worker` for worker
discovery while `worker_role` carries the assignment role; the sidebar's second
line shows `status · role · agent [· model]` using available metadata and omits
missing role/agent/model cleanly.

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
services, real Inbox data, SSH, GitHub, or the system clipboard (frontend
tests install clipboard isolation before tests run; fake `hc`/`gh` fixtures
only):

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
storage, and the shared service contract (Inbox/Dashboard/PRs backend modules
use isolated fake `hc`/`gh` fixtures only); frontend tests cover opt-in
startup/no-Herdr startup, mapping/editor preservation, project sidebar layout
and empty states, row scope and authoritative manager rows, stale-response
guards across project/machine switches (including no project), Actions menu
actions/submenus/focus restoration, attach-session scoping and warnings,
terminal normal-mode shortcuts and untouched input keys, transient timeout and
Status details with `notify_errors = false`, active context tags/details,
dialog validation/errors (including optional SSH port composition, blank/
alias/inline targets, range boundaries, inline conflict, unbracketed IPv6
guidance, SSH-to-local switching, value retention and retry), Manager setup
model picker keyboard browsing/filtering/cancellation, loading/empty/
unavailable/failure retry states, source/fallback display, normalized failure
kinds and interactive login Run guidance, missing service, stale-result
guards across agent/project/machine/dialog changes, selected-ID validation and
free-text rejection, Agent default omission, exact launch payload, reconnect
and running-worker attachment preservation, Manager setup reconnect guidance
(reconnect preserves existing session/instructions without restarting or
auto-sending; points to Actions → Copy worker workflow for manual paste;
narrow 40x20/40x16/80x24/120x30 layouts keep dialog borders, wrapped guidance,
focus/navigation, and zero launch/workflow/send/clipboard side effects),
Actions worker-workflow explicit copy (keyboard focus/flow, isolated fake
clipboard preserving user clipboard, success preserving unnamed register,
warnings/success state that nothing was sent automatically, nonzero returns,
thrown errors, missing provider, total failure `clipboard_failed`, no
clipboard reads, manual/no auto-send/restart/attachment, disabled without
project, backend errors/missing service, stale responses), sidebar
role/agent/model/status display with
missing metadata and `r` refresh, attachment by worker address with distinct
tabs, reopening existing tabs, detach-only closing, project scoping/switching
and reopen persistence, Inbox top-entry/Actions counts and watcher stop on
close, Inbox list/detail read counts, approve/revise/reject/reply previews and
explicit confirmation, optional/required note validation, cancellation,
stale/decided/mismatch/uncertain-send blocking and no auto retry (including
state_error delivered/already-delivered payloads, persistence warnings,
uncertain_delivery, malformed/missing success payloads, definitive failed
results), inbox watcher suspend outside active workspace tab/resume on
re-entry/stop on close, loading/empty/failure/retry and stale callbacks,
Dashboard manager/totals/roles/models/
needs-approval/attach-by-address dedupe and unavailable/unknown/zero states,
PRs worker marker detection/detail fields/read-only guarantee/loading/empty/
failure/retry/stale/context switching, project-view resizing, and health.

## Implemented features and future work

Implemented features:

- Opt-in lazy.nvim plugin setup, `hnvim` launcher, `:Herdr`/`:HerdrClose`,
  `:HerdrInbox`, `:HerdrDashboard`, `:HerdrPRs`.
- Dedicated workspace tabpage with project-focused sidebar, responsive tab
  bar with visible Actions entry, floating Actions menu, transient messages,
  Status details, form dialogs, and help dialog.
- Local and SSH machine listing/registration (including interactive-login
  error guidance), configurable agent detection.
- Local/SSH project registration with path validation, duplicate prevention,
  normalized absolute path storage (local symlinks preserved; realpath used
  for duplicate detection/UI matching), and restart persistence.
- Manager launch/reconnect without duplicates or auto-sent instructions;
  reconnect guidance preserving existing sessions/instructions; worker
  discovery by labels and role metadata; request → Inbox approval → worker
  verification guidance; Actions copy of project worker workflow for existing
  managers; persistent shell and worker terminals with distinct attachments
  and detach-only lifecycle that never kills sessions.
- Project management views: Inbox read/decision workflow with explicit
  confirmed previews and stale/mismatch/duplicate guards; Dashboard manager/
  worker counts, roles, models, states, approvals, and attach-by-address;
  read-only GitHub PR list/detail with Herdr worker markers; clickable
  top-right entries with compact Actions fallback; workspace-active inbox
  summary watcher stopped on close.
- Health check, Vim help, examples, and backend/frontend test suites.

Not implemented (future/out-of-scope work):

- Spawning workers from the UI, editing/removing/disabling machines in the UI,
  interactive SSH prompts inside Neovim, and background agent-status polling
  (only the lightweight active-workspace Inbox summary refreshes).
- GitHub mutations (merge, review, comment, close), deployment, merging,
  changing Herdr App internals, and remote execution beyond the backend's
  `hc` forwarding support.

See [README](../README.md) for installation and the first-session quickstart,
and [doc/herdrctl.nvim.txt](../doc/herdrctl.nvim.txt) for the Neovim help
reference.
