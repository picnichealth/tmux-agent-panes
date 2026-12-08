#!/usr/bin/env bats
# Antigravity panes: found by the lock file the agy process holds open for its
# conversation, and opened again by conversation id.

load helpers

setup() { isolate; start_server; }
teardown() { cleanup; }

launches() { cat "$HOME/stub-launches.log"; }
agy_dir() { echo "$HOME/.gemini/antigravity-cli"; }

# The tool's own list of the sessions that are running in panes.
live_sessions() {
  bash -c 'source "$1"; live_agent_panes' _ "$TOOL"
}

# A prompted conversation in a window of its own, saved.
save_agy_pane() {
  A="$(new_uuid)"
  write_agy_conversation "$A" "$HOME" prompted "Fix the tests"
  agy_window agy "$A"
  run tap save
}

# A prompted Claude session in a window of its own, so a save has one pane
# that is worth a snapshot.
prompted_claude_pane() {
  C="$(new_uuid)"; write_transcript "$C" "$HOME"
  claude_window claude "$C"
}

@test "an Antigravity pane is saved with its conversation id, its title and its launch directory" {
  a="$(new_uuid)"
  mkdir -p "$HOME/launch"
  # The conversation started in another directory than the pane is in now.
  write_agy_conversation "$a" "$HOME/launch" prompted "Fix the tests"
  agy_window agy "$a"

  run tap save
  [ "$status" -eq 0 ]
  assert_contains "$output" "saved 1 pane(s)"
  assert_contains "$(snapshot_panes)" "antigravity $a Fix the tests $HOME/launch None"
  # A copy of the tool that reads only format 1 or 2 can start this pane as Claude.
  [ "$(python3 -c 'import json, sys; print(json.load(open(sys.argv[1]))["version"])' "$(snapshot)")" = 3 ]
}

@test "restore opens an Antigravity conversation by its id" {
  save_agy_pane
  [ "$status" -eq 0 ]
  tx kill-server
  : > "$HOME/stub-launches.log"

  run tap restore
  [ "$status" -eq 0 ]
  assert_contains "$(launches)" "$HOME :: agy --conversation $A"
  assert_contains "$output" "work:1: 1 pane(s)"
}

@test "an Antigravity conversation that is running is never resumed twice" {
  save_agy_pane
  : > "$HOME/stub-launches.log"

  run tap restore
  [ "$status" -eq 0 ]
  assert_contains "$output" "already restored — all 1 session(s) in the snapshot are running"
  [ ! -s "$HOME/stub-launches.log" ]
}

# True once a process named agy holds conversation $1's lock open.
agy_holds() {
  local pid
  for pid in $(pgrep -x agy 2>/dev/null); do
    if [ "$(uname)" = Darwin ]; then
      lsof -p "$pid" -Fn 2>/dev/null | grep -qF "presence/$1.lock" && return 0
    else
      ls -l /proc/"$pid"/fd 2>/dev/null | grep -qF "presence/$1.lock" && return 0
    fi
  done
  return 1
}

@test "restore doesn't resume an Antigravity conversation that runs outside tmux, or on another tmux server" {
  a="$(new_uuid)"; b="$(new_uuid)"; c="$(new_uuid)"; d="$(new_uuid)"
  write_agy_conversation "$a" "$HOME" prompted "In a terminal"
  write_agy_conversation "$b" "$HOME" prompted "On another server"
  write_agy_conversation "$c" "$HOME" prompted "Here"
  write_agy_conversation "$d" "$HOME" prompted "Ended"
  agy_window one "$a"
  agy_window two "$b"
  agy_window three "$c"
  agy_window four "$d"
  tap save >/dev/null
  tx kill-server
  # a runs in a plain terminal, and b on another tmux server, each holding its
  # conversation's lock. d's process ended with the server, and its lock file
  # stays on disk, which doesn't make it running.
  ( cd "$HOME" && agy --conversation "$a" >/dev/null 2>&1 3>&- & )
  tmux -L tap-other new-session -d -s elsewhere -c "$HOME" "agy --conversation $b"
  wait_until 10 agy_holds "$a"
  wait_until 10 agy_holds "$b"
  [ -f "$(agy_dir)/presence/$d.lock" ]
  : > "$HOME/stub-launches.log"

  run tap restore
  [ "$status" -eq 0 ]
  assert_contains "$output" "(2 session(s) already running)"
  assert_contains "$output" "antigravity session 'In a terminal' ($a)"
  assert_contains "$output" "antigravity session 'On another server' ($b)"
  refute_contains "$(launches)" "agy --conversation $a"
  refute_contains "$(launches)" "agy --conversation $b"
  assert_contains "$(launches)" "agy --conversation $c"
  assert_contains "$(launches)" "agy --conversation $d"
}

@test "a fresh agy has no conversation: its pane is saved with no id and comes back as a fresh agy" {
  prompted_claude_pane
  tx new-window -d -t work -n fresh -c "$HOME" "agy"
  wait_until 10 pane_runs work:fresh agy

  # A pane with no conversation is saved in the directory tmux reports for it,
  # which has its symlinks resolved.
  home="$(cd "$HOME" && pwd -P)"

  run tap save
  [ "$status" -eq 0 ]
  assert_contains "$output" "has no conversation yet"
  assert_contains "$(snapshot_panes)" "antigravity None None $home None"
  tx kill-server
  : > "$HOME/stub-launches.log"

  run tap restore
  [ "$status" -eq 0 ]
  grep -qx "$home :: agy " "$HOME/stub-launches.log"
}

@test "a fresh agy by itself is not worth a snapshot" {
  tx new-window -d -t work -n fresh -c "$HOME" "agy"
  wait_until 10 pane_runs work:fresh agy

  run tap save
  assert_contains "$output" "skip: 1 of 1 agent pane(s) could not be identified"
  [ ! -e "$(snapshot)" ]
}

@test "a conversation with no message yet, as /new makes one, doesn't count as prompted" {
  a="$(new_uuid)"
  write_agy_conversation "$a" "$HOME" fresh
  agy_window agy "$a"

  run tap save
  assert_contains "$output" "skip: all 1 agent pane(s) are fresh, empty sessions"
  [ ! -e "$(snapshot)" ]
}

@test "a conversation whose file is gone starts a fresh agy" {
  save_agy_pane
  tx kill-server
  rm "$(agy_dir)/conversations/$A.db"
  : > "$HOME/stub-launches.log"

  run tap restore
  assert_contains "$output" "has no conversation file for agy conversation $A — starting a fresh agy"
  grep -qx "$HOME :: agy " "$HOME/stub-launches.log"
  refute_contains "$(launches)" "--conversation"
}

@test "a process that runs a sub-agent is saved as its own conversation, and both count as running" {
  a="$(new_uuid)"; b="$(new_uuid)"
  write_agy_conversation "$a" "$HOME" prompted "Parent"
  write_agy_conversation "$b" "$HOME" prompted "Child" "$a"
  tx new-window -d -t work -n agy -c "$HOME" "STUB_AGY_ALSO=$b agy --conversation $a"
  wait_until 10 pane_runs work:agy agy

  run tap save
  [ "$status" -eq 0 ]
  assert_contains "$(snapshot_panes)" "antigravity $a Parent"
  refute_contains "$(snapshot_panes)" "$b"

  run live_sessions
  assert_contains "$output" "$a"
  assert_contains "$output" "$b"
}

@test "a process that holds two conversations of its own is saved with no id, and both count as running" {
  a="$(new_uuid)"; b="$(new_uuid)"
  write_agy_conversation "$a" "$HOME"; write_agy_conversation "$b" "$HOME"
  prompted_claude_pane
  tx new-window -d -t work -n agy -c "$HOME" "STUB_AGY_ALSO=$b agy --conversation $a"
  wait_until 10 pane_runs work:agy agy

  run tap save
  [ "$status" -eq 0 ]
  assert_contains "$(snapshot_panes)" "antigravity None"
  refute_contains "$(snapshot_panes)" "$a"
  refute_contains "$(snapshot_panes)" "$b"

  run live_sessions
  assert_contains "$output" "$a"
  assert_contains "$output" "$b"
}

@test "an agy with no lock yet is saved with no id, and the id in its command line still counts as running" {
  a="$(new_uuid)"; b="$(new_uuid)"
  write_agy_conversation "$a" "$HOME"; write_agy_conversation "$b" "$HOME"
  prompted_claude_pane
  mkdir -p "$HOME/.stub/sleepers/argv"
  cp /bin/bash "$HOME/.stub/sleepers/argv/agy"
  tx new-window -d -t work -n spaced -c "$HOME" \
    "$HOME/.stub/sleepers/argv/agy -c 'while :; do sleep 60; done' agy --conversation $a"
  tx new-window -d -t work -n joined -c "$HOME" \
    "$HOME/.stub/sleepers/argv/agy -c 'while :; do sleep 60; done' agy --conversation=$b"
  wait_until 10 pane_runs work:spaced agy
  wait_until 10 pane_runs work:joined agy

  # The id in a command line goes stale after /new, so save doesn't record it.
  run tap save
  [ "$status" -eq 0 ]
  assert_contains "$(snapshot_panes)" "antigravity None"
  refute_contains "$(snapshot_panes)" "$a"
  refute_contains "$(snapshot_panes)" "$b"

  # Both forms of the argument are read for the check on running sessions.
  run live_sessions
  assert_contains "$output" "$a"
  assert_contains "$output" "$b"
}

@test "a lock held on two descriptors is one conversation" {
  a="$(new_uuid)"
  write_agy_conversation "$a" "$HOME" prompted "Twice"
  tx new-window -d -t work -n agy -c "$HOME" "STUB_AGY_ALSO=$a agy --conversation $a"
  wait_until 10 pane_runs work:agy agy

  run tap save
  [ "$status" -eq 0 ]
  assert_contains "$(snapshot_panes)" "antigravity $a Twice"
}

@test "a conversation file whose steps can't be counted counts as prompted, with no summaries database" {
  a="$(new_uuid)"
  mkdir -p "$(agy_dir)/conversations"
  : > "$(agy_dir)/conversations/$a.db"
  agy_window agy "$a"

  run tap save
  [ "$status" -eq 0 ]
  assert_contains "$output" "saved 1 pane(s)"
  assert_contains "$(snapshot_panes)" "antigravity $a None"
}

@test "a process with a sub-agent gets no id when the summaries database is gone" {
  a="$(new_uuid)"; b="$(new_uuid)"
  write_agy_conversation "$a" "$HOME" prompted "Parent"
  write_agy_conversation "$b" "$HOME" prompted "Child" "$a"
  rm "$(agy_dir)/conversation_summaries.db"
  prompted_claude_pane
  tx new-window -d -t work -n agy -c "$HOME" "STUB_AGY_ALSO=$b agy --conversation $a"
  wait_until 10 pane_runs work:agy agy

  run tap save
  [ "$status" -eq 0 ]
  assert_contains "$(snapshot_panes)" "antigravity None"
  refute_contains "$(snapshot_panes)" "$a"
}

@test "a conversation with no workspace on record is saved in its pane's directory" {
  a="$(new_uuid)"
  mkdir -p "$HOME/now"
  write_agy_conversation "$a" "$HOME" prompted "No workspace"
  python3 - "$(agy_dir)/conversation_summaries.db" "$a" <<'PY'
import sqlite3, sys
db = sqlite3.connect(sys.argv[1])
db.execute("update conversation_summaries set workspace_uris = '[]' where conversation_id = ?", (sys.argv[2],))
db.commit()
PY
  agy_window agy "$a" "$HOME/now"

  run tap save
  [ "$status" -eq 0 ]
  assert_contains "$output" "no cwd"
  # macOS gives the directory through /private, so only its end is matched.
  assert_contains "$output" "$HOME/now, which is where the session is now rather than where it was launched"
  assert_contains "$(snapshot_panes)" "antigravity $a"
  assert_contains "$(snapshot_panes)" "$HOME/now"
}

@test "a conversation whose summaries database can't be read is saved in its pane's directory" {
  a="$(new_uuid)"
  mkdir -p "$HOME/now"
  write_agy_conversation "$a" "$HOME" prompted "Unreadable summaries"
  echo "not a database" > "$(agy_dir)/conversation_summaries.db"
  agy_window agy "$a" "$HOME/now"

  run tap save
  [ "$status" -eq 0 ]
  assert_contains "$output" "could not be read — recording"
  assert_contains "$output" "$HOME/now, which is where the session is now"
  assert_contains "$(snapshot_panes)" "antigravity $a"
}

@test "a conversation id that is not a UUID is never typed, and the pane starts a fresh agy" {
  save_agy_pane
  tx kill-server
  python3 - "$(snapshot)" <<'PY'
import json, sys
d = json.load(open(sys.argv[1]))
d["sessions"][0]["windows"][0]["panes"][0]["session_id"] = "x; touch $HOME/typed"
json.dump(d, open(sys.argv[1], "w"))
PY
  : > "$HOME/stub-launches.log"

  run tap restore
  assert_contains "$output" "has a session id that is not a UUID — starting a fresh agy"
  grep -qx "$HOME :: agy " "$HOME/stub-launches.log"
  [ ! -e "$HOME/typed" ]
}

@test "a window with one pane of each kind comes back whole" {
  a="$(new_uuid)"; b="$(new_uuid)"; c="$(new_uuid)"; d="$(new_uuid)"
  write_transcript "$a" "$HOME"
  write_rollout "$b" "$HOME" >/dev/null
  write_grok_session "$c" "$HOME"
  write_agy_conversation "$d" "$HOME"
  claude_window four "$a"
  tx split-window -d -t work:four -c "$HOME" "codex resume $b"
  tx split-window -d -t work:four -c "$HOME" "grok --resume $c"
  tx split-window -d -t work:four -c "$HOME" "agy --conversation $d"
  wait_until 10 codex_running
  wait_until 10 grok_running "$c"
  all_four_saved() { tap save >/dev/null 2>&1; [ "$(snapshot_panes 2>/dev/null | grep -c .)" -eq 4 ] && snapshot_panes | grep -q "antigravity $d"; }
  wait_until 10 all_four_saved
  tx kill-server
  : > "$HOME/stub-launches.log"

  run tap restore
  [ "$status" -eq 0 ]
  assert_contains "$output" "work:1: 4 pane(s)"
  assert_contains "$(launches)" ":: --resume $a"
  assert_contains "$(launches)" ":: codex resume $b"
  assert_contains "$(launches)" ":: grok --resume $c"
  assert_contains "$(launches)" ":: agy --conversation $d"
}

@test "list shows an Antigravity pane by its conversation's title" {
  save_agy_pane
  run tap list
  [ "$status" -eq 0 ]
  assert_contains "$output" "Fix the tests  [antigravity]"
}

@test "doctor counts a live Antigravity conversation, and says when Antigravity has no save trigger" {
  save_agy_pane
  run tap doctor
  assert_contains "$output" "all 1 live session(s) appear in a snapshot"
  assert_contains "$output" "--    Antigravity SessionStart save trigger not installed (~/.gemini/config/hooks.json)"
  doctor_json
  assert_warning antigravity_hook_missing
  [ "$(jget hooks.antigravity)" = false ]
}

@test "doctor doesn't warn about a fresh agy, and warns about one whose conversation can't be told" {
  a="$(new_uuid)"; b="$(new_uuid)"
  write_agy_conversation "$a" "$HOME"; write_agy_conversation "$b" "$HOME"
  mkdir -p "$(SNAPSHOT_DIR)"
  tx new-window -d -t work -n fresh -c "$HOME" "agy"
  wait_until 10 pane_runs work:fresh agy

  run tap doctor
  refute_contains "$output" "antigravity pane(s) have no session id"

  tx new-window -d -t work -n two -c "$HOME" "STUB_AGY_ALSO=$b agy --conversation $a"
  wait_until 10 pane_runs work:two agy
  run tap doctor
  assert_contains "$output" "WARN  1 live antigravity pane(s) have no session id, so a restore would open a fresh one there"
  doctor_json
  assert_problem antigravity_pane_unidentified
}

@test "doctor finds an Antigravity save trigger in its hooks file" {
  mkdir -p "$(agy_dir)" "$HOME/.gemini/config" "$(SNAPSHOT_DIR)"
  printf '{"tmux-agent-panes":{"SessionStart":[{"type":"command","command":"%s save"}]}}\n' \
    "$TOOL" > "$HOME/.gemini/config/hooks.json"

  run tap doctor
  assert_contains "$output" "ok    Antigravity save trigger installed in ~/.gemini/config/hooks.json"
  doctor_json
  [ "$(jget hooks.antigravity)" = true ]
}

@test "doctor doesn't take a hook on another Antigravity event as a save trigger" {
  mkdir -p "$(agy_dir)" "$HOME/.gemini/config" "$(SNAPSHOT_DIR)"
  printf '{"tmux-agent-panes":{"Stop":[{"type":"command","command":"%s save"}]}}\n' \
    "$TOOL" > "$HOME/.gemini/config/hooks.json"

  run tap doctor
  [ "$status" -eq 0 ]
  assert_contains "$output" "--    Antigravity SessionStart save trigger not installed"
}

@test "doctor counts only an Antigravity SessionStart hook's command as a save trigger" {
  mkdir -p "$(agy_dir)" "$HOME/.gemini/config" "$(SNAPSHOT_DIR)"
  printf '{"tmux-agent-panes":{"SessionStart":[{"type":"command","command":"true","statusMessage":"%s save"}]}}\n' \
    "$TOOL" > "$HOME/.gemini/config/hooks.json"

  run tap doctor
  [ "$status" -eq 0 ]
  assert_contains "$output" "--    Antigravity SessionStart save trigger not installed"
}

@test "doctor doesn't count a hook that Antigravity's hooks file disables" {
  # Antigravity's hooks page puts `enabled` on each named hook, beside its
  # events, and says false disables the hook without removing it.
  mkdir -p "$(agy_dir)" "$HOME/.gemini/config" "$(SNAPSHOT_DIR)"
  printf '{"tmux-agent-panes":{"enabled":false,"SessionStart":[{"type":"command","command":"%s save"}]}}\n' \
    "$TOOL" > "$HOME/.gemini/config/hooks.json"
  run tap doctor
  [ "$status" -eq 0 ]
  assert_contains "$output" "--    Antigravity SessionStart save trigger not installed"
  doctor_json
  [ "$(jget hooks.antigravity)" = false ]

  # Another hook that is on still counts, and so does one marked enabled.
  for other in '' '"enabled":true,'; do
    printf '{"off":{"enabled":false,"SessionStart":[{"type":"command","command":"%s save"}]},"on":{%s"SessionStart":[{"type":"command","command":"%s save"}]}}\n' \
      "$TOOL" "$other" "$TOOL" > "$HOME/.gemini/config/hooks.json"
    run tap doctor
    assert_contains "$output" "ok    Antigravity save trigger installed in ~/.gemini/config/hooks.json"
  done
}

@test "doctor says nothing about Antigravity on a machine without it" {
  mkdir -p "$(SNAPSHOT_DIR)"
  run tap doctor
  assert_contains "$output" "tmux-agent-panes doctor"
  refute_contains "$output" "Antigravity"
}

@test "doctor finds an Antigravity save trigger in a workspace's hooks file" {
  mkdir -p "$(agy_dir)" "$(SNAPSHOT_DIR)" .agents
  printf '{"tmux-agent-panes":{"SessionStart":[{"type":"command","command":"%s save"}]}}\n' \
    "$TOOL" > .agents/hooks.json
  run tap doctor
  assert_contains "$output" "ok    Antigravity save trigger installed in $PWD/.agents/hooks.json"
  doctor_json
  [ "$(jget hooks.antigravity)" = true ]

  # From a subdirectory of a git checkout, the file at the checkout's root.
  git init -q .
  mkdir -p sub
  cd sub
  doctor_json
  [ "$(jget hooks.antigravity)" = true ]
}

@test "on macOS, the paths a process holds open are read with lsof, without looking up host names or port names" {
  # A stand-in lsof, first on PATH, records its arguments and reports one
  # file. -n and -P keep lsof from looking up a name for each network
  # connection, which can stall on a slow resolver.
  mkdir -p "$HOME/lsof-bin"
  printf '#!/bin/sh\nprintf "%%s\\n" "$*" > "$HOME/lsof-args"\nprintf "p4242\\nn/tmp/held.lock\\n"\n' > "$HOME/lsof-bin/lsof"
  chmod +x "$HOME/lsof-bin/lsof"
  run env PATH="$HOME/lsof-bin:$PATH" bash -c 'source "$1"; UNAME=Darwin; open_paths_of 4242' _ "$TOOL"
  [ "$status" -eq 0 ]
  [ "$output" = /tmp/held.lock ]
  read -r -a args < "$HOME/lsof-args"
  [[ " ${args[*]} " == *" -n "* ]] || return 1
  [[ " ${args[*]} " == *" -P "* ]] || return 1
  [[ " ${args[*]} " == *" -p 4242 "* ]] || return 1
}
