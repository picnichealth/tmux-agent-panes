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

@test "concurrent starts leave one timer where mkdir doesn't fail on an existing directory" {
  racy="$(racy_mkdir)"
  for i in 1 2 3 4 5 6; do
    PATH="$racy:$PATH" TMUX_CLAUDE_PANES_SYNC_INTERVAL=5 "$DAEMON" start >/dev/null 2>&1 &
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

@test "stop stops a timer started under the project's earlier name" {
  # A copy of the timer from before the rename: its script has the old name,
  # and it writes the same pidfile.
  old="$HOME/.stub/sleepers/old/tmux-claude-panes-daemon.sh"
  mkdir -p "$(dirname "$old")"
  printf 'while :; do sleep 1; done\n' > "$old"
  bash "$old" _run >/dev/null 2>&1 &
  oldpid=$!
  mkdir -p "$HOME/.local/share/tmux-claude-panes"
  echo "$oldpid" > "$HOME/.local/share/tmux-claude-panes/daemon.pid"

  run "$DAEMON" stop
  [ "$status" -eq 0 ]
  assert_contains "$output" "Daemon stopped"
  wait_until 5 bash -c "! kill -0 $oldpid 2>/dev/null || ps -p $oldpid -o stat= | grep -q Z"
}

@test "restart waits for a start that holds the lock before stopping the timer" {
  TMUX_CLAUDE_PANES_SYNC_INTERVAL=5 "$DAEMON" start >/dev/null
  first="$(cat "$HOME/.local/share/tmux-claude-panes/daemon.pid")"
  # A start in progress holds this lock.
  mkdir "$HOME/.local/share/tmux-claude-panes/daemon.pid.starting"
  TMUX_CLAUDE_PANES_SYNC_INTERVAL=5 "$DAEMON" restart >/dev/null 2>&1 &
  restarter=$!
  sleep 2
  kill -0 "$first"
  rmdir "$HOME/.local/share/tmux-claude-panes/daemon.pid.starting"
  wait "$restarter"
  [ "$(timers_running)" -eq 1 ]
  [ "$(cat "$HOME/.local/share/tmux-claude-panes/daemon.pid")" != "$first" ]
}

@test "a tmux server that doesn't answer is logged as that, not as no server" {
  mkdir -p "$HOME/slow-tmux"
  printf '#!/bin/sh\nexec sleep 30\n' > "$HOME/slow-tmux/tmux"
  chmod +x "$HOME/slow-tmux/tmux"
  PATH="$HOME/slow-tmux:$PATH" TMUX_CLAUDE_PANES_SYNC_INTERVAL=1 "$DAEMON" start >/dev/null
  wait_until 20 log_has "didn't answer within 10 seconds"
  refute_contains "$(daemon_log)" "no tmux server visible"
}

timers_running() { test_timer_pids | wc -l | tr -d ' '; }
no_timer_running() { [ "$(timers_running)" -eq 0 ]; }

log_has() { daemon_log | grep -qF "$1"; }
