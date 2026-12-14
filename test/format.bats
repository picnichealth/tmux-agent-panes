#!/usr/bin/env bats
# The snapshot's format version: what save writes, and what the readers accept.

load helpers

setup() { isolate; start_server; }
teardown() { cleanup; }

launches() { cat "$HOME/stub-launches.log"; }

# A snapshot in the format save wrote before the version field existed: one
# window, "pair", with a prompted session $A and a session saved by name only.
# $1 is the file to write, and $2 the version to give it, or nothing for none.
# Sets A.
write_fixture() {
  A="$(new_uuid)"
  write_transcript "$A" "$HOME"
  mkdir -p "$(dirname "$1")"
  python3 - "$1" "$A" "$HOME" "${2:-}" <<'PY'
import json, sys
path, a, home, version = sys.argv[1:5]
panes = [
    {"session_id": a, "name": "fixture-one", "cwd": home, "repo": "",
     "title": "fixture-one", "active": True, "tool": "claude", "status": "idle"},
    {"session_id": None, "name": "fixture-two", "cwd": home, "repo": "",
     "title": "fixture-two", "active": True, "tool": "claude", "status": None},
]
state = {"sessions": [{"name": "work", "windows": [
    {"index": "1", "name": "pair", "layout": "", "panes": panes}]}]}
if version:
    state = {"version": int(version), **state}
json.dump(state, open(path, "w"), indent=2)
PY
}

snapshot_version() {
  python3 -c 'import json, sys; print(json.load(open(sys.argv[1])).get("version", "none"))' "$(snapshot)"
}

@test "save writes the snapshot's format version" {
  a="$(new_uuid)"; write_transcript "$a" "$HOME"
  claude_window one "$a"
  tap save >/dev/null
  [ "$(snapshot_version)" = 1 ]
}

@test "a snapshot from before the version field is listed and restored" {
  write_fixture "$(snapshot)"
  run tap list
  [ "$status" -eq 0 ]
  assert_contains "$output" "${A:0:8}  fixture-one"
  assert_contains "$output" "fixture-two"

  tx kill-server
  run tap restore
  [ "$status" -eq 0 ]
  assert_contains "$output" "restored 1 window(s)"
  [ "$(tx list-panes -t work:pair | wc -l | tr -d ' ')" -eq 2 ]
  assert_contains "$(launches)" "--resume $A"
  assert_contains "$(launches)" "--resume fixture-two"
}

@test "the first save after an upgrade adds the version without a new generation" {
  a="$(new_uuid)"; write_transcript "$a" "$HOME"
  claude_window one "$a"
  tap save >/dev/null
  # The same snapshot as an older copy wrote it.
  python3 -c 'import json, sys; d = json.load(open(sys.argv[1])); d.pop("version"); json.dump(d, open(sys.argv[1], "w"))' "$(snapshot)"
  before="$(generation_count)"

  run tap save
  [ "$status" -eq 0 ]
  [ "$(generation_count)" -eq "$before" ]
  [ "$(snapshot_version)" = 1 ]
}

@test "restore refuses a snapshot in a newer format, and builds nothing" {
  write_fixture "$(snapshot)" 5
  windows_before="$(tx list-windows -a | wc -l | tr -d ' ')"

  run tap restore
  [ "$status" -ne 0 ]
  assert_contains "$output" "written by a newer tmux-agent-panes (snapshot format 5; this copy reads up to 4) — update tmux-agent-panes"
  [ ! -s "$HOME/stub-launches.log" ]
  [ "$(tx list-windows -a | wc -l | tr -d ' ')" -eq "$windows_before" ]
}

@test "restore --at refuses a generation in a newer format" {
  write_fixture "$(snapshot)"
  write_fixture "$(SNAPSHOT_DIR)/state.20261101-120000.json" 5

  run tap restore --at 20261101-120000
  [ "$status" -ne 0 ]
  assert_contains "$output" "written by a newer tmux-agent-panes"
  [ ! -s "$HOME/stub-launches.log" ]
}

@test "list refuses a snapshot in a newer format" {
  write_fixture "$(snapshot)" 5
  run tap list
  [ "$status" -ne 0 ]
  assert_contains "$output" "written by a newer tmux-agent-panes (snapshot format 5"
  refute_contains "$output" "fixture-one"
}

@test "list --all marks a generation in a newer format, and lists the rest" {
  write_fixture "$(snapshot)"
  write_fixture "$(SNAPSHOT_DIR)/state.20261101-120000.json" 5

  run tap list --all
  [ "$status" -eq 0 ]
  assert_contains "$output" "fixture-one"
  assert_contains "$output" "generation 20261101-120000  ·  written by a newer tmux-agent-panes — update to list or restore it"
}

@test "save takes a pane's checkout from the previous snapshot only in a format it reads" {
  make_checkout
  # Neither the directory the session was launched in nor the one it is in now
  # is a checkout, so the checkout can only come from the previous snapshot.
  plain="$BATS_TEST_TMPDIR/plain"; mkdir -p "$plain"
  a="$(new_uuid)"; write_transcript "$a" "$plain"
  claude_window plain "$a" "$plain"

  for version in 1 5; do
    python3 - "$(snapshot)" "$a" "$plain" "$CHECKOUT" "$version" <<'PY'
import json, os, sys
path, sid, cwd, repo, version = sys.argv[1:6]
os.makedirs(os.path.dirname(path), exist_ok=True)
pane = {"session_id": sid, "name": None, "cwd": cwd, "repo": repo, "title": "",
        "active": True, "tool": "claude", "status": None}
json.dump({"version": int(version), "sessions": [{"name": "work", "windows": [
    {"index": "9", "name": "old", "layout": "", "panes": [pane]}]}]}, open(path, "w"))
PY
    tap save >/dev/null
    got="$(python3 -c '
import json, sys
for s in json.load(open(sys.argv[1]))["sessions"]:
    for w in s["windows"]:
        for p in w["panes"]:
            if p.get("session_id") == sys.argv[2]:
                print(p.get("repo") or "")' "$(snapshot)" "$a")"
    if [ "$version" = 1 ]; then
      [ "$(cd "$got" && pwd -P)" = "$(cd "$CHECKOUT" && pwd -P)" ]
    else
      [ -z "$got" ]
    fi
  done
}

@test "doctor reports the snapshot's format" {
  write_fixture "$(snapshot)"
  run tap doctor
  assert_contains "$output" "format 1"
  refute_contains "$output" "newer tmux-agent-panes"
}

@test "doctor warns about a snapshot in a newer format" {
  write_fixture "$(snapshot)" 5
  run tap doctor
  [ "$status" -ne 0 ]
  assert_contains "$output" "WARN  the snapshot is in format 5, written by a newer tmux-agent-panes; this copy reads up to format 4"
}

@test "a copy that reads up to format 3 refuses a snapshot that holds a background session" {
  p="$(new_uuid)"; write_transcript "$p" "$HOME"
  claude_window one "$p"
  a="$(new_uuid)"; write_transcript "$a" "$HOME"
  start_bg_session "$a" "${a:0:8}"
  tap save >/dev/null
  [ "$(snapshot_version)" = 4 ]
  # A copy of the tool as it was before format 4.
  old="$BATS_TEST_TMPDIR/old/bin/tmux-agent-panes"
  mkdir -p "$(dirname "$old")"
  cp -R "$REPO/lib" "$BATS_TEST_TMPDIR/old/"
  sed 's/^SNAPSHOT_VERSION=.*$/SNAPSHOT_VERSION=3/' "$TOOL" > "$old"
  chmod +x "$old"
  grep -qx 'SNAPSHOT_VERSION=3' "$old"
  tx kill-server
  run "$old" restore
  [ "$status" -ne 0 ]
  assert_contains "$output" "(snapshot format 4; this copy reads up to 3)"
  run "$old" list
  [ "$status" -ne 0 ]
  assert_contains "$output" "snapshot format 4"
}
