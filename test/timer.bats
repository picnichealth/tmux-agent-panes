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

  TMUX_CLAUDE_PANES_SYNC_INTERVAL=1 run "$DAEMON" start
  [ "$status" -eq 0 ]
  tx kill-pane -t "work:pair.1"
  wait_until 15 bash -c "[ \"\$(grep -c '\"session_id\"' '$(snapshot)')\" -eq 1 ]"
  # The timer logs a save's outcome after the save returns, so the snapshot
  # can change a moment before the log line appears.
  wait_until 10 log_has "saved 1 pane(s)"
}

@test "a second start leaves the one timer running" {
  TMUX_CLAUDE_PANES_SYNC_INTERVAL=5 "$DAEMON" start >/dev/null
  run "$DAEMON" start
  [ "$status" -eq 0 ]
  assert_contains "$output" "already running"
  run "$DAEMON" status
  assert_contains "$output" "Daemon is running"
}

@test "the timer refuses an interval it cannot use" {
  TMUX_CLAUDE_PANES_SYNC_INTERVAL=0 run "$DAEMON" start
  [ "$status" -eq 2 ]
  run "$DAEMON" status
  refute_contains "$output" "Daemon is running"
}

@test "stop works even with a bad interval set" {
  TMUX_CLAUDE_PANES_SYNC_INTERVAL=5 "$DAEMON" start >/dev/null
  TMUX_CLAUDE_PANES_SYNC_INTERVAL=nonsense run "$DAEMON" stop
  [ "$status" -eq 0 ]
  run "$DAEMON" status
  refute_contains "$output" "Daemon is running"
}

@test "a timer that cannot see a tmux server says so once" {
  TMUX_CLAUDE_PANES_SOCKET=no-such-server TMUX_CLAUDE_PANES_SYNC_INTERVAL=1 "$DAEMON" start >/dev/null
  sleep 4
  "$DAEMON" stop >/dev/null
  [ "$(daemon_log | grep -c 'no tmux server visible from this container')" -eq 1 ]
}

@test "start replaces a timer running in another container (Linux)" {
  can_unshare || skip "this machine doesn't allow an unprivileged mount namespace"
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
    TMUX_CLAUDE_PANES_SYNC_INTERVAL=5 "$DAEMON" start >/dev/null 2>&1 &
  done
  wait
  [ "$(timers_running)" -eq 1 ]

  "$DAEMON" stop >/dev/null
  wait_until 10 no_timer_running
}

timers_running() { pgrep -f "$DAEMON _run" | wc -l | tr -d ' '; }
no_timer_running() { [ "$(timers_running)" -eq 0 ]; }

log_has() { daemon_log | grep -qF "$1"; }
