# shellcheck shell=bash
# Shared setup for the test suite. Load it from each test file with
# `load helpers`, and call `isolate` from `setup`.

REPO="$(cd "$BATS_TEST_DIRNAME/.." && pwd)"
TOOL="$REPO/bin/tmux-agent-panes"
# The files bin/tmux-agent-panes sources, and the Python they run. The test
# files read it.
# shellcheck disable=SC2034
TOOL_LIB="$REPO/lib/tmux-agent-panes"
DAEMON="$REPO/bin/tmux-agent-panes-daemon"
SOCK=tap-test
# The tool's run_limited, which tap and the helpers below use to limit how
# long a command runs.
# shellcheck source=lib/tmux-agent-panes/run-limited.sh
. "$TOOL_LIB/run-limited.sh"

# Give the test its own HOME and tmux socket directory, so nothing it does can
# reach the user's tmux server, snapshots, Claude Code sessions or timer.
#
# Unsetting TMUX matters most. Inside a tmux pane, $TMUX names the user's
# server, and a bare `tmux` command follows it whatever TMUX_TMPDIR says.
isolate() {
  unset TMUX TMUX_PANE
  # cleanup acts on both, so neither may come from the developer's shell.
  unset STANDIN TAP_TMUX_TMPDIR
  # BASH_ENV names a file every non-interactive bash sources, and a pane's
  # `bash -c "claude …"` is one. A user's rc file there can define a `claude`
  # function that would run instead of the stub.
  unset BASH_ENV ENV
  # An exported prompt can set the pane title from every pane's shell, which
  # some tests read.
  unset PS1 PROMPT_COMMAND
  unset -f claude codex grok agy 2>/dev/null || true
  # Every one of the tool's own settings, matched by prefix, so neither a
  # developer's settings nor one added to the tool later changes what a test sees.
  local var
  for var in $(compgen -v | grep -E '^TMUX_AGENT_PANES_'); do unset "$var"; done
  # git's own variables, such as GIT_DIR, which git exports to a hook it runs,
  # so a pre-push hook that runs the suite has them. With GIT_DIR naming a
  # linked worktree's git directory, a test's `git init` re-initializes that
  # repository rather than making a new one, and writes core.bare = true into
  # the main checkout's config.
  for var in $(compgen -v | grep -E '^GIT_'); do unset "$var"; done
  # The plugin hook's root, and where doctor finds Claude Code's plugin record.
  unset CODEX_HOME GROK_HOME CLAUDE_CONFIG_DIR CLAUDE_PLUGIN_ROOT CLAUDE_CODE_PLUGIN_CACHE_DIR
  # Grok's switches for reading Claude Code's and Cursor's hooks, which doctor
  # reads from its own environment. A test that sets one sets it in front of
  # its own call.
  unset GROK_CLAUDE_HOOKS_ENABLED GROK_CURSOR_HOOKS_ENABLED
  # The config directory the fixture helpers below write to, which a test sets
  # in front of a single call.
  unset CLAUDE_DIR
  export HOME="$BATS_TEST_TMPDIR/home"
  export XDG_CONFIG_HOME="$HOME/.config"
  # The timer's pidfile and log live under XDG_STATE_HOME, so it is set inside
  # the test's HOME rather than left to whatever the developer has.
  export XDG_STATE_HOME="$HOME/.local/state"
  # A short path of its own: a unix socket path is limited to about 100
  # characters, and BATS_TEST_TMPDIR on macOS is long.
  TMUX_TMPDIR="$(mktemp -d /tmp/tapt.XXXXXX)" || return 1
  export TMUX_TMPDIR
  # What cleanup removes, recorded only once the directory is this test's own.
  TAP_TMUX_TMPDIR="$TMUX_TMPDIR"
  export TMUX_AGENT_PANES_SOCKET="$SOCK"
  # Claude Code's managed settings live in a system directory, which a
  # developer's machine can have. doctor reads them from an empty one.
  export TMUX_AGENT_PANES_CLAUDE_MANAGED_DIR="$BATS_TEST_TMPDIR/managed"
  # The same for Grok's managed files in /etc/grok.
  export TMUX_AGENT_PANES_GROK_SYSTEM_DIR="$BATS_TEST_TMPDIR/grok-system"
  export SHELL=/bin/bash
  export TAP_TEST=1
  # PATH is cut down to the stubs, a directory of links to the commands the
  # suite runs that can live outside the system directories, and the system
  # directories. A developer's PATH can hold another copy of tmux-agent-panes,
  # which doctor would report on. Each command is linked, rather than its
  # directory added, because that copy can sit beside one of them, as in
  # Homebrew's bin or ~/.local/bin. A link points at the first match on PATH,
  # and the links come before the system directories, because CI picks the
  # bash a run uses by putting it first, and the scripts find it through
  # `#!/usr/bin/env bash`.
  local cmd found tools="$BATS_TEST_TMPDIR/path-tools"
  mkdir -p "$tools"
  for cmd in bash tmux python3 git script; do
    found="$(type -P "$cmd" 2>/dev/null)" || continue
    case "$found" in /*) ln -s "$found" "$tools/$cmd" ;; esac
  done
  export PATH="$REPO/test/stubs:$tools:/usr/bin:/bin:/usr/sbin:/sbin"
  # doctor reads the settings of the directory it runs in and of its git
  # checkout, so a test doesn't run in the checkout bats was started from.
  mkdir -p "$BATS_TEST_TMPDIR/cwd"
  cd "$BATS_TEST_TMPDIR/cwd" || return 1

  mkdir -p "$HOME/.claude/sessions" "$HOME/.claude/projects/-fixture" "$HOME/.stub/sleepers"
  # Panes run a shell that reads no rc file, so nothing reorders PATH ahead of
  # the stubs. default-shell is set too, because it runs every command a test
  # gives a pane, and a system tmux config could otherwise pick a shell that
  # reads startup files. Any tmux server started under this HOME reads this
  # config, including one that `restore` starts.
  printf 'set -g default-shell /bin/bash\nset -g default-command "bash --norc --noprofile"\n' > "$HOME/.tmux.conf"
  # A process named `claude` or `codex` has to be a binary with that file
  # name, because a script's process name is its interpreter's. The sleepers
  # are copies of bash that run $HOME/.stub/sleep-for, not copies of sleep. On
  # Ubuntu 26.04 sleep is one program for all of coreutils, which reads the
  # name it runs under to decide what to be, so a copy named claude exits.
  cp /bin/bash "$HOME/.stub/sleepers/claude"
  cp /bin/bash "$HOME/.stub/sleepers/codex"
  cp /bin/bash "$HOME/.stub/sleepers/grok"
  cp /bin/bash "$HOME/.stub/sleepers/agy"
  printf '%s\n' 'i=0' 'while [ "$i" -lt "$1" ]; do sleep 1; i=$((i + 1)); done' \
    > "$HOME/.stub/sleep-for"
  mkdir -p "$HOME/.stub/sleepers/bash"
  cp /bin/bash "$HOME/.stub/sleepers/bash/codex"
  cp /bin/bash "$HOME/.stub/sleepers/bash/claude"
  : > "$HOME/stub-launches.log"
  : > "$HOME/stub-config-dirs.log"

  # Refuse to go on unless the isolation holds.
  if tmux list-sessions >/dev/null 2>&1; then
    echo "isolation failed: a bare tmux command reached a server" >&2
    return 1
  fi
  if [ "$(type -t claude)" != file ] || [ "$(command -v claude)" != "$REPO/test/stubs/claude" ]; then
    echo "isolation failed: claude resolves to $(command -v claude)" >&2; return 1
  fi
  if [ "$(type -t codex)" != file ] || [ "$(command -v codex)" != "$REPO/test/stubs/codex" ]; then
    echo "isolation failed: codex resolves to $(command -v codex)" >&2; return 1
  fi
  if [ "$(type -t grok)" != file ] || [ "$(command -v grok)" != "$REPO/test/stubs/grok" ]; then
    echo "isolation failed: grok resolves to $(command -v grok)" >&2; return 1
  fi
  if [ "$(type -t agy)" != file ] || [ "$(command -v agy)" != "$REPO/test/stubs/agy" ]; then
    echo "isolation failed: agy resolves to $(command -v agy)" >&2; return 1
  fi
}

# A process's command line followed by its environment. macOS spells the
# environment option -E; its -e selects every process instead.
command_and_env() {
  if [ "$(uname)" = Darwin ]; then
    ps -E -ww -p "$1" -o command= 2>/dev/null
  else
    ps eww -p "$1" -o command= 2>/dev/null
  fi
}

# Every timer started by this test, found by the HOME in its environment rather
# than by its path: a real timer could be running from this same checkout. A
# timer's forked subshells carry its arguments until they exec, so a process
# whose parent also matches is one of those, and is left out.
test_timer_pids() {
  local all pid ppid
  all=" $(pgrep -f "tmux-agent-panes-daemon _run" 2>/dev/null | tr '\n' ' ') "
  for pid in $all; do
    command_and_env "$pid" | grep -q "HOME=$HOME " || continue
    ppid="$(ps -o ppid= -p "$pid" 2>/dev/null | tr -d ' ')"
    case "$all" in *" $ppid "*) continue ;; esac
    echo "$pid"
  done
}

kill_test_timers() {
  local pid
  for pid in $(test_timer_pids); do kill "$pid" 2>/dev/null; done
  return 0
}

# Only after isolate made the directories its own. A fixture that fails before
# isolate leaves the developer's HOME and TMUX_TMPDIR in place, and stopping
# the timer or removing that directory would act on theirs.
cleanup() {
  [ -n "${TAP_TMUX_TMPDIR:-}" ] && [ "${TMUX_TMPDIR:-}" = "$TAP_TMUX_TMPDIR" ] || return 0
  "$DAEMON" stop >/dev/null 2>&1 || true
  kill_test_timers
  tmux -L "$SOCK" kill-server >/dev/null 2>&1 || true
  # The second server some doctor tests start.
  tmux -L tap-other kill-server >/dev/null 2>&1 || true
  pkill -f "$HOME/.stub/sleepers/" >/dev/null 2>&1 || true
  [ -z "${STANDIN:-}" ] || kill "$STANDIN" >/dev/null 2>&1 || true
  rm -rf "$TMUX_TMPDIR"
}

# The test's tmux server, by its socket name.
tx() { tmux -L "$SOCK" "$@"; }

# Run the tool with a time limit, so a hang fails the test instead of the run.
tap() { run_limited 60 "$TOOL" "$@"; }

new_uuid() { python3 -c 'import uuid; print(uuid.uuid4())'; }

# Start the test's server with one plain shell window, which holds no agent.
start_server() {
  tx new-session -d -s work -n placeholder
}

# Poll until a command succeeds, for up to $1 seconds.
wait_until() {
  local limit="$1"; shift
  local end=$(( $(date +%s) + limit ))
  until "$@"; do
    [ "$(date +%s)" -lt "$end" ] || return 1
    sleep 0.1
  done
}

# True once the process in pane $1, or one of its children, runs a program
# named $2. A stub execs that program, a copy of bash named after the CLI, as
# its last step, after it has written its registry entry or opened the files
# save reads. So those exist by the time this is true.
#
# The program is the first word of the process's command line, read with
# `ps -ww` so that ps doesn't cut a long path to a column width. tmux's
# #{pane_current_command} can't be used: when tmux can't read which program
# the pane runs, it reports the command the pane was started with, and that
# names the CLI before the stub has run. Nor can the process's name: on Linux,
# while env starts a stub's script, the process is already named after the
# script, and the stub hasn't written anything yet.
pane_runs() {
  local pid args
  pid="$(tx display-message -p -t "$1" '#{pane_pid}' 2>/dev/null)"
  [ -n "$pid" ] || return 1
  for pid in "$pid" $(pgrep -P "$pid" 2>/dev/null); do
    args="$(ps -ww -p "$pid" -o args= 2>/dev/null)" || continue
    args="${args%% *}"
    [ "${args##*/}" != "$2" ] || return 0
  done
  return 1
}

# A Claude transcript: written before the session starts, as the real CLI's
# first entry is. With "prompted" it carries a user message, so the session
# counts as active. A third argument adds a later entry in another directory,
# for a session that moved after it launched.
#
# This helper and the three below it that read the registry work on the
# default config directory. Set CLAUDE_DIR in front of a call to name another
# one, as in `CLAUDE_DIR="$WORK" write_transcript "$a" "$HOME"`.
write_transcript() {
  local sid="$1" cwd="$2" prompted="${3:-prompted}" moved_to="${4:-}"
  mkdir -p "${CLAUDE_DIR:-$HOME/.claude}/projects/-fixture"
  python3 - "${CLAUDE_DIR:-$HOME/.claude}/projects/-fixture/$sid.jsonl" "$cwd" "$prompted" "$moved_to" <<'PY'
import json, sys
path, cwd, prompted, moved_to = sys.argv[1:5]
with open(path, "w") as f:
    kind = "user" if prompted == "prompted" else "summary"
    f.write(json.dumps({"type": kind, "cwd": cwd,
                        "message": {"role": "user", "content": "hello"}}) + "\n")
    if moved_to:
        f.write(json.dumps({"type": "assistant", "cwd": moved_to,
                            "message": {"role": "assistant", "content": "moved"}}) + "\n")
PY
}

# True once the stub for a session has registered and become `claude`.
claude_running() {
  local sid="$1" f pid
  for f in "${CLAUDE_DIR:-$HOME/.claude}"/sessions/*.json; do
    [ -f "$f" ] || continue
    grep -q "\"$sid\"" "$f" || continue
    pid="$(basename "$f" .json)"
    [ "$(ps -p "$pid" -o comm= 2>/dev/null | sed 's|.*/||')" = claude ] && return 0
  done
  return 1
}

# Open a window running a resumed Claude session, and wait until it is up.
# Usage: claude_window <window> <session id> [directory]
claude_window() {
  local window="$1" sid="$2" cwd="${3:-$HOME}"
  tx new-window -d -t work -n "$window" -c "$cwd" "claude --resume $sid"
  wait_until 10 claude_running "$sid"
}

# Open a window running a resumed Claude session on config directory $1, and
# wait until it is up.
# Usage: claude_window_on <config directory> <window> <session id> [directory]
claude_window_on() {
  local config="$1" window="$2" sid="$3" cwd="${4:-$HOME}"
  tx new-window -d -t work -n "$window" -c "$cwd" "CLAUDE_CONFIG_DIR=$(printf '%q' "$config") claude --resume $sid"
  CLAUDE_DIR="$config" wait_until 10 claude_running "$sid"
}

# Write the list of extra config directories, one line for each argument.
list_config_dirs() {
  mkdir -p "$XDG_CONFIG_HOME/tmux-agent-panes"
  printf '%s\n' "$@" > "$XDG_CONFIG_HOME/tmux-agent-panes/claude-config-dirs"
}

# Split a window with another resumed Claude session, and wait until it is up.
claude_split() {
  local window="$1" sid="$2" cwd="${3:-$HOME}"
  tx split-window -d -t "work:$window" -c "$cwd" "claude --resume $sid"
  wait_until 10 claude_running "$sid"
}

# Open window $1 running a process named claude that has no registry entry,
# with the remaining arguments as its command line. That is how a session looks
# to save before Claude Code writes its entry. The claude stub can't stand in,
# because it replaces itself with a copy of bash that runs the sleep-for script,
# which drops the arguments it was given. A copy of bash given these arguments
# keeps them, on Linux and macOS alike.
argv_claude_window() {
  local window="$1"; shift
  mkdir -p "$HOME/.stub/sleepers/argv"
  [ -x "$HOME/.stub/sleepers/argv/claude" ] || cp /bin/bash "$HOME/.stub/sleepers/argv/claude"
  tx new-window -d -t work -n "$window" -c "$HOME" \
    "$HOME/.stub/sleepers/argv/claude -c 'while :; do sleep 60; done' claude $*"
  wait_until 10 pane_runs "work:$window" claude
}

# A procStart that names a different process start than session $1's entry
# does: one clock tick later on Linux, an hour earlier on macOS, whose check
# allows two seconds of difference.
other_proc_start() {
  python3 - "$(registry_file "$1")" <<'PY'
import calendar, json, sys, time
v = str(json.load(open(sys.argv[1]))["procStart"])
if v.isdigit():
    print(int(v) + 1)
else:
    fmt = "%a %b %d %H:%M:%S %Y"
    t = calendar.timegm(time.strptime(" ".join(v.split()), fmt))
    print(time.strftime(fmt, time.gmtime(t - 3600)))
PY
}

# Start session $1 as a background session under job $2, the way a /fork
# runs: a process named claude with a registry entry of kind "bg". With $3, the
# process is named that instead. Sets BG_PID.
start_bg_session() {
  BG_COMM="${3:-claude}"
  [ -x "$HOME/.stub/sleepers/$BG_COMM" ] || cp /bin/bash "$HOME/.stub/sleepers/$BG_COMM"
  "$HOME/.stub/sleepers/$BG_COMM" "$HOME/.stub/sleep-for" 900 >/dev/null 2>&1 3>&- &
  BG_PID=$!
  wait_until 10 bg_session_ready
  mkdir -p "${CLAUDE_DIR:-$HOME/.claude}/sessions"
  python3 - "${CLAUDE_DIR:-$HOME/.claude}/sessions/$BG_PID.json" "$BG_PID" "$1" "$2" \
    "$("$REPO/test/stubs/procstart" "$BG_PID")" <<'PY'
import json, sys, time
path, pid, sid, job, start = sys.argv[1:6]
json.dump({"pid": int(pid), "sessionId": sid, "name": "forked", "cwd": "",
           "procStart": start, "kind": "bg", "jobId": job,
           "startedAt": int(time.time() * 1000)}, open(path, "w"))
PY
}
bg_session_ready() { [ "$(ps -o comm= -p "$BG_PID" | sed 's|.*/||')" = "$BG_COMM" ]; }

# True once a `claude attach $1` client is running.
attach_running() { pgrep -f "claude attach $1" >/dev/null 2>&1; }

# The registry file of a running session.
registry_file() {
  grep -l "\"$1\"" "${CLAUDE_DIR:-$HOME/.claude}"/sessions/*.json | head -1
}

# The pid of the running claude whose registry entry holds session $1. An
# earlier process of the session can have left an entry of its own.
session_pid() {
  local f pid
  for f in "${CLAUDE_DIR:-$HOME/.claude}"/sessions/*.json; do
    [ -f "$f" ] || continue
    grep -q "\"$1\"" "$f" || continue
    pid="$(basename "$f" .json)"
    [ "$(ps -p "$pid" -o comm= 2>/dev/null | sed 's|.*/||')" = claude ] && { echo "$pid"; return 0; }
  done
  return 1
}

# kill_later <seconds> <pid>... — after the delay, add the line $KILLED to the
# launch log, then kill each pid with SIGKILL. It runs in the background, with
# fd 3, which bats reads, closed. The line is written before the kill, so a
# launch logged after it came after the kill.
KILLED="-- the test killed a process here --"
kill_later() {
  local delay="$1"; shift
  ( sleep "$delay"; echo "$KILLED" >> "$HOME/stub-launches.log"; kill -9 "$@" 2>/dev/null ) 3>&- &
}

# The number of the first line of the launch log that holds $1, or nothing.
launch_line() { grep -n -F -- "$1" "$HOME/stub-launches.log" | head -1 | cut -d: -f1; }

# Start Claude session $1 outside tmux, under a parent that never reaps it, as
# an init process in a container may not, then kill it and wait until it is a
# zombie. The registry entry it wrote still names it, with the right start
# time. Sets STANDIN to the parent, which cleanup kills.
start_zombie_session() {
  local pid
  ( cd "$HOME" && exec python3 -c 'import subprocess, sys, time; subprocess.Popen(sys.argv[1:]); time.sleep(300)' \
      claude --resume "$1" >/dev/null 2>&1 3>&- ) &
  STANDIN=$!
  wait_until 10 claude_running "$1" || return 1
  pid="$(session_pid "$1")"
  [ -n "$pid" ] || return 1
  kill -9 "$pid"
  wait_until 5 bash -c "ps -p $pid -o stat= | grep -q '^ *Z'"
}

# Start Claude session $1 outside tmux, under a parent that waits for it, so
# that the process is reaped as soon as it exits, whatever reaps orphans on
# this machine. Sets STANDIN to the parent, which cleanup kills.
start_reaped_session() {
  ( cd "$HOME" && exec python3 -c 'import subprocess, sys, time; subprocess.Popen(sys.argv[1:]).wait(); time.sleep(300)' \
      claude --resume "$1" >/dev/null 2>&1 3>&- ) &
  STANDIN=$!
  wait_until 10 claude_running "$1"
}

# Change one field of a session's registry entry.
set_registry_field() {
  python3 - "$(registry_file "$1")" "$2" "$3" <<'PY'
import json, sys
path, key, value = sys.argv[1:4]
d = json.load(open(path)); d[key] = value; json.dump(d, open(path, "w"))
PY
}

SNAPSHOT_DIR() { echo "$HOME/.claude/tmux-snapshots"; }
snapshot() { echo "$HOME/.claude/tmux-snapshots/state.json"; }

# Print a directory holding a `mkdir` that reports success even when the
# directory already exists. That is the worst case of Ubuntu 26.04's mkdir,
# which can report success to two copies racing to create one directory. Put
# the directory first on PATH to check that a lock doesn't depend on mkdir.
racy_mkdir() {
  mkdir -p "$HOME/racy-mkdir"
  printf '#!/bin/sh\n/bin/mkdir -p "$@" 2>/dev/null\nexit 0\n' > "$HOME/racy-mkdir/mkdir"
  chmod +x "$HOME/racy-mkdir/mkdir"
  echo "$HOME/racy-mkdir"
}

# Run restore with a terminal for its output, which is when it attaches.
restore_on_a_terminal() {
  if [ "$(uname -s)" = Darwin ]; then
    run_limited 30 script -q /dev/null "$TOOL" restore
  else
    run_limited 30 script -qec "$TOOL restore" /dev/null
  fi
}

# One line per saved pane: "<tool> <session id> <name> <cwd> <status>".
snapshot_panes() {
  python3 - "$(snapshot)" <<'PY'
import json, sys
d = json.load(open(sys.argv[1]))
for s in d["sessions"]:
    for w in s["windows"]:
        for p in w["panes"]:
            print(p.get("tool") or "claude", p.get("session_id"), p.get("name"),
                  p.get("cwd"), p.get("status"))
PY
}

generation_count() {
  local f n=0
  for f in "$(SNAPSHOT_DIR)"/state.[0-9]*-[0-9]*.json; do
    [ -e "$f" ] && n=$((n + 1))
  done
  echo "$n"
}

# A save run right after a restore is skipped while the restore settles.
# Tests that restore and then save clear that marker first.
clear_settling() { rm -f "$(SNAPSHOT_DIR)/.state.restoring"; }

file_hash() {
  if command -v md5sum >/dev/null 2>&1; then md5sum < "$1"; else md5 -q "$1"; fi
}

# A git checkout, and a directory beside it standing in for a worktree.
make_checkout() {
  CHECKOUT="$BATS_TEST_TMPDIR/checkout"
  WORKTREE="$BATS_TEST_TMPDIR/checkout-worktrees/feature"
  mkdir -p "$CHECKOUT" "$WORKTREE"
  git -C "$CHECKOUT" init -q
}

assert_contains() {
  case "$1" in
    *"$2"*) return 0 ;;
  esac
  printf 'expected to find:\n  %s\nin:\n%s\n' "$2" "$1" >&2
  return 1
}

refute_contains() {
  case "$1" in
    *"$2"*) printf 'expected not to find:\n  %s\nin:\n%s\n' "$2" "$1" >&2; return 1 ;;
  esac
}

# A Codex rollout under ~/.codex/sessions, with a user message so the session
# counts as prompted. With a parent id, it is a sub-agent's rollout.
# Prints the rollout's path.
write_rollout() {
  local id="$1" cwd="$2" parent="${3:-}" dir="$HOME/.codex/sessions/2026/01/01" owner
  mkdir -p "$dir"
  owner="${parent:-$id}"
  local f="$dir/rollout-2026-01-01T00-00-00-$id.jsonl"
  python3 - "$f" "$id" "$owner" "$cwd" "$parent" <<'PY'
import json, sys
path, id_, owner, cwd, parent = sys.argv[1:6]
meta = {"session_id": owner, "id": id_, "cwd": cwd}
if parent:
    meta.update({"parent_thread_id": parent, "thread_source": "subagent"})
with open(path, "w") as f:
    f.write(json.dumps({"type": "session_meta", "payload": meta}) + "\n")
    f.write(json.dumps({"type": "response_item",
                        "payload": {"type": "message", "role": "user"}}) + "\n")
PY
  echo "$f"
}

codex_running() { pgrep -f "$HOME/.stub/sleepers/codex" >/dev/null 2>&1; }

# Stand in for the shared Codex server: a process named `codex` that holds the
# given rollouts open, recorded in the file the real server writes.
start_codex_server() {
  mkdir -p "$HOME/.codex/app-server-daemon"
  (
    exec 3>&-
    fd=3
    for rollout in "$@"; do
      eval "exec $fd<'$rollout'"
      fd=$((fd + 1))
    done
    exec "$HOME/.stub/sleepers/codex" "$HOME/.stub/sleep-for" 900
  ) >/dev/null 2>&1 &
  CODEX_SERVER=$!
  printf '{"pid":%s}\n' "$CODEX_SERVER" > "$HOME/.codex/app-server-daemon/daemon.pid"
  wait_until 10 codex_server_ready
}
codex_server_ready() { [ "$(ps -o comm= -p "$CODEX_SERVER" | sed 's|.*/||')" = codex ]; }

# Add a session to the stand-in for Codex's state database. With a parent id, it
# is a sub-agent's thread.
write_thread() {
  python3 - "$HOME/.codex/state_5.sqlite" "$@" <<'PY'
import sqlite3, sys
path, id_, name, cwd = sys.argv[1:5]
parent = sys.argv[5] if len(sys.argv) > 5 else None
db = sqlite3.connect(path)
db.execute("create table if not exists threads (id text, name text, cwd text, archived integer)")
db.execute("create table if not exists thread_spawn_edges (parent_thread_id text, child_thread_id text)")
db.execute("insert into threads values (?, ?, ?, 0)", (id_, name, cwd))
if parent:
    db.execute("insert into thread_spawn_edges values (?, ?)", (parent, id_))
db.commit()
PY
}

# A Codex client pane in $HOME, showing title $2 as window $1.
codex_client_pane() {
  tx new-window -d -t work -n "$1" -c "$HOME" "TAP_CODEX_CLIENT=1 codex ${3:-}"
  tx select-pane -t "work:$1" -T "$2"
}

# The files of a Grok session that started in directory $2. With "prompted" it
# received a prompt, so the session counts as active.
write_grok_session() {
  python3 - "${GROK_HOME:-$HOME/.grok}" "$1" "$2" "${3:-prompted}" <<'PY'
import json, os, sys, urllib.parse
home, sid, cwd, prompted = sys.argv[1:5]
d = os.path.join(home, "sessions", urllib.parse.quote(cwd, safe=""), sid)
os.makedirs(d, exist_ok=True)
turns = 1 if prompted == "prompted" else 0
json.dump({"info": {"id": sid, "cwd": cwd}, "next_trace_turn": turns}, open(os.path.join(d, "summary.json"), "w"))
with open(os.path.join(d, "chat_history.jsonl"), "w") as f:
    f.write(json.dumps({"role": "system", "content": "stub"}) + "\n")
    if turns:
        f.write(json.dumps({"role": "assistant", "content": "ok"}) + "\n")
PY
}

# The pid in the Grok registry entry of session $1, or nothing.
grok_pid() {
  python3 - "${GROK_HOME:-$HOME/.grok}/active_sessions.json" "$1" <<'PY'
import json, sys
try:
    entries = json.load(open(sys.argv[1]))
except Exception:
    entries = []
for e in entries:
    if e.get("session_id") == sys.argv[2]:
        print(e["pid"])
PY
}

# True once the stub for a Grok session has registered and become `grok`.
grok_running() {
  local pid
  for pid in $(grok_pid "$1"); do
    [ "$(ps -p "$pid" -o comm= 2>/dev/null | sed 's|.*/||')" = grok ] && return 0
  done
  return 1
}

# Open a window running a resumed Grok session, and wait until it is up.
# Usage: grok_window <window> <session id> [directory]
grok_window() {
  local window="$1" sid="$2" cwd="${3:-$HOME}"
  tx new-window -d -t work -n "$window" -c "$cwd" "grok --resume $sid"
  wait_until 10 grok_running "$sid"
}

# An Antigravity conversation that started in directory $2: its file, and its
# row in the summaries database. With "prompted" it holds a message, so it
# counts as active. $4 is its title, and $5 its parent's id, for a sub-agent's.
write_agy_conversation() {
  python3 - "$HOME/.gemini/antigravity-cli" "$1" "$2" "${3:-prompted}" "${4:-}" "${5:-}" <<'PY'
import json, os, pathlib, sqlite3, sys
home, cid, cwd, prompted, title, parent = sys.argv[1:7]
os.makedirs(os.path.join(home, "conversations"), exist_ok=True)
db = sqlite3.connect(os.path.join(home, "conversations", cid + ".db"))
db.execute("create table if not exists steps (idx integer, step_type integer)")
if prompted == "prompted":
    db.execute("insert into steps values (0, 1)")
db.commit()
db = sqlite3.connect(os.path.join(home, "conversation_summaries.db"))
db.execute("create table if not exists conversation_summaries (conversation_id text primary key, "
           "title text, workspace_uris text, parent_conversation_id text)")
db.execute("insert or replace into conversation_summaries values (?, ?, ?, ?)",
           (cid, title, json.dumps([pathlib.Path(cwd).as_uri()]), parent))
db.commit()
PY
}

# Open a window running agy on a conversation, and wait until it is up.
# Usage: agy_window <window> <conversation id> [directory]
agy_window() {
  local window="$1" cid="$2" cwd="${3:-$HOME}"
  tx new-window -d -t work -n "$window" -c "$cwd" "agy --conversation $cid"
  wait_until 10 pane_runs "work:$window" agy
}

daemon_log() { cat "$HOME/.local/state/tmux-agent-panes/daemon.log" 2>/dev/null; }

# Start a stand-in for a timer running in another container: a process whose
# arguments are a timer's, `bash <path>/tmux-agent-panes-daemon _run`. The
# timer and doctor read mount namespaces under TMUX_AGENT_PANES_PROC_DIR, which
# this exports, pointing at a directory where this process's namespace differs
# from everyone else's. Sets STANDIN.
start_standin_timer() {
  mkdir -p "$HOME/.local/state/tmux-agent-panes" "$HOME/elsewhere"
  printf 'while :; do sleep 1; done\n' > "$HOME/elsewhere/tmux-agent-panes-daemon"
  bash "$HOME/elsewhere/tmux-agent-panes-daemon" _run >/dev/null 2>&1 3>&- &
  STANDIN=$!
  echo "$STANDIN" > "$HOME/.local/state/tmux-agent-panes/daemon.pid"
  mkdir -p "$HOME/proc/self/ns" "$HOME/proc/$STANDIN/ns"
  ln -s "mnt:[4026531841]" "$HOME/proc/self/ns/mnt"
  ln -s "mnt:[4026532999]" "$HOME/proc/$STANDIN/ns/mnt"
  export TMUX_AGENT_PANES_PROC_DIR="$HOME/proc"
}

# Print a directory holding a link to every command on PATH except the ones
# named, to put in PATH's place.
path_without() {
  local dir="$BATS_TEST_TMPDIR/path-without" d f name skip
  mkdir -p "$dir"
  local IFS=:
  for d in $PATH; do
    for f in "$d"/*; do
      [ -x "$f" ] && [ ! -d "$f" ] || continue
      name="${f##*/}"
      [ ! -e "$dir/$name" ] || continue
      for skip in "$@"; do [ "$name" != "$skip" ] || continue 2; done
      ln -s "$f" "$dir/$name"
    done
  done
  echo "$dir"
}

# The working directory of process $1, with symlinks resolved.
cwd_of() {
  if [ "$(uname)" = Darwin ]; then
    lsof -a -p "$1" -d cwd -Fn 2>/dev/null | sed -n 's/^n//p'
  else
    readlink "/proc/$1/cwd"
  fi
}

# A snapshot holding an escape sequence in every name and directory list
# prints. save can no longer store one, but an older snapshot can hold it.
# $1 is the pane's session id. With `every` as $2, the window's index, the
# pane's tool and the start of its session id hold one too. Only list reads
# such a snapshot, because restore skips a pane whose tool is no agent kind.
write_snapshot_with_escapes() {
  mkdir -p "$(SNAPSHOT_DIR)"
  python3 - "$(snapshot)" "$HOME" "${1:-}" "${2:-}" <<'PY'
import json, sys
path, home, sid, every = sys.argv[1:5]
e = "\x1b]0;set-by-a-name\x07"
panes = [{"session_id": sid or None, "name": "na" + e, "cwd": home + "/di" + e, "repo": "",
          "title": "ti" + e, "active": True, "tool": "claude", "status": None}]
index = "1"
if every:
    index = "1" + e
    panes[0].update({"session_id": e + "x", "tool": "to" + e})
json.dump({"version": 1, "sessions": [{"name": "se" + e, "windows": [
    {"index": index, "name": "wi" + e, "layout": "", "panes": panes}]}]}, open(path, "w"))
PY
}

# A file's permission bits, in octal, such as 600.
mode_of() {
  if [ "$(uname)" = Darwin ]; then stat -f %Lp "$1"; else stat -c %a "$1"; fi
}

# Run doctor --json into JSON and JSON_STATUS, after checking three things:
# the output is one JSON object and nothing else, stderr included, because
# `run` merges it in; `ok` agrees with the exit status; and plain doctor
# agrees on whether there is a problem.
#
# The command that runs doctor is the arguments, `tap doctor` when there are
# none, and --json is added to it for the second run.
# bats's run sets status and output.
# shellcheck disable=SC2154
doctor_json() {
  local plain_status
  [ "$#" -gt 0 ] || set -- tap doctor
  run "$@"
  plain_status="$status"
  run "$@" --json
  JSON="$output"
  JSON_STATUS="$status"
  python3 - "$JSON" "$JSON_STATUS" "$plain_status" <<'PY'
import json, sys
out, status, plain = sys.argv[1], int(sys.argv[2]), int(sys.argv[3])
d = json.loads(out)
assert isinstance(d, dict), "not an object"
assert d["ok"] == (status == 0), f"ok is {d['ok']} with exit status {status}"
assert (status == 0) == (plain == 0), f"--json exited {status}, plain doctor {plain}"
assert d["ok"] == (not d["problems"]), "ok disagrees with problems"
PY
}

# Print one value of the JSON as JSON, for example `jget timer.running`.
jget() {
  python3 - "$JSON" "$1" <<'PY'
import json, sys
d = json.loads(sys.argv[1])
for key in sys.argv[2].split("."):
    d = d[key]
print(json.dumps(d))
PY
}

# The codes in the JSON's `problems` or `warnings`, space-separated.
jcodes() {
  python3 - "$JSON" "$1" <<'PY'
import json, sys
print(" ".join(f["code"] for f in json.loads(sys.argv[1])[sys.argv[2]]))
PY
}

# The message of the first finding with code $2 in list $1.
jmessage() {
  python3 - "$JSON" "$1" "$2" <<'PY'
import json, sys
print(next(f["message"] for f in json.loads(sys.argv[1])[sys.argv[2]] if f["code"] == sys.argv[3]), end="")
PY
}

assert_problem() { assert_contains " $(jcodes problems) " " $1 "; }
assert_warning() { assert_contains " $(jcodes warnings) " " $1 "; }
