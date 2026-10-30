#!/usr/bin/env bats
# Codex panes: found by the rollout file the process holds open.

load helpers

setup() { isolate; start_server; }
teardown() { cleanup; }

launches() { cat "$HOME/stub-launches.log"; }

@test "a Codex pane is saved with its session id" {
  id="$(new_uuid)"; write_rollout "$id" "$HOME" >/dev/null
  tx new-window -d -t work -n cx "codex resume $id"
  wait_until 10 codex_running

  run tap save
  [ "$status" -eq 0 ]
  assert_contains "$output" "saved 1 pane(s)"
  assert_contains "$(snapshot_panes)" "codex $id"
  run tap list
  assert_contains "$output" "[codex]"
}

@test "a Codex pane is restored with codex resume" {
  id="$(new_uuid)"; write_rollout "$id" "$HOME" >/dev/null
  tx new-window -d -t work -n cx "codex resume $id"
  wait_until 10 codex_running
  tap save >/dev/null
  tx kill-server
  : > "$HOME/stub-launches.log"

  run tap restore
  [ "$status" -eq 0 ]
  assert_contains "$(launches)" ":: codex resume $id"
}

@test "a Codex session whose rollout is gone comes back as a fresh codex" {
  id="$(new_uuid)"; rollout="$(write_rollout "$id" "$HOME")"
  tx new-window -d -t work -n cx "codex resume $id"
  wait_until 10 codex_running
  tap save >/dev/null
  tx kill-server
  rm "$rollout"
  : > "$HOME/stub-launches.log"

  run tap restore
  assert_contains "$output" "has no rollout for codex session $id — starting a fresh codex"
  [ "$(sed -n 's/^.* :: //p' "$HOME/stub-launches.log")" = "codex " ]
}

@test "a Codex session with a sub-agent is saved as the parent session" {
  parent="$(new_uuid)"; sub="$(new_uuid)"
  parent_rollout="$(write_rollout "$parent" "$HOME")"
  sub_rollout="$(write_rollout "$sub" "$HOME" "$parent")"
  # The sub-agent's rollout on the lower descriptor, so it is read first.
  tx new-window -d -t work -n cx \
    "exec 3<\"$sub_rollout\" 4<\"$parent_rollout\"; exec \"$HOME/.stub/sleepers/codex\" 900"
  # Not codex_running: this pane's own shell has the sleeper's path in its
  # arguments, so pgrep matches it before the exec.
  wait_until 10 pane_runs work:cx codex

  run tap save
  [ "$status" -eq 0 ]
  assert_contains "$output" "saved 1 pane(s)"
  assert_contains "$(snapshot_panes)" "codex $parent"
  refute_contains "$(snapshot_panes)" "$sub"
}
