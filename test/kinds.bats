#!/usr/bin/env bats
# The table of agent kinds: what every kind has to supply, and what a pane's
# tool may be.

load helpers

setup() { isolate; start_server; }
teardown() { cleanup; }

launches() { cat "$HOME/stub-launches.log"; }

# A snapshot of one pane, with the tool given.
write_snapshot_with_tool() {
  mkdir -p "$(SNAPSHOT_DIR)"
  python3 - "$(snapshot)" "$1" "$2" "$HOME" <<'PY'
import json, sys
path, tool, a, home = sys.argv[1:5]
json.dump({"version": 1, "sessions": [{"name": "work", "windows": [{
    "index": "1", "name": "main", "layout": "",
    "panes": [{"session_id": a, "name": "saved", "cwd": home, "title": "saved",
               "active": True, "tool": tool}],
}]}]}, open(path, "w"))
PY
}

# Add a Claude pane on session $1 to the snapshot's one window.
add_claude_pane() {
  python3 - "$(snapshot)" "$1" "$HOME" <<'PY'
import json, sys
path, b, home = sys.argv[1:4]
d = json.load(open(path))
d["sessions"][0]["windows"][0]["panes"].append(
    {"session_id": b, "name": "known", "cwd": home, "title": "known", "active": True, "tool": "claude"})
json.dump(d, open(path, "w"))
PY
}

@test "every agent kind supplies each function that save and restore call" {
  run bash -c '
    source "$1"
    for entry in $AGENT_KINDS; do
      kind="${entry%%:*}"
      for question in session_for_pid live_sessions launch_cwd has_activity unresolved_note plan_launch; do
        declare -F "agent_${kind}_${question}" >/dev/null || echo "missing: agent_${kind}_${question}"
      done
    done' _ "$TOOL"
  [ "$status" -eq 0 ]
  [ -z "$output" ]
}

@test "every agent kind's process name is its own" {
  run bash -c '
    source "$1"
    for entry in $AGENT_KINDS; do echo "${entry#*:}"; done | sort | uniq -d' _ "$TOOL"
  [ "$status" -eq 0 ]
  [ -z "$output" ]
}

@test "a kind's name and its process name are read from the right side of its entry" {
  # Both kinds in the table have one word for the two, so a table of its own.
  run bash -c '
    source "$1"
    AGENT_KINDS="demo:demoproc"
    comm_of() { echo demoproc; }
    agent_pid_for_pane 1
    is_agent_kind demo && echo "demo is a kind"
    is_agent_kind demoproc || echo "demoproc is no kind"' _ "$TOOL"
  [ "$status" -eq 0 ]
  assert_contains "$output" "1"$'\t'"demo"
  assert_contains "$output" "demo is a kind"
  assert_contains "$output" "demoproc is no kind"
}

@test "a pane whose tool is no kind in the table is skipped, and the rest is restored" {
  a="$(new_uuid)"; b="$(new_uuid)"
  write_transcript "$a" "$HOME"; write_transcript "$b" "$HOME"
  write_snapshot_with_tool "unknown" "$a"
  add_claude_pane "$b"
  tx kill-server

  run tap restore
  [ "$status" -eq 0 ]
  assert_contains "$output" "skip: pane 'saved' was saved as a 'unknown' pane, an agent this copy of tmux-agent-panes doesn't know"
  assert_contains "$output" "(1 pane(s) skipped for an agent this copy doesn't know)"
  refute_contains "$output" "no agent in"
  assert_contains "$(launches)" ":: --resume $b"
  refute_contains "$(launches)" "$a"
}

@test "a restore that skipped a pane of an unknown kind doesn't attach over the line that names it" {
  command -v script >/dev/null || skip "no script command"
  a="$(new_uuid)"; b="$(new_uuid)"
  write_transcript "$a" "$HOME"; write_transcript "$b" "$HOME"
  write_snapshot_with_tool "unknown" "$a"
  add_claude_pane "$b"
  tx kill-server

  run restore_on_a_terminal
  assert_contains "$output" "skip: pane 'saved' was saved as a 'unknown' pane"
  assert_contains "$output" "(1 pane(s) skipped for an agent this copy doesn't know)"
  assert_contains "$output" "attach with: tmux"
  refute_contains "$output" "attaching to"
}

@test "restore says when the rest of the snapshot is running and a pane's kind is unknown" {
  a="$(new_uuid)"; b="$(new_uuid)"
  write_transcript "$a" "$HOME"; write_transcript "$b" "$HOME"
  claude_window known "$b"
  write_snapshot_with_tool "unknown" "$a"
  add_claude_pane "$b"
  : > "$HOME/stub-launches.log"

  run tap restore
  [ "$status" -eq 0 ]
  assert_contains "$output" "already restored — 1 session(s) in the snapshot are running (1 pane(s) skipped for an agent this copy doesn't know):
  claude session 'known' ($b)
If one of them was still exiting, run tmux-agent-panes restore again to resume it, before the next save.
After that save, which replaces the snapshot, use restore --at with the newest generation from before this restore, which list --all shows."
  [ ! -s "$HOME/stub-launches.log" ]
}

@test "a row whose tool is no kind never names a function, whatever the plan let through" {
  # restore_one_window builds the function's name, so it checks the tool
  # itself. A window with no pane left to start fails before any tmux call.
  run bash -c '
    source "$1"
    us=$(printf "\037")
    restore_one_window 0 work main "" 1 "id${us}name${us}/tmp${us}${us}title${us}nope${us}idle${us}"' _ "$TOOL"
  [ "$status" -eq 1 ]
  refute_contains "$output" "command not found"
}

@test "a tool in a snapshot never becomes part of a command" {
  a="$(new_uuid)"; write_transcript "$a" "$HOME"
  # With no check, this value would name the function to call.
  write_snapshot_with_tool 'codex_plan_launch; touch "$HOME/typed"; agent_claude' "$a"
  tx kill-server

  run tap restore
  [ "$status" -ne 0 ]
  assert_contains "$output" "nothing to restore: 1 pane(s) were saved as an agent this copy doesn't know"
  [ ! -s "$HOME/stub-launches.log" ]
  [ ! -e "$HOME/typed" ]
}
