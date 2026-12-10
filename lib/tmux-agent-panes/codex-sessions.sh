# shellcheck shell=bash
# tmux-agent-panes: finding the Codex session a pane runs. bin/tmux-agent-
# panes sources this file.

# Print "<uuid><US><rollout path>" for the codex PID in a pane, or nothing.
# $2 and $3 are the pane's title and current directory.
#
# Where the session runs decides what can be read:
#
# - By default the `codex` in a pane is only a client of a shared background
#   server, `codex app-server`, and that server holds every session's rollout
#   open. Nothing connects a client to its session: not its open files or
#   environment, not Codex's logs, not the app-server protocol. So the pane is
#   matched by the name Codex shows in its title. See codex_session_by_name.
# - With `codex --no-daemon`, and in older releases, the pane's own process runs
#   the session and holds the rollout open. That is exact, so it is tried first.
# - A pane restored by this tool has the id in its argv. That goes stale after
#   /new, so it is the last resort, for a session Codex hasn't named yet, and
#   codex_session_by_name fails with 2 when that id can't be trusted.
codex_session_for_pid() {
  local info uuid="" rc=0
  info="$(codex_session_from_open_files "$1")" || rc=$?
  # The process holds the rollouts of more than one session, so it could be
  # running either, and neither of the lookups below can say which.
  [ "$rc" -ne 2 ] || return 1
  rc=0
  if [ -z "$info" ]; then
    uuid="$(uuid_from_pid "$1" resume)"
    info="$(codex_session_by_name "${2:-}" "${3:-}" "$uuid")" || rc=$?
    if [ -z "$info" ] && [ "$rc" -ne 2 ] && [ -n "$uuid" ]; then
      info="$uuid"$'\x1f'"$(codex_rollout_for_session "$uuid")"
    fi
  fi
  [ -n "$info" ] || return 1
  printf '%s\n' "$info"
}

# Print "<uuid><US><rollout path>" for the one session that the Codex server has
# open, in directory $2, under the name shown in pane title $1, or nothing.
#
# The server's open rollouts limit this to live sessions, so an old session with
# the same name doesn't match. They include sessions whose pane has closed, so
# the name has to match too. Two open sessions with one name and directory could
# be either, and resuming the wrong conversation is worse than a fresh one, so
# that prints nothing. A session Codex hasn't named yet also prints nothing, and
# the next save finds it. A `tui.terminal_title` setting that drops the session's
# name from the title leaves nothing to match.
#
# $3 is the session id in the client's argv, if it has one. That id can be stale,
# so this fails with 2 rather than 1 when it can't be trusted: when that session
# has a name and the title doesn't show it, because the client has moved on to
# another session, when the name is ambiguous, and when the lookup can't run,
# because a change to Codex's internals is no reason to guess. A session with no
# name looks the same as the one /new starts, which has no name either, so its
# id is trusted only while no other open session in the directory is unnamed.
codex_session_by_name() {
  local title="$1" cwd="$2" resumed="${3:-}" codex_home="${CODEX_HOME:-$HOME/.codex}" server id path
  [ -n "$title" ] && [ -n "$cwd" ] || return 2
  server="$("$PY_BIN" -I -c 'import json, sys; print(json.load(open(sys.argv[1]))["pid"])' \
    "$codex_home/app-server-daemon/daemon.pid" 2>/dev/null)" || return 2
  [ "$(comm_of "$server")" = "codex" ] || return 2
  id="$(open_paths_of "$server" | "$PY_BIN" -I "$PY_DIR/codex_session_by_name.py" "$codex_home" "$title" "$cwd" "$resumed" 2>/dev/null)" || return 2
  [ -n "$id" ] || return 1
  path="$(codex_rollout_for_session "$id")"
  [ -n "$path" ] || return 2
  printf '%s\x1f%s\n' "$id" "$path"
}

# Print "<uuid><US><rollout path>" from the rollout a codex PID holds open
# itself, or nothing. The process also holds a lock file named after the same
# uuid, which is deliberately not read — one signal is enough, and the rollout
# is the one restore needs anyway.
#
# A codex that has spawned sub-agents holds one rollout open per sub-agent
# beside its own, in no useful order, and `codex resume` refuses a sub-agent's
# id outright ("resume the parent first"). Every rollout opens with a
# session_meta line whose `session_id` is the session the thread belongs to: its
# own id for the top-level thread, the parent's for a sub-agent. So the id comes
# from that field, and the file name is only the fallback for a rollout written
# before the field existed.
#
# Every open rollout is read, and they have to agree. A process that holds the
# rollouts of two top-level sessions could be running either, so that fails
# with 2, and the pane is recorded with no id. It then prints each candidate
# session id, one per line, so restore can count all of them as running.
codex_session_from_open_files() {
  local path base uuid owner owner_path found="" found_path="" candidates=" "
  while IFS= read -r path; do
    case "$path" in */rollout-*.jsonl) ;; *) continue ;; esac
    base="$(basename "$path" .jsonl)"
    uuid="$(printf '%s' "$base" | grep -oE "${UUID_RE}\$" || true)"
    [ -n "$uuid" ] || continue
    owner="$(head -n 1 "$path" 2>/dev/null | "$PY_BIN" -I "$PY_DIR/codex_session_from_open_files.py" 2>/dev/null || true)"
    if [ -n "$owner" ] && [ "$owner" != "$uuid" ] &&
       printf '%s' "$owner" | grep -qE "^${UUID_RE}\$"; then
      owner_path="$(codex_rollout_for_session "$owner")"
      uuid="$owner"
      [ -z "$owner_path" ] || path="$owner_path"
    fi
    case "$candidates" in *" $uuid "*) ;; *) candidates="$candidates$uuid " ;; esac
    [ -n "$found" ] || found="$uuid" found_path="$path"
  done < <(open_paths_of "$1")
  [ -n "$found" ] || return 1
  if [ "$candidates" != " $found " ]; then
    for uuid in $candidates; do printf '%s\n' "$uuid"; done
    return 2
  fi
  printf '%s\x1f%s\n' "$found" "$found_path"
}

# The rollout file for codex session $1, or nothing. Codex files them by date,
# so the id alone does not give the path — glob for it.
codex_rollout_for_session() {
  compgen -G "$CODEX_SESSIONS_DIR/*/*/*/rollout-*-$1.jsonl" 2>/dev/null | head -1 || true
}
