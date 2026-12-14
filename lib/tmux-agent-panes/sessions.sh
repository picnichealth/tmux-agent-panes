# shellcheck shell=bash
# tmux-agent-panes: finding the agent process in a pane, and the Claude
# session it holds, from Claude Code's registry, including background
# sessions. bin/tmux-agent-panes sources this file.

# True when registry file $1 is a background session's entry, such as a
# /fork's, or can't be read.
registry_entry_is_bg() {
  ! "$PY_BIN" -I -c 'import json, sys; sys.exit(json.load(open(sys.argv[1])).get("kind") == "bg")' "$1" 2>/dev/null
}

# --- session resolution ---------------------------------------------------

# Breadth-first search of a pane shell's descendants for the agent process,
# printing "<pid><TAB><kind>", such as "<pid><TAB>claude". The process names
# come from AGENT_KINDS.
# (MCP subprocesses like docker/npm hang off claude, so we match comm exactly.)
# Searching descendants — rather than trusting #{pane_current_command} — also
# covers panes launched as `tmux new-session 'claude; exec bash -i'`, where
# tmux reports the wrapper bash, not claude, as the pane command. A codex pane
# is the same shape one level deeper: the pane shell runs the `node` launcher,
# which runs the Rust binary whose comm is `codex`.
#
# The SHALLOWEST match wins, which is why every name is matched in one BFS
# rather than in a pass for each. A claude pane's tree can contain a codex process —
# a Claude skill that runs `codex exec` puts one there — and a pass that looked
# for codex first would resume that pane as Codex. A claude found this way is
# then passed to claude_session_process, which can pick a claude below it.
agent_pid_for_pane() {
  local frontier="$1" next pid name entry
  while [ -n "$frontier" ]; do
    next=""
    for pid in $frontier; do
      name="$(comm_of "$pid")"
      for entry in $AGENT_KINDS; do
        if [ "$name" = "${entry#*:}" ]; then
          [ "${entry%%:*}" != claude ] || pid="$(claude_session_process "$pid")"
          printf '%s\t%s\n' "$pid" "${entry%%:*}"; return 0
        fi
      done
      next="$next $(pgrep -P "$pid" 2>/dev/null || true)"
    done
    frontier="$next"
  done
  return 1
}

# The claude process that holds the session of a pane whose shallowest claude
# is $1. That is $1, unless $1 has no registry file and isn't a `claude
# attach` client, and exactly one claude below it has a registry file.
#
# A wrapper script named claude, which runs the CLI as its child rather than
# exec'ing it, is the case this covers. On Linux the wrapper's process is
# named after the script, so it is the shallowest claude. It has no registry
# entry, and its command line keeps the --resume id it started with, which
# goes stale after /clear or /resume. Restoring that id brings back the
# conversation before the move. The child's registry entry has the session it
# runs now.
#
# Only a file's presence is checked here, so this costs no Python, and the
# caller then reads the entry. A claude with no registry file is also one that
# started a second ago. The search doesn't go below a claude that has a file,
# because the processes below it belong to its session. When two claude
# processes below $1 have a file, either could be the pane's session, and
# resuming the wrong conversation is worse than the command line's id, so $1
# is kept.
claude_session_process() {
  local frontier next pid found="" count=0
  if claude_has_registry_file "$1" || [ -n "$(attach_job_of_pid "$1")" ]; then
    printf '%s\n' "$1"
    return 0
  fi
  frontier="$(pgrep -P "$1" 2>/dev/null || true)"
  while [ -n "$frontier" ]; do
    next=""
    for pid in $frontier; do
      if [ "$(comm_of "$pid")" = claude ] && claude_has_registry_file "$pid"; then
        found="$pid" count=$((count + 1))
        continue
      fi
      next="$next $(pgrep -P "$pid" 2>/dev/null || true)"
    done
    frontier="$next"
  done
  if [ "$count" -eq 1 ]; then
    printf '%s\n' "$found"
  else
    printf '%s\n' "$1"
  fi
}

# True when a registry holds a file for claude process $1: the default
# registry, a listed config directory's, or the one in the directory its
# environment names.
claude_has_registry_file() {
  local dir i
  [ ! -f "$REGISTRY_DIR/$1.json" ] || return 0
  for ((i = 0; i < ${#EXTRA_DIRS[@]}; i++)); do
    [ ! -f "${EXTRA_DIRS[$i]}/sessions/$1.json" ] || return 0
  done
  dir="$(claude_env_config_dir "$1" 2>/dev/null)" || true
  [ -n "$dir" ] && [ -f "$dir/sessions/$1.json" ]
}

# Print a registry entry's "sessionId<US>name<US>cwd<US>status" line, then
# the background job it parked its conversation in (or an empty line), or
# fail when the entry does not describe the live process <pid> started at
# <start>. Its own function because a here-document inside a command
# substitution is parsed unreliably by bash 3.2, the macOS system bash.
registry_entry_info() {
  "$PY_BIN" -I "$PY_DIR/registry_entry_info.py" "$1" "$2" "$3" "$UNAME"
}

# Print "sessionId<US>name<US>cwd<US>status" for a live claude PID from its
# registry file, or fail. Rejects a registry file left behind by a dead process
# whose PID was reused (procStart mismatch). A pane process that is a client
# of a background session — a /fork's `claude attach`, or a conversation
# parked in the background — reports that background session instead.
session_info_for_pid() {
  local job bgpid
  registry_session_for_pid "$1" && return 0
  # A /fork runs as a background session under the Claude daemon, and its pane
  # runs only `claude attach <job>`, a client with no registry entry of its own.
  # The session is the background process the client attached to. This is tried
  # whenever no entry describes the process, not only when there is no file:
  # an entry outlives its process, so after a restart a client can get the pid
  # of a file that describes another one.
  job="$(attach_job_of_pid "$1")"
  [ -n "$job" ] || return 1
  for bgpid in $(bg_pids_for_job "$job"); do
    registry_session_for_pid "$bgpid" && return 0
  done
  return 1
}

# Print "sessionId<US>name<US>cwd<US>status<US>config directory" for a live
# claude PID. The last field is empty for the default config directory, and a
# listed directory as the list spells it otherwise. The first four are empty
# when the directory is known and no registry entry describes the process.
#
# Each config directory keeps its own registry, and a background session's
# entry sits in the registry of the directory its client runs under. So
# session_info_for_pid is asked once for each directory.
#
# On Linux the process's environment names its directory, and only that
# registry is read. Where the environment can't be read, the default registry
# and each listed one are searched, and the one that holds the entry is the
# pane's directory.
#
# Returns 1 when nothing describes the process, and 3 when it runs against a
# config directory that is neither the default nor listed, which save skips.
# With READ_UNLISTED_CONFIG_DIRS set, which only the check for running
# sessions does, status 3 also prints the line from that directory's
# registry, with an empty last field. A session there is running too, and
# restore must not resume it a second time. A relative path is relative to the
# directory the claude process started in, which isn't known here, so the
# default registry is read for it. That registry holds the process's entry
# when the path names the default directory, as `.claude` does from HOME. An
# entry counts only when its pid and start time match a live process: the
# pane's own, or for a `claude attach` client, the background session it
# attached to.
# Returns 4, with the line still printed, when more than one directory holds
# the entry. That happens when two of them share one sessions folder through a
# symlink, and then nothing here says which one the pane runs under.
# Returns 5 when no registry holds the entry, the environment can't be read,
# and the list names a directory. The pane can then be on any of them, so save
# records it with no session id: an id from its command line would be resumed
# on the default directory, which can be the wrong account. A claude that
# started a second ago is such a pane, and the next save places it.
claude_session_for_pid() {
  local pid="$1" dir info rc=0 i hits=0 first="" first_dir="" us=$'\x1f'
  dir="$(claude_env_config_dir "$pid")" || rc=$?
  if [ "$rc" -eq 0 ]; then
    info="$(in_claude_dir "$dir" session_info_for_pid "$pid" || true)"
    [ -n "$info" ] || info="$us$us$us"
    printf '%s\n' "$info$us$dir"
    return 0
  fi
  if [ "$rc" -eq 2 ]; then
    if [ -n "$READ_UNLISTED_CONFIG_DIRS" ]; then
      info="$(in_claude_dir "$dir" session_info_for_pid "$pid" || true)"
      [ -z "$info" ] || printf '%s\n' "$info$us"
    fi
    return 3
  fi
  info="$(session_info_for_pid "$pid" || true)"
  if [ -n "$info" ]; then hits=1; first="$info"; fi
  for ((i = 0; i < ${#EXTRA_DIRS[@]}; i++)); do
    info="$(in_claude_dir "${EXTRA_DIRS[$i]}" session_info_for_pid "$pid" || true)"
    [ -n "$info" ] || continue
    hits=$((hits + 1))
    [ "$hits" -gt 1 ] || { first="$info"; first_dir="${EXTRA_DIRS[$i]}"; }
  done
  if [ "$hits" -eq 0 ]; then
    [ "${#EXTRA_DIRS[@]}" -eq 0 ] || return 5
    return 1
  fi
  printf '%s\n' "$first$us$first_dir"
  [ "$hits" -eq 1 ] || return 4
}

# session_info_for_pid for a process that has a registry entry of its own,
# following a parked conversation to its background session.
registry_session_for_pid() {
  local pid="$1" f="$REGISTRY_DIR/$1.json" start bgpid
  [ -f "$f" ] || return 1
  start="$(proc_start_of "$pid")"
  # No start time means no such process: the registry file outlived it.
  [ -n "$start" ] || return 1
  local own parked
  own="$(registry_entry_info "$f" "$pid" "$start")" || return 1
  parked="$(printf '%s\n' "$own" | sed -n 2p)"
  if [ -n "$parked" ]; then
    # Claude Code moved this pane's conversation into a background session
    # and kept the pane's process running as its client. That process's own
    # entry stops updating then: its sessionId and name stay those of the
    # conversation before the move, so the live session is the background
    # one. The stale entry is the answer only when no background process for
    # the job is running.
    # A background entry is never followed further, so this recursion ends.
    for bgpid in $(bg_pids_for_job "$parked"); do
      registry_session_for_pid "$bgpid" && return 0
    done
  fi
  printf '%s\n' "$own" | sed -n 1p
}

# The job id a `claude attach <job>` process is attached to, or nothing. Only
# an alphanumeric job is accepted, because restore types it into a shell.
attach_job_of_pid() {
  cmdline_of "$1" | awk '{
    for (i = 1; i < NF; i++)
      if ($i == "attach" && $(i + 1) ~ /^[0-9A-Za-z]+$/) { print $(i + 1); exit }
  }' || true
}

# PIDs of the background sessions the registry lists under job $1, newest first.
# An entry outlives its process, so callers check each one with
# session_info_for_pid. A job id is the start of the session id, which is the
# fallback match for an entry that carries no jobId.
bg_pids_for_job() {
  [ -d "$REGISTRY_DIR" ] || return 0
  "$PY_BIN" -I "$PY_DIR/bg_pids_for_job.py" "$REGISTRY_DIR" "$1"
}

# "<pid><TAB><job>" for each registry entry that lists session $1 as running in
# the background. A function rather than inline in live_bg_job_for_session's
# process substitution, for the bash 3.2 reason at snapshot_repos.
bg_entries_for_session() {
  "$PY_BIN" -I "$PY_DIR/bg_entries_for_session.py" "$REGISTRY_DIR" "$1"
}

# The job id of session $1 when it is running live as a background session, or
# nothing. restore attaches to such a session instead of resuming it, because
# `claude --resume` would start a second process writing the same transcript.
live_bg_job_for_session() {
  [ -d "$REGISTRY_DIR" ] || return 0
  local pid job
  while IFS=$'\t' read -r pid job; do
    [ -n "$pid" ] || continue
    # The entry itself has to describe the live process. session_info_for_pid
    # would also accept a client of another job that has since taken the pid.
    # A process that has exited and wasn't reaped still matches the entry, and
    # claude attach can't reach it, so its session is resumed instead.
    registry_session_for_pid "$pid" >/dev/null || continue
    ! process_exited "$pid" || continue
    printf '%s' "$job"
    return 0
  done < <(bg_entries_for_session "$1")
  return 0
}

# The job of registry file $1 when it is a background session's entry in the
# file named after its own pid, $2, or fail. The job is the entry's jobId, or
# else the first 8 characters of its session id, as bg_pids_for_job matches
# it. Only an alphanumeric job is printed, because restore and doctor put it
# on a command line.
bg_entry_job() {
  "$PY_BIN" -I "$PY_DIR/bg_entry_job.py" "$1" "$2" 2>/dev/null
}

# Print "<session id><US><job><US><name><US><directory><US><config
# directory>" for each live Claude background session whose id isn't in $1,
# a space-delimited list with a space at each end. The default registry is
# read, and then the registry of each listed config directory, whose path is
# the last field, as the list spells it. save records these sessions, which
# no pane of the server attaches to, and restore opens a window for each.
#
# A background session, such as a /fork's, runs under Claude Code's
# background service, and its entry, kind "bg", records no tmux pane, parent
# session or pane. Its entry counts when it is in the file named after its own
# pid, and registry_session_for_pid finds that the pid and the start time
# match a live process that hasn't exited. That process can run outside every
# pane, so it isn't waited for as pids_running waits for one whose tmux
# server died.
#
# A session is printed whether or not its transcript has a prompt yet, as a
# pane is recorded either way, and doctor counts every one as a live session
# the snapshot should hold. A session with two live entries is printed once.
# The directory is where the session was launched, from its transcript, or
# else the one its entry names.
paneless_bg_sessions() {
  local skip="$1" cdir rdir rf pid job info sid name cwd lcwd us=$'\x1f'
  for cdir in "" ${EXTRA_DIRS[@]+"${EXTRA_DIRS[@]}"}; do
    rdir="$REGISTRY_DIR"
    [ -z "$cdir" ] || rdir="$cdir/sessions"
    for rf in "$rdir"/*.json; do
      [ -f "$rf" ] || continue
      pid="$(basename "$rf" .json)"
      case "$pid" in '' | *[!0-9]*) continue ;; esac
      [ -n "$(proc_start_of "$pid")" ] || continue
      job="$(bg_entry_job "$rf" "$pid")" || continue
      info="$(in_claude_dir "$cdir" registry_session_for_pid "$pid" 2>/dev/null)" || continue
      ! process_exited "$pid" || continue
      sid="${info%%"$us"*}"
      [[ "$sid" =~ ^$UUID_RE$ ]] || continue
      case "$skip" in *" $sid "*) continue ;; esac
      skip="$skip$sid "
      IFS="$us" read -r _ name cwd _ <<<"$info"
      lcwd="$(agent_claude_launch_cwd "$sid" "$cdir" 2>/dev/null || true)"
      [ -z "$lcwd" ] || cwd="$lcwd"
      printf '%s\n' "$sid$us$job$us$name$us$cwd$us$cdir"
    done
  done
  return 0
}
