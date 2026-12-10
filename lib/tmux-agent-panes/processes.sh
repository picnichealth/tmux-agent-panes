# shellcheck shell=bash
# tmux-agent-panes: what the tool reads about a process, with a branch for
# Linux and one for macOS. bin/tmux-agent-panes sources this file.

# --- platform shims -------------------------------------------------------
# macOS has no /proc; `ps` supplies the same three facts. Linux branches read
# /proc.

# Process name. Linux /proc/<pid>/comm is the thread name, truncated to 15
# chars; macOS `ps -o comm=` may return a path, so strip any directory to get
# comparable output. Note both platforms report Claude's pre-warmed spares as
# "claude bg-spare" (exactly 15 chars, so Linux does not truncate it further),
# which the exact match against "claude" deliberately skips on both.
comm_of() {
  if [ "$UNAME" = "Darwin" ]; then
    ps -p "$1" -o comm= 2>/dev/null | sed 's|.*/||' || true
  else
    cat /proc/"$1"/comm 2>/dev/null || true
  fi
}

# Process start time, in whatever form the platform reports it. Compared
# against the registry's procStart by session_info_for_pid, which knows how to
# interpret each platform's format.
#
# On Linux it is field 22 of /proc/<pid>/stat. Field 2 is the process name in
# parentheses, which can hold spaces, such as Claude Code's "claude bg-spare",
# so the fields are counted from after the last `)`, where the start time is
# the 20th.
#
# On macOS it is `ps -o lstart=`, run under the C locale. Apple's ps writes the
# date in the language of the locale, and the Python that compares it reads
# only the English form, so in a German locale, for example, every registry
# entry would be rejected.
proc_start_of() {
  if [ "$UNAME" = "Darwin" ]; then
    LC_ALL=C ps -p "$1" -o lstart= 2>/dev/null || true
  else
    local stat
    stat="$(cat /proc/"$1"/stat 2>/dev/null)" || return 0
    printf '%s\n' "${stat##*) }" | awk '{print $20}'
  fi
}

# Whether a process is running inside tmux, read from its own environment.
# `save` records the panes `list-panes -a` returns, so a Claude session started
# in a plain shell or an editor terminal is in no pane and can never reach a
# snapshot — doctor uses this to avoid reporting those as missing. A Claude
# background session is the exception, which save records with no pane, and
# doctor doesn't ask this about one. An
# environment we cannot read counts as inside tmux, so an unknown case is still
# reported rather than silently dropped.
pid_in_tmux() {
  local envfile="/proc/$1/environ" dump
  # No /proc on Darwin, and reading another process's environment there needs
  # elevated privileges, so fall back to reporting rather than hiding.
  { [ "$UNAME" != "Darwin" ] && [ -r "$envfile" ]; } || return 0
  dump="$(tr '\0' '\n' < "$envfile" 2>/dev/null || true)"
  case $'\n'"$dump" in *$'\n'TMUX=*) return 0 ;; esac
  return 1
}

# The socket of the tmux server a process runs in, from the TMUX in its own
# environment, or nothing where that can't be read, as on macOS.
tmux_socket_of_pid() {
  local envfile="/proc/$1/environ" value
  { [ "$UNAME" != "Darwin" ] && [ -r "$envfile" ]; } || return 0
  value="$(tr '\0' '\n' < "$envfile" 2>/dev/null | sed -n 's/^TMUX=//p' | sed -n 1p || true)"
  printf '%s\n' "${value%%,*}"
}

# True when process $1 has exited and its parent hasn't reaped it, so it still
# has its pid and start time, and a registry entry still describes it. An init
# process in a container may never reap it.
process_exited() {
  local state
  if [ "$UNAME" = "Darwin" ]; then
    state="$(ps -p "$1" -o stat= 2>/dev/null || true)"
    case "${state#"${state%%[! ]*}"}" in Z*) return 0 ;; esac
    return 1
  fi
  state="$(cat /proc/"$1"/stat 2>/dev/null)" || return 1
  # Counted from after the last `)`, as proc_start_of does: the state is the
  # 1st field.
  state="$(printf '%s\n' "${state##*) }" | awk '{print $1}')"
  case "$state" in Z | X) return 0 ;; esac
  return 1
}

# True when process $1 looks like it is on its way out: on Linux, it started
# in a pane of a tmux server that is gone, and it has no terminal. When a tmux
# server dies, it closes each pane's terminal, and the kernel takes that
# terminal away from every process that had it. A process that the hangup
# ends can still be running while it exits. A process that ignores the hangup,
# such as an agent started with nohup or setsid, looks the same and keeps
# running. So pids_running waits for such a process before it decides.
#
# The server is gone when no process has the pid that the TMUX in the
# process's environment names, or when the process that has it is a zombie or
# started later, because the pid went to another process. A process that still
# has a terminal isn't leaving, whatever TMUX says, such as a session in an
# editor's terminal that inherited TMUX from a server that has since gone. Nor
# is a process with no terminal whose server still runs.
#
# On macOS a process's environment can't be read, so this is false there, and
# restore skips the session of a process that is still exiting.
process_leaving() {
  local stat tty start envfile value server sstate sstart
  [ "$UNAME" != "Darwin" ] || return 1
  stat="$(cat /proc/"$1"/stat 2>/dev/null)" || return 1
  # Counted from after the last `)`, as proc_start_of does: the terminal's
  # device number is the 5th field, and the start time the 20th. The device
  # number is 0 for a process with no terminal.
  read -r tty start <<<"$(printf '%s\n' "${stat##*) }" | awk '{print $5, $20}')"
  [ "$tty" = 0 ] || return 1
  envfile="/proc/$1/environ"
  [ -r "$envfile" ] || return 1
  value="$(tr '\0' '\n' < "$envfile" 2>/dev/null | sed -n 's/^TMUX=//p' | sed -n 1p || true)"
  # TMUX is the socket's path, the server's pid and the session's number,
  # joined by commas. The pid is read from the right, past the number.
  case "$value" in *,*,*) ;; *) return 1 ;; esac
  server="${value%,*}"
  server="${server##*,}"
  case "$server" in '' | *[!0-9]*) return 1 ;; esac
  stat="$(cat /proc/"$server"/stat 2>/dev/null)" || return 0
  read -r sstate sstart <<<"$(printf '%s\n' "${stat##*) }" | awk '{print $1, $20}')"
  case "$sstate" in Z | X) return 0 ;; esac
  case "$sstart$start" in *[!0-9]*) return 1 ;; esac
  [ "$sstart" -gt "$start" ]
}

# How long pids_running waits for the processes that process_leaving says look
# like they are on their way out, in polls 0.2 seconds apart: 5 seconds.
#
# The length is a choice, not a measurement, because how long Claude Code or
# Grok takes to exit after the hangup hasn't been measured. The wait ends as
# soon as each such process is gone, so after a crash it lasts only as long as
# the slowest one takes to exit. It lasts the whole 5 seconds only while such a
# process keeps running, such as an agent started with nohup, and then on each
# restore and doctor until that process ends. A process that takes longer to
# exit counts as running, and restore names its session and says to run it
# again.
LEAVING_WAIT_POLLS=25

# True while process $1 is the process that started at $2, and hasn't exited.
pid_runs_as() { [ "$(proc_start_of "$1")" = "$2" ] && ! process_exited "$1"; }

# Read pids from stdin, one on each line, and print each one whose process
# still runs, so its session counts as running. A process that has exited and
# hasn't been reaped is left out. One that process_leaving says looks like it
# is on its way out is waited for, all of them together, for up to
# LEAVING_WAIT_POLLS polls. It is left out if it is gone by then, as a process
# that the hangup ended is. It is printed if it still runs, as an agent
# started with nohup does, because its session is still in use. restore and
# doctor both ask this, so they agree on which sessions run.
#
# Each pid's start time is read first, and every pid is checked again after
# the wait, by its pid and that start time. So a process that exits during
# the wait isn't printed, though it didn't look like it was leaving, and
# neither is a process that took its pid in the meantime.
pids_running() {
  local pid start polls=0 waiting i
  local pids=() starts=() leaving=() leaving_starts=()
  while IFS= read -r pid; do
    case "$pid" in '' | *[!0-9]*) continue ;; esac
    start="$(proc_start_of "$pid")"
    [ -n "$start" ] || continue
    ! process_exited "$pid" || continue
    pids+=("$pid"); starts+=("$start")
    if process_leaving "$pid"; then
      leaving+=("$pid"); leaving_starts+=("$start")
    fi
  done
  [ "${#pids[@]}" -gt 0 ] || return 0
  if [ "${#leaving[@]}" -eq 0 ]; then
    printf '%s\n' "${pids[@]}"
    return 0
  fi
  while [ "$polls" -lt "$LEAVING_WAIT_POLLS" ]; do
    waiting=0
    for ((i = 0; i < ${#leaving[@]}; i++)); do
      ! pid_runs_as "${leaving[$i]}" "${leaving_starts[$i]}" || { waiting=1; break; }
    done
    [ "$waiting" -eq 1 ] || break
    sleep 0.2
    polls=$((polls + 1))
  done
  for ((i = 0; i < ${#pids[@]}; i++)); do
    ! pid_runs_as "${pids[$i]}" "${starts[$i]}" || printf '%s\n' "${pids[$i]}"
  done
  return 0
}

# Every path a process has open. The Codex kind finds a rollout file with it,
# because Codex's argv carries no session id for a fresh launch, and the
# Antigravity kind a lock file. On macOS lsof reads them, with -n and -P so
# that it doesn't look up a host name or a port name for each network
# connection the process holds. Only file paths are wanted, and each lookup
# can wait on a slow or unreachable resolver.
open_paths_of() {
  if [ "$UNAME" = "Darwin" ]; then
    lsof -n -P -p "$1" -Fn 2>/dev/null | sed -n 's/^n//p' || true
  else
    local fd
    for fd in /proc/"$1"/fd/*; do
      [ -e "$fd" ] || continue
      readlink "$fd" 2>/dev/null || true
    done
  fi
}

# The pid of each process of this user whose name is $1, one on each line.
# macOS's ps can give the name as a path, so the name is compared after its
# last /.
user_pids_named() {
  ps -A -o uid= -o pid= -o comm= 2>/dev/null | awk -v uid="$(id -u)" -v name="$1" '
    $1 == uid {
      comm = $0
      sub(/^ *[0-9]+ +[0-9]+ +/, "", comm)
      sub(/.*\//, "", comm)
      if (comm == name) print $2
    }' || true
}

# Full argv as a single space-separated string.
cmdline_of() {
  if [ "$UNAME" = "Darwin" ]; then
    ps -ww -p "$1" -o args= 2>/dev/null || true
  else
    tr '\0' ' ' < /proc/"$1"/cmdline 2>/dev/null || true
  fi
}

# The arguments process $1 was started with, one per element of the global
# ARGV array. Linux keeps each argument whole, so a prompt stays one element
# however many words or lines it has. macOS has only `ps`, which joins the
# arguments with spaces, so there each word of a prompt is an element of its
# own, and a flag written inside a prompt reads like a real one.
ARGV=()
argv_of() {
  ARGV=()
  local a
  if [ "$UNAME" = "Darwin" ]; then
    read -r -a ARGV <<<"$(ps -ww -p "$1" -o args= 2>/dev/null || true)"
  else
    # The braces make a missing file, from a process that has exited, a failed
    # command that `|| true` absorbs, rather than an error that ends the script.
    { while IFS= read -r -d '' a; do ARGV+=("$a"); done; } 2>/dev/null </proc/"$1"/cmdline || true
  fi
  return 0
}

# The session id a process was started with, read from its command line, or
# nothing: the id after `--resume`, `-r` or `--session-id`, and the id after the
# word given as $2, which is `resume` for `codex resume <id>` and
# `--conversation` for `agy --conversation <id>`. Only those positions count,
# because a UUID anywhere else, such as in a config file's path or a prompt,
# names something other than the session. `resume` is a Codex subcommand and
# means nothing to Claude Code, so a Claude command line is never read that
# way. A `--fork-session` launch runs under a new id, so it gives
# nothing. On macOS, a prompt that contains one of these words can still be
# mistaken for it; see argv_of.
uuid_from_pid() {
  local i prev="" resume_word="${2:---resume}"
  argv_of "$1"
  [ "${#ARGV[@]}" -gt 0 ] || return 0
  for i in "${ARGV[@]}"; do
    [ "$i" != "--fork-session" ] || return 0
  done
  for i in "${ARGV[@]}"; do
    case "$prev" in
      --resume | -r | --session-id | "$resume_word")
        if [[ "$i" =~ ^$UUID_RE$ ]]; then printf '%s\n' "$i"; return 0; fi
        ;;
    esac
    case "$i" in
      --resume=* | --session-id=* | "$resume_word"=*)
        if [[ "${i#*=}" =~ ^$UUID_RE$ ]]; then printf '%s\n' "${i#*=}"; return 0; fi
        ;;
    esac
    prev="$i"
  done
  return 0
}
