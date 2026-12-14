#!/usr/bin/env bats
# run_limited, in lib/tmux-agent-panes/run-limited.sh, which runs a command
# with a time limit. helpers.bash sources it.

load helpers

# For `run -127`, which checks a command's exit status.
bats_require_minimum_version 1.5.0

setup() { isolate; }
teardown() {
  # A process a test left running on purpose, such as one that left the
  # command's process group, by the pid it recorded.
  local f
  for f in "$HOME"/keep-*.pid; do
    [ -s "$f" ] && kill "$(cat "$f")" 2>/dev/null
  done
  cleanup
}

# True once process $1 is gone.
gone() { ! kill -0 "$1" 2>/dev/null; }

# The real sleep, by its path, so that a stand-in for sleep on PATH doesn't
# see the calls a test makes on purpose.
SLEEP="$(type -P sleep)"

@test "run_limited returns the status of a command that finishes in time" {
  run run_limited 5 true
  [ "$status" -eq 0 ]
  run run_limited 5 sh -c 'exit 7'
  [ "$status" -eq 7 ]
  run run_limited 5 sh -c 'exit 255'
  [ "$status" -eq 255 ]
  run -127 run_limited 5 no-such-command-here
}

@test "run_limited returns 128 plus the signal's number for a command a signal ended" {
  run run_limited 5 sh -c 'kill -TERM $$'
  [ "$status" -eq 143 ]
  run run_limited 5 sh -c 'kill -KILL $$'
  [ "$status" -eq 137 ]
}

@test "run_limited returns as soon as the command does" {
  local start="$SECONDS"
  run_limited 30 true
  [ $((SECONDS - start)) -le 2 ]
}

@test "run_limited stops a command that runs over, and returns 124" {
  local start="$SECONDS"
  run run_limited 1 sh -c "echo \$\$ > '$HOME/cmd.pid'; exec '$SLEEP' 60"
  [ "$status" -eq 124 ]
  [ $((SECONDS - start)) -ge 1 ] && [ $((SECONDS - start)) -le 6 ]
  wait_until 5 gone "$(cat "$HOME/cmd.pid")"
}

@test "run_limited kills a command that ignores TERM" {
  local start="$SECONDS"
  run run_limited 1 sh -c "trap '' TERM; echo \$\$ > '$HOME/cmd.pid'; while :; do '$SLEEP' 1; done"
  [ "$status" -eq 124 ]
  # One second of limit, then up to RUN_LIMITED_GRACE_SECONDS for the TERM.
  [ $((SECONDS - start)) -ge 2 ] && [ $((SECONDS - start)) -le 8 ]
  wait_until 5 gone "$(cat "$HOME/cmd.pid")"
}

@test "run_limited stops the command's children in its process group" {
  run run_limited 1 sh -c "'$SLEEP' 60 & echo \$! > '$HOME/child.pid'; wait"
  [ "$status" -eq 124 ]
  wait_until 5 gone "$(cat "$HOME/child.pid")"
}

# A child that calls setsid leaves the process group, so the signals, which go
# to the group, don't reach it. macOS has no setsid command.
@test "a child that leaves the process group with setsid outlives an overrun" {
  type -P setsid >/dev/null || skip "no setsid on this system"
  run run_limited 1 sh -c "setsid '$SLEEP' 60 >/dev/null 2>&1 & echo \$! > '$HOME/keep-setsid.pid'; wait"
  [ "$status" -eq 124 ]
  sleep 1
  kill -0 "$(cat "$HOME/keep-setsid.pid")"
}

@test "a child the command leaves running when it finishes in time keeps running" {
  local start="$SECONDS"
  run run_limited 30 sh -c "'$SLEEP' 60 >/dev/null 2>&1 & echo \$! > '$HOME/keep-child.pid'"
  [ "$status" -eq 0 ]
  [ $((SECONDS - start)) -le 2 ]
  kill -0 "$(cat "$HOME/keep-child.pid")"
}

@test "run_limited starts no sleep, and leaves no process behind, when the command finishes or is stopped" {
  # A sleep on PATH that records each call. The helper waits with `read -t`,
  # so it is never called.
  mkdir -p "$HOME/sleep-stub"
  printf '#!/bin/sh\necho called >> "%s/sleep-calls"\nexec "%s" "$@"\n' "$HOME" "$SLEEP" > "$HOME/sleep-stub/sleep"
  chmod +x "$HOME/sleep-stub/sleep"
  local in_time over
  # The command records its process group, and the shell that calls
  # run_limited lists what is left once it returns.
  in_time="ps -o pgid= -p \$\$ > '$HOME/pgid'; exit 3"
  over="ps -o pgid= -p \$\$ > '$HOME/pgid'; exec '$SLEEP' 60"
  for cmd in "$in_time" "$over"; do
    rm -f "$HOME/pgid"
    run env PATH="$HOME/sleep-stub:$PATH" bash -c '
      . "$1"
      run_limited 2 sh -c "$2"
      echo "status $?"
      pgid="$(cat "$3/pgid")"
      ps -A -o pid= -o ppid= -o pgid= -o args= > "$3/ps.out"
      awk -v g="${pgid// /}" -v c="$$" '\''$3 == g || ($2 == c && $4 != "ps") { print }'\'' "$3/ps.out"' \
      _ "$TOOL_LIB/run-limited.sh" "$cmd" "$HOME"
    [ "$status" -eq 0 ]
    [ "${lines[0]}" = "status 3" ] || [ "${lines[0]}" = "status 124" ]
    [ "${#lines[@]}" -eq 1 ]
  done
  [ ! -e "$HOME/sleep-calls" ]
}

@test "run_limited passes stdin, stdout and stderr through" {
  run bash -c '. "$1"; printf "in\n" | run_limited 5 sh -c "read line; echo \"out \$line\"; echo err >&2" 2>"$2"' \
    _ "$TOOL_LIB/run-limited.sh" "$HOME/stderr"
  [ "$status" -eq 0 ]
  [ "$output" = "out in" ]
  [ "$(cat "$HOME/stderr")" = "err" ]
}

@test "run_limited passes a large stdout through without blocking" {
  run bash -c '. "$1"; run_limited 20 python3 -I -c "import sys; sys.stdout.write(\"x\" * 4000000)" | wc -c' \
    _ "$TOOL_LIB/run-limited.sh"
  [ "$status" -eq 0 ]
  [ "$(echo "$output" | tr -d ' ')" = 4000000 ]
}

@test "the command keeps the caller's working directory and environment" {
  mkdir -p "$HOME/here"
  cd "$HOME/here"
  RUN_LIMITED_TEST_VALUE="a value" run run_limited 5 sh -c 'pwd; echo "$RUN_LIMITED_TEST_VALUE"'
  [ "$status" -eq 0 ]
  [ "${lines[0]}" = "$(pwd)" ]
  [ "${lines[1]}" = "a value" ]
}

@test "run_limited rejects a limit that isn't a whole number of 1 or more, and a missing command" {
  local limit
  for limit in 0 -1 1.5 abc ""; do
    run run_limited "$limit" touch "$HOME/ran"
    [ "$status" -eq 125 ]
    assert_contains "$output" "run_limited: usage:"
  done
  run run_limited 5
  [ "$status" -eq 125 ]
  [ ! -e "$HOME/ran" ]
}

@test "run_limited works in a caller with set -e, set -u and pipefail" {
  run bash -euo pipefail -c '
    . "$1"
    run_limited 5 true
    out="$(run_limited 5 echo hello)"
    rc=0
    run_limited 1 "$2" 30 || rc=$?
    echo "$out $rc"' _ "$TOOL_LIB/run-limited.sh" "$SLEEP"
  [ "$status" -eq 0 ]
  [ "$output" = "hello 124" ]
}

# The caller runs in the background, as the timer runs its save, and is
# killed with TERM, as `stop` kills it, and with KILL, which it can't trap.
@test "the command stops soon after the shell that called run_limited is killed" {
  local sig caller
  for sig in TERM KILL; do
    rm -f "$HOME/cmd.pid"
    bash -c '. "$1"; run_limited 60 sh -c "echo \$\$ > \"\$0\"; exec \"\$1\" 60" "$2" "$3"' \
      _ "$TOOL_LIB/run-limited.sh" "$HOME/cmd.pid" "$SLEEP" >/dev/null 2>&1 3>&- &
    caller=$!
    wait_until 10 test -s "$HOME/cmd.pid"
    kill "-$sig" "$caller"
    # About a second for the watcher to notice, and up to two more for TERM.
    wait_until 6 gone "$(cat "$HOME/cmd.pid")"
    wait "$caller" || true
  done
}

# A status that arrives while a read times out can be split. The watcher's
# timed read waits for the empty line before the status, which can't be split.
# When a timeout drops that empty line, the status line that follows it is
# read whole.
@test "the watcher reads a status line that arrives in two pieces, or without the empty line before it" {
  run bash -c '. "$1"; { "$2" 0.5; printf "\n4"; "$2" 1.5; printf "2\n"; } | run_limited_watch 10 "$$"' \
    _ "$TOOL_LIB/run-limited.sh" "$SLEEP"
  [ "$output" = 42 ]
  run bash -c '. "$1"; { "$2" 1.5; printf "42\n"; } | run_limited_watch 10 "$$"' \
    _ "$TOOL_LIB/run-limited.sh" "$SLEEP"
  [ "$output" = 42 ]
}

# The watcher signals its group with `kill 0`, so a process group of its own
# is what keeps the signals from the caller.
@test "the watcher signals only a process group of its own" {
  run bash -c '. "$1"; run_limited_in_own_group' _ "$TOOL_LIB/run-limited.sh"
  [ "$status" -eq 1 ]
  run bash -c 'set -m; bash -c ". \"\$0\"; run_limited_in_own_group" "$1" & wait $!' _ "$TOOL_LIB/run-limited.sh"
  [ "$status" -eq 0 ]
}

# On macOS, the setpgid call that bash's job control makes in a new process
# sometimes fails, and bash prints "child setpgid (<pid> to <pgid>):
# Operation not permitted" to that process's stderr. strace makes every
# setpgid call fail, so the command's subshell leads no process group of its
# own. The message stays out of the caller's stderr, and the command isn't run.
@test "job control's messages don't reach the caller, and a command with no process group of its own isn't run" {
  type -P strace >/dev/null || skip "no strace on this system"
  strace -f -o /dev/null true 2>/dev/null || skip "strace can't trace here"
  run strace -f -o /dev/null -e trace=setpgid -e inject=setpgid:error=EPERM \
    bash -c '. "$1"; run_limited 5 sh -c "echo ran >> \"\$0\"; echo err >&2" "$2" 2>"$3"' \
    _ "$TOOL_LIB/run-limited.sh" "$HOME/ran" "$HOME/stderr"
  [ "$(cat "$HOME/stderr")" = "run_limited: job control didn't give the command a process group of its own, so it wasn't run" ]
  [ "$status" -eq 125 ]
  [ ! -e "$HOME/ran" ]
}

# A ps on PATH that reports the wrong process group for the first $1 calls,
# then runs the real ps. Only the subshell's check calls ps when the command
# finishes in time.
lying_ps() {
  local real
  real="$(type -P ps)"
  mkdir -p "$HOME/ps-stub"
  echo "$1" > "$HOME/ps-lies"
  printf '#!/bin/sh\nleft="$(cat "%s/ps-lies")"\nif [ "$left" -gt 0 ]; then\n  echo $((left - 1)) > "%s/ps-lies"\n  echo "    1"\n  exit 0\nfi\nexec "%s" "$@"\n' \
    "$HOME" "$HOME" "$real" > "$HOME/ps-stub/ps"
  chmod +x "$HOME/ps-stub/ps"
}

@test "run_limited sets up again when the command's subshell doesn't lead its own process group" {
  lying_ps 2
  run env PATH="$HOME/ps-stub:$PATH" bash -c '. "$1"; run_limited 5 sh -c "echo ran >> \"\$0\"; exit 3" "$2"' \
    _ "$TOOL_LIB/run-limited.sh" "$HOME/ran"
  [ "$status" -eq 3 ]
  [ "$(cat "$HOME/ran")" = ran ]
}

@test "run_limited gives up after three tries, and doesn't run the command" {
  lying_ps 3
  run env PATH="$HOME/ps-stub:$PATH" bash -c '. "$1"; run_limited 5 sh -c "echo ran >> \"\$0\"" "$2" 2>"$3"' \
    _ "$TOOL_LIB/run-limited.sh" "$HOME/ran" "$HOME/stderr"
  [ "$status" -eq 125 ]
  [ "$(cat "$HOME/stderr")" = "run_limited: job control didn't give the command a process group of its own, so it wasn't run" ]
  [ ! -e "$HOME/ran" ]
}

# The message above is intermittent on macOS. Many calls give it many chances
# to appear, and the caller's stderr must hold only the command's own output.
@test "over many calls, the caller's stderr holds only the command's own output" {
  run bash -c '. "$1"; i=0; while [ "$i" -lt 200 ]; do run_limited 5 sh -c "echo err >&2" || exit 1; i=$((i + 1)); done 2>"$2"' \
    _ "$TOOL_LIB/run-limited.sh" "$HOME/stderr"
  [ "$status" -eq 0 ]
  [ "$(grep -c . "$HOME/stderr")" -eq 200 ]
  [ "$(grep -vc '^err$' "$HOME/stderr")" -eq 0 ]
}
