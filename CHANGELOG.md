# Changelog

What changes for you when you upgrade, release by release. The newest release comes first. Releases after 0.4.0 start their notes on GitHub with their section from this file, above the list of pull requests they contain. On the [releases page](https://github.com/picnichealth/tmux-agent-panes/releases), 0.4.0 and the releases before it have only that list, and releases before 0.3.0 have no section here.

Changes merged since the last release go under "Unreleased". A release renames that heading to its version and date, as [CONTRIBUTING.md](CONTRIBUTING.md#releasing) says.

## Unreleased

## 0.6.3 (2026-12-18)

- No change in what the commands do.
- Releases reach npm in two steps. The release workflow stages each new version on npm, and the version becomes public, and installable with `npm install -g @picnicai/tmux-agent-panes`, only after a maintainer approves it. So a new version can reach npm some time after its GitHub release.

## 0.6.2 (2026-12-17)

- The tool is published to npm as `@picnicai/tmux-agent-panes`. `npm install -g @picnicai/tmux-agent-panes` puts `tmux-agent-panes` and `tmux-agent-panes-daemon` on your `PATH`, in place of a clone. The package holds the command and its `lib/` directory, not the Claude Code plugin, so the plugin is still how the save hook and the timer are set up. The commands themselves don't change.

## 0.6.1 (2026-12-17)

- `restore` with nothing saved now also prints the command to start a session, `To start a session: tmux new-session`, with `-L <name>` when `TMUX_AGENT_PANES_SOCKET` is set. It still exits non-zero. It prints no such line inside tmux, or for `restore --at` with a generation that doesn't exist.

## 0.6.0 (2026-12-16)

- The tool no longer needs `timeout` or `gtimeout`. It sets its own time limits in bash, so on macOS it no longer needs Homebrew's coreutils. The timer starts without them, and still stops a save after 60 seconds and its check of the tmux server after 10. The plugin's hook now always limits its save to 60 seconds, where it used to run the save without a limit when neither command was installed. `doctor`'s two checks that run another program, of a hand-off's version and of the timer's tmux server, are always limited to 10 seconds.
- When a save runs over its limit, the timer's log now says `save didn't finish within 60 seconds and was stopped`, where it said `save failed`.
- `tmux-agent-panes-daemon` now needs the `lib/` directory beside its `bin/` directory, as `tmux-agent-panes` does. A copy of the daemon without it declines to start, and says that `lib/tmux-agent-panes/run-limited.sh` is missing. A plugin update can remove an older version's directory while that version's timer runs. That timer then logs `can't read <path>/run-limited.sh` on each cycle and skips the cycle.

**What can change for a script that calls the tool:**

- `doctor` no longer reports `timer_no_timeout_command`, the problem for a timer that couldn't start without `timeout` or `gtimeout`. `doctor --json` keeps `schema` 1.

## 0.5.2 (2026-12-14)

- No change in what the commands do.
- The tool's code is now split into files under `lib/tmux-agent-panes/`: the bash in `*.sh` files, by area, and the Python in `py/*.py`. `bin/tmux-agent-panes` runs them from the `lib/` directory beside its own `bin/` directory, and finds that directory through a symlink to the script. So a package or an install has to ship `lib/` beside `bin/`, and a copy of `bin/tmux-agent-panes` on its own stops with an error that says `lib/` is missing.

## 0.5.1 (2026-12-10)

**Fixes:**

- `doctor` no longer warns `codex_hook_missing` when a Codex hook's command names its script through `${VAR:-default}`, such as `"${CODEX_HOME:-$HOME/.codex}/hooks/save-panes.sh"`. 0.5.0 didn't expand that form, so it didn't see that the hook runs the script.
- `doctor`'s warning `background_session_no_pane` no longer prints a listed config directory's launch command, which can hold a secret. For a session on such a directory, the warning names the directory and leaves a placeholder where its launch command goes.

## 0.5.0 (2026-12-09)

**What can change for a script that calls the tool:**

- `doctor` reads the Claude Code settings files that a session started in its directory loads. Run from a subdirectory of a checkout, it no longer reads the shared `.claude/settings.json` at the checkout's root, and it reads the local `.claude/settings.local.json` there. It also reads Claude Code's managed settings files, in `/etc/claude-code` on Linux and `/Library/Application Support/ClaudeCode` on macOS, which take precedence over the rest.
- `doctor` counts a save hook only when it runs: a `SessionStart` hook's command, not a status message or a comment that names the tool, and not a Claude Code hook with an `if` field or an Antigravity hook marked `"enabled": false`. A script in Codex's `hooks/` directory counts only when a hook's command runs it by its path, not when the command only mentions the script's name.
- `doctor` reports four new warnings, `save_hook_has_if`, `hooks_managed_only`, `grok_hook_via_cursor` and `grok_hooks_managed_only`. `save_hook_matcher_narrow` now also warns about a matcher that leaves out `resume` or `fork`.
- `doctor --json`'s `timer.count` counts only your own timers.
- `restore` names each session it leaves out because it is already running, by its agent, its name and its id, below the line that counts them. It also says to run `restore` again if one of them was still exiting, and how long that works: within the settle time, `TMUX_AGENT_PANES_RESTORE_SETTLE_MINUTES`, 2 minutes by default, or before the next save when that setting is 0. A restore that finds every session running, and builds no window, now starts the settle time too, so saves leave the snapshot alone for those minutes. After that, `restore --at` with the newest generation from before the restore still has the session.
- `save` writes a snapshot that holds a Claude background session with no pane in a new format, 4. A copy of the tool from before this release refuses to `restore` or `list` such a snapshot, and says to update, as it refuses a format newer than it reads. Its `save` still overwrites the snapshot, in a format it reads, without the background sessions. The generations beside the snapshot keep what 0.5.0 saved. A snapshot without such a session keeps the format it had.
- `doctor` reports a new warning, `background_session_no_pane`, when a live Claude background session has no pane attached to it. The warning counts those sessions, and lists the `claude attach <job>` command that opens each one, up to six. `doctor --json`'s `live_sessions.total` counts these sessions too. Until a save records such a session, `doctor` reports the problem `sessions_not_in_snapshot` for it and exits non-zero. On Linux, when the session's process had no `TMUX` in its environment, 0.4.0 warned with `sessions_outside_tmux` for it instead and exited 0. A server with no agent pane, or only fresh ones, isn't saved, so there the problem stays until a prompted agent pane exists.
- `doctor --json` keeps `schema` 1.

**Fixes:**

- A Claude background session that no pane attaches to, such as a `/fork` whose pane never opened, is saved and restored. tmux lists no pane for it, so `save` recorded nothing for it, and a restore after a reboot didn't bring it back. `save` now records each live one from Claude Code's registry, when it saves the server at all: a server with no agent pane, or only fresh ones, is still skipped. `restore` opens a window for each in a tmux session called `background`. The window attaches to the session while it still runs in the background, and resumes it once it doesn't.
- `restore` resumes a background session whose process has exited and hasn't been reaped. It attached to it before, which fails, because nothing runs the session.
- A session or window name with a backslash keeps its name through a save and a restore. Before, it gained a backslash for each one on every restore: a session's name on tmux 3.2 and later, and a window's on tmux 3.7 and later.
- `restore` doesn't resume a Claude Code, Grok or Antigravity session that runs outside tmux, or on another tmux server. It reads Claude Code's and Grok's registries of running sessions, and which conversations each `agy` process holds a lock file for. A Codex session there is still resumed again. A session whose process has exited and hasn't been reaped is still resumed. On Linux, so is a session whose process lost its terminal because the tmux server it ran in died, when the process exits within 5 seconds of `restore` looking, because `restore` waits that long for it. A process that is still running then, such as an agent started with `nohup`, counts as running. On macOS, `restore` skips the session of a process that is still exiting.
- `doctor` finds a save hook in a Grok project's `.grok/hooks`, in Cursor's `hooks.json`, which Grok reads, and in an Antigravity workspace's `.agents/hooks.json`.
- `doctor` reads Grok's managed files, `managed_config.toml` and `requirements.toml` in `/etc/grok` and in `~/.grok`. A save hook there counts. When `allow_managed_hooks_only` is set in one of them, or in Claude Code's `managed-settings.json`, `doctor` counts only a save hook in `/etc/grok`, because Grok then skips the others. Grok still runs a hook in the `requirements.toml` in `~/.grok` while that file matches the signature that Grok's deployment sent, which `doctor` can't check, so `doctor`'s warning names such a hook.
- `doctor` reads the switches that turn off Grok's reading of Claude Code's and Cursor's hook files, `hooks` under `[compat.claude]` and `[compat.cursor]`, from `config.toml`, and from `managed_config.toml` and `requirements.toml` in `/etc/grok` and `~/.grok`. A later file in Grok's order wins, and `GROK_CLAUDE_HOOKS_ENABLED` or `GROK_CURSOR_HOOKS_ENABLED` wins over every file, as Grok's configuration reference says. `no`, `off` and `disabled` in the variable turn the reading off, as they do for Grok. Before, `doctor` counted a save hook in Claude Code's settings for Grok whatever these switches said.
- `doctor` reads Grok's hooks as Grok does. It reads the files that `~/.grok/hooks-paths` names, which Grok's `/hooks` command adds, and Claude Code's `~/.claude/settings.local.json`, and it doesn't count a save hook that `~/.grok/disabled-hooks` turns off. It reads a project's Grok, Claude Code and Cursor files only at the root of its git checkout, as Grok does, and doesn't count for Grok a save hook in Claude Code's managed settings, or a project's Claude Code settings elsewhere, which Grok doesn't read, or in Claude Code's files after Grok imported your Claude Code settings. It counts only a hook file Grok can parse, so a Grok config file whose group has no inner `hooks` list no longer counts, and a Cursor file in Cursor's own shape doesn't count.
- `doctor` counts a save hook in a plugin that Grok runs: one in `~/.grok/plugins` or `~/.claude/plugins`, one Grok installed, or one Claude Code installed, while Grok's `[plugins]` lists, or Claude Code's `enabledPlugins`, enable it. A hook counts only when Grok can run its command: through a shell, when the command holds a space or a shell character, or else as a path that exists.
- The Claude Code plugin's hook runs `bash "${CLAUDE_PLUGIN_ROOT}/scripts/session-start"`, so Grok, which runs the plugins Claude Code enables, runs it through a shell and saves Grok's sessions too. Grok ran the old command, `"${CLAUDE_PLUGIN_ROOT}"/scripts/session-start`, as a path that kept its quotes, so it didn't run. `doctor` counts the plugin as Grok's save trigger where Grok enables it.
- On macOS, when a live session is missing from the snapshot, `doctor` says it may run in another tmux server.
- `doctor` doesn't count a session as live when its process has exited and hasn't been reaped, or, on Linux, when its process lost its terminal because its tmux server died and exits within 5 seconds of `doctor` looking. It follows the same rule as `restore`.

## 0.4.0 (2026-12-04)

Fixes from a second review of the whole repository, in [#27](https://github.com/picnichealth/tmux-agent-panes/pull/27) and [#28](https://github.com/picnichealth/tmux-agent-panes/pull/28).

**What can change for a script that calls the tool:**

- `save` refuses arguments, and `list` accepts only `--all`. Before, `save` ignored every argument, and `list` ignored the arguments after its first.
- A missing Codex, Grok or Antigravity save trigger is a `doctor` warning instead of a problem, so `doctor` exits 0 where it used to exit non-zero.
- `doctor` reports three new warnings: `hooks_disabled`, `save_hook_matcher_narrow` and `sessions_not_in_snapshot_opted_out`. While the opt-out marker is present, `sessions_not_in_snapshot_opted_out` replaces the problem `sessions_not_in_snapshot`, so `doctor` exits 0 there too.
- `doctor` counts only `SessionStart` hooks as save triggers. A Claude Code `Stop` hook that runs `save`, beside the plugin, no longer raises the problem `duplicate_save_hooks`.
- `TMUX_AGENT_PANES_KEEP_GENERATIONS` must be a whole number of 1 or more.
- `tmux-agent-panes-daemon restart` checks that a timer can start before it stops the running one.
- `doctor --json` keeps `schema` 1.

**Fixes:**

- `restore` keeps a bare `!` out of the line it types into a pane. Before, a pane title or session name could run a command in a pane whose shell is bash 4.0 or older, such as macOS's `/bin/bash`.
- Every Python call runs in isolated mode, so a file such as `json.py` in the directory you run the tool from is no longer imported.
- A grouped tmux session saves each pane once.
- On macOS outside a US-English locale, Claude and Grok sessions are identified again.
- A Codex client's session isn't resumed a second time when the server's files can't be read.
- A wrapper script named `claude` that runs the CLI without `exec` no longer makes `save` record a stale session.
- A directory name that holds a newline can't add a row to `save`'s list of panes.
- The plugin's hook replaces a running timer only when the timer runs an older version. Hooks from 0.3.0 and earlier still replace a newer timer, so restart sessions that run them, or run `/reload-plugins` in each.
- Text that ends in `;` reaches tmux intact, and a session name with a backslash is restored.

**Snapshots:** the format is unchanged. Going back to 0.3.0 still restores what 0.4.0 saved, without 0.4.0's fixes.

## 0.3.0 (2026-12-02)

**New:**

- Claude Code panes on another config directory, which you list, are saved and restored on that directory ([#17](https://github.com/picnichealth/tmux-agent-panes/pull/17)).
- Grok Build panes ([#19](https://github.com/picnichealth/tmux-agent-panes/pull/19)) and Antigravity CLI panes ([#20](https://github.com/picnichealth/tmux-agent-panes/pull/20)) are saved and restored.
- `doctor --json` prints one JSON object, for scripts and monitoring ([#22](https://github.com/picnichealth/tmux-agent-panes/pull/22)).
- A session on a relative config directory that names the default one isn't resumed twice ([#25](https://github.com/picnichealth/tmux-agent-panes/pull/25)).

**Snapshots:** a snapshot that holds a pane on a listed config directory is written in format 2, and one that holds a Grok or Antigravity pane in format 3. A copy of the tool older than 0.3.0 can't restore either format: it refuses the snapshot and says to update. Its `save` still overwrites the snapshot, in format 1, without the Grok and Antigravity panes it doesn't know. The generations beside the snapshot keep what 0.3.0 saved. A snapshot with neither is still in format 1, which every release restores.
