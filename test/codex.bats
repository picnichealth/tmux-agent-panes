#!/usr/bin/env bats
# Codex panes: found by the rollout file the process holds open, or, when a
# shared server runs the session, by the name in the pane's title.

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

@test "a CODEX_HOME in the tool's own environment is carried into the launch line" {
  export CODEX_HOME="$HOME/codex-elsewhere"
  id="$(new_uuid)"; write_rollout "$id" "$HOME" >/dev/null
  mkdir -p "$CODEX_HOME"
  mv "$HOME/.codex/sessions" "$CODEX_HOME/sessions"
  tx new-window -d -t work -n cx "CODEX_HOME=$CODEX_HOME codex resume $id"
  wait_until 10 codex_running
  tap save >/dev/null
  assert_contains "$(snapshot_panes)" "codex $id"
  tx kill-server

  run tap restore
  [ "$status" -eq 0 ]
  typed() { tx capture-pane -p -J -t work:1 | grep -q "env CODEX_HOME=$CODEX_HOME codex resume $id"; }
  wait_until 10 typed
}

@test "two Codex panes saved with one session id resume it once" {
  id="$(new_uuid)"; write_rollout "$id" "$HOME" >/dev/null
  tx new-window -d -t work -n cx "codex resume $id"
  tx new-window -d -t work -n cx2 "codex resume $id"
  wait_until 10 two_codex_running
  tap save >/dev/null
  [ "$(snapshot_panes | grep -c "codex $id")" -eq 2 ]
  tx kill-server
  : > "$HOME/stub-launches.log"

  run tap restore
  [ "$status" -eq 0 ]
  [ "$(grep -c -- ":: codex resume $id" "$HOME/stub-launches.log")" -eq 1 ]
  assert_contains "$output" "which another pane is resuming — starting a fresh codex"
}
two_codex_running() { [ "$(pgrep -f "$HOME/.stub/sleepers/codex" | wc -l | tr -d ' ')" -ge 2 ]; }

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
    "exec 3<\"$sub_rollout\" 4<\"$parent_rollout\"; exec \"$HOME/.stub/sleepers/codex\" \"$HOME/.stub/sleep-for\" 900"
  # Not codex_running: this pane's own shell has the sleeper's path in its
  # arguments, so pgrep matches it before the exec.
  wait_until 10 pane_runs work:cx codex

  run tap save
  [ "$status" -eq 0 ]
  assert_contains "$output" "saved 1 pane(s)"
  assert_contains "$(snapshot_panes)" "codex $parent"
  refute_contains "$(snapshot_panes)" "$sub"
}

@test "a Codex client is matched to the server's session by directory and name" {
  id="$(new_uuid)"; rollout="$(write_rollout "$id" "$HOME")"
  write_thread "$id" "Fix the tests" "$HOME"
  start_codex_server "$rollout"
  codex_client_pane cx "Fix the tests | project"
  wait_until 10 codex_running

  run tap save
  [ "$status" -eq 0 ]
  assert_contains "$(snapshot_panes)" "codex $id"
}

@test "a spinner in the title doesn't stop the match" {
  id="$(new_uuid)"; rollout="$(write_rollout "$id" "$HOME")"
  write_thread "$id" "Fix the tests" "$HOME"
  start_codex_server "$rollout"
  codex_client_pane cx "⠋ Fix the tests | project"

  tap save >/dev/null
  assert_contains "$(snapshot_panes)" "codex $id"
}

@test "two Codex clients in one directory each get their own session" {
  a="$(new_uuid)"; b="$(new_uuid)"
  ra="$(write_rollout "$a" "$HOME")"; rb="$(write_rollout "$b" "$HOME")"
  write_thread "$a" "First task" "$HOME"
  write_thread "$b" "Second task" "$HOME"
  start_codex_server "$ra" "$rb"
  codex_client_pane one "First task | project"
  codex_client_pane two "Second task | project"

  tap save >/dev/null
  panes="$(snapshot_panes)"
  assert_contains "$panes" "codex $a"
  assert_contains "$panes" "codex $b"
}

@test "two open sessions with one name and directory are left unidentified" {
  a="$(new_uuid)"; b="$(new_uuid)"
  ra="$(write_rollout "$a" "$HOME")"; rb="$(write_rollout "$b" "$HOME")"
  write_thread "$a" "Same name" "$HOME"
  write_thread "$b" "Same name" "$HOME"
  start_codex_server "$ra" "$rb"
  codex_client_pane cx "Same name | project"

  run tap save
  assert_contains "$output" "has no recoverable codex session id"
  assert_contains "$output" "leaving the snapshot untouched"
}

@test "a session the server doesn't have open is not matched by name" {
  old="$(new_uuid)"; write_rollout "$old" "$HOME" >/dev/null
  write_thread "$old" "Fix the tests" "$HOME"
  start_codex_server
  codex_client_pane cx "Fix the tests | project"

  run tap save
  assert_contains "$output" "has no recoverable codex session id"
}

@test "a session in another directory is not matched by name" {
  id="$(new_uuid)"; rollout="$(write_rollout "$id" /tmp)"
  write_thread "$id" "Fix the tests" /tmp
  start_codex_server "$rollout"
  codex_client_pane cx "Fix the tests | project"

  run tap save
  assert_contains "$output" "has no recoverable codex session id"
}

@test "a sub-agent's thread is not matched by name" {
  parent="$(new_uuid)"; child="$(new_uuid)"
  rp="$(write_rollout "$parent" "$HOME")"; rc="$(write_rollout "$child" "$HOME" "$parent")"
  write_thread "$parent" "Parent task" "$HOME"
  write_thread "$child" "Child task" "$HOME" "$parent"
  start_codex_server "$rp" "$rc"
  codex_client_pane cx "Child task | project"

  run tap save
  assert_contains "$output" "has no recoverable codex session id"
}

@test "a resumed Codex client Codex hasn't named yet is found by its command line" {
  id="$(new_uuid)"; rollout="$(write_rollout "$id" "$HOME")"
  write_thread "$id" "" "$HOME"
  start_codex_server "$rollout"
  codex_client_pane cx "project" "resume $id"

  tap save >/dev/null
  assert_contains "$(snapshot_panes)" "codex $id"
}

@test "restore doesn't resume a session a live Codex client already has" {
  id="$(new_uuid)"; rollout="$(write_rollout "$id" "$HOME")"
  write_thread "$id" "Fix the tests" "$HOME"
  start_codex_server "$rollout"
  codex_client_pane cx "Fix the tests | project"
  tap save >/dev/null
  : > "$HOME/stub-launches.log"

  run tap restore
  [ "$status" -eq 0 ]
  refute_contains "$(launches)" "codex resume"
}

# A client restore started with `codex resume <id>`, while no server pid file
# lets save match it by name. save records no id for it, because the id in
# its command line can be stale. restore counts that id as running all the
# same, as it does for the other kinds: a stale id can only stop a resume.
@test "restore doesn't resume a session a restored Codex client runs when the name lookup can't run" {
  id="$(new_uuid)"; write_rollout "$id" "$HOME" >/dev/null
  write_thread "$id" "Fix the tests" "$HOME"
  mkdir -p "$(SNAPSHOT_DIR)"
  python3 - "$(snapshot)" "$HOME" "$id" <<'PY'
import json, sys
path, home, sid = sys.argv[1:4]
panes = [{"session_id": sid, "name": None, "cwd": home, "repo": "",
          "title": "Fix the tests | project", "active": True, "tool": "codex", "status": None}]
json.dump({"version": 1, "sessions": [{"name": "work", "windows": [
    {"index": "1", "name": "cx", "layout": "", "panes": panes}]}]}, open(path, "w"))
PY
  codex_client_pane cx "Fix the tests | project" "resume $id"
  wait_until 10 pane_runs work:cx codex
  # No server has started, so there is no pid file to find it by.
  [ ! -e "$HOME/.codex/app-server-daemon/daemon.pid" ]
  : > "$HOME/stub-launches.log"

  run tap restore
  [ "$status" -eq 0 ]
  refute_contains "$(launches)" "codex resume $id"
}

@test "doctor counts a live Codex client's session" {
  id="$(new_uuid)"; rollout="$(write_rollout "$id" "$HOME")"
  write_thread "$id" "Fix the tests" "$HOME"
  start_codex_server "$rollout"
  codex_client_pane cx "Fix the tests | project"
  tap save >/dev/null

  run tap doctor
  assert_contains "$output" "all 1 live session(s) appear in a snapshot"
}

@test "a Codex client waiting for an answer keeps its session" {
  id="$(new_uuid)"; rollout="$(write_rollout "$id" "$HOME")"
  write_thread "$id" "Fix the tests" "$HOME"
  start_codex_server "$rollout"
  codex_client_pane cx "[ ! ] Action Required | Fix the tests | project"

  tap save >/dev/null
  assert_contains "$(snapshot_panes)" "codex $id"
}

@test "the blink in the Action Required title doesn't stop the match" {
  id="$(new_uuid)"; rollout="$(write_rollout "$id" "$HOME")"
  write_thread "$id" "Fix the tests" "$HOME"
  start_codex_server "$rollout"
  codex_client_pane cx "[ . ] Action Required | Fix the tests | project"

  tap save >/dev/null
  assert_contains "$(snapshot_panes)" "codex $id"
}

@test "restore doesn't resume a session whose client is waiting for an answer" {
  id="$(new_uuid)"; rollout="$(write_rollout "$id" "$HOME")"
  write_thread "$id" "Fix the tests" "$HOME"
  start_codex_server "$rollout"
  codex_client_pane cx "Fix the tests | project"
  tap save >/dev/null
  tx select-pane -t work:cx -T "[ ! ] Action Required | Fix the tests | project"
  : > "$HOME/stub-launches.log"

  run tap restore
  [ "$status" -eq 0 ]
  refute_contains "$(launches)" "codex resume"
}

@test "a name too long for the title is matched by what the title shows" {
  name="Refactor the snapshot writer so that every generation is pruned"
  id="$(new_uuid)"; rollout="$(write_rollout "$id" "$HOME")"
  write_thread "$id" "$name" "$HOME"
  start_codex_server "$rollout"
  codex_client_pane cx "${name:0:45}... | project"

  tap save >/dev/null
  assert_contains "$(snapshot_panes)" "codex $id"
}

@test "a name of exactly 48 characters isn't truncated" {
  name="Refactor the snapshot writer so generations prun"
  [ "${#name}" -eq 48 ]
  id="$(new_uuid)"; rollout="$(write_rollout "$id" "$HOME")"
  write_thread "$id" "$name" "$HOME"
  start_codex_server "$rollout"
  codex_client_pane cx "$name | project"

  tap save >/dev/null
  assert_contains "$(snapshot_panes)" "codex $id"
}

@test "a name that starts with punctuation is matched" {
  id="$(new_uuid)"; rollout="$(write_rollout "$id" "$HOME")"
  write_thread "$id" "[WIP] fix tests" "$HOME"
  start_codex_server "$rollout"
  codex_client_pane cx "[ ! ] Action Required | [WIP] fix tests | project"

  tap save >/dev/null
  assert_contains "$(snapshot_panes)" "codex $id"
}

@test "a save skipped after a restore doesn't bring back a removed snapshot" {
  id="$(new_uuid)"; rollout="$(write_rollout "$id" "$HOME")"
  write_thread "$id" "Fix the tests" "$HOME"
  start_codex_server "$rollout"
  codex_client_pane cx "Fix the tests | project"
  tap save >/dev/null
  : > "$(SNAPSHOT_DIR)/.state.restoring"
  rm -f "$(snapshot)"

  run tap save
  [ "$status" -eq 0 ]
  assert_contains "$output" "still settling"
  [ ! -e "$(snapshot)" ]

  clear_settling
  tap save >/dev/null
  assert_contains "$(snapshot_panes)" "codex $id"
}

@test "a restored client on a conversation with another name isn't saved under the old id" {
  old="$(new_uuid)"; new="$(new_uuid)"
  ro="$(write_rollout "$old" "$HOME")"; rn="$(write_rollout "$new" "$HOME")"
  write_thread "$old" "First task" "$HOME"
  write_thread "$new" "Second task" "$HOME"
  other="$(new_uuid)"; rx="$(write_rollout "$other" "$HOME")"
  write_thread "$other" "Second task" "$HOME"
  start_codex_server "$ro" "$rn" "$rx"
  codex_client_pane cx "Second task | project" "resume $old"

  run tap save
  assert_contains "$output" "has no recoverable codex session id"
}

@test "a restored client that started a new conversation isn't saved under the old id" {
  old="$(new_uuid)"; ro="$(write_rollout "$old" "$HOME")"
  write_thread "$old" "First task" "$HOME"
  start_codex_server "$ro"
  codex_client_pane cx "project" "resume $old"

  run tap save
  assert_contains "$output" "has no recoverable codex session id"
}

@test "a restored client that left an unnamed conversation with /new isn't saved under the old id" {
  old="$(new_uuid)"; new="$(new_uuid)"
  ro="$(write_rollout "$old" "$HOME")"; rn="$(write_rollout "$new" "$HOME")"
  write_thread "$old" "" "$HOME"
  write_thread "$new" "" "$HOME"
  start_codex_server "$ro" "$rn"
  codex_client_pane cx "project" "resume $old"

  run tap save
  assert_contains "$output" "has no recoverable codex session id"
}

@test "a restored client that moved on isn't saved under the old id when the server holds no rollouts" {
  old="$(new_uuid)"; write_rollout "$old" "$HOME" >/dev/null
  write_thread "$old" "First task" "$HOME"
  start_codex_server
  codex_client_pane cx "project" "resume $old"

  run tap save
  assert_contains "$output" "has no recoverable codex session id"
}

@test "an unnamed session in another directory leaves a restored client's id alone" {
  id="$(new_uuid)"; other="$(new_uuid)"
  mkdir -p "$HOME/elsewhere"
  ri="$(write_rollout "$id" "$HOME")"; ro="$(write_rollout "$other" "$HOME/elsewhere")"
  write_thread "$id" "" "$HOME"
  write_thread "$other" "" "$HOME/elsewhere"
  start_codex_server "$ri" "$ro"
  codex_client_pane cx "project" "resume $id"

  tap save >/dev/null
  assert_contains "$(snapshot_panes)" "codex $id"
}

@test "a restored client is left unidentified when its name is ambiguous" {
  a="$(new_uuid)"; b="$(new_uuid)"
  ra="$(write_rollout "$a" "$HOME")"; rb="$(write_rollout "$b" "$HOME")"
  write_thread "$a" "Same name" "$HOME"
  write_thread "$b" "Same name" "$HOME"
  start_codex_server "$ra" "$rb"
  codex_client_pane cx "Same name | project" "resume $a"

  run tap save
  assert_contains "$output" "has no recoverable codex session id"
}

# A restored client that has moved on: the id in its command line is out of date,
# and only the lookup can show that.
restored_client_that_moved_on() {
  old="$(new_uuid)"; ro="$(write_rollout "$old" "$HOME")"
  write_thread "$old" "First task" "$HOME"
  start_codex_server "$ro"
  codex_client_pane cx "project" "resume $old"
}

@test "a command-line id isn't trusted when a query on the state database fails" {
  restored_client_that_moved_on
  python3 -c 'import sqlite3, sys; sqlite3.connect(sys.argv[1]).execute("drop table thread_spawn_edges")' \
    "$HOME/.codex/state_5.sqlite"

  run tap save
  assert_contains "$output" "has no recoverable codex session id"
}

@test "a command-line id isn't trusted when there's no state database" {
  restored_client_that_moved_on
  rm "$HOME/.codex/state_5.sqlite"

  run tap save
  assert_contains "$output" "has no recoverable codex session id"
}

@test "a command-line id isn't trusted when the server's pid file is gone" {
  restored_client_that_moved_on
  rm "$HOME/.codex/app-server-daemon/daemon.pid"

  run tap save
  assert_contains "$output" "has no recoverable codex session id"
}

@test "a Codex process holding two sessions' rollouts is saved with no id, and save warns" {
  a="$(new_uuid)"; b="$(new_uuid)"
  ra="$(write_rollout "$a" "$HOME")"; rb="$(write_rollout "$b" "$HOME")"
  # The shared server has one of them open under the name in the pane's
  # title, which the lookup by name would otherwise settle on.
  write_thread "$a" "Shown name" "$HOME"
  start_codex_server "$ra"
  tx new-window -d -t work -n two -c "$HOME" \
    "exec 3<\"$ra\" 4<\"$rb\"; exec \"$HOME/.stub/sleepers/codex\" \"$HOME/.stub/sleep-for\" 900"
  wait_until 10 pane_runs work:two codex
  tx select-pane -t work:two -T "Shown name | project"
  # A prompted Claude session beside it, so the save writes a snapshot.
  c="$(new_uuid)"; write_transcript "$c" "$HOME"
  claude_window one "$c"

  run tap save
  [ "$status" -eq 0 ]
  assert_contains "$output" "has no recoverable codex session id"
  assert_contains "$(snapshot_panes)" "codex None"
  refute_contains "$(snapshot_panes)" "$a"
  refute_contains "$(snapshot_panes)" "$b"
}

@test "restore doesn't resume either session of a live Codex process holding two" {
  a="$(new_uuid)"; b="$(new_uuid)"
  ra="$(write_rollout "$a" "$HOME")"; rb="$(write_rollout "$b" "$HOME")"
  tx new-window -d -t work -n two -c "$HOME" \
    "exec 3<\"$ra\" 4<\"$rb\"; exec \"$HOME/.stub/sleepers/codex\" \"$HOME/.stub/sleep-for\" 900"
  wait_until 10 pane_runs work:two codex
  # A snapshot from before the process held both, with each of them in a pane.
  mkdir -p "$(SNAPSHOT_DIR)"
  python3 - "$(snapshot)" "$a" "$b" "$HOME" <<'PY'
import json, sys
path, sa, sb, home = sys.argv[1:5]
panes = [{"session_id": sid, "name": None, "cwd": home, "repo": "", "title": "t",
          "active": True, "tool": "codex", "status": None} for sid in (sa, sb)]
json.dump({"version": 1, "sessions": [{"name": "work", "windows": [
    {"index": "7", "name": "older", "layout": "", "panes": panes}]}]}, open(path, "w"))
PY
  : > "$HOME/stub-launches.log"

  run tap restore
  [ "$status" -eq 0 ]
  refute_contains "$(cat "$HOME/stub-launches.log")" "codex resume $a"
  refute_contains "$(cat "$HOME/stub-launches.log")" "codex resume $b"
}
