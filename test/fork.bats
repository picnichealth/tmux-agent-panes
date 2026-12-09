#!/usr/bin/env bats
# /fork panes: a client attached to a session running in the background.

load helpers

setup() { isolate; start_server; }
teardown() { cleanup; }

launches() { cat "$HOME/stub-launches.log"; }
bg_session_gone() { ! kill -0 "$BG_PID" 2>/dev/null; }

# A window running `claude attach` to a live background session, saved.
save_forked_pane() {
  A="$(new_uuid)"; JOB="${A:0:8}"
  write_transcript "$A" "$HOME"
  start_bg_session "$A" "$JOB"
  tx new-window -d -t work -n forked -c "$HOME" "claude attach $JOB"
  wait_until 10 attach_running "$JOB"
  run tap save
}

@test "save records a /fork pane as the background session it is attached to" {
  save_forked_pane
  [ "$status" -eq 0 ]
  refute_contains "$output" "no recoverable session id"
  assert_contains "$(snapshot_panes)" "claude $A"
}

@test "restore attaches to a background session that is still running" {
  save_forked_pane
  tx kill-server
  : > "$HOME/stub-launches.log"

  run tap restore
  [ "$status" -eq 0 ]
  assert_contains "$(launches)" ":: attach $JOB"
  refute_contains "$(launches)" "--resume"
  assert_contains "$output" "attached to a background session"
}

@test "restore resumes a background session that is gone" {
  save_forked_pane
  tx kill-server
  kill "$BG_PID"
  : > "$HOME/stub-launches.log"

  run tap restore
  [ "$status" -eq 0 ]
  assert_contains "$(launches)" ":: --resume $A"
  refute_contains "$(launches)" "attach"
}

# Two windows running `claude attach` to one live background session, saved.
save_two_forked_panes() {
  save_forked_pane
  tx new-window -d -t work -n forked2 -c "$HOME" "claude attach $JOB"
  wait_until 10 two_attach_running
  run tap save
}
two_attach_running() { [ "$(pgrep -f "claude attach $JOB" | wc -l | tr -d ' ')" -ge 2 ]; }

@test "two panes attached to one background session that is gone resume it once" {
  save_two_forked_panes
  [ "$(snapshot_panes | grep -c "claude $A")" -eq 2 ]
  tx kill-server
  kill "$BG_PID"
  : > "$HOME/stub-launches.log"

  run tap restore
  [ "$status" -eq 0 ]
  [ "$(grep -c -- "--resume $A" "$HOME/stub-launches.log")" -eq 1 ]
  assert_contains "$(launches)" ":: --resume forked"
  assert_contains "$output" "which another pane is resuming"
}

@test "two panes attached to a running background session both attach" {
  save_two_forked_panes
  tx kill-server
  : > "$HOME/stub-launches.log"

  run tap restore
  [ "$status" -eq 0 ]
  [ "$(grep -c -- ":: attach $JOB" "$HOME/stub-launches.log")" -eq 2 ]
  refute_contains "$(launches)" "--resume"
}

@test "a pane attached to a running background session counts as live" {
  save_forked_pane
  : > "$HOME/stub-launches.log"

  run tap restore
  [ "$status" -eq 0 ]
  [ ! -s "$HOME/stub-launches.log" ]
}

@test "an attach client whose background session is gone is not identified" {
  A="$(new_uuid)"; JOB="${A:0:8}"
  write_transcript "$A" "$HOME"
  start_bg_session "$A" "$JOB"
  kill "$BG_PID"
  wait_until 10 bg_session_gone
  tx new-window -d -t work -n forked -c "$HOME" "claude attach $JOB"
  wait_until 10 attach_running "$JOB"

  run tap save
  assert_contains "$output" "no recoverable session id"
}

@test "an attach client is identified even when a stale registry file has its pid" {
  A="$(new_uuid)"; JOB="${A:0:8}"
  write_transcript "$A" "$HOME"
  start_bg_session "$A" "$JOB"
  tx new-window -d -t work -n forked -c "$HOME" "claude attach $JOB"
  wait_until 10 attach_running "$JOB"
  # A registry file outlives its process, so after a restart a new process can
  # get the pid of a file that describes another one.
  cpid="$(pgrep -f "claude attach $JOB" | head -1)"
  python3 - "$HOME/.claude/sessions/$cpid.json" "$cpid" "$(new_uuid)" <<'PY'
import json, sys
path, pid, sid = sys.argv[1:4]
json.dump({"pid": int(pid), "sessionId": sid, "cwd": "",
           "procStart": "Mon Jan  1 00:00:00 2024"}, open(path, "w"))
PY

  run tap save
  [ "$status" -eq 0 ]
  assert_contains "$(snapshot_panes)" "claude $A"
}

@test "a stale background entry at an attach client's pid isn't taken for a live session" {
  save_forked_pane
  # A background entry for session S whose process has exited, at a pid that an
  # attach client for another, live job now holds.
  S="$(new_uuid)"; write_transcript "$S" "$HOME"
  cpid="$(pgrep -f "claude attach $JOB" | head -1)"
  python3 - "$HOME/.claude/sessions/$cpid.json" "$cpid" "$S" "$(snapshot)" "$HOME" <<'PY'
import json, sys
path, pid, sid, snap, home = sys.argv[1:6]
json.dump({"pid": int(pid), "sessionId": sid, "cwd": "", "kind": "bg",
           "jobId": sid[:8], "procStart": "Mon Jan  1 00:00:00 2024",
           "startedAt": 1}, open(path, "w"))
d = json.load(open(snap))
d["sessions"][0]["windows"].append({"index": "9", "name": "stale", "layout": "", "panes": [
    {"session_id": sid, "name": "", "cwd": home, "repo": "", "title": "stale",
     "tool": "claude", "status": "idle"}]})
json.dump(d, open(snap, "w"))
PY
  : > "$HOME/stub-launches.log"

  run tap restore
  assert_contains "$(launches)" ":: --resume $S"
  refute_contains "$(launches)" "attach ${S:0:8}"
}

@test "a background entry in a file named after another pid isn't followed" {
  A="$(new_uuid)"; JOB="${A:0:8}"
  write_transcript "$A" "$HOME"
  claude_window parked "$A"
  set_registry_field "$A" parkedJobId "$JOB"
  # An entry that says it is the background process for the job, but names the
  # parked pane's own process, in a file of its own.
  pid="$(basename "$(registry_file "$A")" .json)"
  python3 - "$HOME/.claude/sessions/1.json" "$pid" "$JOB" "$A" <<'PY'
import json, sys
path, pid, job, sid = sys.argv[1:5]
json.dump({"pid": int(pid), "sessionId": sid, "kind": "bg", "jobId": job}, open(path, "w"))
PY

  run "$TIMEOUT_BIN" 20 "$TOOL" save
  [ "$status" -eq 0 ]
  assert_contains "$(snapshot_panes)" "claude $A"
}

@test "save follows a conversation parked in the background to its live session" {
  A="$(new_uuid)"; B="$(new_uuid)"; JOB="${B:0:8}"
  write_transcript "$A" "$HOME"; write_transcript "$B" "$HOME"
  claude_window parked "$A"
  set_registry_field "$A" parkedJobId "$JOB"
  start_bg_session "$B" "$JOB"

  tap save >/dev/null
  assert_contains "$(snapshot_panes)" "claude $B forked"

  # With no live background process for the job, the pane's own entry is the answer.
  kill "$BG_PID"
  wait_until 10 bg_session_gone
  clear_settling
  tap save >/dev/null
  assert_contains "$(snapshot_panes)" "claude $A"
}

@test "a background session whose process name has a space is found (Linux)" {
  # On Linux, the start time that guards against a reused pid is read from
  # /proc/<pid>/stat, where the process name is a field of its own.
  [ "$(uname)" = Linux ] || skip "the start time is read from /proc, which macOS doesn't have"
  A="$(new_uuid)"; JOB="${A:0:8}"
  write_transcript "$A" "$HOME"
  start_bg_session "$A" "$JOB" "claude bg-x"
  tx new-window -d -t work -n forked -c "$HOME" "claude attach $JOB"
  wait_until 10 attach_running "$JOB"

  run tap save
  [ "$status" -eq 0 ]
  assert_contains "$(snapshot_panes)" "claude $A"
  tx kill-server
  : > "$HOME/stub-launches.log"
  run tap restore
  [ "$status" -eq 0 ]
  assert_contains "$(launches)" ":: attach $JOB"
}

# Background sessions that no pane attaches to, such as a /fork whose pane
# never opened. A prompted pane beside it keeps the save from being skipped.
paneless_bg_session() {
  P="$(new_uuid)"; write_transcript "$P" "$HOME"
  claude_window one "$P"
  A="$(new_uuid)"; JOB="${A:0:8}"
  write_transcript "$A" "$HOME"
  start_bg_session "$A" "$JOB"
}

# One line for each background session in the snapshot: its session id, job,
# name, directory and config directory, or - for none.
snapshot_background() {
  python3 - "$(snapshot)" <<'PY'
import json, sys
for b in json.load(open(sys.argv[1])).get("background", []):
    print(b.get("session_id"), b.get("job_id"), b.get("name"), b.get("cwd"), b.get("config_dir") or "-")
PY
}
snapshot_version() {
  python3 -c 'import json, sys; print(json.load(open(sys.argv[1])).get("version", "none"))' "$(snapshot)"
}

# Run the Claude stub with the arguments given outside tmux, as in a plain
# terminal, with no output, and with fd 3, which bats reads, closed.
claude_outside_tmux() {
  ( cd "$HOME" && claude "$@" >/dev/null 2>&1 3>&- & )
}

@test "save records a live background session that no pane attaches to, in format 4" {
  paneless_bg_session
  run tap save
  [ "$status" -eq 0 ]
  [ "$(snapshot_background)" = "$A $JOB forked $HOME -" ]
  [ "$(snapshot_version)" = 4 ]
  assert_contains "$output" "1 background session(s) with no pane"
  # It isn't recorded as a pane too.
  refute_contains "$(snapshot_panes)" "$A"
}

@test "save doesn't record a background session that a pane attaches to, and keeps the format it would have had" {
  save_forked_pane
  [ "$status" -eq 0 ]
  [ -z "$(snapshot_background)" ]
  [ "$(snapshot_version)" = 1 ]
}

@test "save doesn't record a background session whose process is gone, or has exited and wasn't reaped" {
  paneless_bg_session
  kill "$BG_PID"
  wait_until 10 bg_session_gone
  # Z's process has exited, and its parent hasn't reaped it.
  Z="$(new_uuid)"; write_transcript "$Z" "$HOME"
  start_zombie_session "$Z"
  set_registry_field "$Z" kind bg
  run tap save
  [ "$status" -eq 0 ]
  [ -z "$(snapshot_background)" ]
  [ "$(snapshot_version)" = 1 ]
}

@test "restore opens a window in the tmux session 'background' that attaches to a live background session" {
  paneless_bg_session
  tap save >/dev/null
  tx kill-server
  : > "$HOME/stub-launches.log"

  run tap restore
  [ "$status" -eq 0 ]
  assert_contains "$(launches)" "$HOME :: attach $JOB"
  refute_contains "$(launches)" "--resume $A"
  [ "$(tx list-windows -t '=background:' -F '#{window_name}')" = forked ]
  assert_contains "$output" "restored 2 window(s) (1 for a background session)"
  # The window counts toward the settle time.
  run tap save
  assert_contains "$output" "still settling"
}

@test "restore resumes a saved background session whose process is gone, in its directory" {
  paneless_bg_session
  tap save >/dev/null
  tx kill-server
  kill "$BG_PID"
  wait_until 10 bg_session_gone
  : > "$HOME/stub-launches.log"

  run tap restore
  [ "$status" -eq 0 ]
  assert_contains "$(launches)" "$HOME :: --resume $A"
  refute_contains "$(launches)" "attach"
  [ "$(tx list-windows -t '=background:' -F '#{window_name}')" = forked ]
}

@test "restore doesn't resume a saved background session that runs in a plain terminal, and names it" {
  paneless_bg_session
  tap save >/dev/null
  tx kill-server
  kill "$BG_PID"
  wait_until 10 bg_session_gone
  claude_outside_tmux --resume "$A"
  wait_until 10 claude_running "$A"
  : > "$HOME/stub-launches.log"

  run tap restore
  [ "$status" -eq 0 ]
  assert_contains "$output" "claude background session 'forked' ($A)"
  refute_contains "$(launches)" "$A"
  refute_contains "$(launches)" "attach"
}

@test "restore --session restores the background sessions only under the name background" {
  paneless_bg_session
  tap save >/dev/null
  tx kill-server
  : > "$HOME/stub-launches.log"

  run tap restore --session work
  [ "$status" -eq 0 ]
  refute_contains "$(launches)" "attach"
  tx kill-server
  : > "$HOME/stub-launches.log"
  run tap restore --session background
  [ "$status" -eq 0 ]
  assert_contains "$(launches)" ":: attach $JOB"
  refute_contains "$(launches)" "--resume $P"
}

@test "list marks a saved background session" {
  paneless_bg_session
  tap save >/dev/null
  run tap list
  [ "$status" -eq 0 ]
  assert_contains "$output" "1 background session"
  assert_contains "$output" "${A:0:8}  forked  (background)"
}

@test "doctor warns about a live background session that no pane attaches to, with the command that opens it" {
  paneless_bg_session
  tap save >/dev/null
  run tap doctor
  [ "$status" -eq 0 ]
  assert_contains "$output" "1 live Claude background session(s) have no pane"
  assert_contains "$output" "claude attach $JOB"
  assert_contains "$output" "all 2 live session(s) appear in a snapshot"
  doctor_json
  assert_warning background_session_no_pane
  [ "$(jget schema)" = 1 ]
  assert_contains "$(jmessage warnings background_session_no_pane)" "claude attach $JOB"

  # One that a pane attaches to isn't reported.
  tx new-window -d -t work -n forked -c "$HOME" "claude attach $JOB"
  wait_until 10 attach_running "$JOB"
  run tap doctor
  refute_contains "$output" "background session(s) have no pane"
}

@test "restore resumes a background session whose process has exited and wasn't reaped, rather than attach to it" {
  P="$(new_uuid)"; write_transcript "$P" "$HOME"
  claude_window one "$P"
  tap save >/dev/null
  # Z's background process has exited, and its parent hasn't reaped it, so
  # its entry still names a process with the right start time.
  Z="$(new_uuid)"; write_transcript "$Z" "$HOME"
  start_zombie_session "$Z"
  set_registry_field "$Z" kind bg
  set_registry_field "$Z" jobId "${Z:0:8}"
  python3 - "$(snapshot)" "$Z" "$HOME" <<'PY'
import json, sys
path, sid, home = sys.argv[1:4]
d = json.load(open(path))
d["version"] = 4
d["background"] = [{"session_id": sid, "job_id": sid[:8], "name": "zombie", "cwd": home}]
json.dump(d, open(path, "w"))
PY
  tx kill-server
  : > "$HOME/stub-launches.log"

  run tap restore
  [ "$status" -eq 0 ]
  assert_contains "$(launches)" "$HOME :: --resume $Z"
  refute_contains "$(launches)" "attach"
}

@test "save records a live background session with no prompt yet, and doctor agrees" {
  P="$(new_uuid)"; write_transcript "$P" "$HOME"
  claude_window one "$P"
  # A background session whose transcript has no prompt yet.
  A="$(new_uuid)"; JOB="${A:0:8}"
  write_transcript "$A" "$HOME" unprompted
  start_bg_session "$A" "$JOB"
  run tap save
  [ "$status" -eq 0 ]
  [ "$(snapshot_background)" = "$A $JOB forked $HOME -" ]
  run tap doctor
  [ "$status" -eq 0 ]
  assert_contains "$output" "all 2 live session(s) appear in a snapshot"
}
