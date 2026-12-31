# herdrctl.nvim

Herdr workspace for Neovim: browse machines, projects, and agents, launch or
reconnect a manager, and interact with persistent Herdr terminals without
leaving the editor.

The plugin is a normal lazy.nvim plugin. Plain `nvim .` stays the current
editor and makes no Herdr calls. Opt in with `hnvim .` (or `HERDR_NVIM=1`) to
open the dedicated workspace tabpage; `:Herdr` and `:HerdrClose` are always
available as explicit commands.

## Requirements

- Neovim >= 0.10 (developed and tested on 0.12)
- lazy.nvim or LazyVim (optional for manual `rtp` loading, shown below)
- The herdrctl backend services from this repository
  (`lua/herdrctl/services/{machines,projects,agents,sessions}.lua` and
  `lua/herdrctl/core/**`)
- Herdr Core `hc` available on `PATH` when the workspace loads backend data

No external Lua dependencies are needed; the UI uses native Neovim windows,
buffers, floating dialogs, terminal buffers, and async callbacks.

## Installation

### lazy.nvim / LazyVim

Add a plugin spec like `examples/lazyvim.lua`:

```lua
return {
  {
    -- For a local checkout use dir; for a remote plugin use "owner/repo".
    dir = vim.fn.expand("~/path/to/herdr-neovim"),
    name = "herdrctl",
    lazy = false,
    opts = {},
    config = function(_, opts)
      require("herdrctl").setup(opts)
    end,
  },
}
```

`setup()` only merges config, registers `:Herdr` and `:HerdrClose`, and
installs the opt-in auto-open hook. It does not start processes, call `hc`,
create global mappings, or modify existing LazyVim/OpenCode mappings.

### `hnvim` launcher

`bin/hnvim` sets `HERDR_NVIM=1` and execs Neovim with the same arguments:

```sh
ln -s "$PWD/bin/hnvim" ~/.local/bin/hnvim
hnvim .                 # workspace for the current project
hnvim /path/to/project  # workspace for another project
```

Set `HNVIM_NVIM=/path/to/nvim` to choose a different Neovim binary. The
launcher forwards arguments unchanged; `vim.fn.argv()` from a plain `nvim`
launch is used when `HERDR_NVIM=1` is set directly.

## Activation and lifecycle

- **Plain `nvim`**: no backend or `hc` calls at startup or while editing. Only
  `:Herdr`/`:HerdrClose` commands and an opt-in autocmd exist. Existing editor
  buffers, tabs, window layout, cursor positions, and global/buffer mappings
  are untouched.
- **`hnvim .` / `HERDR_NVIM=1`**: auto-opens the workspace after startup for
  the requested project path. Directories and file arguments are resolved to
  their project directory; a relative path is resolved from Neovim's cwd. If
  the path matches a registered project (or a project root containing the
  path), that project is selected; otherwise the explorer marks it as
  unregistered and `a` opens a prefilled registration dialog.
- **`:Herdr [path]`**: opens (or focuses) the singleton workspace tabpage for
  the current directory or the given path. Calling `:Herdr` again reuses the
  existing workspace tabpage.
- **`:HerdrClose`**: closes the workspace, deletes local terminal buffers, and
  returns to the editor tabpage, window layout, and cursor/state that existed
  before the workspace opened. Attachments are detached with
  `sessions.detach` when available; closing a tab, closing the workspace, or
  exiting Neovim never calls a kill/close operation on a persistent Herdr
  terminal. Persistent sessions remain listed and can be reattached after
  reopening.

## Workspace layout

The workspace is one dedicated Neovim tabpage:

- **Left explorer**: a scratch buffer listing machines, projects on the
  selected machine, agents for the selected project, open terminal tabs,
  discovered persistent sessions, and a status/error footer. Agent rows show
  the agent kind badge (`[codex]`, `[opencode]`, `[agy]`, ...), name, model,
  status (`working`, `complete`, `idle`, `needs approval`, ...), and role
  (manager/worker). Managers are discovered from project-labelled persistent
  sessions and workers from the backend worker discovery.
- **Top-right tab bar**: open terminal tabs with the active tab marked `*`
  and a `[+]` action for a new shell tab.
- **Right terminal area**: shows the active terminal buffer or a placeholder.
  Terminal buffers are native Neovim terminal buffers attached through the
  backend's `attach_info` command. Selecting an already attached agent/session
  focuses the existing tab instead of opening a duplicate.

All workspace keymaps are buffer-local to plugin-created buffers. Global
LazyVim/OpenCode mappings and mappings on editor buffers are not modified.

### Explorer keys (`*` buffer-local)

| Key | Action |
| --- | --- |
| `j` / `k` | Move cursor (standard motions) |
| `<CR>` | Activate the item under the cursor: machine, project, agent/session, terminal tab, or action row |
| `A` | Open the Add machine dialog |
| `a` | Open the Register project dialog (prefilled with the current/unregistered path) |
| `m` | Open the Manager setup dialog for the selected project |
| `t` | Create a new shell terminal tab via `sessions.create` and attach it |
| `x` | Close the active terminal tab (detach only, never kill) |
| `<Tab>` / `<S-Tab>` | Switch active terminal tab |
| `<C-l>` | Focus the terminal area (enters terminal mode when a tab is attached) |
| `r` | Refresh machines, projects, sessions, and workers from the backend |
| `?` | Open the key help dialog |
| `q` | Close the workspace (`:HerdrClose`) |

### Tab bar keys

`<CR>` activates the tab or `[+]` under the cursor; `<Tab>`/`<S-Tab>` switch
terminal tabs; `<C-h>` focuses the explorer; `<C-l>` focuses the terminal;
`t` opens a new shell tab; `x` closes the active tab; `q` closes the
workspace.

### Terminal buffer keys

Terminal insert mode is left to your shell. Use Neovim's native
`<C-\><C-n>` to leave terminal mode, then buffer-local normal-mode mappings
in the terminal buffer are:

- `<Tab>` / `<S-Tab>`: switch to the next/previous terminal tab
- `<C-h>`: focus the explorer

## Dialogs

Dialogs are native floating windows with a form buffer. All dialog keys are
buffer-local:

- `j`/`k`, arrow keys, `<Tab>`/`<S-Tab>` move between fields and the action
  row.
- `<CR>`/`e` on a text field starts inline editing; `<CR>` or `<Esc>` ends
  editing and commits the field value.
- `<CR>`/`Space` on a select field cycles the options.
- `<CR>` on `[ Save ]` or `[ Cancel ]` activates that action; `s`/`<C-s>`
  submits; `q`/`<Esc>` in normal dialog mode cancels.

Available dialogs:

- **Add machine** (`A`): label, kind (`local`/`ssh`), optional SSH target.
  Validates required fields locally and calls `machines.add`. Interactive SSH
  authentication errors from the backend stay in the dialog with `Hint:` and
  `Run:` lines showing the interactive command; Neovim stays responsive and
  retry succeeds once authentication is complete.
- **Register project** (`a`): name, path, and machine selector, prefilled
  from the requested path. Calls `projects.add`; backend validation and
  duplicate errors keep the entered values and show the error inline and in
  the explorer. On success the project is selected and its workers load.
- **Manager setup** (`m`): calls `agents.detect` for the current machine,
  lists installed agents, lets you choose agent/model, and calls
  `projects.launch_manager`. Existing managers are shown and reconnect via the
  same action without creating duplicates. Launch/reconnect opens or focuses
  the manager terminal tab, refreshes workers/sessions, and reports status.
  Detection failures and empty installed-agent lists are shown in the dialog.
- **Help** (`?`): key reference and persistence reminder.

## Status and error display

Every workspace has a status footer in the explorer (`Status: ...`) and a
persistent error block (`Error [kind]: message`, plus `Hint:` and `Run:` when
provided by the backend). Errors are also sent to `vim.notify` with
`vim.log.levels.ERROR` when `notify_errors` is enabled. Loading indicators are
shown while async backend requests are in flight; failed requests never close
the workspace or crash the UI. Refresh (`r`) recovers after an error.

## Health check

Run `:checkhealth herdrctl` (or call `require("herdrctl.health").check()`).
It reports:

- Neovim version recommendation
- Whether opt-in activation (`HERDR_NVIM=1`) is active
- Whether `hc` exists on `PATH`
- Whether each backend service module is available and exposes its expected
  async methods
- Whether the workspace is currently open

Health inspection is read-only and does not start services or run `hc`.

## Configuration

`require("herdrctl").setup(opts)` accepts:

| Option | Default | Description |
| --- | --- | --- |
| `auto_open` | `nil` | `nil` follows `HERDR_NVIM=1`; `true`/`false` overrides opt-in behavior |
| `explorer_width` | `40` | Explorer column width (clamped to keep the terminal area usable) |
| `notify_errors` | `true` | Send workspace errors to `vim.notify` at ERROR level |
| `auto_insert_terminal` | `true` | Enter terminal mode when focusing a newly attached terminal tab |
| `services` | `nil` | Inject mocked/alternate backend services for tests or embedding |
| `keys` | see `config.lua` | Override buffer-local key tables for `explorer`, `tabbar`, and `terminal` |

`opts.keys` is deep-merged with defaults; all keys remain buffer-local.
`services` replaces the default service lookup and has the shape
`{ machines = ..., projects = ..., agents = ..., sessions = ... }`.

## Backend service contract

The workspace talks only to the frontend service facade
`lua/herdrctl/ui/backend.lua`, which loads `lua/herdrctl/services/*` by default
or uses injected `services`. The shared async contract (approved with the
backend role) is:

- Methods take an input Lua table where shown and a callback `(err, result)`.
- Success calls `cb(nil, result)`; failure calls `cb(err, nil)` where `err`
  is a table with string `kind` and `message` (optional `hint`, `interactive`,
  `interactive_command`, `field`, etc.). Expected failures never throw.
- Service data is JSON-like Lua tables (string keys/arrays, no functions or
  userdata).

Interface surface:

```lua
machines.list({}, cb) -> { machines }
machines.add({ label, kind = "local"|"ssh", target? }, cb) -> machine
machines.status({ id? }, cb) -> machine_status
agents.detect({ machine_id? }, cb) -> { agents }
projects.list({ machine_id? }, cb) -> { projects }
projects.add({ name, path, machine_id }, cb) -> project
projects.launch_manager({ project_id, agent_kind?, model? }, cb)
  -> { manager, launched, reconnected }
projects.workers({ project_id }, cb) -> { workers }
sessions.list({ machine_id? }, cb) -> { sessions }
sessions.create({ machine_id?, cwd?, title? }, cb) -> session
sessions.attach_info({ id }, cb) -> { session, attach }
sessions.close({ id }, cb) -> result
sessions.detach({ id }, cb) -> result
```

`close` and `detach` must never kill a persistent Herdr terminal; the frontend
only uses `detach` as a best-effort notification when closing an attachment
and never uses `close` to tear down persistent sessions.

Backend services live in `lua/herdrctl/services/{machines,projects,agents,sessions}.lua`
with shared `lua/herdrctl/core/**` helpers and their own tests under
`tests/backend/**`. Frontend tests mock these services and do not invoke `hc`.

## Tests and checks

Run the frontend headless tests:

```sh
nvim --headless -u NONE -l tests/frontend/run.lua
```

Run Lua syntax checks across the plugin and frontend tests:

```sh
find lua tests/frontend -name '*.lua' -print0 | xargs -0 -n1 luajit -bl >/dev/null
```

Check the launcher shell syntax and help tags:

```sh
sh -n bin/hnvim
```

The frontend suite covers opt-in startup/no-Herdr-call behavior, mapping and
editor-state preservation, workspace layout and singleton close/restore,
machine/project/agent navigation, dialogs and validation/errors (including
interactive SSH errors), manager launch/reconnect, terminal tab creation,
switching, detaching and persistence, exit status, backend error
normalization, and health checks.

## Project layout

```
bin/hnvim                         opt-in launcher (HERDR_NVIM=1)
lua/herdrctl/init.lua             setup, open/close API, auto-open
lua/herdrctl/config.lua           defaults and merge logic
lua/herdrctl/commands.lua         :Herdr, :HerdrClose
lua/herdrctl/health.lua           :checkhealth herdrctl
lua/herdrctl/ui/workspace.lua     workspace state, async loads, actions
lua/herdrctl/ui/explorer.lua      explorer rendering/rows
lua/herdrctl/ui/tabbar.lua        terminal tab bar rendering/spans
lua/herdrctl/ui/terminal.lua      terminal tabs/buffers/detach
lua/herdrctl/ui/dialog.lua        native floating form dialog
lua/herdrctl/ui/dialogs.lua       machine/project/manager/help dialogs
lua/herdrctl/ui/backend.lua       service facade, callback/error normalization
lua/herdrctl/ui/model.lua         JSON-like record normalizers
examples/lazyvim.lua              LazyVim/lazy.nvim spec example
doc/herdrctl.nvim.txt             Vim help documentation
tests/frontend/**                 headless frontend tests and mocks
```

## Out of scope for this MVP

Dashboard, Inbox UI, GitHub PR tracker/review flows, deployment, merging,
changing Herdr App internals, and remote execution beyond the backend's `hc`
forwarding support are not part of phases 1-3.

## License

Apache-2.0 (see `LICENSE`).
