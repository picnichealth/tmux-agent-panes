#!/usr/bin/env bats
# What `restore` rebuilds, and how it reports what it couldn't.

load helpers

setup() { isolate; start_server; }
teardown() { cleanup; }

# Two prompted sessions side by side in one window, saved.
save_pair() {
  A="$(new_uuid)"; B="$(new_uuid)"
  write_transcript "$A" "$HOME"; write_transcript "$B" "$HOME"
  claude_window pair "$A"
  claude_split pair "$B"
  tap save >/dev/null
}

launches() { cat "$HOME/stub-launches.log"; }

@test "restore rebuilds the saved window after the server is gone" {
  save_pair
  tx kill-server
  : > "$HOME/stub-launches.log"

  run tap restore
  [ "$status" -eq 0 ]
  assert_contains "$output" "restored 1 window(s)"
  assert_contains "$output" "attach with: tmux -L $SOCK attach -t work"
  [ "$(tx list-panes -t work:pair | wc -l | tr -d ' ')" -eq 2 ]
  assert_contains "$(launches)" "--resume $A"
  assert_contains "$(launches)" "--resume $B"
}

@test "restore with nothing saved names the command that starts a session" {
  TMUX_AGENT_PANES_SOCKET= run tap restore
  [ "$status" -ne 0 ]
  assert_contains "$output" "tmux-agent-panes: no snapshot ("
  assert_contains "$output" ") — nothing has been saved yet"
  assert_contains "$output" "To start a session: tmux new-session"
  refute_contains "$output" " -L "
}

@test "restore with nothing saved names the socket in the command that starts a session" {
  run tap restore
  [ "$status" -ne 0 ]
  assert_contains "$output" "nothing has been saved yet"
  assert_contains "$output" "To start a session: tmux -L $SOCK new-session"

  # The die comes before any tmux call, so a name that no server has is safe.
  TMUX_AGENT_PANES_SOCKET='my server' run tap restore
  [ "$status" -ne 0 ]
  assert_contains "$output" "To start a session: tmux -L my\\ server new-session"
}

@test "restore with nothing saved, run inside tmux, names no command to start a session" {
  inside="$(tx display-message -p '#{socket_path}'),0,0"
  TMUX="$inside" run tap restore
  [ "$status" -ne 0 ]
  assert_contains "$output" "nothing has been saved yet"
  refute_contains "$output" "new-session"
}

@test "restore --at a generation that doesn't exist names no command to start a session" {
  run tap restore --at 20260101-000000
  [ "$status" -ne 0 ]
  assert_contains "$output" "no snapshot at generation 20260101-000000"
  assert_contains "$output" "nothing has been saved yet"
  refute_contains "$output" "new-session"
}

@test "a save after a restore records the same sessions as before" {
  save_pair
  before="$(snapshot_panes | sort)"
  tx kill-server
  tap restore >/dev/null
  clear_settling

  run tap save
  [ "$status" -eq 0 ]
  [ "$(snapshot_panes | sort)" = "$before" ]
}

@test "a session that is already running is never resumed twice" {
  save_pair
  tx kill-server
  tap restore >/dev/null
  : > "$HOME/stub-launches.log"

  run tap restore
  [ "$status" -eq 0 ]
  # Each session that is running is named, below the count.
  [ "$output" = "already restored — all 2 session(s) in the snapshot are running:
  claude session 'session-${A%%-*}' ($A)
  claude session 'session-${B%%-*}' ($B)
If one of them was still exiting, run tmux-agent-panes restore again within 2 minutes to resume it.
After that, a save replaces the snapshot. Then use restore --at with the newest generation from before this restore, which list --all shows." ]
  [ ! -s "$HOME/stub-launches.log" ]
  [ "$(tx list-panes -s -t work | wc -l | tr -d ' ')" -eq 2 ]
  # The restore started the settle time, as the advice says.
  run tap save
  assert_contains "$output" "still settling"
}

# Run the Claude stub with the arguments given outside tmux, as in a plain
# terminal, with no output, and with fd 3, which bats reads, closed.
claude_outside_tmux() {
  ( cd "$HOME" && claude "$@" >/dev/null 2>&1 3>&- & )
}

@test "restore doesn't resume a Claude session that runs outside tmux, or on another tmux server" {
  A="$(new_uuid)"; B="$(new_uuid)"; C="$(new_uuid)"
  write_transcript "$A" "$HOME"; write_transcript "$B" "$HOME"; write_transcript "$C" "$HOME"
  claude_window one "$A"
  claude_window two "$B"
  claude_window three "$C"
  tap save >/dev/null
  tx kill-server
  # A runs in a plain terminal, and B on another tmux server. Each registers
  # itself in the registry, as Claude Code does wherever it runs.
  claude_outside_tmux --resume "$A"
  tmux -L tap-other new-session -d -s elsewhere -c "$HOME" "claude --resume $B"
  wait_until 10 claude_running "$A"
  wait_until 10 claude_running "$B"
  : > "$HOME/stub-launches.log"

  run tap restore
  [ "$status" -eq 0 ]
  assert_contains "$output" "(2 session(s) already running)"
  # The sessions that are running are named before the windows are built.
  assert_contains "$output" "already running, so not resumed:
  claude session 'session-${A%%-*}' ($A)
  claude session 'session-${B%%-*}' ($B)
If one of them was still exiting, run tmux-agent-panes restore again within 2 minutes to resume it.
After that, a save replaces the snapshot. Then use restore --at with the newest generation from before this restore, which list --all shows.
"
  wait_until 10 claude_running "$C"
  assert_contains "$(cat "$HOME/stub-launches.log")" "--resume $C"
  refute_contains "$(cat "$HOME/stub-launches.log")" "--resume $A"
  refute_contains "$(cat "$HOME/stub-launches.log")" "--resume $B"
}

@test "a registry entry that no live process matches doesn't stop a resume" {
  A="$(new_uuid)"; B="$(new_uuid)"
  write_transcript "$A" "$HOME"; write_transcript "$B" "$HOME"
  claude_window one "$A"
  claude_window two "$B"
  tap save >/dev/null
  tx kill-server
  # A's entry names a process that has exited. B's names a live process that
  # started at another time, as when the pid went to a new process.
  sleep 0 & gone=$!
  wait "$gone"
  sleep 300 3>&- & live=$!
  python3 - "$HOME/.claude/sessions" "$gone" "$A" "$live" "$B" <<'PY'
import json, os, sys
d, gone, a, live, b = sys.argv[1:6]
for pid, sid in ((gone, a), (live, b)):
    json.dump({"pid": int(pid), "sessionId": sid, "name": "stale", "cwd": "",
               "procStart": "1"}, open(os.path.join(d, pid + ".json"), "w"))
PY
  : > "$HOME/stub-launches.log"

  run tap restore
  kill "$live" 2>/dev/null || true
  [ "$status" -eq 0 ]
  refute_contains "$output" "already running"
  wait_until 10 claude_running "$A"
  wait_until 10 claude_running "$B"
}

@test "restore resumes a Claude session whose process exits while restore waits for it" {
  [ "$(uname)" = Linux ] || skip "restore reads a process's environment only on Linux"
  A="$(new_uuid)"; B="$(new_uuid)"; C="$(new_uuid)"; D="$(new_uuid)"
  write_transcript "$A" "$HOME"; write_transcript "$B" "$HOME"
  write_transcript "$C" "$HOME"; write_transcript "$D" "$HOME"
  # A's and D's processes ignore the hangup when their terminal closes, so
  # they are still running when restore starts, as a real Claude Code process
  # may be while it shuts down after the server dies. A is the pane's own
  # process. D is the child of the pane's shell, which exits on the hangup,
  # as when claude is typed at a prompt.
  tx new-window -d -t work -n one -c "$HOME" "trap '' HUP; exec claude --resume $A"
  wait_until 10 claude_running "$A"
  tx new-window -d -t work -n four -c "$HOME" "bash -c \"trap '' HUP; exec claude --resume $D\"; true"
  wait_until 10 claude_running "$D"
  claude_window two "$B"
  claude_window three "$C"
  tap save >/dev/null
  tx kill-server
  # The first processes of A and D are still running, with no terminal, in no
  # tmux server.
  claude_running "$A"
  claude_running "$D"
  # C runs again, with no terminal, from a pane of another server that still
  # runs. It counts as running.
  tmux -L tap-other new-session -d -s elsewhere -c "$HOME" "setsid -f claude --resume $C; exec sleep 300"
  wait_until 10 claude_running "$C"
  : > "$HOME/stub-launches.log"
  # A and D exit while restore waits for them.
  kill_later 2 "$(session_pid "$A")" "$(session_pid "$D")"

  run tap restore
  [ "$status" -eq 0 ]
  assert_contains "$output" "(1 session(s) already running)"
  assert_contains "$output" "claude session 'session-${C%%-*}' ($C)"
  assert_contains "$(launches)" "--resume $A"
  assert_contains "$(launches)" "--resume $B"
  refute_contains "$(launches)" "--resume $C"
  assert_contains "$(launches)" "--resume $D"
  # restore resumed A and D only after their first processes were killed.
  wait_until 5 grep -qF -- "$KILLED" "$HOME/stub-launches.log"
  [ "$(launch_line "$KILLED")" -lt "$(launch_line "--resume $A")" ]
  [ "$(launch_line "$KILLED")" -lt "$(launch_line "--resume $D")" ]
}

@test "restore resumes a Claude session whose process exits while restore waits for another one" {
  [ "$(uname)" = Linux ] || skip "restore reads a process's environment only on Linux"
  A="$(new_uuid)"; B="$(new_uuid)"
  write_transcript "$A" "$HOME"; write_transcript "$B" "$HOME"
  # A's process ignores the hangup when its terminal closes, and keeps
  # running, so restore waits the whole 5 seconds for it.
  tx new-window -d -t work -n one -c "$HOME" "trap '' HUP; exec claude --resume $A"
  wait_until 10 claude_running "$A"
  claude_window two "$B"
  tap save >/dev/null
  tx kill-server
  claude_running "$A"
  # B runs again in a plain terminal, so it doesn't look like it is exiting,
  # and it exits while restore waits for A.
  start_reaped_session "$B"
  : > "$HOME/stub-launches.log"
  kill_later 2 "$(session_pid "$B")"

  run tap restore
  [ "$status" -eq 0 ]
  assert_contains "$output" "(1 session(s) already running)"
  assert_contains "$output" "claude session 'session-${A%%-*}' ($A)"
  refute_contains "$output" "claude session 'session-${B%%-*}' ($B)"
  refute_contains "$(launches)" "--resume $A"
  assert_contains "$(launches)" "--resume $B"
}

@test "restore doesn't resume a Claude session whose process outlives the tmux server it ran in and keeps running" {
  [ "$(uname)" = Linux ] || skip "restore reads a process's environment only on Linux"
  A="$(new_uuid)"; B="$(new_uuid)"; D="$(new_uuid)"; E="$(new_uuid)"
  write_transcript "$A" "$HOME"; write_transcript "$B" "$HOME"
  write_transcript "$D" "$HOME"; write_transcript "$E" "$HOME"
  # A's and D's processes ignore the hangup when their terminal closes, and
  # keep running, as an agent started with nohup does. A is the pane's own
  # process. D is the child of the pane's shell.
  tx new-window -d -t work -n one -c "$HOME" "trap '' HUP; exec claude --resume $A"
  wait_until 10 claude_running "$A"
  tx new-window -d -t work -n four -c "$HOME" "bash -c \"trap '' HUP; exec claude --resume $D\"; true"
  wait_until 10 claude_running "$D"
  claude_window two "$B"
  claude_window five "$E"
  tap save >/dev/null
  tx kill-server
  claude_running "$A"
  claude_running "$D"
  # E runs again, started with setsid from a pane of another server, so it has
  # no terminal. That server then dies, and E keeps running.
  tmux -L tap-other new-session -d -s elsewhere -c "$HOME" "setsid -f claude --resume $E; exec sleep 300"
  wait_until 10 claude_running "$E"
  tmux -L tap-other kill-server
  claude_running "$E"
  : > "$HOME/stub-launches.log"

  run tap restore
  [ "$status" -eq 0 ]
  assert_contains "$output" "(3 session(s) already running)"
  assert_contains "$output" "claude session 'session-${A%%-*}' ($A)"
  assert_contains "$output" "claude session 'session-${D%%-*}' ($D)"
  assert_contains "$output" "claude session 'session-${E%%-*}' ($E)"
  assert_contains "$output" "If one of them was still exiting, run tmux-agent-panes restore again within 2 minutes to resume it.
After that, a save replaces the snapshot. Then use restore --at with the newest generation from before this restore, which list --all shows."
  refute_contains "$(launches)" "--resume $A"
  assert_contains "$(launches)" "--resume $B"
  refute_contains "$(launches)" "--resume $D"
  refute_contains "$(launches)" "--resume $E"
  claude_running "$A"
  claude_running "$D"
  claude_running "$E"
}

@test "restore resumes a Claude session whose process has exited but not been reaped" {
  A="$(new_uuid)"; B="$(new_uuid)"
  write_transcript "$A" "$HOME"; write_transcript "$B" "$HOME"
  claude_window one "$A"
  claude_window two "$B"
  tap save >/dev/null
  tx kill-server
  start_zombie_session "$A"
  : > "$HOME/stub-launches.log"

  run tap restore
  [ "$status" -eq 0 ]
  refute_contains "$output" "already running"
  assert_contains "$(launches)" "--resume $A"
  assert_contains "$(launches)" "--resume $B"
}

# Start a process that looks like a running restore, a script named
# tmux-agent-panes run with `restore`, and set holder to its pid. It sleeps a
# second at a time, so that no child outlives it once it is killed, and fd 3,
# which bats reads, is closed.
start_restore_holder() {
  mkdir -p "$HOME/holder"
  printf 'while :; do sleep 1; done\n' > "$HOME/holder/tmux-agent-panes"
  bash "$HOME/holder/tmux-agent-panes" restore 3>&- &
  holder=$!
}

@test "restore refuses to run while another restore holds the lock" {
  save_pair
  tx kill-server
  start_restore_holder
  mkdir "$(SNAPSHOT_DIR)/state.restore.lock"
  printf '%s' "$holder" > "$(SNAPSHOT_DIR)/state.restore.lock/owner"
  : > "$HOME/stub-launches.log"

  run tap restore
  kill "$holder"
  [ "$status" -ne 0 ]
  assert_contains "$output" "another restore is running (pid $holder)"
  [ ! -s "$HOME/stub-launches.log" ]
}

@test "restore refuses a held lock where mkdir doesn't fail on an existing directory" {
  save_pair
  tx kill-server
  start_restore_holder
  mkdir "$(SNAPSHOT_DIR)/state.restore.lock"
  printf '%s' "$holder" > "$(SNAPSHOT_DIR)/state.restore.lock/owner"
  : > "$HOME/stub-launches.log"
  racy="$(racy_mkdir)"

  PATH="$racy:$PATH" run tap restore
  kill "$holder"
  [ "$status" -ne 0 ]
  assert_contains "$output" "another restore is running (pid $holder)"
  [ ! -s "$HOME/stub-launches.log" ]
}

@test "restore takes over a lock whose pid now belongs to something else" {
  # After a restart, the pid a lock names can belong to an unrelated process.
  save_pair
  tx kill-server
  sleep 300 3>&- &
  other=$!
  mkdir "$(SNAPSHOT_DIR)/state.restore.lock"
  printf '%s' "$other" > "$(SNAPSHOT_DIR)/state.restore.lock/owner"
  : > "$HOME/stub-launches.log"

  run tap restore
  kill "$other"
  [ "$status" -eq 0 ]
  refute_contains "$output" "another restore"
  assert_contains "$(launches)" "--resume $A"
}

@test "restore takes over a lock whose restore is gone, and releases it" {
  save_pair
  tx kill-server
  sleep 0 &
  gone=$!
  wait "$gone"
  mkdir "$(SNAPSHOT_DIR)/state.restore.lock"
  printf '%s' "$gone" > "$(SNAPSHOT_DIR)/state.restore.lock/owner"
  : > "$HOME/stub-launches.log"

  run tap restore
  [ "$status" -eq 0 ]
  assert_contains "$(launches)" "--resume $A"
  [ ! -e "$(SNAPSHOT_DIR)/state.restore.lock" ]
}

@test "restore says so when it can't create its lock" {
  save_pair
  tx kill-server
  # A regular file where the lock directory goes: no lock exists, and none can
  # be made, so no other restore is involved.
  : > "$(SNAPSHOT_DIR)/state.restore.lock"
  : > "$HOME/stub-launches.log"

  run tap restore
  [ "$status" -ne 0 ]
  assert_contains "$output" "can't create the restore lock"
  refute_contains "$output" "another restore"
  [ ! -s "$HOME/stub-launches.log" ]
}

@test "restore refuses a lock that has no owner yet" {
  save_pair
  tx kill-server
  mkdir "$(SNAPSHOT_DIR)/state.restore.lock"
  : > "$HOME/stub-launches.log"

  run tap restore
  [ "$status" -ne 0 ]
  assert_contains "$output" "another restore is starting"
  [ ! -s "$HOME/stub-launches.log" ]
}

@test "restore takes over a lock that never got an owner" {
  save_pair
  tx kill-server
  mkdir "$(SNAPSHOT_DIR)/state.restore.lock"
  python3 -c 'import os, sys, time; t = time.time() - 60; os.utime(sys.argv[1], (t, t))' \
    "$(SNAPSHOT_DIR)/state.restore.lock"
  : > "$HOME/stub-launches.log"

  run tap restore
  [ "$status" -eq 0 ]
  assert_contains "$(launches)" "--resume $A"
  [ ! -e "$(SNAPSHOT_DIR)/state.restore.lock" ]
}

@test "a running session that save found by its command line is not resumed again" {
  a="$(new_uuid)"; write_transcript "$a" "$HOME"
  argv_claude_window one --resume "$a"
  tap save >/dev/null
  assert_contains "$(snapshot_panes)" "claude $a"
  : > "$HOME/stub-launches.log"

  run tap restore
  [ "$status" -eq 0 ]
  [ ! -s "$HOME/stub-launches.log" ]
}

@test "a partly running window gets only its missing pane, in a new window" {
  save_pair
  tx kill-server
  tap restore >/dev/null
  tx kill-pane -t "work:pair.1"
  : > "$HOME/stub-launches.log"

  run tap restore
  [ "$status" -eq 0 ]
  [ "$(grep -c -- '--resume' "$HOME/stub-launches.log")" -eq 1 ]
  # Both windows carry the saved name, each with one pane.
  [ "$(tx list-windows -t work -F '#{window_name} #{window_panes}')" = "$(printf 'pair 1\npair 1')" ]
}

@test "a partly running window's missing panes get an even split, not part of the saved layout" {
  A="$(new_uuid)"; B="$(new_uuid)"; C="$(new_uuid)"
  for id in "$A" "$B" "$C"; do write_transcript "$id" "$HOME"; done
  claude_window trio "$A"
  claude_split trio "$B"
  claude_split trio "$C"
  # Stacked, which an even split of the two missing panes, side by side, isn't.
  tx select-layout -t work:trio even-vertical
  tap save >/dev/null
  tx kill-pane -t work:trio.1
  tx kill-pane -t work:trio.1
  : > "$HOME/stub-launches.log"

  run tap restore
  [ "$status" -eq 0 ]
  [ "$(grep -c -- '--resume' "$HOME/stub-launches.log")" -eq 2 ]
  rebuilt="$(tx list-windows -t work -F '#{window_index} #{window_panes}' | awk '$2 == 2 { print $1 }')"
  [ -n "$rebuilt" ]
  got="$(tx display-message -p -t "work:$rebuilt" '#{window_layout}')"
  tx select-layout -t "work:$rebuilt" even-horizontal
  [ "$got" = "$(tx display-message -p -t "work:$rebuilt" '#{window_layout}')" ]
}

@test "a session with no transcript is resumed by name" {
  save_pair
  name="$(snapshot_panes | awk -v id="$A" '$2 == id {print $3}')"
  rm "$HOME/.claude/projects/-fixture/$A.jsonl"
  tx kill-server

  run tap restore
  assert_contains "$output" "has no transcript for session $A — resuming by name instead"
  assert_contains "$output" "(1 via the /resume picker)"
  assert_contains "$(launches)" "--resume $name"
}

# A snapshot of one window, session "big", with $1 prompted sessions in it and
# layout $2. Sets IDS.
write_window_snapshot() {
  local n="$1" layout="$2" i
  IDS=()
  for ((i = 0; i < n; i++)); do IDS+=("$(new_uuid)"); write_transcript "${IDS[$i]}" "$HOME"; done
  python3 - "$(snapshot)" "$HOME" "$layout" "${IDS[@]}" <<'PY2'
import json, os, sys
path, home, layout, *ids = sys.argv[1:]
os.makedirs(os.path.dirname(path), exist_ok=True)
panes = [{"session_id": i, "name": f"s{n}", "cwd": home, "repo": "", "title": f"s{n}",
          "active": n == 0, "tool": "claude", "status": "idle"} for n, i in enumerate(ids)]
json.dump({"sessions": [{"name": "big", "windows": [{"index": "0", "name": "big",
           "layout": layout, "panes": panes}]}]}, open(path, "w"))
PY2
}

@test "a window is built at its saved size, even in a tiny detached session" {
  # At 5x3 without the saved size, only four of these eight panes fit.
  write_window_snapshot 8 "0000,178x47,0,0,1"
  tx set -g default-size 5x3

  run tap restore
  [ "$status" -eq 0 ]
  [ "$(tx list-panes -t big | wc -l | tr -d ' ')" -eq 8 ]
  [ "$(wc -l < "$HOME/stub-launches.log" | tr -d ' ')" -eq 8 ]
  # The size is set by hand only while building, then left to the client.
  [ -z "$(tx show-options -w -v -t big window-size 2>/dev/null)" ]
}

@test "panes tmux has no room for are printed to start by hand, not typed elsewhere" {
  write_window_snapshot 6 ""
  tx set -g default-size 2x2

  run tap restore
  [ "$status" -ne 0 ]
  built="$(tx list-panes -t big | wc -l | tr -d ' ')"
  [ "$built" -lt 6 ]
  assert_contains "$output" "tmux had no room for $((6 - built)) more pane(s); start each yourself:"
  [ "$(grep -c 'cd .* && claude --resume' <<<"$output")" -eq $((6 - built)) ]
  # One launch per built pane, and none typed into the pane already running.
  [ "$(wc -l < "$HOME/stub-launches.log" | tr -d ' ')" -eq "$built" ]
  refute_contains "$(tx capture-pane -p -t work)" "--resume"
}

@test "an incomplete restore doesn't attach, even with a terminal for its output" {
  command -v script >/dev/null || skip "no script command"
  write_window_snapshot 6 ""
  tx set -g default-size 2x2

  run restore_on_a_terminal
  assert_contains "$output" "start each yourself"
  assert_contains "$output" "attach with: tmux"
  refute_contains "$output" "attaching to"
}

# A pane with neither an id nor a name, titled the way a status hook and
# Claude Code decorate a title.
untitled_pane_restore() {
  save_pair
  python3 - "$(snapshot)" "$A" "$1" <<'PY2'
import json, sys
path, sid, title = sys.argv[1:4]
d = json.load(open(path))
for s in d["sessions"]:
    for w in s["windows"]:
        for p in w["panes"]:
            if p.get("session_id") == sid:
                p["session_id"], p["name"], p["title"] = "", "", title
json.dump(d, open(path, "w"))
PY2
  tx kill-server
  : > "$HOME/stub-launches.log"
  run tap restore
}

@test "a pane with only a title is searched without its status tag and glyph" {
  untitled_pane_restore "[done] ✳ Foo bar"
  assert_contains "$(launches)" ":: --resume Foo bar"
}

@test "a spinner frame in front of the title is left out of the search" {
  untitled_pane_restore "[review] [done] ⠋ Foo bar"
  assert_contains "$(launches)" ":: --resume Foo bar"
}

@test "a pane whose title is only decorations starts a fresh claude, not an empty search" {
  untitled_pane_restore "[done] ✳ "
  [ "$status" -eq 0 ]
  wait_until 10 bash -c "grep -qE ' :: \$' '$HOME/stub-launches.log'"
  refute_contains "$(launches)" "--resume "$'\n'
  [ "$(grep -c -- '--resume' "$HOME/stub-launches.log")" -eq 1 ]
}

# A title that a program in the pane can set, with a quote and a `!#`. Under
# the C locale, printf %q writes it in the $'…' form, because of the é. Bash
# 4.0 and older, macOS's /bin/bash among them, take the ' in that form's \' as
# the end of the quoting when they expand history. A bare `!#` after it then
# puts the line typed so far into the line, and the touch runs.
BANG_TITLE="é'!#&touch pwned&#"

@test "restore types a title with no bare !, which bash 4.0 and older would expand" {
  run env LC_ALL=C LANG= bash -c '
    source "$1"
    agent_claude_plan_launch 0 pane "" "" "$2" "" ""
    printf "%s\n" "$LAUNCH"' _ "$TOOL" "$BANG_TITLE"
  [ "$status" -eq 0 ]
  refute_contains "$output" "!"
  # A shell reads the line back as the title.
  eval "set -- $output"
  [ "$#" -eq 3 ]
  [ "$3" = "$BANG_TITLE" ]
}

# Only a pane whose shell is bash 4.0 or older runs the touch, as in the macOS
# run under the system's bash 3.2. Everywhere, the search has to reach claude
# as the title was written.
@test "a title with a quote and a ! is searched as written under the C locale, and runs nothing" {
  save_pair
  python3 - "$(snapshot)" "$A" "$BANG_TITLE" <<'PY2'
import json, sys
path, sid, title = sys.argv[1:4]
d = json.load(open(path))
for s in d["sessions"]:
    for w in s["windows"]:
        for p in w["panes"]:
            if p.get("session_id") == sid:
                p["session_id"], p["name"], p["title"] = "", "", title
json.dump(d, open(path, "w"))
PY2
  tx kill-server
  : > "$HOME/stub-launches.log"
  run env LC_ALL=C LANG= "$TOOL" restore
  [ "$status" -eq 0 ]
  wait_until 10 grep -qF -- ":: --resume $BANG_TITLE" "$HOME/stub-launches.log"
  sleep 1
  [ -z "$(find "$HOME" -name pwned)" ]
}

@test "a pane title that starts with a dash starts a fresh claude, not an option" {
  untitled_pane_restore "--dangerously-skip-permissions"
  [ "$status" -eq 0 ]
  wait_until 10 bash -c "grep -qE ' :: \$' '$HOME/stub-launches.log'"
  refute_contains "$(launches)" "--resume -"
  [ "$(grep -c -- '--resume' "$HOME/stub-launches.log")" -eq 1 ]
}

@test "a session name that starts with a dash starts a fresh claude, not an option" {
  save_pair
  python3 - "$(snapshot)" "$A" <<'PY2'
import json, sys
path, sid = sys.argv[1:3]
d = json.load(open(path))
for s in d["sessions"]:
    for w in s["windows"]:
        for p in w["panes"]:
            if p.get("session_id") == sid:
                p["session_id"], p["name"] = "", "--mcp-config={}"
json.dump(d, open(path, "w"))
PY2
  tx kill-server
  : > "$HOME/stub-launches.log"
  run tap restore
  [ "$status" -eq 0 ]
  wait_until 10 bash -c "grep -qE ' :: \$' '$HOME/stub-launches.log'"
  refute_contains "$(launches)" "--resume -"
}

@test "a # in a directory, a session, a window or a name is restored as written, and #() runs nothing" {
  A="$(new_uuid)"
  mkdir -p "$HOME/out"
  d="$HOME/proj#S#(touch $HOME/out/ran)"
  mkdir -p "$d"
  write_transcript "$A" "$d"
  # tmux expands formats in these values, so the test doubles each # to make
  # them, as restore has to.
  tx new-session -d -s 'se##S' -n 'wi##S' -c "${d//\#/##}" "claude --resume $A"
  wait_until 10 claude_running "$A"
  set_registry_field "$A" name 'na#S'
  tap save >/dev/null
  tx kill-server
  : > "$HOME/stub-launches.log"

  run tap restore
  [ "$status" -eq 0 ]
  sleep 1
  [ ! -e "$HOME/out/ran" ]
  [ "$(tx list-panes -a -F '#{session_name}|#{window_name}|#{pane_title}')" = 'se#S|wi#S|na#S' ]
  # Compared with symlinks resolved, because macOS's temporary directory is
  # under a symlink.
  [ "$(cd "$(tx list-panes -a -F '#{pane_current_path}')" && pwd -P)" = "$(cd "$d" && pwd -P)" ]
  launched_in="$(sed -n "s/ :: --resume $A\$//p" "$HOME/stub-launches.log")"
  [ "$(cd "$launched_in" && pwd -P)" = "$(cd "$d" && pwd -P)" ]
}

@test "a window name, a directory and a filter that end in ; are restored as written" {
  # tmux ends a command at an argument that ends in `;`, and turns a final
  # `\;` into `;`, so the test makes them with `\;`, as restore has to.
  A="$(new_uuid)"; B="$(new_uuid)"
  d="$HOME/semi;"; mkdir -p "$d"
  write_transcript "$A" "$HOME"; write_transcript "$B" "$d"
  w="$(tx new-window -d -P -F '#{window_id}' -t work -n 'build\;' -c "$HOME" "claude --resume $A")"
  wait_until 10 claude_running "$A"
  tx split-window -d -t "$w" -c "$d\\;" "claude --resume $B"
  wait_until 10 claude_running "$B"
  set_registry_field "$A" name "fix the build;"
  set_registry_field "$A" sessionId ""
  tap save >/dev/null
  tx kill-server
  : > "$HOME/stub-launches.log"

  run tap restore
  [ "$status" -eq 0 ]
  assert_contains "$output" "restored 1 window(s)"
  [ "$(tx list-windows -t work -F '#{window_name}')" = 'build;' ]
  wait_until 10 grep -qF -- ":: --resume fix the build;" "$HOME/stub-launches.log"
  launched_in="$(sed -n "s/ :: --resume $B\$//p" "$HOME/stub-launches.log")"
  [ "$(cd "$launched_in" && pwd -P)" = "$(cd "$d" && pwd -P)" ]
}

@test "a session whose name holds a backslash comes back as one session with every window" {
  A="$(new_uuid)"; B="$(new_uuid)"
  write_transcript "$A" "$HOME"; write_transcript "$B" "$HOME"
  # tmux reports this name with its backslash doubled.
  id="$(tx new-session -d -P -F '#{session_id}' -s 'a\b' -n one -c "$HOME" "claude --resume $A")"
  wait_until 10 claude_running "$A"
  tx new-window -d -t "$id:" -n two -c "$HOME" "claude --resume $B"
  wait_until 10 claude_running "$B"
  tap save >/dev/null
  tx kill-server
  : > "$HOME/stub-launches.log"

  run tap restore
  [ "$status" -eq 0 ]
  assert_contains "$output" "restored 2 window(s)"
  [ "$(tx list-sessions | wc -l | tr -d ' ')" -eq 1 ]
  [ "$(tx list-windows -a -F '#{window_name}' | tr '\n' ' ')" = "one two " ]
  assert_contains "$(launches)" "--resume $A"
  assert_contains "$(launches)" "--resume $B"
}

@test "a session name that tmux escapes comes back unchanged after each save and restore" {
  A="$(new_uuid)"; write_transcript "$A" "$HOME"
  # Backslashes, which tmux stores escaped. tmux 3.7 and later refuse a name
  # with a tab or a control character, so the next test covers those.
  tx new-session -d -s 'a\b\\c' -c "$HOME" "claude --resume $A"
  wait_until 10 claude_running "$A"
  name="$(tx list-sessions -F '#{session_name}' | grep -v '^work$')"
  for round in 1 2; do
    tap save >/dev/null
    tx kill-server
    run tap restore
    [ "$status" -eq 0 ]
    [ "$(tx list-sessions -F '#{session_name}')" = "$name" ]
    wait_until 10 claude_running "$A"
    clear_settling
  done
}

@test "a window name that tmux escapes comes back unchanged after each save and restore" {
  A="$(new_uuid)"; write_transcript "$A" "$HOME"
  win="$(tx new-window -d -P -F '#{window_id}' -t work -n plain -c "$HOME" "claude --resume $A")"
  wait_until 10 claude_running "$A"
  # Named as a person names a window, with rename-window, which stores the
  # name escaped on tmux 3.0 and later. tmux 3.7 and later also escape the
  # name new-window -n gives, so there restore has to undo the escapes.
  tx rename-window -t "$win" 'a\b\\c'
  name="$(tx display-message -p -t "$win" '#{window_name}')"
  for round in 1 2; do
    tap save >/dev/null
    tx kill-server
    run tap restore
    [ "$status" -eq 0 ]
    [ "$(tx list-windows -a -F '#{window_name}')" = "$name" ]
    wait_until 10 claude_running "$A"
    clear_settling
  done
}

@test "a saved name with an escaped tab and control character comes back, as saved where tmux refuses them" {
  A="$(new_uuid)"; write_transcript "$A" "$HOME"
  tx new-session -d -s plain -c "$HOME" "claude --resume $A"
  wait_until 10 claude_running "$A"
  # tmux 3.7 and later refuse a tab or a control character in a name, so
  # there restore gives the name below as saved, and tmux escapes its
  # backslashes.
  # The probe's session holds no agent, so it isn't saved.
  expected='a\tb\001c'
  tx new-session -d -s $'probe\tname' 2>/dev/null || expected='a\\tb\\001c'
  tap save >/dev/null
  # The name tmux 3.2 to 3.6 report for a session named with a tab and a
  # control character.
  python3 - "$(snapshot)" <<'PY'
import json, sys
d = json.load(open(sys.argv[1]))
for s in d["sessions"]:
    if s["name"] == "plain":
        s["name"] = "a\\tb\\001c"
json.dump(d, open(sys.argv[1], "w"))
PY
  tx kill-server

  run tap restore
  [ "$status" -eq 0 ]
  [ "$(tx list-sessions -F '#{session_name}')" = "$expected" ]
  wait_until 10 claude_running "$A"
}

# Giving the saved name instead is for a name tmux refuses. After any other
# failure, tmux 3.2 to 3.6 would store the saved name escaped again.
@test "restore stops when tmux fails to make a session for a reason other than its name" {
  A="$(new_uuid)"; write_transcript "$A" "$HOME"
  tx new-session -d -s 'a\b' -c "$HOME" "claude --resume $A"
  wait_until 10 claude_running "$A"
  tap save >/dev/null
  tx kill-server
  # The first session restore makes fails once, as when the client reaches a
  # server that is exiting.
  local link="$BATS_TEST_TMPDIR/path-tools/tmux" real
  real="$(readlink "$link")"
  rm "$link"
  cat > "$link" <<EOF
#!/bin/sh
case " \$* " in
  *" new-session -d -P "*)
    if [ ! -e "$BATS_TEST_TMPDIR/failed-once" ]; then
      : > "$BATS_TEST_TMPDIR/failed-once"
      echo "server exited unexpectedly" >&2
      exit 1
    fi ;;
esac
exec "$real" "\$@"
EOF
  chmod +x "$link"

  run tap restore
  [ "$status" -ne 0 ]
  assert_contains "$output" "server exited unexpectedly"
  refute_contains "$(tx list-sessions -F '#{session_name}' 2>/dev/null || true)" 'a\\\\b'
}

# tmux before 3.2 stores a name as given, so a saved name with its escapes
# undone can be the name of another session.
@test "on a tmux that stores names as given, restore gives the saved name when its unescaped form is taken" {
  tx new-session -d -s 'probe\q'
  [ "$(tx list-sessions -F '#{session_name}' | grep '^probe')" = 'probe\q' ] ||
    skip "this tmux escapes a session's name"
  A="$(new_uuid)"; write_transcript "$A" "$HOME"
  tx new-session -d -s 'a\\b' -c "$HOME" "claude --resume $A"
  wait_until 10 claude_running "$A"
  tap save >/dev/null
  tx kill-session -t '=a\\b'
  # The name the saved one has with its escapes undone, held by a session
  # with no agent.
  tx new-session -d -s 'a\b'

  run tap restore
  [ "$status" -eq 0 ]
  [ "$(tx list-sessions -F '#{session_name}' | grep '^a' | sort)" = "$(printf '%s\n' 'a\\b' 'a\b' | sort)" ]
  wait_until 10 claude_running "$A"
}

@test "the attach command restore prints quotes the session's name" {
  A="$(new_uuid)"; write_transcript "$A" "$HOME"
  tx new-session -d -s 'my $(work)' -c "$HOME" "claude --resume $A"
  wait_until 10 claude_running "$A"
  tap save >/dev/null
  tx kill-server

  run tap restore
  [ "$status" -eq 0 ]
  assert_contains "$output" "attach with: tmux -L $SOCK attach -t my\\ \\\$\\(work\\)"
}

@test "the attach command restore prints reaches a session whose name ends in ;" {
  A="$(new_uuid)"; write_transcript "$A" "$HOME"
  tx new-session -d -s 'w\;' -c "$HOME" "claude --resume $A"
  wait_until 10 claude_running "$A"
  tap save >/dev/null
  tx kill-server

  run tap restore
  [ "$status" -eq 0 ]
  # A session named w, which a target of `w` would reach instead.
  tx new-session -d -s w
  line="$(printf '%s\n' "$output" | sed -n 's/.* — attach with: //p')"
  [ -n "$line" ]
  # The printed line, asking which session its target reaches.
  ask=" list-panes -F '#{session_name}' -t "
  run bash -c "${line/ attach -t /$ask}"
  [ "$status" -eq 0 ]
  [ "$output" = 'w;' ]
}

@test "restore marks itself as settling again before each window it builds" {
  A="$(new_uuid)"; B="$(new_uuid)"
  write_transcript "$A" "$HOME"; write_transcript "$B" "$HOME"
  claude_window one "$A"
  claude_window two "$B"
  tap save >/dev/null
  tx kill-server
  # A tmux in front of the real one, which records how old the marker is at
  # each new window, then makes it look old, as a long restore would.
  mkdir -p "$BATS_TEST_TMPDIR/wrap"
  cat > "$BATS_TEST_TMPDIR/wrap/tmux" <<EOF
#!/bin/bash
m="$(SNAPSHOT_DIR)/.state.restoring"
case " \$* " in *" new-window "*)
  python3 -c 'import os, sys, time; print(int(time.time() - os.path.getmtime(sys.argv[1])))' "\$m" >> "$HOME/marker-ages"
  touch -t 202001010000 "\$m" ;;
esac
exec "$BATS_TEST_TMPDIR/path-tools/tmux" "\$@"
EOF
  chmod +x "$BATS_TEST_TMPDIR/wrap/tmux"

  PATH="$BATS_TEST_TMPDIR/wrap:$PATH" run tap restore
  [ "$status" -eq 0 ]
  [ "$(wc -l < "$HOME/marker-ages" | tr -d ' ')" -eq 2 ]
  while read -r age; do [ "$age" -lt 60 ]; done < "$HOME/marker-ages"
}

@test "a newline or a record separator in an edited snapshot can't add a pane that resumes a running session" {
  sid="$(new_uuid)"; write_transcript "$sid" "$HOME"
  claude_window live "$sid"
  # The live pane, and a pane in another window whose title, and that
  # window's name, each end a field early and name the live session.
  python3 - "$(snapshot)" "$sid" "$HOME" <<'PY2'
import json, os, sys
path, sid, home = sys.argv[1:4]
os.makedirs(os.path.dirname(path), exist_ok=True)
def pane(sid, title):
    return {"session_id": sid, "name": None, "cwd": home, "repo": "", "title": title,
            "active": True, "tool": "claude", "status": None}
windows = [{"index": "1", "name": "live", "layout": "", "panes": [pane(sid, "live")]},
           {"index": "2", "name": "w\nx\x1e1\x1ew\x1e\x1e1\x1e" + sid, "layout": "",
            "panes": [pane(None, "t\x1e" + sid)]}]
json.dump({"version": 1, "sessions": [{"name": "work", "windows": windows}]}, open(path, "w"))
PY2
  : > "$HOME/stub-launches.log"

  run tap restore
  [ "$status" -eq 0 ]
  assert_contains "$output" "(1 session(s) already running)"
  wait_until 10 grep -qF -- ":: --resume t $sid" "$HOME/stub-launches.log"
  sleep 1
  [ "$(grep -c -- "--resume $sid" "$HOME/stub-launches.log")" -eq 0 ]
}

@test "a pane whose directory is gone opens in its checkout" {
  make_checkout
  A="$(new_uuid)"; write_transcript "$A" "$CHECKOUT"
  claude_window moved "$A" "$CHECKOUT"
  tap save >/dev/null
  python3 - "$(snapshot)" "$BATS_TEST_TMPDIR/never-existed" <<'PY'
import json, sys
path, gone = sys.argv[1:3]
d = json.load(open(path))
for s in d["sessions"]:
    for w in s["windows"]:
        for p in w["panes"]:
            p["cwd"] = gone
json.dump(d, open(path, "w"), indent=2)
PY
  tx kill-server
  : > "$HOME/stub-launches.log"

  run tap restore
  assert_contains "$output" "is gone — opening in"
  launched_in="$(sed -n 's/ :: .*//p' "$HOME/stub-launches.log" | head -1)"
  [ "$(cd "$launched_in" && pwd -P)" = "$(cd "$CHECKOUT" && pwd -P)" ]
}

@test "restore's messages print no control character from a saved name or directory" {
  # A session id with no transcript, so restore warns, naming the pane, and a
  # directory that is gone, beside a checkout that isn't. The session's own
  # name is plain, because tmux 3.7 and later refuse one with a control
  # character.
  make_checkout
  write_snapshot_with_escapes "$(new_uuid)"
  python3 - "$(snapshot)" "$CHECKOUT" <<'PY'
import json, sys
path, checkout = sys.argv[1:3]
d = json.load(open(path))
d["sessions"][0]["name"] = "plain"
d["sessions"][0]["windows"][0]["panes"][0]["repo"] = checkout
json.dump(d, open(path, "w"))
PY
  tx kill-server

  run tap restore
  assert_contains "$output" "has no transcript for session"
  assert_contains "$output" "is gone — opening in"
  refute_contains "$output" $'\033'
}

@test "restore writes each control character in a saved name as a space, as save does" {
  # tmux 3.7 and later refuse a session name with a control character, so
  # restore builds the session under the name save would have recorded.
  write_snapshot_with_escapes "$(new_uuid)"
  tx kill-server

  run tap restore
  [ "$status" -eq 0 ]
  refute_contains "$output" $'\033'
  [ "$(tx list-sessions -F '#{session_name}')" = 'se ]0;set-by-a-name ' ]
  [ "$(tx list-windows -a -F '#{window_name}')" = 'wi ]0;set-by-a-name ' ]
}

@test "restore reports a pane whose agent did not start" {
  save_pair
  echo "$B" > "$HOME/stub-fail-ids"
  tx kill-server

  run tap restore
  [ "$status" -ne 0 ]
  assert_contains "$output" "1 of 2 pane(s) came up; no agent in:"
  assert_contains "$output" "1 failed"
}

@test "--continue-busy prompts only the session saved as busy" {
  A="$(new_uuid)"; B="$(new_uuid)"
  write_transcript "$A" "$HOME"; write_transcript "$B" "$HOME"
  claude_window pair "$A"
  claude_split pair "$B"
  set_registry_field "$A" status busy
  tap save >/dev/null
  tx kill-server
  : > "$HOME/stub-launches.log"

  run tap restore --continue-busy
  [ "$status" -eq 0 ]
  assert_contains "$output" "(1 prompted to continue)"
  busy="$(grep -- "--resume $A" "$HOME/stub-launches.log")"
  idle="$(grep -- "--resume $B" "$HOME/stub-launches.log")"
  assert_contains "$busy" "--resume $A The workspace restarted"
  [ "${idle##* :: }" = "--resume $B" ]
}

@test "--continue-busy cannot be combined with --at" {
  run tap restore --at 20260101-000000 --continue-busy
  [ "$status" -ne 0 ]
  assert_contains "$output" "--continue-busy cannot be combined with --at"
}

@test "restore --at rebuilds an older generation" {
  save_pair
  first="$(ls "$(SNAPSHOT_DIR)" | grep '\.[0-9]\{8\}-[0-9]\{6\}\.json$' | head -1 | sed 's/^state\.//; s/\.json$//')"
  tx kill-pane -t "work:pair.1"
  sleep 1
  tap save >/dev/null
  [ "$(snapshot_panes | wc -l | tr -d ' ')" -eq 1 ]
  tx kill-server
  : > "$HOME/stub-launches.log"

  run tap restore --at "$first"
  [ "$status" -eq 0 ]
  [ "$(grep -c -- '--resume' "$HOME/stub-launches.log")" -eq 2 ]
}

@test "restore's advice for a session that was still exiting follows the settle time, and names the generation it restored" {
  save_pair
  gen="$(ls "$(SNAPSHOT_DIR)" | grep '\.[0-9]\{8\}-[0-9]\{6\}\.json$' | head -1 | sed 's/^state\.//; s/\.json$//')"
  tx kill-server
  # B runs outside tmux, so restore leaves it out and builds A's window.
  claude_outside_tmux --resume "$B"
  wait_until 10 claude_running "$B"

  run env TMUX_AGENT_PANES_RESTORE_SETTLE_MINUTES=5 "$TOOL" restore
  [ "$status" -eq 0 ]
  assert_contains "$output" "If one of them was still exiting, run tmux-agent-panes restore again within 5 minutes to resume it."

  tx kill-server
  run tap restore --at "$gen"
  [ "$status" -eq 0 ]
  assert_contains "$output" "  claude session 'session-${B%%-*}' ($B)
If one of them was still exiting, run tmux-agent-panes restore --at $gen again to resume it."
  refute_contains "$output" "within"

  # With no settle time, saves don't wait, so the advice is to run restore
  # again before the next save.
  tx kill-server
  run env TMUX_AGENT_PANES_RESTORE_SETTLE_MINUTES=0 "$TOOL" restore
  [ "$status" -eq 0 ]
  assert_contains "$output" "run tmux-agent-panes restore again to resume it, before the next save."
}

@test "a window of eight panes is restored whole into a fresh session" {
  # A fresh detached session is 80x24, the size restore gets after a reboot.
  # Eight panes fit there only if each split re-tiles the window first: halving
  # the newest pane on every split runs out of room at the seventh.
  ids=()
  for i in 1 2 3 4 5 6 7 8; do
    id="$(new_uuid)"; ids+=("$id"); write_transcript "$id" "$HOME"
    if [ "$i" -eq 1 ]; then claude_window wide "$id"; else claude_split wide "$id"; fi
    tx select-layout -t work:wide tiled
  done
  tap save >/dev/null
  [ "$(snapshot_panes | wc -l | tr -d ' ')" -eq 8 ]
  tx kill-server
  : > "$HOME/stub-launches.log"

  run tap restore
  [ "$status" -eq 0 ]
  [ "$(tx list-panes -t work:wide | wc -l | tr -d ' ')" -eq 8 ]
  for id in "${ids[@]}"; do
    [ "$(grep -c -- "--resume $id" "$HOME/stub-launches.log")" -eq 1 ]
  done
}

@test "restore --session rebuilds only the session named" {
  save_pair
  O="$(new_uuid)"; write_transcript "$O" "$HOME"
  tx new-session -d -s other -n solo -c "$HOME" "claude --resume $O"
  wait_until 10 claude_running "$O"
  tap save >/dev/null
  tx kill-server
  : > "$HOME/stub-launches.log"

  run tap restore --session other
  [ "$status" -eq 0 ]
  assert_contains "$output" "restored 1 window(s)"
  [ "$(tx list-sessions -F '#{session_name}')" = other ]
  assert_contains "$(launches)" "--resume $O"
  refute_contains "$(launches)" "--resume $A"

  run tap restore --session nosuch
  [ "$status" -ne 0 ]
  assert_contains "$output" "nothing to restore for session 'nosuch'"
}

@test "restore run inside tmux doesn't attach, even with a terminal for its output" {
  command -v script >/dev/null || skip "no script command"
  save_pair
  tx kill-server
  # A server that is still exiting refuses the new session, so try until it
  # exists.
  wait_until 10 bash -c "tmux -L $SOCK has-session -t elsewhere 2>/dev/null || tmux -L $SOCK new-session -d -s elsewhere 2>/dev/null"
  inside="$(tx display-message -p '#{socket_path}'),0,0"

  TMUX="$inside" run restore_on_a_terminal
  assert_contains "$output" "restored 1 window(s)"
  refute_contains "$output" "attaching to"
  refute_contains "$output" "attach with:"
}
