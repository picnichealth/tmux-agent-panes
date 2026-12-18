# tmux-agent-panes: bring your agent panes back after a reboot

This tool is for working with terminal coding agents ([Claude Code](https://code.claude.com/docs/en/overview), [Codex CLI](https://github.com/openai/codex), [Grok Build](https://docs.grok.com/build/overview) or [Antigravity CLI](https://antigravity.google/docs/cli-overview)) run in [tmux](https://github.com/tmux/tmux), such as in a cloud workspace.

**`tmux-agent-panes` snapshots every agent pane in tmux, and puts them back after a reboot or a dead tmux server, with each pane resuming its own session.**

Without it, rebuilding a window of agent panes by hand means splitting each pane, remembering which session belonged where, and finding that session in the `/resume` picker. `tmux-agent-panes` does that for you, with **`tmux-agent-panes restore`**.

## Interface

```
tmux-agent-panes save                # snapshot the whole tmux state (the hook and timer run this, once set up)
tmux-agent-panes list [--all]        # what is saved, and its generations
tmux-agent-panes restore             # put it all back
tmux-agent-panes doctor [--json]     # check that snapshotting is working
```

## Requirements

- bash (3.2 or later, so the macOS system bash works), tmux, and `python3` on `PATH`. On macOS, `python3` comes with the Xcode Command Line Tools, or from Homebrew.
- `ps` and `pgrep`, which most systems have, and which a minimal Linux container gets from procps. Without `pgrep`, `save` finds no agent in a pane and saves nothing, and `doctor` warns.
- Linux or macOS

**Disclaimer:** This package has been mostly tested with Claude Code, and to lesser degrees with Codex, Grok Build and Antigravity.

## Install

Snapshots stay current in two ways: a save hook when a session starts, and a timer that notices panes you close. For Claude Code, the plugin sets up both. Once the command is on your `PATH`, run `tmux-agent-panes doctor` to check the setup.

### Install the Claude Code plugin

In Claude Code, add this repository as a plugin marketplace, then install the plugin from it:

```
/plugin marketplace add picnichealth/tmux-agent-panes
/plugin install tmux-agent-panes@picnicai
```

`picnicai` is the marketplace's name, which [`.claude-plugin/marketplace.json`](.claude-plugin/marketplace.json) sets. On Claude Code 2.1.275 or later, `/plugin install tmux-agent-panes --marketplace picnichealth/tmux-agent-panes` does both in one step. Run `/reload-plugins`, or start a new session, to load it.

The plugin adds a `SessionStart` hook. When a session starts in a tmux pane, the hook runs `save` in the background, and starts the timer if it isn't running. A timer that runs from an older version of the tool, or from a copy whose files are gone, is replaced with one that runs from the plugin. A timer from a copy of the same version or a newer one, such as a clone, is left running, so two installs of one version, one for each config directory, don't take the timer from each other. The hook returns at once and never fails a session start, so a broken save has no symptom, which is what `doctor` is for.

**Updates follow releases.** The marketplace installs the plugin from the latest full release's tag, not from `main`, so unreleased changes and pre-releases never reach an installed plugin. Claude Code fetches a new copy of the plugin only when the version in its manifest changes, and each release changes both the tag and the version. Claude Code doesn't update plugins from this marketplace on its own unless you turn on auto-update for it under `/plugin` > **Marketplaces**. To update by hand, run `claude plugin marketplace update picnicai`, then `claude plugin update tmux-agent-panes@picnicai`, and restart your sessions. The next session start replaces the timer with one from the new version. A session you don't restart, or reload with `/reload-plugins`, keeps running the old version's hook. If that version is 0.3.0 or earlier, the hook replaces the new timer with its own when the session is cleared or compacts, because those versions replace a timer from any other copy.

**Don't also install the hook below in your settings.** Each would save on every session start. `doctor` warns when both are installed.

**To uninstall,** run `/plugin uninstall tmux-agent-panes@picnicai`. The timer keeps running from the plugin's copy. Stop it with `tmux-agent-panes-daemon stop` from the npm package or a clone of this repository, which [Put the command on your PATH](#put-the-command-on-your-path) sets up, because any copy's daemon stops the timer. The plugin copy's own daemon works too: in releases after 0.3.0, `doctor` names its script on the `timer running` line, and `<that script> stop` stops it. A session that was running before you uninstalled may keep the plugin's hook loaded, and start the timer again when it is cleared or compacts. So restart those sessions, or run `/reload-plugins` in each, before you stop the timer. Or create the opt-out marker, `~/.claude/no-tmux-agent-panes`, which stops every save.

### Put the command on your PATH

The plugin doesn't put `tmux-agent-panes` on your shell's `PATH`. Claude Code adds the plugin's `bin/` only to the commands Claude itself runs. To run `restore`, `list` and `doctor` from a shell, as after a reboot, install the package from npm, or clone this repository.

**From npm:**

```bash
npm install -g @picnicai/tmux-agent-panes
```

That puts `tmux-agent-panes` and `tmux-agent-panes-daemon` on your `PATH`, from the latest release. It doesn't install the plugin, so the plugin is still how the save hook and the timer get set up. To update, run the same command again. The package needs no Node.js to run, only to install.

**From a clone,** put its `bin/` on your `PATH`:

```bash
git clone --branch v0.6.3 https://github.com/picnichealth/tmux-agent-panes.git ~/src/tmux-agent-panes
export PATH="$HOME/src/tmux-agent-panes/bin:$PATH"   # add this to your shell profile
```

That checks out the latest release, the one the plugin installs. To update the clone to a later release, run `git -C ~/src/tmux-agent-panes fetch --tags`, then `git -C ~/src/tmux-agent-panes checkout <tag>` with that release's tag. A clone of `main` holds changes that no release has yet. The clone and the plugin can be different versions.

The command runs the files under `lib/` beside its `bin/` directory. So put the clone's `bin/` on your `PATH`, as above, or a symbolic link (`ln -s`) to `bin/tmux-agent-panes`, but not a copy or a hard link of that file on its own.

### After a reboot

**After a reboot, run `tmux-agent-panes restore` from a terminal, outside tmux.** It creates each saved tmux session that doesn't exist yet, and rebuilds its windows and panes. Creating the first session starts the tmux server if none is running. When every pane has come back, `restore` attaches you to the first session it restored. When a pane couldn't be restored, it doesn't attach, and prints the command to attach instead.

**With nothing saved yet, `restore` prints the command to start a session,** `tmux new-session`, and exits non-zero. The command includes `-L <name>` when `TMUX_AGENT_PANES_SOCKET` names a socket. `restore` doesn't print it inside tmux, or with `--at`.

**To attach when tmux is running and restore when it isn't, add a function like this to your shell profile:**

```bash
agents() { if tmux has-session 2>/dev/null; then tmux attach; else tmux-agent-panes restore; fi; }
```

`tmux has-session` succeeds when a tmux server is running with a session, and then `agents` attaches to it. After a reboot no server is running, so `agents` runs `restore`. If something starts tmux for you at login, such as your shell profile or your terminal's settings, a server is already running after a reboot, and your shell is in one of its sessions. There `agents` runs `tmux attach`, which tmux refuses inside a session, and doesn't run `restore`. Run `restore` yourself from that session. It rebuilds the saved sessions on that server without attaching, and you switch to one with `tmux switch-client -t <name>` or tmux's session list. If you set `TMUX_AGENT_PANES_SOCKET`, add `-L <name>` to both `tmux` commands in the function.

### Save when a Claude Code session starts, without the plugin

Instead of the plugin, you can add a `SessionStart` hook to `~/.claude/settings.json` yourself, using the full path to your clone:

```json
{
  "hooks": {
    "SessionStart": [
      {
        "hooks": [
          {
            "type": "command",
            "command": "[ -n \"$TMUX\" ] || exit 0; [ -e \"$HOME/.claude/no-tmux-agent-panes\" ] && exit 0; \"$HOME/src/tmux-agent-panes/bin/tmux-agent-panes\" save >/dev/null 2>&1; exit 0",
            "timeout": 10
          }
        ]
      }
    ]
  }
}
```

Two details of that hook matter:

- **It has no `matcher`.** An omitted matcher fires on every kind of session start, including `/clear`, `/resume` and `/branch` inside a session. Each of those switches the pane to another session id mid-process, so a hook limited to `"startup"` would leave the snapshot pointing at a session the pane no longer runs.
- **It calls the tool and then exits 0**, rather than `exec`-ing it. `save` exits non-zero for ordinary reasons, such as timing out while another save holds the snapshot lock, and the hook should never fail a session start. The cost is that a broken save has no symptom, which is what `doctor` is for.

The hook runs `save` in the foreground, so a save waiting on another save's lock can hold it for up to its timeout.

### Save when a Codex session starts

Codex reads hooks from `~/.codex/hooks.json` (or `$CODEX_HOME/hooks.json`), in the same shape. Use the full path to your clone, as above. Run the save in the background there, because Codex reads a hook's output until the hook's stdout closes:

```json
{
  "hooks": {
    "SessionStart": [
      {
        "hooks": [
          {
            "type": "command",
            "command": "[ -n \"$TMUX\" ] || exit 0; [ -e \"$HOME/.claude/no-tmux-agent-panes\" ] && exit 0; ( \"$HOME/src/tmux-agent-panes/bin/tmux-agent-panes\" save >/dev/null 2>&1 </dev/null & ); exit 0",
            "timeout": 10
          }
        ]
      }
    ]
  }
}
```

Codex runs a hook only after you trust it. To trust the new hook, open `/hooks` in Codex. Until then Codex skips it, and `doctor` can't tell, because it only reads the hook files.

Codex runs hooks in its shared background server, not in your pane, so a hook sees the environment of the client that started that server. If that client was outside tmux, `$TMUX` is empty and the hook does nothing, and the timer records the session instead.

### Save when a Grok session starts

Grok Build reads hooks from each `.json` file in `~/.grok/hooks/` (or `$GROK_HOME/hooks/`), in the same shape, and from each file or directory that `~/.grok/hooks-paths` names, which Grok's `/hooks` command adds. It runs a project's own hooks, in the `.grok/hooks/` at the root of its git checkout, once you trust the project. It also runs the hooks in Claude Code's `~/.claude/settings.json` and `~/.claude/settings.local.json` and in Cursor's `.cursor/hooks.json`, unless you turned that compatibility off in Grok's config or Grok imported your Claude Code settings. Grok reads every one of these files in the shape above, with a `hooks` list in each group and a `type` in each hook, and loads nothing from a file where an event it knows is in another shape. So it doesn't run the hooks in a Cursor file written in Cursor's own shape, whose entries have no inner `hooks` list. Grok's hooks guide says such a file "loads unchanged". Grok's source disagrees, and `doctor` follows the source. So with the hook from [the section above](#save-when-a-claude-code-session-starts-without-the-plugin) in place, Grok needs nothing more. Grok also runs the hooks of the plugins it finds and enables, and its source enables a plugin that Claude Code installed and that `enabledPlugins` in `~/.claude/settings.json` turns on. So the Claude Code plugin's hook saves Grok's sessions too, where Grok enables the plugin. Grok runs a command that holds a space or a shell character through a shell, and any other command as a path, without a shell. The plugin's command, `bash "${CLAUDE_PLUGIN_ROOT}/scripts/session-start"`, holds a space, so Grok runs it through a shell. The plugin's command in 0.4.0 and earlier, `"${CLAUDE_PLUGIN_ROOT}"/scripts/session-start`, holds none, so Grok ran it as a path that kept its quotes, and no file has that path. This rests on a reading of Grok's source, not on a run of Grok. Where `doctor` reports `grok_hook_missing`, put the same hook, with the full path to your clone, in `~/.grok/hooks/tmux-agent-panes.json`.

Grok starts a new session inside the same process on `/new`, and runs the hook again then.

### Save when an Antigravity conversation starts

The Antigravity CLI (`agy`) reads hooks from `~/.gemini/config/hooks.json`, where each hook has a name of its own. It runs a `SessionStart` hook when a conversation starts, which is at the first prompt. It reads the hook's reply from its stdout and waits for the hook, so run the save in the background and print an empty reply. Use the full path to your clone:

```json
{
  "tmux-agent-panes": {
    "SessionStart": [
      {
        "type": "command",
        "command": "[ -n \"$TMUX\" ] && [ ! -e \"$HOME/.claude/no-tmux-agent-panes\" ] && ( \"$HOME/src/tmux-agent-panes/bin/tmux-agent-panes\" save >/dev/null 2>&1 </dev/null & ); echo '{}'",
        "timeout": 10
      }
    ]
  }
}
```

### Start the timer

A session-start hook can't see a pane go away, so on its own it would leave a closed pane in the snapshot until another session started. [`bin/tmux-agent-panes-daemon`](bin/tmux-agent-panes-daemon) re-saves the whole tmux state every 5 minutes. The Claude Code plugin starts it. Without the plugin, start it yourself:

```bash
tmux-agent-panes-daemon start      # also: stop, status, restart
```

Start it from wherever your machine runs things at login, such as a shell profile. With the plugin installed too, the next session start replaces a timer started from your clone when the clone's version is older than the plugin's. A timer from a clone of the same version or a newer one keeps running. One instance runs at a time, guarded by a pidfile at `~/.local/state/tmux-agent-panes/daemon.pid`, or under `$XDG_STATE_HOME` when that is set, and it logs to `daemon.log` beside it. Set `TMUX_AGENT_PANES_SYNC_INTERVAL` to change the interval, in whole seconds.

**If your tmux server runs on a named socket** (`tmux -L <name>`), set `TMUX_AGENT_PANES_SOCKET` to that name. The tool saves one tmux server.

- **Without the variable,** a timer the plugin's hook starts watches the default tmux server. The hook doesn't pass the pane's `TMUX` on, because the timer outlives that pane. A timer you start by hand inside a pane watches that pane's server.
- **The variable takes a socket name,** as `tmux -L` does, not a path. Export it in your shell profile, or wherever else you set the environment you start Claude Code from.
- **A timer started by a session's hook inherits the variable** from the shell that started Claude Code, because the hook passes its environment on to the timer, except `TMUX` and `TMUX_PANE`.
- **After you set the variable, run `tmux-agent-panes-daemon restart` once** from a shell that has it. A running timer keeps the environment it started with, and the hook leaves alone a timer that runs from the same copy of the plugin.
- **Set it only when your agent panes all run in that one server.** Every `tmux-agent-panes` command reads the variable, not only the timer, so a save from a pane on another server would save the named server instead.
- **`doctor`, run in a tmux pane, warns** when the timer watches another server than the one `TMUX_AGENT_PANES_SOCKET` names in your shell. With the variable unset, it warns when the timer's server has no panes while the pane's server has some. It prints the full path of the `tmux-agent-panes-daemon` to restart, which the plugin doesn't put on your `PATH`.

**The timer has to run in the same container as the tmux server.** It reaches tmux through a socket under `/tmp`. A Kubernetes pod gives each container its own `/tmp` while sharing the home volume and the PID namespace, so a daemon started in a sidecar looks alive to `ps` but can never see the server. `start` replaces a daemon it finds in another container, and `status` and `doctor` report the mismatch.

It's a timer rather than a tmux `window-layout-changed` hook, although a hook would fire the moment a pane closes. A save per layout change is triggered by the thing it reacts to, so a burst of window activity would start an unbounded number of concurrent saves, enough to exhaust a container's memory. A timer is one process, at a rate that doesn't depend on what tmux is doing. The cost is that a closed pane is recorded within one interval rather than within seconds.

### Save panes on another Claude config directory

Someone with two Claude accounts on one machine keeps each account in its own config directory, and starts the second one with `CLAUDE_CONFIG_DIR` set. `save` leaves such a pane out unless you list its directory. Put one path on each line of `~/.config/tmux-agent-panes/claude-config-dirs`, or of that file under `$XDG_CONFIG_HOME` when that is set:

```
# the second account
~/.claude-work
```

A path is absolute, or starts with `~/`. `save` then records which config directory each pane runs on, and `restore` types `env CLAUDE_CONFIG_DIR=<directory> claude --resume <id>` into a pane on a listed one. `list` shows the directory beside the pane, and `doctor` names each listed directory.

**If a directory's sessions need more than the variable,** such as a wrapper that also sets a proxy, name a launch command after the path:

```
~/.claude-work=claude-work
```

`restore` then types `claude-work --resume <id>`. It types the command as the line gives it, so an alias or a shell function works, and the command has to select the config directory itself. The path ends at the first `=`, so a directory with an `=` in its name can't be listed.

**The list is a file because every save has to read the same one.** `save` runs from the timer, from a hook and by hand, and a running timer keeps the environment it started with. Saves that disagreed about the list would rewrite each other's snapshot. `TMUX_AGENT_PANES_CLAUDE_CONFIG_DIRS_FILE` names another file, and the same caution applies to it as to the other settings: set it where the timer starts too.

**A session on a listed directory runs the save hook only when that directory has the plugin or the hook.** Each config directory has its own plugins, and `doctor` reads `<directory>/settings.json` as that directory's user settings file. Without either, the timer records the pane within one interval. `doctor` says so for a listed directory that has neither.

### Turn it off

`touch ~/.claude/no-tmux-agent-panes`. The plugin's hook, the hooks above and the timer all check for that file first.

### Settings

Each setting is an environment variable. Set it where the timer starts too, because a running timer keeps the environment it started with.

- `TMUX_AGENT_PANES_SOCKET`: the tmux server to save and restore, by socket name, as [Start the timer](#start-the-timer) describes.
- `TMUX_AGENT_PANES_SYNC_INTERVAL`: the timer's interval, in whole seconds. The default is 300.
- `TMUX_AGENT_PANES_NO_TIMER`: when it is set, the plugin's hook saves, and doesn't start or replace the timer.
- `TMUX_AGENT_PANES_DIR`: where snapshots are kept. The default is `~/.claude/tmux-snapshots`.
- `TMUX_AGENT_PANES_KEEP_GENERATIONS`: how many generations to keep, a whole number of 1 or more. The default is 30.
- `TMUX_AGENT_PANES_RESTORE_SETTLE_MINUTES`: how long saves are skipped after a restore starts each window, in whole minutes. The default is 2.
- `TMUX_AGENT_PANES_CLAUDE_CONFIG_DIRS_FILE`: the list of extra Claude config directories, as [Save panes on another Claude config directory](#save-panes-on-another-claude-config-directory) describes.

`TMUX_AGENT_PANES_CLAUDE_SESSIONS_DIR`, `TMUX_AGENT_PANES_CLAUDE_PROJECTS_DIR`, `TMUX_AGENT_PANES_CLAUDE_MANAGED_DIR`, `TMUX_AGENT_PANES_CODEX_SESSIONS_DIR` and `TMUX_AGENT_PANES_PROC_DIR` point the tool at test fixtures, and are for testing only.

### Upgrading from 0.1.0

Version 0.2.0 renamed everything that still carried the project's earlier name, `tmux-claude-panes`, and it doesn't read the old names:

| 0.1.0 | 0.2.0 |
|---|---|
| `~/.local/share/tmux-claude-panes/` (`daemon.pid`, `daemon.log`) | `~/.local/state/tmux-agent-panes/`, or under `$XDG_STATE_HOME` when that is set |
| `~/.claude/no-tmux-claude-panes` | `~/.claude/no-tmux-agent-panes` |
| `TMUX_CLAUDE_PANES_DIR`, `_SOCKET`, `_SYNC_INTERVAL`, `_NO_TIMER` | `TMUX_AGENT_PANES_DIR`, `_SOCKET`, `_SYNC_INTERVAL`, `_NO_TIMER` |
| `TMUX_CLAUDE_KEEP_GENERATIONS`, `TMUX_CLAUDE_RESTORE_SETTLE_MINUTES` | `TMUX_AGENT_PANES_KEEP_GENERATIONS`, `TMUX_AGENT_PANES_RESTORE_SETTLE_MINUTES` |
| `TMUX_CLAUDE_SESSIONS_DIR`, `TMUX_CLAUDE_PROJECTS_DIR`, `TMUX_CODEX_SESSIONS_DIR` | `TMUX_AGENT_PANES_CLAUDE_SESSIONS_DIR`, `TMUX_AGENT_PANES_CLAUDE_PROJECTS_DIR`, `TMUX_AGENT_PANES_CODEX_SESSIONS_DIR` |

Before upgrading, stop a 0.1.0 timer with 0.1.0's own `tmux-agent-panes-daemon stop`, or remove `~/.local/share/tmux-claude-panes/` once no timer runs from it. 0.2.0 doesn't see a 0.1.0 timer, so it would start a second one beside it. If you use the opt-out marker, rename it. Snapshots stay where they were, in `~/.claude/tmux-snapshots`.

## How it works

**One snapshot describes the whole state:** every tmux session that holds agent panes, its windows, and the panes in them, and each live Claude background session that no pane attaches to, as the bullets below on background sessions say. That is the state of one tmux server, the one `TMUX_AGENT_PANES_SOCKET` names, or else the server of the pane the command runs in, or else the default one. With agent panes on two servers, a save of either one replaces the snapshot of the other. On Linux, `doctor` says so when a live session missing from the snapshot runs in another server. macOS doesn't let it read another process's environment, which names the server, so there it says that a missing session may run in another server. `save` replaces it and `restore` puts it back, so the two are inverses, and a window you closed is absent from the next snapshot. `restore` behaves the same in tmux or out. Outside tmux it attaches afterwards, once every pane has come up. Inside it doesn't, because tmux refuses a nested attach, so you end up with one extra pane, the one you ran it from.

Narrow a restore with `--session <name>` for one session, or `--at <timestamp>` for an older generation.

**A window that several sessions show is recorded once.** The sessions of a group, such as one `tmux new-session -t work` makes for a second view of `work`, show the same windows. `save` records each pane once, under the session the group is named after. When that session is gone, it records the pane under the first session by name that shows it. `restore` brings back that one session, and doesn't rebuild the group.

**A session that is already running is never resumed twice, where `restore` can see it.** `restore` compares by session id, and subtracts the running sessions first, because two `claude --resume` on one id means two processes writing one transcript. It sees every agent session live in a pane of the server it restores into. It also sees every Claude Code and Grok session that a live process holds in its registry, and every Antigravity conversation whose lock file a live `agy` process of yours holds open, wherever that process runs, such as in a plain terminal or another tmux server. A process that has exited and hasn't been reaped doesn't count. On Linux, a process with no terminal whose tmux server is gone looks like it is exiting, because the server took its terminal with it. `restore` waits up to 5 seconds for such processes to exit, and doesn't count the ones that do, so a `restore` right after a crash resumes the sessions of that server's panes. One that is still running after the wait counts as running, such as an agent started with `nohup`. `doctor` follows the same rule when it counts live sessions. macOS doesn't let `restore` read another process's environment, so there it skips the session of a process that is still exiting. For Claude Code that is the registry of the default config directory and of each [listed](#save-panes-on-another-claude-config-directory) one. Codex keeps no list of running sessions, so `restore` resumes a Codex session that runs outside this server's panes again. So does a Claude session outside them on a config directory that isn't listed. A window whose panes are all live is skipped. `restore` names each session it leaves out as running, by its agent, its name and its id, and says to run `restore` again if one of them was still exiting. That works only while the snapshot still holds the session. After a restore, saves leave the snapshot alone for `TMUX_AGENT_PANES_RESTORE_SETTLE_MINUTES`, 2 minutes by default, and `restore` names that time. That includes a restore that finds every session running and builds no window. With the setting at 0, the next save can replace the snapshot at once, and `restore` says to run it again before that save. A save that replaces the snapshot records only what runs in this server, so the session left out is no longer in it. `restore --at` with the newest generation from before the restore still has the session, and `restore` says so. After `restore --at`, it says to run the same `restore --at` again. One restore runs at a time: a second one started while the first is still running says so and exits non-zero, because the first one's agents may not have registered yet.

**A partly-live window gets its missing panes in a new window, not beside the survivors.** This rough edge is deliberate. Two situations look the same: a pane whose agent failed to launch, which you'd want back beside the others, and a pane you closed in the last few minutes before the snapshot caught up, which you don't want back. Nothing tells them apart, so a new window is the option that stays visible and is easy to undo either way.

**How a pane is matched to a session.** `save` walks each pane's process tree, breadth first, to the shallowest process with an agent's name, such as `claude`, `codex`, `grok` or `agy`, so a Claude pane that runs `codex exec` underneath still counts as Claude. A wrapper script named `claude` that runs the CLI as its child, rather than with `exec`, is that shallowest process on Linux, and it has no registry entry of its own. So when the shallowest `claude` has no registry entry, `save` uses the one `claude` below it that has one. When more than one below it has an entry, `save` uses the wrapper's command line.

- For Claude, `save` reads that process's entry in `~/.claude/sessions/<pid>.json`, which holds the session id it is using now. That's why `/clear` doesn't confuse it.
- A `/fork` runs as a background session under the Claude daemon, and its pane runs only `claude attach <job>`, a client with no registry entry of its own. `save` follows the job id to the background session's entry. `restore` attaches to a background session that is still running with `claude attach <job>`, and resumes one that is gone, as after a reboot, with `claude --resume <id>`. Two panes attached to the same background session are saved as that one session. Once it is gone, only the first pane resumes it, and the second opens the `/resume` picker, filtered to the session's name.
- A background session can run with no pane attached to it, for example when the pane a `/fork` should have opened in never opened. tmux lists no pane for it, so `save` reads the registry of the default config directory and of each listed one for it. It records each live background session that no pane of the server attaches to: its session id, its job, its name, the directory it was launched in, and its config directory. An entry counts when it has `"kind": "bg"`, is in the file named after its own pid, and that pid and its start time match a live process that hasn't exited. These sessions don't count toward the skips below, so a save that finds no agent pane, or only fresh ones, still leaves the snapshot alone. `restore` opens a window for each one, named after the session, in a tmux session called `background`, which it creates if it doesn't exist. It runs `claude attach <job>` while the session still runs in the background, and `claude --resume <id>` in the session's directory once it doesn't, with the session's config directory, as for a pane. It leaves out one that runs elsewhere, by the rules below. `restore --session background` restores only these windows and a tmux session of that name, and `--session` with another name leaves them out. `list` shows them, marked `(background)`, and `doctor` names each live one that no pane attaches to, with the `claude attach <job>` command that opens it.
- Each listed config directory has its own registry, at `<directory>/sessions`, and its own transcripts, at `<directory>/projects`. On Linux, `save` reads the process's `CLAUDE_CONFIG_DIR` and looks in that directory's registry. On macOS, where it can't read another process's environment, it looks in the default registry and in each listed one, and the one that holds the entry is the pane's directory. When none holds it, `save` records the pane with no session id, and `doctor` reports the pane. A background session's entry is in the registry of the directory its client runs under, and `restore` attaches to it with the same variable.
- When Claude Code moves a conversation into the background, the pane's own process keeps running as its client. That process's registry entry stops updating, so its session id goes stale, but it gains a `parkedJobId`. `save` follows that job to the live background session the same way, and uses the entry's own session only when no background process for the job is running.
- Codex keeps no session registry. By default the `codex` in a pane is a client of a shared background server, `codex app-server`, which holds every session's rollout transcript open under `~/.codex/sessions/YYYY/MM/DD/`. Nothing links a client to its session, so `save` looks in the `threads` table of `~/.codex/state_*.sqlite` for a session that the server has open, in the pane's directory, with the name Codex shows in the pane's title.
  - If two open sessions share a name and directory, `save` records no id, because resuming the wrong conversation is worse than opening a fresh one.
  - A session Codex hasn't named yet can't be matched until a later save, unless this tool restored it, because then its id is in its command line. That id is ignored once the title no longer shows that session's name, for example after `/new`, and also when the name is ambiguous or `save` can't read Codex's state. For a session with no name, it is ignored while another open session in the same directory has no name either, because `/new` starts one. When `save` ignores the id, `restore` still counts it as running, because a stale id can only stop a resume.
  - A `tui.terminal_title` setting that leaves the session's name out of the title stops the match.
  - With `codex --no-daemon`, the pane's own process runs the session and holds the rollout open, so `save` reads the id from there, and the limits above don't apply. One other limit does: if that process holds the rollouts of more than one session, `save` records no id for the pane and warns, because the pane could be running any of them. `restore` doesn't resume any of those sessions while the process runs. A sub-agent's rollout counts as its parent session's, so a session with sub-agents is still matched.
- The session id comes from the rollout's `session_meta` line, so a Codex session with sub-agents comes back as the parent session. `restore` runs `codex resume <uuid>`, or a bare `codex` when the rollout no longer exists.
- Grok keeps a registry of its running sessions in `~/.grok/active_sessions.json`, with each session's process and start time. `save` reads the entry of the pane's `grok` process, and records no id for a pane with no entry yet. After `/new`, one process has an entry for each of its sessions: the one opened last is the pane's, and `restore` counts every one as running. When the entries can't be put in order, `save` records no id. `restore` runs `grok --resume <uuid>`, or a bare `grok` when the session's files no longer exist.
- Antigravity keeps no registry. An `agy` process holds a lock file open for its conversation, `~/.gemini/antigravity-cli/presence/<id>.lock`, and `save` reads the id from there. A fresh `agy` has no conversation until its first prompt, so its pane is saved with no id and comes back as a fresh `agy`. `save` doesn't take the id from a restored pane's command line, because it goes stale after `/new`. `restore` still counts that id as running while the process holds no lock. A process that holds more than one lock runs sub-agents: its own conversation is the one with no parent, and `restore` counts every one as running. `restore` runs `agy --conversation <uuid>`, or a bare `agy` when the conversation's file no longer exists.

**Which directory a pane comes back in.** The registry says where a session is now, and a session can move, for example into a git worktree with `EnterWorktree`. So `save` records where the session was launched, from the first entry of its transcript. Launch from a main checkout and enter a worktree per session, and the pane comes back in the checkout. Launch inside a worktree, and it comes back there. `save` also records the checkout each directory belongs to, so a pane whose directory has since been deleted opens in that checkout and says so.

One case the rule doesn't reach: a session cleared after it moved starts a fresh transcript whose first entry already names the worktree, so that pane is restored in the worktree.

**Generations.** Every content change except a pane's status also writes a timestamped copy beside the snapshot. They are the undo for a `save` you didn't want: `list --all` prints each one, and `restore --at <timestamp>` rebuilds from one. The newest 30 are kept, or as many as `TMUX_AGENT_PANES_KEEP_GENERATIONS` says. The cap is a count rather than an age on purpose, because an age cutoff deletes old generations when you have few, after time away from the machine.

**Each snapshot records its format version.** A copy of `tmux-agent-panes` that finds a snapshot in a newer format than it reads won't `restore` or `list` it, and says to update. Its `save` still writes, and the generations keep what the newer copy saved. A snapshot that holds a pane on a listed config directory is written in format 2, because a copy that reads only format 1 would bring that pane back on the default config directory. A snapshot that holds a pane of a later agent, such as Grok or Antigravity, is written in format 3, because a copy that reads only format 1 or 2 can start that pane as Claude. A snapshot that holds a [background session with no pane](#how-it-works) is written in format 4, because a copy that reads only formats 1 to 3 would leave that session out of a restore without saying so. A snapshot with none of these is still written in format 1. Since 0.3.0, `restore` skips a pane saved as an agent it doesn't know, with a line that says so. Earlier copies start such a pane as Claude.

**A save just after a restart leaves the snapshot alone.** A save is skipped when every agent pane holds a fresh, empty session, or a session it can't identify yet, and a save that finds no agent panes is ignored. Those are what a reboot looks like before you have restored: a shell plugin or terminal profile starts tmux, and maybe an empty `claude`, and recording that would replace the snapshot you were about to restore from. The trade-off is that the snapshot never shrinks to empty. To clear it on purpose, delete `~/.claude/tmux-snapshots/state.json`. The generations beside it stay.

**`--continue-busy` prompts the sessions that were mid-task.** `save` records each Claude pane's status: `busy`, `idle`, `waiting` or `shell`. `restore --continue-busy` resumes a pane saved as `busy` with a first message that says the machine restarted, and asks the session to check files, git, and anything outside the machine before it redoes a step. It's off by default, because a restart can land in the middle of a tool call, and a session can still repeat a step with effects outside the machine. A save whose only change is a status writes no generation, so `--continue-busy` can't be combined with `--at`.

**Restore builds every pane of a window before it launches any.** It sizes the window to the size it was saved at, splits it once per saved pane, re-tiling before each split, and applies the saved layout. Only then does it type each pane's launch command, so each agent starts at its final size. If tmux still has no room for every pane, `restore` launches the panes it built, prints a `cd … && claude --resume …` line for each one it couldn't, exits non-zero, and doesn't attach.

**Restore tells you when a pane didn't come up.** Each pane is rebuilt by typing its launch command into a fresh shell, so anything in your shell config that intercepts `claude` or `codex` can refuse the launch. `restore` waits a few seconds, then reports how many of each window's panes came up and names the ones with no agent process. It then exits non-zero, and outside tmux it prints the command to attach instead of attaching. A session id with no transcript falls back to the `/resume` picker instead of an error. A pane with no session name either is searched by its pane title, without status tags in front such as `[done] ` or the glyph Claude Code puts before its title, because the picker matches neither. A title that is only those decorations leaves nothing to search for, so that pane starts a fresh `claude`.

**A pane running claude with a private `CLAUDE_CONFIG_DIR` is not snapshotted, on Linux.** A config directory of its own is one way to keep a session isolated from your everyday one, and a restore must not bring that session back as an ordinary `claude`. So a directory counts as private unless it is [listed](#save-panes-on-another-claude-config-directory). Its session still counts as running, so `restore` doesn't resume it a second time. A relative path to a directory other than the default is the exception. For such a pane, `restore` goes only by the session id on the `claude` command line, so a session the pane opened later with `/resume` can be resumed a second time. The check reads the process environment from `/proc`, so it doesn't apply on macOS, where a pane on a directory that isn't listed is snapshotted like any other.

**`restore` uses a saved config directory only while the list names it.** A snapshot is a file anyone can edit, so it only chooses among the directories you listed: the directory and its launch command are read from the list, never from the snapshot. A pane whose directory has left the list is skipped, and `restore` prints the line that starts it by hand. `doctor` reports such a pane.

**Two listed directories can share one `projects` folder through a symlink, but not one `sessions` folder.** With shared transcripts, a session resumed under the other directory keeps its id, and the next `save` records the directory it runs on now. With a shared registry, both directories hold the same entries. On Linux the process environment still says which one a pane runs on. On macOS nothing does, so `save` skips the pane and warns, and `doctor` reports the shared folder.

## When something looks wrong

Run `tmux-agent-panes doctor`. Because the hooks are silent, a broken save has no symptom until a restore comes back empty. `doctor` reports whether the plugin or the hooks are installed, whether the timer is running where it can reach tmux, whether every live agent session appears in the snapshot, how many generations have accumulated, whether a dead save left a lock behind, and whether a different copy of the script earlier on your `PATH` is what your shell runs. A script on your `PATH` that only hands off to an installed release is fine when it runs the same version. Mark such a script with a line that starts with `# tmux-agent-panes-handoff` in its first 20 lines, and `doctor` checks its `--version` instead of warning. `doctor` never runs an unmarked copy.

**Run `doctor` from the directory you start Claude Code in.** It reads the Claude Code settings files that a session started there loads: `~/.claude/settings.json`, that directory's `.claude/settings.json` and `.claude/settings.local.json`, and the `.claude/settings.local.json` at the root of its git checkout, unless that root is your home directory. In a git worktree, that last file is the one at the root of the main checkout. Only Claude Code 2.1.211 and later read that file. `doctor` doesn't check your version, so it reads the file either way. It also reads the managed settings files that an administrator puts in `/etc/claude-code` on Linux or `/Library/Application Support/ClaudeCode` on macOS, `managed-settings.json` and the `*.json` files in `managed-settings.d`, which take precedence over the rest. A save hook there runs for every session, and `disableAllHooks` or `allowManagedHooksOnly` there can keep the other hooks from running. A session started in a subdirectory doesn't read the `.claude/settings.json` at the root of its checkout, so `doctor` doesn't either. For Grok, `doctor` reads the files Grok reads, in the shape Grok's parser accepts: its hooks directory, the files that `~/.grok/hooks-paths` names, Claude Code's `~/.claude/settings.json` and `~/.claude/settings.local.json` and Cursor's `~/.cursor/hooks.json`, and a project's `.grok/hooks`, `.claude` settings files and `.cursor/hooks.json` at the root of its git checkout, and none outside one. It reads only the hooks in Claude Code's files, as Grok does, so `disableAllHooks` and a hook's `if` field there don't change what it counts for Grok. It reads none of Claude Code's files once Grok has imported your Claude Code settings. It reads the plugins Grok finds for you: the directories in `~/.grok/plugins` and `~/.claude/plugins`, the plugins Grok installed, in its `installed-plugins/registry.json`, and those Claude Code installed, in `~/.claude/plugins/installed_plugins.json`. A plugin's hooks count while the `[plugins]` lists in Grok's config, or Claude Code's `enabledPlugins` for a plugin those lists don't name, enable it. A hook counts only when Grok can run its command: through a shell, when the command holds a space or a shell character, or else as a path that exists. A save hook that `~/.grok/disabled-hooks` turns off doesn't count, and neither does a copy of it in another file, because Grok loads one copy of a hook it finds twice. `doctor` also reads the files an organization manages: `managed_config.toml` and `requirements.toml` in `/etc/grok`, whose hooks Grok always runs, and `managed_config.toml` and `requirements.toml` in `~/.grok`. Grok's deployment writes the `requirements.toml` in `~/.grok` and signs it, and Grok runs its hooks whether or not the signature verifies. A save hook in any of these files counts. When one of them or Claude Code's `managed-settings.json` sets `allow_managed_hooks_only`, Grok skips every hook outside `/etc/grok`, except those in the `requirements.toml` in `~/.grok` while that file matches its signature. Grok reads the setting from that file whether or not the signature verifies, and so does `doctor`. `doctor` can't check the signature, so with the setting on it counts only a save hook in `/etc/grok`, and its warning says when the `requirements.toml` in `~/.grok` holds one. It also reads the switches that turn off Grok's reading of Claude Code's and Cursor's hook files, `hooks` under `[compat.claude]` and `[compat.cursor]`, from those files, `config.toml` and the `requirements.toml` in `~/.grok`, in Grok's order: `/etc/grok`'s `managed_config.toml`, then the one in `~/.grok`, then `config.toml`, then the `requirements.toml` in `~/.grok`, then `/etc/grok`'s, a later file winning. `GROK_CLAUDE_HOOKS_ENABLED` or `GROK_CURSOR_HOOKS_ENABLED` in `doctor`'s environment wins over every file.

**What `doctor` doesn't cover.** It reads files, so a save trigger that comes from somewhere else isn't seen, and neither is one that a file names but something else turns off:

- settings given on Claude Code's command line with `--settings`, or left out with `--setting-sources`
- `enabledPlugins` in the settings of a directory added with `--add-dir` or `/add-dir`
- the settings of a directory a session moved to with `/cd`, or of a worktree session started from Claude Code's desktop app
- managed settings that MDM or the claude.ai admin console deliver, rather than a file in the system directory. When either one delivers a policy, Claude Code by default ignores the managed settings files, which `doctor` still reads
- whether you trusted a Codex hook, or a project's Claude Code, Grok or Cursor hooks
- an Antigravity hook in an installed plugin, and Cursor's team and enterprise hooks
- a Grok plugin in a project's `.grok/plugins` or `.claude/plugins`, in a marketplace that `~/.claude/plugins/known_marketplaces.json` names, in `[plugins].paths`, or given with `--plugin-dir`. Grok prefers such a plugin to one of the same name that `doctor` reads, which `doctor` can't see
- Grok's compatibility with Claude Code or Cursor turned on or off by a variable in the environment Grok starts with, when it differs from the one `doctor` runs in
- whether the `requirements.toml` in `~/.grok` matches the signature that Grok's deployment sent. Under `allow_managed_hooks_only`, Grok runs that file's hooks only while it does, so `doctor` doesn't count a save hook there then
- the policy that macOS device management can deliver to Grok, and a compatibility setting that Grok's deployment sends, which decides when no file or variable sets it
- a patch to Grok's configuration that sets a compatibility switch, from a file's `[[version_overrides]]` or `[[campaigns]]` tables, from `GROK_CAMPAIGNS_OVERRIDE`, or from Grok's deployment

Snapshots live in `~/.claude/tmux-snapshots/`, with mode 0600, because they record session ids, directories and conversation titles. They are machine-local on purpose: a session id only resolves against that machine's transcripts.

The tool depends on Claude Code, Codex, Grok and Antigravity internals that are not a public contract: the `~/.claude/sessions/<pid>.json` registry, the `~/.claude/projects/*/<uuid>.jsonl` transcript layout, the Codex rollout files, server and state database, Grok's `active_sessions.json` registry and session files, and Antigravity's lock files, conversation files and summaries database. A release of any of them can change them. `doctor` reporting that no live session appears in the snapshot, that a live Codex, Grok or Antigravity pane or a pane attached to a background session has no session id, or that a Claude pane's config directory can't be told, is what that breakage looks like from outside.

### `doctor --json`, for scripts and monitoring

`tmux-agent-panes doctor --json` runs the same checks and prints one JSON object on stdout, and nothing else. It exits 0 when there are no problems and non-zero otherwise, as plain `doctor` does. For example:

```json
{"schema": 1, "version": "0.6.3", "ok": false,
 "problems": [{"code": "leftover_locks", "message": "leftover lock directories older than 60s: 1 — a save died holding one, and the next save reclaims it\nstate.lock (age 412s)"}],
 "warnings": [{"code": "no_save_hook", "message": "no SessionStart hook found — a save then depends on the timer, or on you running `save` yourself"}],
 "opted_out": false,
 "tmux": {"server_running": true},
 "timer": {"running": true, "count": 1, "reachable": true, "pid": 4242, "script": "/home/me/src/tmux-agent-panes/bin/tmux-agent-panes-daemon", "socket": "/tmp/tmux-1000/default"},
 "hooks": {"claude": [], "codex": false, "grok": false, "antigravity": false},
 "snapshot": {"exists": true, "format": 1, "age_seconds": 95, "generations": 12, "sessions": 2, "windows": 5, "panes": 9},
 "live_sessions": {"total": 9, "missing_from_snapshot": 0},
 "locks": {"leftover": 1}}
```

- **`schema`** is 1. It changes only when a field is renamed or removed, or changes meaning, so a reader can check it without parsing versions. **`version`** is the tool's version.
- **`ok`** is true when `problems` is empty.
- **`problems`** and **`warnings`** are lists of `{"code", "message"}`. A problem is what plain `doctor` prints as `WARN`, and makes the exit status non-zero. The exceptions are `snapshot_missing` and `lock_scan_failed`: plain `doctor` prints them as `WARN`, but they don't count toward the exit status, so `--json` reports them as warnings. A warning is a state worth knowing about that isn't a problem. Codes are stable, so a monitor can match on them. Messages are for people, and can change.
- **`opted_out`** is true when `~/.claude/no-tmux-agent-panes` exists.
- **`tmux.server_running`** is whether doctor reaches a tmux server: the one `TMUX_AGENT_PANES_SOCKET` names, else the one `TMUX` names, else the default one.
- **`timer`:**
  - `running` is whether the timer in the pidfile is running, wherever it runs. `pid` and `script` are its process id and the script it runs, and `socket` is the path of the tmux socket it recorded watching. Each is null when it doesn't apply.
  - `count` is how many of your timers are running in this PID namespace, from any copy of the tool, or null when doctor couldn't list processes. Another user's timer isn't counted. More than 1 usually means a timer that another copy started is still running beside this one. Plain `doctor` says so too.
  - `reachable` is false when the timer can't reach the tmux server it should: it runs in another container, or it watches another server than doctor's. It is true when doctor checked and the timer reaches it, and null when the timer isn't running or doctor couldn't check. doctor compares the two servers only when it runs inside a tmux pane. With `TMUX_AGENT_PANES_SOCKET` unset, a timer that watches another server that has panes is not a problem, because that server may be the one you mean, so `ok` can be true while `reachable` is false.
- **`hooks.claude`** lists Claude Code's save triggers: `"plugin"`, `"settings"` for a `SessionStart` hook in a settings file, or both, which saves twice. It is empty when `disableAllHooks` or `allowManagedHooksOnly` keeps every save hook from running. **`hooks.codex`**, **`hooks.grok`** and **`hooks.antigravity`** are whether a save trigger runs for that CLI's sessions, and are false on a machine without the CLI. For Grok that is its own trigger, a plugin's, a project's, or, failing those, the hook in Cursor's or Claude Code's files, which `grok_hook_via_cursor` and `grok_hook_via_claude` report. A project's trigger counts though Grok runs it only once you trust the project. Grok's hooks guide says it skips a project's hooks, in its `.grok/hooks`, its `.claude` settings files and its `.cursor/hooks.json`, until you trust the folder with `/hooks-trust` or `--trust`. `doctor` doesn't read that trust, as it doesn't read whether you trusted a Codex hook. Under `allow_managed_hooks_only` it is false for a trigger in the `requirements.toml` in `~/.grok`, whose signature `doctor` can't check. For Codex it is whether the trigger is in Codex's files, because `doctor` can't see whether you trusted it.
- **`snapshot`** is null when the snapshot check itself failed. Otherwise `exists` is whether `state.json` exists. `format` is its format version, and `age_seconds` is the time since it was saved. Both are null when it doesn't exist, and `format` is null when it can't be read. `generations`, `sessions`, `windows` and `panes` are counts.
- **`live_sessions`** is null when no tmux server is running, or when the snapshot check failed. `total` is the agent sessions identified in tmux panes, and the live Claude background sessions that no pane attaches to, which `save` records too. `missing_from_snapshot` is how many of them no snapshot holds, or null before the snapshot directory exists.
- **`locks.leftover`** is the number of lock directories that a save left behind, or null when doctor couldn't list them. A lock counts only once it is older than 60 seconds, the age at which the next save reclaims it, because a younger one belongs to a save in progress.

Without `python3`, the tool exits with an error before `doctor` runs, so `--json` prints nothing, and `python3_missing` never appears in its output.

The problem codes:

| Code | Problem |
|---|---|
| `python3_missing` | `python3` isn't on `PATH` |
| `tmux_missing` | `tmux` isn't on `PATH` |
| `pgrep_missing` | `pgrep` isn't on `PATH`, so `save` finds no agent |
| `path_shadowed` | another copy of the tool, whose script or `lib/` files differ, comes first on `PATH` |
| `path_handoff_version` | a hand-off script on `PATH` runs another version |
| `settings_unreadable` | a Claude Code settings file isn't valid JSON |
| `plugin_not_installed` | the plugin is enabled in settings but not installed |
| `duplicate_save_hooks` | both the plugin and a settings hook are installed, so each session start saves twice |
| `config_dirs_line_invalid` | a line of the config directories list holds a control character or isn't an absolute path, so it is ignored |
| `claude_config_dir_inherited` | panes start with `CLAUDE_CONFIG_DIR` set, so a pane saved on the default config directory comes back on another |
| `config_dir_missing` | a listed config directory doesn't exist |
| `config_dir_settings_unreadable` | a listed config directory's `settings.json` isn't valid JSON |
| `config_dirs_share_sessions` | on macOS, two config directories share one sessions folder, so save skips their panes |
| `timer_other_container` | the timer runs in another container, where it can't reach tmux |
| `timer_script_deleted` | the timer runs from a script that no longer exists |
| `timer_other_server` | the timer watches another tmux server |
| `timer_bad_interval` | the timer isn't running, and the plugin can't start it with this `TMUX_AGENT_PANES_SYNC_INTERVAL` |
| `snapshot_unreadable` | the snapshot can't be read |
| `snapshot_newer_format` | a newer copy of the tool wrote the snapshot, so `restore` and `list` refuse it |
| `sessions_not_in_snapshot` | a live session in a tmux pane is in no snapshot |
| `codex_pane_unidentified` | a live Codex pane has no session id |
| `attach_pane_unidentified` | a live pane attached to a background session has no session id |
| `claude_pane_unknown_config` | a live Claude pane is on a config directory that can't be told, so a save records it with no session id |
| `grok_pane_unidentified` | a live Grok pane has no session id |
| `antigravity_pane_unidentified` | a live Antigravity pane has no session id |
| `snapshot_unlisted_config_dir` | a saved pane is on a config directory that is no longer listed, so restore skips it |
| `snapshot_check_failed` | the snapshot check itself failed |
| `leftover_locks` | a lock directory is older than 60 seconds, so a save died holding it |

The warning codes:

| Code | Warning |
|---|---|
| `not_on_path` | `tmux-agent-panes` isn't on `PATH` |
| `path_identical_copy` | `PATH` finds an identical copy of the script and its `lib/` files |
| `plugin_disabled` | the plugin is installed but disabled in settings |
| `plugin_other_project` | the plugin is installed only for another project |
| `no_save_hook` | no Claude Code save trigger is installed |
| `hooks_disabled` | `disableAllHooks` in a Claude Code settings file turns off the save hook in settings files and the plugin's. In a managed settings file it turns off every hook. Elsewhere it leaves a managed save hook, and the plugin when managed settings enable it |
| `save_hook_matcher_narrow` | the save hooks in the Claude Code settings files a session loads all have matchers that leave out the same one of `clear`, `compact`, `resume` and `fork`, and the plugin's hook isn't running, so no save runs on that kind of session start |
| `hooks_managed_only` | `allowManagedHooksOnly` in Claude Code's managed settings keeps the save hook in another settings file, or the plugin's, from running |
| `save_hook_has_if` | a Claude Code save hook has an `if` field, which Claude Code evaluates only on tool events, so on `SessionStart` the hook doesn't run |
| `config_dirs_line_unneeded` | a line of the config directories list names the default directory or repeats another, so it is ignored |
| `config_dir_no_save_hook` | a listed config directory has no save hook or plugin, so its panes are saved only by the timer |
| `config_dirs_share_sessions_told_apart` | on Linux, two config directories share one sessions folder, and a pane's environment tells which one it runs under |
| `codex_hook_missing` | Codex is installed without the save hook |
| `grok_hook_missing` | Grok is installed with no save trigger, of its own or in Claude Code's or Cursor's files |
| `antigravity_hook_missing` | Antigravity is installed without the save hook |
| `grok_hook_via_claude` | Grok has no save trigger of its own, and runs the one in Claude Code's settings, because its Claude compatibility isn't off |
| `grok_hook_via_cursor` | Grok has no save trigger of its own, and runs the one in Cursor's `hooks.json`, because its Cursor compatibility isn't off |
| `grok_hooks_managed_only` | `allow_managed_hooks_only` makes Grok run only the hooks in the files your organization enforces, and none in `/etc/grok` is a save trigger. A save trigger in the `requirements.toml` in `~/.grok` runs only while that file matches its signature, which `doctor` can't check, and the message says so |
| `timer_not_running` | the timer isn't running |
| `opted_out` | the opt-out marker exists |
| `no_snapshot_dir` | nothing has been saved yet |
| `snapshot_missing` | the snapshot directory has no snapshot |
| `legacy_snapshots` | per-window snapshots from an old version are left over |
| `sessions_outside_tmux` | live Claude sessions run outside tmux, where nothing saves them |
| `sessions_not_in_snapshot_opted_out` | a live session in a tmux pane is in no snapshot while the opt-out marker exists, which turns saving off on purpose |
| `background_session_no_pane` | a live Claude background session has no pane attached to it. `save` records it, and `restore` opens it in the tmux session `background`. The message gives the `claude attach <job>` command that opens it now. For a session on a listed config directory with a launch command, it names the directory and leaves a placeholder where that launch command goes |
| `lock_scan_failed` | doctor couldn't list the snapshot directory's lock directories, so whether a save left one behind is unknown |

## Testing

The suite uses [bats-core](https://github.com/bats-core/bats-core) 1.14 or later, and `git`. Four tests also need `script`, and skip themselves without it. One test packs and installs the npm package into a directory of its own, and skips itself without `npm`.

```bash
bats test/                 # the whole suite
bats --filter restore test/
test/run-in-docker         # the same, inside an Ubuntu 24.04 container
UBUNTU_VERSION=26.04 test/run-in-docker   # inside Ubuntu 26.04
TMUX_VERSION=3.8 test/run-in-docker       # with tmux 3.8, built from its release
```

The suite runs in GitHub Actions in five jobs: on macOS under Homebrew's bash 5, on macOS under the system bash 3.2, on Ubuntu 24.04, on Ubuntu 26.04, and on Ubuntu 24.04 with tmux 3.8 in the container that `test/run-in-docker` builds. [`test/run-in-docker`](test/run-in-docker) runs the release you name, Ubuntu 24.04 by default, with that release's tmux unless you set `TMUX_VERSION`. Run it on both 24.04 and 26.04 when a change touches a lock or a stand-in, because 26.04's coreutils are the Rust rewrite: its `mkdir` can report success to two copies racing to create one directory, and a copy of `sleep` or `tail` under another name doesn't run.

**Each test isolates itself, so the suite is safe to run on your own machine.** Before anything runs, a test unsets `TMUX`, points `HOME` and `TMUX_TMPDIR` at fresh directories, gives the tool its own tmux socket name, and unsets `BASH_ENV`, which could otherwise load a `claude` shell function into a pane. It unsets git's own variables, such as `GIT_DIR`, which git sets for a hook it runs, so that a test's `git init` can't change your repository when a git hook runs the suite. It also moves to a fresh directory, because `doctor` reads the Claude Code settings of the directory it runs in. It cuts `PATH` down to the stand-ins, links to the commands the suite runs that can live outside the system directories, such as `tmux` and `python3`, and the system directories. It links each command rather than adding its directory, so another copy of the tool on your `PATH` isn't seen, even one beside `tmux` in Homebrew's `bin`, unless it's in a system directory. It then refuses to continue unless a bare `tmux` command reaches no server, and unless `claude`, `codex`, `grok` and `agy` resolve to the test stand-ins. Every file the tool keeps is under `HOME`, so the snapshots, registry, transcripts, rollouts and timer a test uses are its own. The suite also records the sessions on the tmux server that a bare `tmux` command reaches from where you start it, which is the one `TMUX` names inside tmux and the default server outside it, and fails if they differ at the end. It doesn't check servers on other sockets.

**No test runs the real Claude Code, Codex, Grok or Antigravity CLI.** [`test/stubs/claude`](test/stubs/claude), [`test/stubs/codex`](test/stubs/codex), [`test/stubs/grok`](test/stubs/grok) and [`test/stubs/agy`](test/stubs/agy) stand in for them. The `claude` stub registers itself in `~/.claude/sessions/<pid>.json`, or under `CLAUDE_CONFIG_DIR` when that is set, and then becomes a process named `claude`, as a resumed session does. The `codex` stub holds its session's rollout file open, or, as a client, nothing, with a test helper standing in for the server. The `grok` stub adds itself to `~/.grok/active_sessions.json` and keeps its session's files under `~/.grok/sessions/`. The `agy` stub holds its conversation's lock file open. Each stub logs what it was asked to run, which is how the tests see what `restore` typed.

**What the suite doesn't cover** is the real CLIs' behavior. The stubs encode what each CLI does, as far as it is known, so a release that changes any of the following can break the tool while every test still passes:

- the fields in Claude Code's session registry, and when it writes them
- where transcripts and rollouts are written, and what their first lines contain
- that Codex's server holds its open sessions' rollouts, records its process in `~/.codex/app-server-daemon/daemon.pid`, keeps the name shown in the pane title in the `threads` table, and records sub-agents in the `thread_spawn_edges` table
- what Codex puts in a pane's title: `<name> | <project>`, with a spinner or `Action Required` in front of it, and a name over 48 characters cut short
- that `claude --resume <id>`, `claude --resume <name>`, `codex resume <id>`, `grok --resume <id>` and `agy --conversation <id>` bring back the conversation
- that an `agy` process holds `~/.gemini/antigravity-cli/presence/<id>.lock` open for its conversation, from the first prompt, and for a resumed conversation from the start
- that Antigravity keeps a conversation in `~/.gemini/antigravity-cli/conversations/<id>.db`, with one row in its `steps` table for each message, and records each conversation's `title`, `workspace_uris` and `parent_conversation_id` in the `conversation_summaries` table of `conversation_summaries.db`
- that Grok lists each running session in `~/.grok/active_sessions.json` with its `session_id`, `pid`, `pid_start` and `opened_at`, where `pid_start` on Linux is the start time in `/proc/<pid>/stat` and `opened_at` is a UTC timestamp, that `/new` adds an entry and keeps the earlier one, and that Grok removes an entry when its process exits
- that Grok keeps a session's files in `~/.grok/sessions/<URL-encoded directory>/<id>/`, with the launch directory under `info` in `summary.json`, and that `next_trace_turn` there is above 0, or `chat_history.jsonl` beside it has a line with the `assistant` role, once the session received a prompt
- that a `/fork` pane runs `claude attach <job>`, with the job on its command line, and that `claude attach <job>` reattaches to a background session that is still running
- that a background session's registry entry has `"kind": "bg"` and a `jobId`, is in the file named after its own pid, and stays there while its process runs, with or without a pane attached
- what Claude Code puts in front of a pane title: ✳, or a braille spinner frame while it works
- what a fresh, never-prompted session leaves on disk
- that a session started with `CLAUDE_CONFIG_DIR` set keeps its registry entry, its transcripts and its background sessions under that directory, and that `claude attach <job>` finds a background session only with the same variable
- that a config directory keeps its user settings in `<directory>/settings.json` and its plugin install record in `<directory>/plugins/installed_plugins.json`, which is where `doctor` looks for a listed directory's hook and plugin
- which settings files a Claude Code session loads: `.claude/settings.json` only from the directory it starts in, and `.claude/settings.local.json` from that directory and from the root of its git checkout, or of the main checkout in a worktree
- that a project install of the plugin in a main checkout also loads in its worktrees
- where Claude Code keeps its managed settings files, and that `disableAllHooks` and `allowManagedHooksOnly` there leave the hooks that `doctor` expects
- where Grok keeps the files an organization manages, `/etc/grok`, and `managed_config.toml` and `requirements.toml` in `~/.grok`, that it always runs the hooks in `/etc/grok`, that it runs the hooks in the `requirements.toml` in `~/.grok` whether or not that file's signature verifies, that `allow_managed_hooks_only` in any of them or in Claude Code's `managed-settings.json` makes it skip every other hook except those in that `requirements.toml` while its signature verifies, that it reads `allow_managed_hooks_only` from that file whether or not the signature verifies, and which of those files Grok names when several set it
- that a Claude Code hook with an `if` field doesn't run on `SessionStart`
- which hook files Grok reads, in which order, and in what shape: its hooks directory, the paths in `~/.grok/hooks-paths`, Claude Code's `settings.json` and `settings.local.json`, Cursor's `hooks.json`, and a project's files at the root of its git checkout, until `imported` under `[claude_compat]` in its `config.toml` says it imported Claude Code's settings
- where Grok finds plugins, where Grok and Claude Code record the plugins they installed, how Grok's `[plugins]` lists and Claude Code's `enabledPlugins` enable one, and where a plugin keeps its manifest and hooks
- how Grok names a hook in `~/.grok/disabled-hooks`, by its source, its file's name, the event, and the positions of its group and of the hook, and that it keeps one copy of a hook it finds in several files
- that Grok reads Claude Code's and Cursor's hook files unless its compatibility settings turn that off, the order in which its files and variables decide those settings, and that Antigravity reads a workspace's `.agents/hooks.json` and skips a hook marked `"enabled": false`
- for the plugin, Claude Code's install record in `~/.claude/plugins/installed_plugins.json`, how `enabledPlugins` in user, project and local settings combine, that an update moves the plugin to a new directory and deletes the old one later, that a marketplace's `url` source with a `ref` installs the plugin from that tag, that Claude Code runs the plugin's hook with `CLAUDE_PLUGIN_ROOT` and the pane's `TMUX` set, and that the processes the hook leaves in the background keep running after it exits

The Grok and Antigravity stubs mark some of what they do as a guess, because no run of the real CLI showed it, in a section of each that starts "Some of this is a guess". The guesses are how each CLI fails to resume a session whose files are gone, when Grok adds its registry entry, what Grok records as a process's start time on macOS, and how `agy` opens its lock file.

`doctor` reporting that a live session appears in no snapshot, that a live Codex, Grok or Antigravity pane or a pane attached to a background session has no session id, or that a Claude pane's config directory can't be told, is the usual sign that one of these changed.

**After you upgrade Claude Code or Codex, run [`test/manual-check`](test/manual-check).** It starts a real `claude` session, and a real `codex` session if Codex is installed, in a tmux server of its own, and gives each a one-line prompt. It then saves, kills that server, restores into a new one, and checks that each restored pane shows its conversation again. Your own tmux server and snapshots aren't touched, with one exception: if you installed the Codex hook and Codex's shared server started inside tmux, the hook runs in that server, so it saves your own tmux server to your own snapshots, as it does for any Codex session. The sessions are real, though: they use your logins, each costs one short exchange with the model, and they appear in `claude --resume` and `codex resume` afterwards. If a CLI asks something before it starts, such as whether to trust the folder, the script attaches you to the session to answer it. The timer isn't part of the check. The check sets `TMUX_AGENT_PANES_NO_TIMER` in its server, so the Claude Code plugin's hook, if you installed it, saves to the check's snapshots and leaves your timer alone. The check starts no other agent, so no scripted check runs Grok or Antigravity.

Fourteen tests are Linux-only: twelve because what they check reads `/proc`, one because macOS's `ps` joins a command line's arguments with spaces, and one because macOS names a script's process after its interpreter. One test runs only on macOS.

## Maintenance

Maintained by PicnicAI engineers for their own use. Issues and pull requests are welcome, with no promised response time.

## License

[MIT](LICENSE)
