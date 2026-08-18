#!/usr/bin/env bash
#
# tmux-claude-panes-daemon.sh — re-snapshot every live Claude window on a timer.
#
#   tmux-claude-panes-daemon.sh start|stop|status|restart
#
# Why a timer, when a save already runs on SessionStart:
#
# `save` only fires when a Claude session STARTS (or is cleared/resumed/forked)
# in a tmux pane. Nothing fires when a pane goes AWAY. So closing a pane leaves
# the snapshot describing a window that no longer exists, and it stays that way
# until you happen to start another session there — which might be hours, or
# never. Reboot inside that window and `restore` puts back the pane you
# deliberately closed.
#
# The first attempt at this was a tmux `window-layout-changed` hook, which fires
# the moment a pane closes. It was withdrawn: a hook that runs a save per layout
# change is triggered by the very thing it reacts to, so a burst of window
# activity spawns an unbounded number of concurrent saves. Each one held a tmux
# client and its python3 children while queueing on the snapshot lock, and the
# workspace container was OOM-killed repeatedly.
#
# A timer has neither property. One process, guarded by a pidfile; a fixed rate
# that does not depend on what tmux is doing; and nothing to bail out of, so it
# cannot be blocked before it can decide to stand down — which is the second bug
# the hook turned out to have. The cost is latency: a closed pane is recorded
# within one interval rather than within seconds.
#
# One instance, guarded by a pidfile. The sleep runs in the background and the
# loop `wait`s on it, so a stop is answered promptly rather than after the rest
# of an interval.
# The pidfile's identity check reads
# `ps` rather than /proc, for the portability reason pid_is_daemon explains.

set -uo pipefail

INTERVAL="${TMUX_CLAUDE_PANES_SYNC_INTERVAL:-300}"   # 5 min
# The interval is handed straight to `sleep`, and the loop below does not stop
# on a failed one — this script sets `-u` and `-o pipefail` but not `-e`. So a
# `0`, a negative number, or a typo would return immediately and spin the loop,
# running a save continuously. The override is documented and typed by hand for
# testing, which is what makes a bad value worth catching here rather than
# leaving to a reader of the log.
#
# Called from the two subcommands that consume the interval rather than at load,
# so a bad value cannot stop you from stopping the daemon you already started —
# which is exactly the moment a hand-typed value is most likely to be wrong.
validate_interval() {
  case "$INTERVAL" in
    '' | *[!0-9]*)
      echo "TMUX_CLAUDE_PANES_SYNC_INTERVAL must be a whole number of seconds, got '$INTERVAL'" >&2
      exit 2
      ;;
  esac
  if [ "$INTERVAL" -lt 1 ]; then
    echo "TMUX_CLAUDE_PANES_SYNC_INTERVAL must be at least 1 second, got '$INTERVAL'" >&2
    exit 2
  fi
}
PIDFILE="${HOME}/.local/share/tmux-claude-panes/daemon.pid"
LOGFILE="${HOME}/.local/share/tmux-claude-panes/daemon.log"
OPTOUT_MARKER="${HOME}/.claude/no-tmux-claude-panes"

# Resolved once so the daemon keeps working if the checkout moves underneath it.
TOOL=""
for d in "$HOME/src/tmux-agent-panes"; do
  if [ -x "$d/bin/tmux-claude-panes" ]; then TOOL="$d/bin/tmux-claude-panes"; break; fi
done

# `timeout` is GNU coreutils. macOS ships neither, and installs it as `gtimeout`
# when someone adds coreutils by hand. Resolved once here rather than assumed at
# the call site, because bounding the save is not optional — `start_daemon`
# declines when neither exists rather than running a save that can wedge
# forever.
TIMEOUT_BIN=""
for c in timeout gtimeout; do
  if command -v "$c" >/dev/null 2>&1; then TIMEOUT_BIN="$c"; break; fi
done

log() { echo "[$(date '+%Y-%m-%d %H:%M:%S')] $*"; }

# ─── Liveness ────────────────────────────────────────────────────────────────

# Identity, not just existence: the pidfile lives on the persistent home volume,
# so a stored pid can outlive its process and be reused by something unrelated.
# `ps -ww -p ... -o args=` rather than /proc/<pid>/cmdline, which macOS does not
# have. Reading /proc made this answer "not running" for every pid off Linux, and
# every part of the lifecycle follows from that one answer: `start` spawned the
# daemon and then reported failure, `status` and `stop` could not see it, and a
# second `start` spawned another beside the first. `bin/tmux-claude-panes` set
# the precedent for this form in its own `cmdline_of`. `-ww` matters: without it
# `ps` truncates argv to the terminal width when stdout is a tty, and the script
# name falls off the end.
pid_is_daemon() {
  [ -n "$1" ] && kill -0 "$1" 2>/dev/null || return 1
  # Captured and matched with `case` rather than piped into `grep -q`, which
  # exits on the first match and can SIGPIPE `ps` — under `pipefail` that turns
  # a match into a pipeline failure, inverting the answer.
  local args
  args="$(ps -ww -p "$1" -o args= 2>/dev/null || true)"
  # Matched through the `_run` subcommand, not on the script name alone: an
  # editor open on this file, a shellcheck run against it, or a concurrent
  # `status` all carry the name in their argv, and a recycled pid landing on one
  # of those would report a stopped timer as running — or, from `stop`, signal
  # something unrelated. The real daemon is always `bash <path>/...-daemon.sh _run`.
  case "$args" in *tmux-claude-panes-daemon.sh\ _run*) return 0 ;; esac
  return 1
}

is_running() {
  [ -f "$PIDFILE" ] || return 1
  local pid; pid=$(cat "$PIDFILE" 2>/dev/null)
  pid_is_daemon "$pid"
}

# Same container, not merely same machine. This daemon reaches tmux through a
# unix socket under /tmp, and a Kubernetes pod gives each of its containers a
# private /tmp while sharing the home volume and the PID namespace. So a daemon
# started in a sidecar writes
# its pidfile where we can read it and answers `kill -0` and `ps` from here,
# while being structurally unable to see the tmux server this container runs.
# Comparing mount namespaces is what separates "a daemon is running" from "a
# daemon is running somewhere it can work".
#
# "Cannot tell" has to mean "same". macOS has no /proc at all, and treating an
# unreadable link as a foreign daemon there would leave `stop` and `status`
# unable to find their own — a worse failure than the one this guards against.
pid_is_local() {
  local mine theirs
  mine="$(readlink "/proc/self/ns/mnt" 2>/dev/null)" || return 0
  theirs="$(readlink "/proc/$1/ns/mnt" 2>/dev/null)" || return 0
  [ -n "$mine" ] && [ -n "$theirs" ] || return 0
  [ "$mine" = "$theirs" ]
}

# What `start` asks, because a daemon in another container is not a reason to
# stand down — it is the reason to replace one. `stop` deliberately keeps asking
# the broader `is_running`, since a daemon we cannot use is still one we can
# signal, and leaving it behind would mean two daemons sharing one pidfile.
is_running_here() {
  is_running || return 1
  pid_is_local "$(cat "$PIDFILE" 2>/dev/null)"
}

# ─── The cycle ───────────────────────────────────────────────────────────────

# The socket has to be selected the same way the tool selects it, or the probe
# and the save ask two different servers: the tool routes every tmux call
# through `tmux -L "$TMUX_CLAUDE_PANES_SOCKET"` when that variable is set, which
# is what a test run does to point the timer at a throwaway server.
tmux_server_visible() {
  if [ -n "${TMUX_CLAUDE_PANES_SOCKET:-}" ]; then
    tmux -L "$TMUX_CLAUDE_PANES_SOCKET" list-panes -a >/dev/null 2>&1
  else
    tmux list-panes -a >/dev/null 2>&1
  fi
}

# Whether the last cycle could see a server: "" before the first cycle, then yes
# or no. Deliberately not `local` to run_cycle — it is what makes the log record
# a change rather than a state.
TMUX_SERVER_SEEN=""

# One save records the whole tmux state — every session, window and pane. It
# used to loop windows and call `save <name>` per window, because a snapshot was
# one file per window; now there is a single snapshot and `save` takes no name.
run_cycle() {
  [ -n "$TOOL" ] || { log "no tmux-claude-panes on this machine — nothing to do"; return 0; }
  command -v tmux >/dev/null 2>&1 || { log "tmux is not on PATH — nothing to snapshot"; return 0; }
  if [ -e "$OPTOUT_MARKER" ]; then
    log "opted out ($OPTOUT_MARKER present) — skipping"
    return 0
  fi
  # No tmux server is the normal state on a fresh workspace, not an error — but
  # it is not a state to pass over in silence either. A cycle that returns
  # without writing anything leaves a log holding nothing but "Daemon started",
  # which reads exactly like a timer that never ran, and that is what hid a
  # daemon started in a container with no tmux socket: it stood down on every
  # cycle for days while `status` and `doctor` called it running.
  #
  # The TRANSITION is what gets logged, not the state, so a workspace that comes
  # up before its first tmux session does not pay a line every interval. The
  # first cycle always counts as a transition, so a daemon that can never see a
  # server says so once, at the top of its log. A server appearing needs no line
  # of its own: the save that follows is the record.
  if ! tmux_server_visible; then
    if [ "$TMUX_SERVER_SEEN" != "no" ]; then
      TMUX_SERVER_SEEN=no
      log "no tmux server visible from this container — nothing to snapshot"
    fi
    return 0
  fi
  TMUX_SERVER_SEEN=yes

  # Bounded: a save wedged against an unresponsive tmux server is how the
  # withdrawn layout hook accumulated processes, and a cycle that never returns
  # stops being periodic.
  #
  # Logged whole rather than first-line-only. `save` writes a per-pane `warn:`
  # line to stderr before anything else, so keeping only the first line reports
  # that warning in place of the outcome — and on the failure branch, in place of
  # the reason the save died. This log is the only record that the timer ran.
  local out
  if out="$("$TIMEOUT_BIN" 60 "$TOOL" save 2>&1)"; then
    log "$out"
  else
    log "save failed: $out"
  fi
}

run_daemon() {
  validate_interval
  log "Daemon started (PID: $$, interval: ${INTERVAL}s, tool: ${TOOL:-none})"

  cleanup() {
    trap - TERM INT EXIT
    log "Daemon stopping..."
    [ -n "${SLEEP_PID:-}" ] && kill "$SLEEP_PID" 2>/dev/null
    rm -f "$PIDFILE"
    exit 0
  }
  trap cleanup TERM INT EXIT

  # A backgrounded sleep with `wait`, not a foreground one: bash defers traps
  # until the foreground command finishes, so `stop` would go unanswered for up
  # to a full interval and every stop would escalate to SIGKILL.
  while true; do
    run_cycle
    sleep "$INTERVAL" &
    SLEEP_PID=$!
    wait "$SLEEP_PID"
    SLEEP_PID=""
  done
}

# ─── Lifecycle ───────────────────────────────────────────────────────────────

start_daemon() {
  validate_interval
  # The snapshot the tool writes is mode 0600, because it records session ids,
  # working directories and conversation titles. The log carries a subset of the
  # same content — a save's warnings quote pane titles — so it is created under
  # the same restriction rather than under the workspace's 022 default.
  umask 077
  if [ -e "$OPTOUT_MARKER" ]; then
    # Exit 0 on purpose: workspace setup auto-runs `start`, and an opted-out
    # workspace declining is success, not failure.
    echo "tmux-claude-panes is disabled on this workspace ($OPTOUT_MARKER) — not starting."
    return 0
  fi
  # A workspace with no tmux is a normal state, not a broken one — exit 0 so
  # setup does not report a failure for a machine that simply does not use it.
  if ! command -v tmux >/dev/null 2>&1; then
    echo "tmux is not installed — nothing to snapshot, not starting."
    return 0
  fi
  if [ -z "$TOOL" ]; then
    echo "No tmux-claude-panes checkout found — not starting."
    return 0
  fi
  # Same shape as the two declines above: a machine without a bounded-run
  # command is a machine this daemon should not run on, not a failure of setup.
  # Declining before the `nohup` below is the point — a check that ran after it
  # would leave a spawned process behind.
  if [ -z "$TIMEOUT_BIN" ]; then
    echo "Neither 'timeout' nor 'gtimeout' is on PATH, so a save cannot be bounded — not starting."
    return 0
  fi
  if is_running_here; then
    echo "Daemon is already running (PID: $(cat "$PIDFILE"))"
    return 0
  fi
  # A daemon in another container cannot reach this container's tmux server, so
  # standing down for one would mean no timed snapshots at all. Stop it rather
  # than start a second beside it: the two would share a pidfile, and whichever
  # exited first would take with it the file the other is identified by.
  if is_running; then
    echo "Daemon (PID: $(cat "$PIDFILE")) is running in another container, where it cannot reach this tmux server — replacing it."
    stop_daemon || return 1
  fi

  mkdir -p "$(dirname "$PIDFILE")" "$(dirname "$LOGFILE")"
  echo "Starting tmux-claude-panes daemon..."
  nohup bash "$0" _run >> "$LOGFILE" 2>&1 &
  echo $! > "$PIDFILE"

  sleep 1
  if is_running; then
    echo "Daemon started (PID: $(cat "$PIDFILE")), interval ${INTERVAL}s"
    echo "Logs: $LOGFILE"
  else
    echo "Warning: daemon may have failed to start. Check logs: $LOGFILE"
    return 1
  fi
}

stop_daemon() {
  if ! is_running; then
    echo "Daemon is not running"
    rm -f "$PIDFILE"
    return 0
  fi
  local pid; pid=$(cat "$PIDFILE")
  echo "Stopping daemon (PID: $pid)..."
  kill "$pid" 2>/dev/null || true

  # "Stopped" has to mean the process is gone: kill(2) only queues the signal,
  # and the TERM trap removes the pidfile while the process is still exiting.
  for _ in $(seq 1 50); do
    if ! pid_is_daemon "$pid"; then
      rm -f "$PIDFILE"; echo "Daemon stopped"; return 0
    fi
    sleep 0.1
  done
  # Escalate only while the pid still belongs to this daemon — after a 5s wait
  # it could have died and had its pid recycled by something unrelated.
  pid_is_daemon "$pid" && kill -9 "$pid" 2>/dev/null
  for _ in $(seq 1 50); do
    if ! pid_is_daemon "$pid"; then
      rm -f "$PIDFILE"; echo "Daemon stopped (forced)"; return 0
    fi
    sleep 0.1
  done
  # Survived SIGKILL. Keep the pidfile: removing it would hide a live daemon
  # from `start`, which would then run a second one beside it.
  echo "Daemon (PID: $pid) did not exit after SIGKILL" >&2
  return 1
}

status_daemon() {
  if is_running_here; then
    echo "Daemon is running (PID: $(cat "$PIDFILE")), interval ${INTERVAL}s"
  elif is_running; then
    # Keep the pidfile: the daemon it names is alive, and a `start` from here
    # needs it to find and stop that daemon.
    echo "Daemon (PID: $(cat "$PIDFILE")) is running in ANOTHER container, where it cannot reach this container's tmux server — it snapshots nothing."
    echo "Replace it with: $0 start"   # full path, not the basename: this script is not on PATH
  else
    echo "Daemon is not running"
    rm -f "$PIDFILE" 2>/dev/null || true
  fi
  echo "Tool:   ${TOOL:-none found}"
  echo "Opt out: touch $OPTOUT_MARKER"
  echo ""
  echo "Recent logs:"
  tail -10 "$LOGFILE" 2>/dev/null || echo "No logs yet"
}

# ─── Main ────────────────────────────────────────────────────────────────────

if [[ "${BASH_SOURCE[0]}" == "${0}" ]]; then
  case "${1:-}" in
    start)   start_daemon ;;
    stop)    stop_daemon ;;
    status)  status_daemon ;;
    # Two guards, in this order. The interval is checked before anything stops,
    # because start_daemon would otherwise reject it after the stop and leave
    # nothing running. Then bail if the old daemon outlived `stop`: it kept its
    # pidfile on purpose, so start_daemon would report "already running" and
    # restart would exit 0 having restarted nothing.
    restart) validate_interval; stop_daemon || exit 1; sleep 1; start_daemon ;;
    _run)    run_daemon ;;
    *) echo "Usage: $(basename "$0") start|stop|status|restart" >&2; exit 2 ;;
  esac
fi
