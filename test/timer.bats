#!/usr/bin/env bats
# bin/tmux-agent-panes-daemon, which re-saves on an interval.

load helpers

setup() { isolate; start_server; }
teardown() { cleanup; }

@test "the timer records a closed pane without a manual save" {
  a="$(new_uuid)"; b="$(new_uuid)"
  write_transcript "$a" "$HOME"; write_transcript "$b" "$HOME"
  claude_window pair "$a"
  claude_split pair "$b"
  tap save >/dev/null

  TMUX_AGENT_PANES_SYNC_INTERVAL=1 run "$DAEMON" start
  [ "$status" -eq 0 ]
  tx kill-pane -t "work:pair.1"
  wait_until 15 bash -c "[ \"\$(grep -c '\"session_id\"' '$(snapshot)')\" -eq 1 ]"
  # The timer logs a save's outcome after the save returns, so the snapshot
  # can change a moment before the log line appears.
  wait_until 10 log_has "saved 1 pane(s)"
}

@test "a second start leaves the one timer running" {
  TMUX_AGENT_PANES_SYNC_INTERVAL=5 "$DAEMON" start >/dev/null
  run "$DAEMON" start
  [ "$status" -eq 0 ]
  assert_contains "$output" "already running"
  run "$DAEMON" status
  assert_contains "$output" "Daemon is running"
}

@test "the timer refuses an interval it cannot use" {
  TMUX_AGENT_PANES_SYNC_INTERVAL=0 run "$DAEMON" start
  [ "$status" -eq 2 ]
  run "$DAEMON" status
  assert_contains "$output" "Daemon is not running"
}

@test "stop works even with a bad interval set" {
  TMUX_AGENT_PANES_SYNC_INTERVAL=5 "$DAEMON" start >/dev/null
  TMUX_AGENT_PANES_SYNC_INTERVAL=nonsense run "$DAEMON" stop
  [ "$status" -eq 0 ]
  run "$DAEMON" status
  assert_contains "$output" "Daemon is not running"
}

@test "a timer that cannot see a tmux server says so once" {
  # A tmux in front of the real one counts the timer's calls, one a cycle, so
  # the test can wait for three cycles rather than for a fixed time.
  mkdir -p "$HOME/counting-tmux"
  printf '#!/bin/sh\nprintf x >> "%s/tmux-calls"\nexec "%s" "$@"\n' "$HOME" "$(type -P tmux)" > "$HOME/counting-tmux/tmux"
  chmod +x "$HOME/counting-tmux/tmux"
  PATH="$HOME/counting-tmux:$PATH" TMUX_AGENT_PANES_SOCKET=no-such-server TMUX_AGENT_PANES_SYNC_INTERVAL=1 \
    "$DAEMON" start >/dev/null
  wait_until 30 bash -c "[ \"\$(wc -c < '$HOME/tmux-calls' 2>/dev/null || echo 0)\" -ge 3 ]"
  "$DAEMON" stop >/dev/null
  [ "$(daemon_log | grep -c 'no tmux server visible from this container')" -eq 1 ]
}

@test "start replaces a timer running in another container" {
  start_standin_timer
  run "$DAEMON" status
  assert_contains "$output" "ANOTHER container"

  run "$DAEMON" start
  [ "$status" -eq 0 ]
  # Gone, or left only as an unreaped child of this test, which ps shows as
  # defunct rather than with the timer's arguments.
  wait_until 5 bash -c "! ps -p $STANDIN -o args= 2>/dev/null | grep -q 'tmux-agent-panes-daemon _run'"
  run "$DAEMON" status
  assert_contains "$output" "Daemon is running"
}

@test "starts made at the same moment leave one timer" {
  # A shell profile that starts the timer runs once per terminal, so several
  # terminals opening together start it concurrently.
  for i in 1 2 3 4 5 6; do
    TMUX_AGENT_PANES_SYNC_INTERVAL=5 "$DAEMON" start >/dev/null 2>&1 &
  done
  wait
  [ "$(timers_running)" -eq 1 ]

  "$DAEMON" stop >/dev/null
  wait_until 10 no_timer_running
}

@test "concurrent starts leave one timer where mkdir doesn't fail on an existing directory" {
  racy="$(racy_mkdir)"
  for i in 1 2 3 4 5 6; do
    PATH="$racy:$PATH" TMUX_AGENT_PANES_SYNC_INTERVAL=5 "$DAEMON" start >/dev/null 2>&1 &
  done
  wait
  [ "$(timers_running)" -eq 1 ]

  "$DAEMON" stop >/dev/null
  wait_until 10 no_timer_running
}

@test "start says so when the start lock can't be created at all" {
  mkdir -p "$HOME/no-python"
  printf '#!/bin/sh\nexit 127\n' > "$HOME/no-python/python3"
  chmod +x "$HOME/no-python/python3"
  PATH="$HOME/no-python:$PATH" run "$DAEMON" start
  [ "$status" -ne 0 ]
  assert_contains "$output" "check that python3 is on PATH"
  refute_contains "$output" "too long"
  [ "$(timers_running)" -eq 0 ]
}

@test "stop leaves alone a process whose script has another name" {
  # A process whose arguments end in ` _run` but name another script, such as
  # a timer from a copy with a different name, is not this timer.
  old="$HOME/.stub/sleepers/old/other-daemon.sh"
  mkdir -p "$(dirname "$old")"
  printf 'while :; do sleep 1; done\n' > "$old"
  bash "$old" _run >/dev/null 2>&1 &
  oldpid=$!
  mkdir -p "$HOME/.local/state/tmux-agent-panes"
  echo "$oldpid" > "$HOME/.local/state/tmux-agent-panes/daemon.pid"

  run "$DAEMON" stop
  [ "$status" -eq 0 ]
  assert_contains "$output" "Daemon is not running"
  kill -0 "$oldpid"
  kill "$oldpid"
}

@test "restart waits for a start that holds the lock before stopping the timer" {
  TMUX_AGENT_PANES_SYNC_INTERVAL=5 "$DAEMON" start >/dev/null
  first="$(cat "$HOME/.local/state/tmux-agent-panes/daemon.pid")"
  # A start in progress holds this lock.
  mkdir "$HOME/.local/state/tmux-agent-panes/daemon.pid.starting"
  TMUX_AGENT_PANES_SYNC_INTERVAL=5 "$DAEMON" restart >/dev/null 2>&1 &
  restarter=$!
  sleep 2
  kill -0 "$first"
  rmdir "$HOME/.local/state/tmux-agent-panes/daemon.pid.starting"
  wait "$restarter"
  [ "$(timers_running)" -eq 1 ]
  [ "$(cat "$HOME/.local/state/tmux-agent-panes/daemon.pid")" != "$first" ]
}

@test "a tmux server that doesn't answer is logged as that, not as no server" {
  mkdir -p "$HOME/slow-tmux"
  printf '#!/bin/sh\nexec sleep 30\n' > "$HOME/slow-tmux/tmux"
  chmod +x "$HOME/slow-tmux/tmux"
  PATH="$HOME/slow-tmux:$PATH" TMUX_AGENT_PANES_SYNC_INTERVAL=1 "$DAEMON" start >/dev/null
  wait_until 20 log_has "didn't answer within 10 seconds"
  refute_contains "$(daemon_log)" "no tmux server visible"
}

timers_running() { test_timer_pids | wc -l | tr -d ' '; }
no_timer_running() { [ "$(timers_running)" -eq 0 ]; }

log_has() { daemon_log | grep -qF "$1"; }

@test "the timer and doctor honor a non-default XDG_STATE_HOME" {
  export XDG_STATE_HOME="$HOME/xdg-state"
  TMUX_AGENT_PANES_SYNC_INTERVAL=5 "$DAEMON" start >/dev/null
  [ -s "$HOME/xdg-state/tmux-agent-panes/daemon.pid" ]
  [ ! -e "$HOME/.local/state/tmux-agent-panes" ]
  pid="$(cat "$HOME/xdg-state/tmux-agent-panes/daemon.pid")"

  run tap doctor
  assert_contains "$output" "timer running (pid $pid)"
}

@test "a timer started by a relative path from any directory runs from HOME, by an absolute path" {
  # A timer keeps the directory it was started in. Once that is a deleted
  # worktree, every save it starts fails to read its directory.
  mkdir -p "$BATS_TEST_TMPDIR/worktree"
  cp -R "$REPO/bin" "$REPO/lib" "$BATS_TEST_TMPDIR/worktree/"
  ( cd "$BATS_TEST_TMPDIR/worktree" &&
    TMUX_AGENT_PANES_SYNC_INTERVAL=300 bin/tmux-agent-panes-daemon start >/dev/null )
  pid="$(cat "$HOME/.local/state/tmux-agent-panes/daemon.pid")"
  [ "$(cwd_of "$pid")" = "$(cd "$HOME" && pwd -P)" ]
  [ "$(ps -ww -p "$pid" -o args=)" = "bash $BATS_TEST_TMPDIR/worktree/bin/tmux-agent-panes-daemon _run" ]
}

@test "status leaves the pidfile alone" {
  # A start can write the pidfile between status finding no timer and status
  # acting on it, and the timer that start launched would then be lost.
  sleep 0 & gone=$!; wait "$gone"
  mkdir -p "$HOME/.local/state/tmux-agent-panes"
  echo "$gone" > "$HOME/.local/state/tmux-agent-panes/daemon.pid"
  run "$DAEMON" status
  assert_contains "$output" "Daemon is not running"
  [ "$(cat "$HOME/.local/state/tmux-agent-panes/daemon.pid")" = "$gone" ]
}

@test "start takes over a start lock left more than a minute ago" {
  # find's -mmin rounds to whole minutes, and some builds round 70 seconds
  # down to one, so the lock's age doesn't come from find.
  mkdir -p "$HOME/rounding-find" "$HOME/.local/state/tmux-agent-panes/daemon.pid.starting"
  printf '#!/bin/sh\nexit 0\n' > "$HOME/rounding-find/find"
  chmod +x "$HOME/rounding-find/find"
  python3 -c 'import os, sys, time; t = time.time() - 70; os.utime(sys.argv[1], (t, t))' \
    "$HOME/.local/state/tmux-agent-panes/daemon.pid.starting"

  PATH="$HOME/rounding-find:$PATH" TMUX_AGENT_PANES_SYNC_INTERVAL=300 run "$DAEMON" start
  [ "$status" -eq 0 ]
  refute_contains "$output" "too long"
  [ "$(timers_running)" -eq 1 ]
}

@test "stop leaves alone a process whose arguments only contain the timer's" {
  # Such as an editor open on the script, given a pid a timer once had.
  mkdir -p "$HOME/x"
  printf 'while :; do sleep 1; done\n' > "$HOME/x/tmux-agent-panes-daemon"
  bash "$HOME/x/tmux-agent-panes-daemon" _run --not-the-timer >/dev/null 2>&1 3>&- &
  other=$!
  mkdir -p "$HOME/.local/state/tmux-agent-panes"
  echo "$other" > "$HOME/.local/state/tmux-agent-panes/daemon.pid"

  run "$DAEMON" stop
  assert_contains "$output" "Daemon is not running"
  kill -0 "$other"
  kill "$other"
}

@test "an interrupted restart leaves no start lock behind" {
  TMUX_AGENT_PANES_SYNC_INTERVAL=300 "$DAEMON" start >/dev/null
  lock="$HOME/.local/state/tmux-agent-panes/daemon.pid.starting"
  TMUX_AGENT_PANES_SYNC_INTERVAL=300 "$DAEMON" restart >/dev/null 2>&1 3>&- &
  restarter=$!
  wait_until 10 test -d "$lock"
  sleep 0.3
  kill -TERM "$restarter"
  wait "$restarter" || true
  [ ! -e "$lock" ]
}

@test "stop ends a timer in the middle of a slow save at once, and the save with it" {
  slow="$BATS_TEST_TMPDIR/slow"
  mkdir -p "$slow/bin"
  cp -R "$REPO/lib" "$slow/"
  cp "$DAEMON" "$slow/bin/"
  printf '#!/usr/bin/env bash\necho "$$" > "%s/save.pid"\nexec sleep 37\n' "$HOME" > "$slow/bin/tmux-agent-panes"
  chmod +x "$slow/bin/tmux-agent-panes"
  TMUX_AGENT_PANES_SYNC_INTERVAL=300 "$slow/bin/tmux-agent-panes-daemon" start >/dev/null
  wait_until 15 test -s "$HOME/save.pid"

  run "$slow/bin/tmux-agent-panes-daemon" stop
  [ "$status" -eq 0 ]
  assert_contains "$output" "Daemon stopped"
  refute_contains "$output" "forced"
  wait_until 5 bash -c "! kill -0 $(cat "$HOME/save.pid") 2>/dev/null"
}

@test "restart --if-other-copy compares versions number by number" {
  run bash -c '
    source "$1"
    for pair in "0.3.0 0.3.1" "0.9.0 0.10.0" "0.4.0-rc.1 0.4.0" "1 1.0.1" "0.3.0 1.0.0"; do
      set -- $pair
      version_lower "$1" "$2" || echo "not lower: $pair"
    done
    for pair in "0.3.1 0.3.0" "0.3.0 0.3.0" "0.10.0 0.9.0" "0.4.0 0.4.0-rc.1" "0.4.0-rc.1 0.4.0-rc.2" "1.0 1" "dev 0.3.0" "0.3.0 dev"; do
      set -- $pair
      ! version_lower "$1" "$2" || echo "lower: $pair"
    done
    ! version_lower "" 0.3.0 || echo "lower: empty"' _ "$DAEMON"
  [ "$status" -eq 0 ]
  [ -z "$output" ]
}

@test "restart leaves a running timer alone when it couldn't start another" {
  TMUX_AGENT_PANES_SYNC_INTERVAL=300 "$DAEMON" start >/dev/null
  first="$(cat "$HOME/.local/state/tmux-agent-panes/daemon.pid")"
  PATH="$(path_without tmux)" TMUX_AGENT_PANES_SYNC_INTERVAL=300 run "$DAEMON" restart
  [ "$status" -eq 0 ]
  assert_contains "$output" "tmux is not installed"
  assert_contains "$output" "Leaving the running daemon alone (PID: $first)"
  kill -0 "$first"
  [ "$(timers_running)" -eq 1 ]
}

@test "with the opt-out marker, restart stops the timer and starts none" {
  TMUX_AGENT_PANES_SYNC_INTERVAL=300 "$DAEMON" start >/dev/null
  touch "$HOME/.claude/no-tmux-agent-panes"
  run "$DAEMON" restart
  [ "$status" -eq 0 ]
  assert_contains "$output" "Daemon stopped"
  assert_contains "$output" "disabled on this workspace"
  wait_until 10 no_timer_running
}

@test "the opt-out marker stops a start, and a running timer's saves" {
  touch "$HOME/.claude/no-tmux-agent-panes"
  TMUX_AGENT_PANES_SYNC_INTERVAL=1 run "$DAEMON" start
  [ "$status" -eq 0 ]
  assert_contains "$output" "disabled on this workspace"
  [ ! -e "$HOME/.local/state/tmux-agent-panes/daemon.pid" ]

  rm "$HOME/.claude/no-tmux-agent-panes"
  TMUX_AGENT_PANES_SYNC_INTERVAL=1 "$DAEMON" start >/dev/null
  touch "$HOME/.claude/no-tmux-agent-panes"
  wait_until 15 log_has "opted out ($HOME/.claude/no-tmux-agent-panes present) — skipping"
}

@test "status prints the running timer's interval, not the one in its own environment" {
  TMUX_AGENT_PANES_SYNC_INTERVAL=7 "$DAEMON" start >/dev/null
  # The timer records its interval once it has started up, which can be after
  # `start` returns.
  wait_until 10 grep -qx 7 "$HOME/.local/state/tmux-agent-panes/daemon.server"
  run "$DAEMON" status
  assert_contains "${lines[0]}" "interval 7s"
}

@test "restart makes the timer's state directory readable only by its owner" {
  TMUX_AGENT_PANES_SYNC_INTERVAL=300 run "$DAEMON" restart
  [ "$status" -eq 0 ]
  [ "$(mode_of "$HOME/.local/state/tmux-agent-panes")" = 700 ]
}

@test "the timer cuts its log back to the newest lines once it is twice as long" {
  log="$BATS_TEST_TMPDIR/daemon.log"
  run bash -c '
    source "$1"
    LOGFILE="$2" LOG_KEEP_LINES=3
    seq 1 6 > "$LOGFILE"
    trim_log
    [ "$(wc -l < "$LOGFILE" | tr -d " ")" -eq 6 ] || echo "trimmed at 6"
    seq 1 7 > "$LOGFILE"
    trim_log
    printf "%s " $(cat "$LOGFILE")
    [ ! -e "$LOGFILE.trim" ] || echo "left $LOGFILE.trim"' _ "$DAEMON" "$log"
  [ "$status" -eq 0 ]
  [ "$output" = "5 6 7 " ]
}

@test "the timer starts and saves with no timeout or gtimeout on PATH" {
  a="$(new_uuid)"
  write_transcript "$a" "$HOME"
  claude_window one "$a"
  PATH="$(path_without timeout gtimeout)" TMUX_AGENT_PANES_SYNC_INTERVAL=1 run "$DAEMON" start
  [ "$status" -eq 0 ]
  assert_contains "$output" "Daemon started"
  wait_until 15 log_has "saved 1 pane(s)"
}

# A copy of the scripts in directory $1, whose timer gives the probe of the
# tmux server $2 seconds and a save $3 seconds, so that a test of a probe or a
# save that runs over waits seconds rather than a minute.
limited_copy() {
  mkdir -p "$1"
  cp -R "$REPO/bin" "$REPO/lib" "$1/"
  sed -e "s/^PROBE_LIMIT_SECONDS=10\$/PROBE_LIMIT_SECONDS=$2/" -e "s/^SAVE_LIMIT_SECONDS=60\$/SAVE_LIMIT_SECONDS=$3/" \
    "$REPO/bin/tmux-agent-panes-daemon" > "$1/bin/tmux-agent-panes-daemon"
}

# True once every pid listed in file $1 is gone.
all_gone() {
  local pid
  for pid in $(cat "$1"); do ! kill -0 "$pid" 2>/dev/null || return 1; done
}

@test "a probe of the tmux server that runs over is stopped and logged, and the next cycle runs" {
  limited_copy "$BATS_TEST_TMPDIR/limited" 2 60
  # A tmux that records its pid, then hangs.
  mkdir -p "$HOME/hanging-tmux"
  printf '#!/bin/sh\necho "$$" >> "%s/probe.pids"\nexec "%s" 60\n' "$HOME" "$(type -P sleep)" > "$HOME/hanging-tmux/tmux"
  chmod +x "$HOME/hanging-tmux/tmux"
  PATH="$HOME/hanging-tmux:$(path_without timeout gtimeout)" TMUX_AGENT_PANES_SYNC_INTERVAL=1 \
    run "$BATS_TEST_TMPDIR/limited/bin/tmux-agent-panes-daemon" start
  [ "$status" -eq 0 ]
  wait_until 15 log_has "the tmux server didn't answer within 2 seconds — skipping this cycle"
  # A second probe is the next cycle, and by then the first has been stopped.
  wait_until 15 bash -c "[ \"\$(wc -l < '$HOME/probe.pids')\" -ge 2 ]"
  first="$(sed -n 1p "$HOME/probe.pids")"
  wait_until 5 bash -c "! kill -0 $first 2>/dev/null"
  "$BATS_TEST_TMPDIR/limited/bin/tmux-agent-panes-daemon" stop >/dev/null
  wait_until 5 all_gone "$HOME/probe.pids"
}

@test "a save that runs over is stopped and logged, and the next cycle runs" {
  limited_copy "$BATS_TEST_TMPDIR/limited" 10 2
  # A tool whose save records its pid, then hangs.
  printf '#!/bin/sh\necho "$$" >> "%s/save.pids"\nexec "%s" 60\n' "$HOME" "$(type -P sleep)" \
    > "$BATS_TEST_TMPDIR/limited/bin/tmux-agent-panes"
  PATH="$(path_without timeout gtimeout)" TMUX_AGENT_PANES_SYNC_INTERVAL=1 \
    run "$BATS_TEST_TMPDIR/limited/bin/tmux-agent-panes-daemon" start
  [ "$status" -eq 0 ]
  wait_until 15 log_has "save didn't finish within 2 seconds and was stopped"
  wait_until 15 bash -c "[ \"\$(wc -l < '$HOME/save.pids')\" -ge 2 ]"
  first="$(sed -n 1p "$HOME/save.pids")"
  wait_until 5 bash -c "! kill -0 $first 2>/dev/null"
  "$BATS_TEST_TMPDIR/limited/bin/tmux-agent-panes-daemon" stop >/dev/null
  wait_until 5 all_gone "$HOME/save.pids"
}

@test "a timer whose copy of run-limited.sh is removed while it runs logs that, not that there's no tmux server" {
  # A plugin update can remove an older version's directory while that
  # version's timer runs.
  limited_copy "$BATS_TEST_TMPDIR/removed" 10 60
  TMUX_AGENT_PANES_SYNC_INTERVAL=1 run "$BATS_TEST_TMPDIR/removed/bin/tmux-agent-panes-daemon" start
  [ "$status" -eq 0 ]
  # The timer names the file by its path with symlinks resolved, and on macOS
  # the test's directory is under /var, a symlink to /private/var.
  helper="$(cd -P "$BATS_TEST_TMPDIR/removed/lib/tmux-agent-panes" && pwd)/run-limited.sh"
  rm "$helper"
  wait_until 15 log_has "can't read $helper"
  "$BATS_TEST_TMPDIR/removed/bin/tmux-agent-panes-daemon" stop >/dev/null
  refute_contains "$(daemon_log)" "no tmux server visible"
}

@test "a probe that run_limited can't run is logged as that, not as no tmux server" {
  # A ps that reports the wrong process group, so run_limited gives up on every
  # call and returns 125. It answers the timer's other questions truthfully.
  mkdir -p "$HOME/pgid-ps"
  printf '#!/bin/sh\ncase "$*" in *pgid=*) echo "    1"; exit 0 ;; esac\nexec "%s" "$@"\n' "$(type -P ps)" > "$HOME/pgid-ps/ps"
  chmod +x "$HOME/pgid-ps/ps"
  PATH="$HOME/pgid-ps:$PATH" TMUX_AGENT_PANES_SYNC_INTERVAL=1 run "$DAEMON" start
  [ "$status" -eq 0 ]
  wait_until 15 log_has "run_limited couldn't run the check of the tmux server"
  "$DAEMON" stop >/dev/null
  assert_contains "$(daemon_log)" "job control didn't give the command a process group of its own"
  refute_contains "$(daemon_log)" "no tmux server visible"
}

@test "a timer started through a symlink finds run-limited.sh and saves" {
  a="$(new_uuid)"
  write_transcript "$a" "$HOME"
  claude_window one "$a"
  # The timer looks for the tool beside the path it was started by.
  mkdir -p "$HOME/links"
  ln -s "$REPO/bin/tmux-agent-panes-daemon" "$HOME/links/tmux-agent-panes-daemon"
  ln -s "$TOOL" "$HOME/links/tmux-agent-panes"
  TMUX_AGENT_PANES_SYNC_INTERVAL=1 run "$HOME/links/tmux-agent-panes-daemon" start
  [ "$status" -eq 0 ]
  assert_contains "$output" "Daemon started"
  wait_until 15 log_has "saved 1 pane(s)"
  "$HOME/links/tmux-agent-panes-daemon" stop >/dev/null
}

@test "a timer started through a chain of symlinks finds run-limited.sh and saves" {
  a="$(new_uuid)"
  write_transcript "$a" "$HOME"
  claude_window one "$a"
  # One absolute link and one relative link, each named as the timer is,
  # because that name is how a timer's process is told from others.
  mkdir -p "$HOME/first" "$HOME/second"
  ln -s "$REPO/bin/tmux-agent-panes-daemon" "$HOME/second/tmux-agent-panes-daemon"
  ln -s ../second/tmux-agent-panes-daemon "$HOME/first/tmux-agent-panes-daemon"
  ln -s "$TOOL" "$HOME/first/tmux-agent-panes"
  TMUX_AGENT_PANES_SYNC_INTERVAL=1 run "$HOME/first/tmux-agent-panes-daemon" start
  [ "$status" -eq 0 ]
  assert_contains "$output" "Daemon started"
  wait_until 15 log_has "saved 1 pane(s)"
  "$HOME/first/tmux-agent-panes-daemon" stop >/dev/null
}

@test "a copy of the timer with no lib directory says so and doesn't start" {
  mkdir -p "$BATS_TEST_TMPDIR/nolib"
  cp -R "$REPO/bin" "$BATS_TEST_TMPDIR/nolib/"
  TMUX_AGENT_PANES_SYNC_INTERVAL=1 run "$BATS_TEST_TMPDIR/nolib/bin/tmux-agent-panes-daemon" start
  [ "$status" -eq 0 ]
  assert_contains "$output" "Can't find lib/tmux-agent-panes/run-limited.sh beside the bin directory of $BATS_TEST_TMPDIR/nolib/bin/tmux-agent-panes-daemon"
  [ "$(timers_running)" -eq 0 ]
  [ ! -e "$HOME/.local/state/tmux-agent-panes/daemon.pid" ]
}
