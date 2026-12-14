# shellcheck shell=bash
# tmux-agent-panes: the Grok kind. bin/tmux-agent-panes sources this file.

# The Grok kind, for the Grok Build CLI. Grok keeps a registry of its running
# sessions in one file, <Grok home>/active_sessions.json: a list of entries
# with `session_id`, `pid`, `pid_start`, `cwd` and `opened_at`. It writes the entry once the
# folder is trusted and removes it when the process exits. A session's files
# are in <Grok home>/sessions/<URL-encoded launch directory>/<session id>/.
#
# The Grok home is ~/.grok, or GROK_HOME when this tool's own environment has
# it. A pane whose grok runs with another GROK_HOME is not found there.
grok_home() { printf '%s\n' "${GROK_HOME:-$HOME/.grok}"; }

# Print "<session id><US><directory>" for each registry entry of grok PID $1,
# the one opened last first.
#
# One process can have more than one entry: `/new` starts another session in
# the same process and leaves the earlier entry in place. The pane shows the
# session opened last, by `opened_at`, so that one is the pane's session.
# restore counts every one of them as running.
#
# An entry can outlive a process that was killed, and the pid can then go to
# another process, so an entry counts only when it belongs to this process. On
# Linux `pid_start` is field 22 of /proc/<pid>/stat, which proc_start_of reads,
# and the two have to match. What Grok writes there on macOS is not known. On
# macOS an entry is left out when its `opened_at` is earlier than the start of
# the process, which `ps` reports: an earlier process left it. An entry with no
# usable `opened_at` can't be checked that way, and counts as uncertain.
#
# The exit status says why nothing, or nothing certain, was printed: 1 when the
# registry holds no entry of this process, 3 when the registry can't be used,
# and 4 when the entries are uncertain: on macOS one of them has no usable
# `opened_at`, or the process has more than one and their `opened_at` values
# don't put them in order. With 4 it prints each entry's session id alone, so
# restore can count them all as running while save records no id.
grok_sessions_for_pid() {
  local file start
  file="$(grok_home)/active_sessions.json"
  [ -f "$file" ] || return 1
  start="$(proc_start_of "$1")"
  [ -n "$start" ] || return 1
  "$PY_BIN" -I "$PY_DIR/grok_sessions_for_pid.py" "$file" "$1" "$start" "$UNAME" "$UUID_RE"
}

# The command that starts Grok. A GROK_HOME in this tool's own environment
# decided which registry and session files were read, so the launch carries it:
# a pane that restore builds starts in the tmux server's environment, which
# need not have the variable.
grok_command() {
  if [ -n "${GROK_HOME:-}" ] && [ "${GROK_HOME%/}" != "${HOME%/}/.grok" ]; then
    printf 'env GROK_HOME=%s grok' "$(shell_quote "$GROK_HOME")"
  else
    printf 'grok'
  fi
}

# The directory that holds Grok session $1's files, or nothing.
grok_session_dir() {
  compgen -G "$(grok_home)/sessions/*/$1" 2>/dev/null | head -1 || true
}

# The id comes from the registry and from nowhere else. The id in a restored
# pane's command line, `grok --resume <id>`, goes stale once the pane runs
# `/new`, and a registry that can't be read is no reason to trust it. So a
# pane with no usable entry is recorded with no id until its entry appears.
# The name and the status stay empty, because the registry has neither.
agent_grok_session_for_pid() {
  local out us=$'\x1f' nl=$'\n'
  out="$(grok_sessions_for_pid "$1")" || return 1
  out="${out%%"$nl"*}"
  [ -n "${out%%"$us"*}" ] || return 1
  printf '%s\n' "${out%%"$us"*}$us$us${out#*"$us"}$us$us"
}

# Every session the registry lists for the process is running. With no entry,
# the id in the command line counts: a stale one can only stop a resume, which
# is the safe direction.
agent_grok_live_sessions() {
  local line found=0 us=$'\x1f'
  while IFS= read -r line; do
    [ -n "$line" ] || continue
    printf '%s\n' "${line%%"$us"*}"
    found=1
  done < <(grok_sessions_for_pid "$1" || true)
  [ "$found" -eq 1 ] || uuid_from_pid "$1"
}

# summary.json records the directory the session started in, under `info`.
agent_grok_launch_cwd() {
  local dir cwd
  dir="$(grok_session_dir "$1")"
  { [ -n "$dir" ] && [ -f "$dir/summary.json" ]; } || return 1
  cwd="$("$PY_BIN" -I "$PY_DIR/agent_grok_launch_cwd.py" "$dir/summary.json" 2>/dev/null)" || return 3
  [ -n "$cwd" ] || return 2
  printf '%s\n' "$cwd"
}

# Grok writes a session's files before the first prompt, so the files alone
# don't show a prompt. summary.json counts the turns in `next_trace_turn`, and
# the first answer adds an assistant line to chat_history.jsonl. Either one
# shows that the session received a prompt.
agent_grok_has_activity() {
  local dir
  dir="$(grok_session_dir "$1")"
  [ -n "$dir" ] || return 1
  "$PY_BIN" -I "$PY_DIR/agent_grok_has_activity.py" "$dir/summary.json" 2>/dev/null && return 0
  [ -f "$dir/chat_history.jsonl" ] && grep -m1 -q '"role": *"assistant"' "$dir/chat_history.jsonl"
}

agent_grok_unresolved_note() {
  echo "has no recoverable grok session id — restore will open a fresh grok"
}

# True when the files of Grok session $1 exist. `grok --resume <id>` finds a
# session by its files.
grok_session_exists() { [ -n "$(grok_session_dir "$1")" ]; }

agent_grok_plan_launch() {
  plan_launch_by_id "$2" "$3" grok "$(grok_command)" --resume "grok session" "session files" grok_session_exists
}

# The Antigravity kind, for the Antigravity CLI, whose command is `agy`. It
# keeps no registry of running sessions. A process holds a lock file open for
# its conversation, <Antigravity home>/presence/<conversation id>.lock, and the
# conversation itself is a SQLite file, conversations/<conversation id>.db. A
# fresh agy has no conversation until its first prompt, and `/new` gives the
# process another conversation and another lock in place of the first.
