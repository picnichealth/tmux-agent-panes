#!/usr/bin/env bats
# Grok panes: found by the entry the process has in Grok's registry of running
# sessions, and resumed by session id.

load helpers

setup() { isolate; start_server; }
teardown() { cleanup; }

launches() { cat "$HOME/stub-launches.log"; }
registry() { echo "${GROK_HOME:-$HOME/.grok}/active_sessions.json"; }

# A prompted Claude session in a window of its own, so a save has one pane
# that is worth a snapshot.
prompted_claude_pane() {
  C="$(new_uuid)"; write_transcript "$C" "$HOME"
  claude_window claude "$C"
}

# A process named grok that keeps its arguments in its command line and has no
# registry entry, as a restored grok looks before it registers.
argv_grok_window() {
  local window="$1"; shift
  mkdir -p "$HOME/.stub/sleepers/argv"
  [ -x "$HOME/.stub/sleepers/argv/grok" ] || cp /bin/bash "$HOME/.stub/sleepers/argv/grok"
  tx new-window -d -t work -n "$window" -c "$HOME" \
    "$HOME/.stub/sleepers/argv/grok -c 'while :; do sleep 60; done' grok $*"
  wait_until 10 pane_runs "work:$window" grok
}

# The tool's own list of the sessions that are running in panes.
live_sessions() {
  bash -c 'source "$1"; live_agent_panes' _ "$TOOL"
}

# A prompted Grok session in a window of its own, saved.
save_grok_pane() {
  A="$(new_uuid)"
  write_grok_session "$A" "$HOME"
  grok_window grok "$A"
  run tap save
}

@test "a Grok pane is saved with its session id and its launch directory" {
  a="$(new_uuid)"
  mkdir -p "$HOME/launch"
  # The session started in another directory than the pane is in now.
  write_grok_session "$a" "$HOME/launch"
  grok_window grok "$a"

  run tap save
  [ "$status" -eq 0 ]
  assert_contains "$output" "saved 1 pane(s)"
  assert_contains "$(snapshot_panes)" "grok $a None $HOME/launch None"
  # A copy of the tool that reads only format 1 or 2 can start this pane as Claude.
  [ "$(python3 -c 'import json, sys; print(json.load(open(sys.argv[1]))["version"])' "$(snapshot)")" = 3 ]
}

@test "restore resumes a Grok session by its id" {
  save_grok_pane
  [ "$status" -eq 0 ]
  tx kill-server
  : > "$HOME/stub-launches.log"

  run tap restore
  [ "$status" -eq 0 ]
  assert_contains "$(launches)" "$HOME :: grok --resume $A"
  assert_contains "$output" "work:1: 1 pane(s)"
}

@test "a Grok session that is running is never resumed twice" {
  save_grok_pane
  : > "$HOME/stub-launches.log"

  run tap restore
  [ "$status" -eq 0 ]
  assert_contains "$output" "already restored — all 1 session(s) in the snapshot are running:
  grok session"
  assert_contains "$output" "($A)
If one of them was still exiting, run tmux-agent-panes restore again to resume it, before the next save.
After that save, which replaces the snapshot, use restore --at with the newest generation from before this restore, which list --all shows."
  [ ! -s "$HOME/stub-launches.log" ]
}

@test "a Grok session whose files are gone starts a fresh grok" {
  save_grok_pane
  tx kill-server
  rm -r "$HOME/.grok/sessions"
  : > "$HOME/stub-launches.log"

  run tap restore
  assert_contains "$output" "has no session files for grok session $A — starting a fresh grok"
  grep -qx "$HOME :: grok " "$HOME/stub-launches.log"
  refute_contains "$(launches)" "--resume"
}

@test "the tests' wait for a pane goes by its process, not by the command tmux reports" {
  # When tmux can't read which program a pane runs, it reports the command the
  # pane was started with. A pane whose process has exited is one such pane.
  # pane_runs must not take that for a running grok, or a test can save before
  # the stub has registered.
  tx set-option -g remain-on-exit on
  tx new-window -d -t work -n gone -c "$HOME" "grok --resume $(new_uuid)"
  pane_dead() { [ "$(tx display-message -p -t work:gone '#{pane_dead}')" = 1 ]; }
  wait_until 10 pane_dead
  [ "$(tx display-message -p -t work:gone '#{pane_current_command}')" = grok ] ||
    skip "this tmux doesn't report a dead pane's start command"

  run pane_runs work:gone grok
  [ "$status" -ne 0 ]
}

@test "a Grok session that received no prompt is not worth a snapshot of its own" {
  tx new-window -d -t work -n fresh -c "$HOME" "grok"
  wait_until 10 pane_runs work:fresh grok

  run tap save
  assert_contains "$output" "skip: all 1 agent pane(s) are fresh, empty sessions"
  [ ! -e "$(snapshot)" ]
}

@test "a prompt is found by the answer in the chat history when the summary has no turn count" {
  a="$(new_uuid)"
  write_grok_session "$a" "$HOME"
  python3 - "$HOME/.grok/sessions" "$a" <<'PY'
import glob, json, os, sys
path = glob.glob(os.path.join(sys.argv[1], "*", sys.argv[2], "summary.json"))[0]
d = json.load(open(path)); del d["next_trace_turn"]; json.dump(d, open(path, "w"))
PY
  grok_window grok "$a"

  run tap save
  [ "$status" -eq 0 ]
  assert_contains "$output" "saved 1 pane(s)"
}

@test "a session whose summary has no launch directory is saved where it runs now" {
  a="$(new_uuid)"
  mkdir -p "$HOME/now"
  write_grok_session "$a" "$HOME"
  grok_window grok "$a" "$HOME/now"
  python3 - "$(compgen -G "$HOME/.grok/sessions/*/$a")/summary.json" <<'PY'
import json, sys
d = json.load(open(sys.argv[1]))
del d["info"]["cwd"]
json.dump(d, open(sys.argv[1], "w"))
PY

  run tap save
  [ "$status" -eq 0 ]
  assert_contains "$output" "no cwd"
  # macOS gives the directory through /private, so only its end is matched.
  assert_contains "$output" "$HOME/now, which is where the session is now rather than where it was launched"
  assert_contains "$(snapshot_panes)" "grok $a"
  assert_contains "$(snapshot_panes)" "$HOME/now"
}

@test "a session whose summary can't be read is saved where it runs now" {
  a="$(new_uuid)"
  mkdir -p "$HOME/now"
  write_grok_session "$a" "$HOME"
  grok_window grok "$a" "$HOME/now"
  echo "not json" > "$(compgen -G "$HOME/.grok/sessions/*/$a")/summary.json"

  # The answer in the chat history still shows a prompt.
  run tap save
  [ "$status" -eq 0 ]
  assert_contains "$output" "could not be read — recording"
  assert_contains "$output" "$HOME/now, which is where the session is now"
  assert_contains "$(snapshot_panes)" "grok $a"
}

@test "a registry entry left by an earlier process with the same pid is not used (Linux)" {
  [ "$(uname)" = Linux ] || skip "the start time is read from /proc, which macOS doesn't have"
  a="$(new_uuid)"
  write_grok_session "$a" "$HOME"
  grok_window grok "$a"
  python3 - "$(registry)" <<'PY'
import json, sys
entries = json.load(open(sys.argv[1]))
for e in entries:
    e["pid_start"] = int(e["pid_start"]) + 1
json.dump(entries, open(sys.argv[1], "w"))
PY

  run tap save
  assert_contains "$output" "has no recoverable grok session id — restore will open a fresh grok"
  refute_contains "$(snapshot_panes 2>/dev/null)" "$a"
}

@test "after /new, the session opened last is the pane's, and both count as running" {
  a="$(new_uuid)"; b="$(new_uuid)"
  write_grok_session "$a" "$HOME"; write_grok_session "$b" "$HOME"
  grok_window grok "$a"
  # /new starts another session in the same process, and its entry joins the first.
  python3 - "$(registry)" "$b" <<'PY'
import json, sys
entries = json.load(open(sys.argv[1]))
later = dict(entries[0], session_id=sys.argv[2], opened_at="9999-01-01T00:00:00.000000000Z")
json.dump(entries + [later], open(sys.argv[1], "w"))
PY

  run tap save
  [ "$status" -eq 0 ]
  assert_contains "$(snapshot_panes)" "grok $b"
  refute_contains "$(snapshot_panes)" "$a"

  run live_sessions
  assert_contains "$output" "$a"
  assert_contains "$output" "$b"
}

@test "two entries of one process that can't be put in order: no id is saved, and both count as running" {
  a="$(new_uuid)"; b="$(new_uuid)"
  write_grok_session "$a" "$HOME"; write_grok_session "$b" "$HOME"
  prompted_claude_pane
  grok_window grok "$a"
  python3 - "$(registry)" "$b" <<'PY'
import json, sys
entries = json.load(open(sys.argv[1]))
del entries[0]["opened_at"]
json.dump(entries + [dict(entries[0], session_id=sys.argv[2])], open(sys.argv[1], "w"))
PY

  run tap save
  [ "$status" -eq 0 ]
  assert_contains "$output" "has no recoverable grok session id — restore will open a fresh grok"
  assert_contains "$(snapshot_panes)" "grok None"
  refute_contains "$(snapshot_panes)" "$a"
  refute_contains "$(snapshot_panes)" "$b"

  run live_sessions
  assert_contains "$output" "$a"
  assert_contains "$output" "$b"
}

@test "a Grok pane with no registry entry yet is saved with no id, and still counts as running" {
  a="$(new_uuid)"
  write_grok_session "$a" "$HOME"
  prompted_claude_pane
  argv_grok_window early --resume "$a"

  # The id in a command line goes stale after /new, so save doesn't record it.
  run tap save
  [ "$status" -eq 0 ]
  assert_contains "$(snapshot_panes)" "grok None"
  refute_contains "$(snapshot_panes)" "$a"

  run live_sessions
  assert_contains "$output" "$a"
}

@test "a registry that can't be read gives no id, even beside an id in the command line" {
  a="$(new_uuid)"
  write_grok_session "$a" "$HOME"
  prompted_claude_pane
  argv_grok_window early --resume "$a"
  mkdir -p "$HOME/.grok"
  echo "not json" > "$(registry)"

  run tap save
  [ "$status" -eq 0 ]
  assert_contains "$(snapshot_panes)" "grok None"
  refute_contains "$(snapshot_panes)" "$a"
}

@test "on macOS an entry opened before the process started is left out" {
  a="$(new_uuid)"; b="$(new_uuid)"
  mkdir -p "$HOME/.grok"
  # A process that started at noon. An earlier process with the same pid left
  # the first entry an hour before, and this one opened the second a minute after.
  printf '[{"session_id":"%s","pid":4242,"cwd":"/old","opened_at":"2026-01-31T11:00:00.5Z"},{"session_id":"%s","pid":4242,"cwd":"/new","opened_at":"2026-01-31T12:01:00.123456789Z"}]\n' \
    "$a" "$b" > "$(registry)"

  run env TZ=UTC bash -c '
    source "$1"
    UNAME=Darwin
    proc_start_of() { echo "Sat Jan 31 12:00:00 2026"; }
    grok_sessions_for_pid 4242' _ "$TOOL"
  [ "$status" -eq 0 ]
  assert_contains "$output" "$b"
  refute_contains "$output" "$a"
}

@test "on macOS an entry with no usable opened_at gives no id, and still counts as running" {
  a="$(new_uuid)"
  mkdir -p "$HOME/.grok"
  printf '[{"session_id":"%s","pid":4242,"cwd":"/somewhere"}]\n' "$a" > "$(registry)"

  run env TZ=UTC bash -c '
    source "$1"
    UNAME=Darwin
    proc_start_of() { echo "Sat Jan 31 12:00:00 2026"; }
    agent_grok_session_for_pid 4242 || echo "no id for save"
    agent_grok_live_sessions 4242' _ "$TOOL"
  [ "$status" -eq 0 ]
  assert_contains "$output" "no id for save"
  assert_contains "$output" "$a"
}

@test "two panes saved with one Grok session resume it once" {
  save_grok_pane
  tx kill-server
  python3 - "$(snapshot)" <<'PY'
import json, sys
d = json.load(open(sys.argv[1]))
panes = d["sessions"][0]["windows"][0]["panes"]
panes.append(dict(panes[0]))
json.dump(d, open(sys.argv[1], "w"))
PY
  : > "$HOME/stub-launches.log"

  run tap restore
  assert_contains "$output" "holds grok session $A, which another pane is resuming — starting a fresh grok"
  [ "$(grep -c -- "--resume $A" "$HOME/stub-launches.log")" -eq 1 ]
}

@test "a GROK_HOME in the tool's own environment is carried into the launch line" {
  export GROK_HOME="$HOME/grok-elsewhere"
  a="$(new_uuid)"
  write_grok_session "$a" "$HOME"
  tx new-window -d -t work -n grok -c "$HOME" "GROK_HOME=$GROK_HOME grok --resume $a"
  wait_until 10 grok_running "$a"
  tap save >/dev/null
  assert_contains "$(snapshot_panes)" "grok $a"
  tx kill-server

  run tap restore
  [ "$status" -eq 0 ]
  typed() { tx capture-pane -p -J -t work:1 | grep -q "env GROK_HOME=$GROK_HOME grok --resume $a"; }
  wait_until 10 typed
}

@test "a session id that is not a UUID is never typed, and the pane starts a fresh grok" {
  save_grok_pane
  tx kill-server
  python3 - "$(snapshot)" <<'PY'
import json, sys
d = json.load(open(sys.argv[1]))
d["sessions"][0]["windows"][0]["panes"][0]["session_id"] = "x; touch $HOME/typed"
json.dump(d, open(sys.argv[1], "w"))
PY
  : > "$HOME/stub-launches.log"

  run tap restore
  assert_contains "$output" "has a session id that is not a UUID — starting a fresh grok"
  grep -qx "$HOME :: grok " "$HOME/stub-launches.log"
  [ ! -e "$HOME/typed" ]
}

@test "a Claude pane and a Grok pane in one window each come back as themselves" {
  a="$(new_uuid)"; b="$(new_uuid)"
  write_transcript "$a" "$HOME"
  write_grok_session "$b" "$HOME"
  claude_window pair "$a"
  tx split-window -d -t work:pair -c "$HOME" "grok --resume $b"
  wait_until 10 grok_running "$b"
  tap save >/dev/null
  tx kill-server
  : > "$HOME/stub-launches.log"

  run tap restore
  [ "$status" -eq 0 ]
  assert_contains "$output" "work:1: 2 pane(s)"
  assert_contains "$(launches)" ":: --resume $a"
  assert_contains "$(launches)" ":: grok --resume $b"
}

@test "list marks a Grok pane" {
  save_grok_pane
  run tap list
  [ "$status" -eq 0 ]
  assert_contains "$output" "[grok]"
}

@test "doctor counts a live Grok session, and says when Grok has no save trigger" {
  save_grok_pane
  run tap doctor
  assert_contains "$output" "all 1 live session(s) appear in a snapshot"
  assert_contains "$output" "--    Grok SessionStart save trigger not installed (~/.grok/hooks)"
  doctor_json
  assert_warning grok_hook_missing
  [ "$(jget hooks.grok)" = false ]
}

@test "doctor warns about a live Grok pane that has no session id" {
  mkdir -p "$HOME/.grok" "$(SNAPSHOT_DIR)"
  argv_grok_window waiting

  run tap doctor
  [ "$status" -ne 0 ]
  assert_contains "$output" "WARN  1 live grok pane(s) have no session id, so a restore would open a fresh one there"
  doctor_json
  assert_problem grok_pane_unidentified
}

@test "doctor finds a Grok save trigger in Grok's hooks directory" {
  mkdir -p "$HOME/.grok/hooks" "$(SNAPSHOT_DIR)"
  printf '{"hooks":{"SessionStart":[{"hooks":[{"type":"command","command":"%s save"}]}]}}\n' \
    "$TOOL" > "$HOME/.grok/hooks/tmux-agent-panes.json"

  run tap doctor
  assert_contains "$output" "ok    Grok save trigger installed in ~/.grok/hooks/tmux-agent-panes.json"
  doctor_json
  [ "$(jget hooks.grok)" = true ]
}

@test "doctor doesn't take a mention of the tool outside Grok's SessionStart hooks as a trigger" {
  mkdir -p "$HOME/.grok/hooks" "$(SNAPSHOT_DIR)"
  printf '# %s save\n[projects."%s/src/tmux-agent-panes"]\ntrusted = true\n\n[[hooks.Stop]]\ncommand = "%s save"\n' \
    "$TOOL" "$HOME" "$TOOL" > "$HOME/.grok/config.toml"
  printf '{"hooks":{"Stop":[{"hooks":[{"type":"command","command":"%s save"}]}]}}\n' \
    "$TOOL" > "$HOME/.grok/hooks/other.json"

  run tap doctor
  [ "$status" -eq 0 ]
  assert_contains "$output" "--    Grok SessionStart save trigger not installed"
}

@test "doctor counts only a Grok SessionStart hook's command as a save trigger" {
  mkdir -p "$HOME/.grok/hooks" "$(SNAPSHOT_DIR)"
  printf '{"hooks":{"SessionStart":[{"hooks":[{"type":"command","command":"true","statusMessage":"%s save"}]}]}}\n' \
    "$TOOL" > "$HOME/.grok/hooks/other.json"
  printf '[[hooks.SessionStart]]\ncommand = "true"  # %s save\n' "$TOOL" > "$HOME/.grok/config.toml"

  run tap doctor
  [ "$status" -eq 0 ]
  assert_contains "$output" "--    Grok SessionStart save trigger not installed"
}

@test "doctor finds a Grok save trigger in Grok's config file" {
  # doctor reads the hooks under [[hooks.SessionStart]], so a mention of the
  # tool elsewhere in the file isn't a trigger.
  mkdir -p "$HOME/.grok" "$(SNAPSHOT_DIR)"
  grok_toml_trigger > "$HOME/.grok/config.toml"

  run tap doctor
  assert_contains "$output" "ok    Grok save trigger installed in ~/.grok/config.toml"
}

@test "doctor says that Grok runs the save hook in Claude Code's settings" {
  mkdir -p "$HOME/.grok" "$(SNAPSHOT_DIR)"
  printf '{"hooks":{"SessionStart":[{"hooks":[{"type":"command","command":"%s save"}]}]}}\n' \
    "$TOOL" > "$HOME/.claude/settings.json"

  run tap doctor
  assert_contains "$output" "Grok has no save trigger of its own (~/.grok/hooks) — it runs the save hook in Claude Code's settings"
  refute_contains "$output" "Grok SessionStart save trigger not installed"
  doctor_json
  assert_warning grok_hook_via_claude
  [ "$(jget hooks.grok)" = true ]
}

@test "doctor says nothing about Grok on a machine without it" {
  mkdir -p "$(SNAPSHOT_DIR)"
  run tap doctor
  assert_contains "$output" "tmux-agent-panes doctor"
  refute_contains "$output" "Grok"
}

@test "restore doesn't resume a Grok session that runs outside tmux" {
  a="$(new_uuid)"; b="$(new_uuid)"
  write_grok_session "$a" "$HOME"; write_grok_session "$b" "$HOME"
  grok_window one "$a"
  grok_window two "$b"
  tap save >/dev/null
  tx kill-server
  # a runs in a plain terminal, where it registers itself as it does in tmux.
  ( cd "$HOME" && grok --resume "$a" >/dev/null 2>&1 3>&- & )
  wait_until 10 grok_running "$a"
  : > "$HOME/stub-launches.log"

  run tap restore
  [ "$status" -eq 0 ]
  assert_contains "$output" "(1 session(s) already running)"
  wait_until 10 grok_running "$b"
  refute_contains "$(launches)" "--resume $a"
}

@test "restore resumes a Grok session whose process exits while restore waits for it, and not one whose process keeps running" {
  [ "$(uname)" = Linux ] || skip "restore reads a process's environment only on Linux"
  a="$(new_uuid)"; b="$(new_uuid)"; c="$(new_uuid)"
  write_grok_session "$a" "$HOME"; write_grok_session "$b" "$HOME"; write_grok_session "$c" "$HOME"
  # a's and c's processes ignore the hangup when their terminal closes, and
  # keep their entries in active_sessions.json. a's then exits while restore
  # waits for it, as a Grok process still exiting does. c's keeps running, as
  # a Grok started with nohup does.
  tx new-window -d -t work -n one -c "$HOME" "bash -c \"trap '' HUP; exec grok --resume $a\"; true"
  wait_until 10 grok_running "$a"
  tx new-window -d -t work -n three -c "$HOME" "bash -c \"trap '' HUP; exec grok --resume $c\"; true"
  wait_until 10 grok_running "$c"
  grok_window two "$b"
  tap save >/dev/null
  tx kill-server
  grok_running "$a"
  grok_running "$c"
  : > "$HOME/stub-launches.log"
  kill_later 2 "$(grok_pid "$a")"

  run tap restore
  [ "$status" -eq 0 ]
  assert_contains "$output" "(1 session(s) already running)"
  assert_contains "$output" "grok session"
  assert_contains "$output" "($c)"
  assert_contains "$(launches)" "--resume $a"
  assert_contains "$(launches)" "--resume $b"
  refute_contains "$(launches)" "--resume $c"
  wait_until 5 grep -qF -- "$KILLED" "$HOME/stub-launches.log"
  [ "$(launch_line "$KILLED")" -lt "$(launch_line "--resume $a")" ]
  grok_running "$c"
}

@test "doctor finds a Grok save trigger in a project's hooks, and in Cursor's hooks file" {
  mkdir -p "$HOME/.grok" "$(SNAPSHOT_DIR)" .grok/hooks
  # Grok reads a project's hooks at the root of its git checkout.
  git init -q
  printf '{"hooks":{"SessionStart":[{"hooks":[{"type":"command","command":"%s save"}]}]}}\n' \
    "$TOOL" > .grok/hooks/save.json
  run tap doctor
  assert_contains "$output" "ok    Grok save trigger found in $(pwd -P)/.grok/hooks/save.json, a project's hooks"
  doctor_json
  [ "$(jget hooks.grok)" = true ]

  # Cursor's file, with Cursor's name for the event.
  rm .grok/hooks/save.json
  mkdir -p "$HOME/.cursor"
  printf '{"version":1,"hooks":{"sessionStart":[{"hooks":[{"type":"command","command":"%s save"}]}]}}\n' "$TOOL" > "$HOME/.cursor/hooks.json"
  doctor_json
  assert_warning grok_hook_via_cursor
  [ "$(jget hooks.grok)" = true ]
  assert_contains "$(jmessage warnings grok_hook_via_cursor)" "it runs the save hook in ~/.cursor/hooks.json, Cursor's hooks file"

  # With Grok's Cursor compatibility off for hooks, Grok doesn't read it.
  printf '[compat.cursor]\nhooks = false\n' > "$HOME/.grok/config.toml"
  doctor_json
  assert_warning grok_hook_missing
  [ "$(jget hooks.grok)" = false ]
}

@test "from a subdirectory, doctor finds a save hook in Cursor's hooks file at the checkout's root" {
  # Cursor's hooks page puts a project's file at <project-root>/.cursor/hooks.json.
  mkdir -p "$HOME/.grok" "$(SNAPSHOT_DIR)"
  project="$BATS_TEST_TMPDIR/project"
  mkdir -p "$project/.cursor" "$project/sub"
  # git gives the checkout's root with its symlinks resolved, and on macOS the
  # temporary directory is under /var, a link to /private/var.
  project="$(cd "$project" && pwd -P)"
  git -C "$project" init -q
  printf '{"version":1,"hooks":{"sessionStart":[{"hooks":[{"type":"command","command":"%s save"}]}]}}\n' "$TOOL" > "$project/.cursor/hooks.json"
  cd "$project/sub"
  doctor_json
  assert_warning grok_hook_via_cursor
  [ "$(jget hooks.grok)" = true ]
  assert_contains "$(jmessage warnings grok_hook_via_cursor)" "it runs the save hook in $project/.cursor/hooks.json, Cursor's hooks file"
}

@test "doctor doesn't count the Claude Code save hook for Grok when Grok's Claude compatibility is off" {
  mkdir -p "$HOME/.grok" "$(SNAPSHOT_DIR)"
  printf '{"hooks":{"SessionStart":[{"hooks":[{"type":"command","command":"%s save"}]}]}}\n' \
    "$TOOL" > "$HOME/.claude/settings.json"
  printf 'compat.claude.hooks = false # in a comment: hooks = true\n' > "$HOME/.grok/config.toml"
  doctor_json
  assert_warning grok_hook_missing
  [ "$(jget hooks.grok)" = false ]

  rm "$HOME/.grok/config.toml"
  GROK_CLAUDE_HOOKS_ENABLED=0 doctor_json
  assert_warning grok_hook_missing
  doctor_json
  assert_warning grok_hook_via_claude
}

@test "doctor reads Grok's Claude compatibility switch from its managed files and /etc/grok's requirements, in Grok's order" {
  sys="$TMUX_AGENT_PANES_GROK_SYSTEM_DIR"
  mkdir -p "$HOME/.grok" "$(SNAPSHOT_DIR)" "$sys"
  printf '{"hooks":{"SessionStart":[{"hooks":[{"type":"command","command":"%s save"}]}]}}\n' \
    "$TOOL" > "$HOME/.claude/settings.json"
  # Grok's configuration reference merges /etc/grok's managed_config.toml,
  # then the one in Grok's home directory, then config.toml, then the
  # requirements.toml in Grok's home directory, then /etc/grok's, a later file
  # winning. The next test covers the one in Grok's home directory.
  printf '[compat.claude]\nhooks = false\n' > "$sys/managed_config.toml"
  doctor_json
  assert_warning grok_hook_missing
  [ "$(jget hooks.grok)" = false ]

  printf '[compat.claude]\nhooks = true\n' > "$HOME/.grok/managed_config.toml"
  doctor_json
  assert_warning grok_hook_via_claude
  rm "$sys/managed_config.toml"
  printf '[compat]\nclaude.hooks = false\n' > "$HOME/.grok/managed_config.toml"
  doctor_json
  assert_warning grok_hook_missing

  printf '[compat.claude]\nhooks = true # turned back on\n' > "$HOME/.grok/config.toml"
  doctor_json
  assert_warning grok_hook_via_claude

  printf '[[hooks.Stop]]\nhooks = []\n\n[compat.claude]\nhooks = false\n' > "$sys/requirements.toml"
  doctor_json
  assert_warning grok_hook_missing
  printf 'compat.claude.hooks = true\n' > "$sys/requirements.toml"
  printf 'compat.claude.hooks = false\n' > "$HOME/.grok/config.toml"
  doctor_json
  assert_warning grok_hook_via_claude

  # A key under an array of tables belongs to that table, so it isn't the switch.
  printf '[[hooks.Stop]]\ncompat.claude.hooks = true\n' > "$sys/requirements.toml"
  doctor_json
  assert_warning grok_hook_missing
}

@test "doctor reads Grok's compatibility switches from the requirements.toml in Grok's home directory, above config.toml and below /etc/grok's" {
  sys="$TMUX_AGENT_PANES_GROK_SYSTEM_DIR"
  mkdir -p "$HOME/.grok" "$(SNAPSHOT_DIR)" "$sys"
  printf '{"hooks":{"SessionStart":[{"hooks":[{"type":"command","command":"%s save"}]}]}}\n' \
    "$TOOL" > "$HOME/.claude/settings.json"
  # Grok merges this file above config.toml and below /etc/grok's
  # requirements.toml, and doesn't check its signature to do so.
  printf '[compat.claude]\nhooks = false\n' > "$HOME/.grok/requirements.toml"
  doctor_json
  assert_warning grok_hook_missing
  [ "$(jget hooks.grok)" = false ]
  printf '[compat.claude]\nhooks = true\n' > "$HOME/.grok/config.toml"
  doctor_json
  assert_warning grok_hook_missing

  printf 'compat.claude.hooks = true\n' > "$HOME/.grok/requirements.toml"
  printf 'compat.claude.hooks = false\n' > "$HOME/.grok/config.toml"
  doctor_json
  assert_warning grok_hook_via_claude

  # /etc/grok's requirements.toml wins over it, either way.
  printf '[compat.claude]\nhooks = false\n' > "$sys/requirements.toml"
  doctor_json
  assert_warning grok_hook_missing
  printf '[compat.claude]\nhooks = true\n' > "$sys/requirements.toml"
  printf '[compat.claude]\nhooks = false\n' > "$HOME/.grok/requirements.toml"
  doctor_json
  assert_warning grok_hook_via_claude
  rm "$sys/requirements.toml"
  doctor_json
  assert_warning grok_hook_missing

  # The variable wins over it.
  GROK_CLAUDE_HOOKS_ENABLED=1 doctor_json
  assert_warning grok_hook_via_claude

  # Cursor's switch is read from it too.
  rm "$HOME/.claude/settings.json" "$HOME/.grok/config.toml"
  mkdir -p "$HOME/.cursor"
  printf '{"version":1,"hooks":{"sessionStart":[{"hooks":[{"type":"command","command":"%s save"}]}]}}\n' "$TOOL" > "$HOME/.cursor/hooks.json"
  doctor_json
  assert_warning grok_hook_via_cursor
  printf '[compat.cursor]\nhooks = false\n' > "$HOME/.grok/requirements.toml"
  doctor_json
  assert_warning grok_hook_missing
}

@test "GROK_CLAUDE_HOOKS_ENABLED and GROK_CURSOR_HOOKS_ENABLED win over every file, read as Grok reads them" {
  sys="$TMUX_AGENT_PANES_GROK_SYSTEM_DIR"
  mkdir -p "$HOME/.grok" "$(SNAPSHOT_DIR)" "$sys" "$HOME/.cursor"
  printf '{"hooks":{"SessionStart":[{"hooks":[{"type":"command","command":"%s save"}]}]}}\n' \
    "$TOOL" > "$HOME/.claude/settings.json"
  printf 'compat.claude.hooks = false\n' > "$HOME/.grok/config.toml"
  GROK_CLAUDE_HOOKS_ENABLED=1 doctor_json
  assert_warning grok_hook_via_claude
  rm "$HOME/.grok/config.toml"

  printf '[compat.claude]\nhooks = false\n' > "$sys/requirements.toml"
  GROK_CLAUDE_HOOKS_ENABLED=Yes doctor_json
  assert_warning grok_hook_via_claude
  # Grok leaves a value it doesn't read as a Boolean to the files.
  GROK_CLAUDE_HOOKS_ENABLED=maybe doctor_json
  assert_warning grok_hook_missing
  rm "$sys/requirements.toml"
  GROK_CLAUDE_HOOKS_ENABLED=' off ' doctor_json
  assert_warning grok_hook_missing
  GROK_CLAUDE_HOOKS_ENABLED=disabled doctor_json
  assert_warning grok_hook_missing

  rm "$HOME/.claude/settings.json"
  printf '{"version":1,"hooks":{"sessionStart":[{"hooks":[{"type":"command","command":"%s save"}]}]}}\n' "$TOOL" > "$HOME/.cursor/hooks.json"
  printf '[compat.cursor]\nhooks = false\n' > "$sys/requirements.toml"
  doctor_json
  assert_warning grok_hook_missing
  GROK_CURSOR_HOOKS_ENABLED=on doctor_json
  assert_warning grok_hook_via_cursor
  rm "$sys/requirements.toml"
  GROK_CURSOR_HOOKS_ENABLED=no doctor_json
  assert_warning grok_hook_missing
}

# A save trigger in Grok's TOML shape.
grok_toml_trigger() {
  printf '[[hooks.SessionStart]]\nhooks = [{ type = "command", command = "%s save" }]\n' "$TOOL"
}

@test "doctor finds a Grok save trigger in /etc/grok, and allow_managed_hooks_only there skips the others" {
  sys="$TMUX_AGENT_PANES_GROK_SYSTEM_DIR"
  mkdir -p "$HOME/.grok/hooks" "$(SNAPSHOT_DIR)" "$sys"
  printf '{"hooks":{"SessionStart":[{"hooks":[{"type":"command","command":"%s save"}]}]}}\n' \
    "$TOOL" > "$HOME/.grok/hooks/save.json"
  doctor_json
  [ "$(jget hooks.grok)" = true ]

  # The policy keeps Grok from running the trigger in its hooks directory.
  printf 'allow_managed_hooks_only = true # an organization set this\n' > "$sys/requirements.toml"
  run tap doctor
  assert_contains "$output" "Grok runs only the hooks your organization manages, because allow_managed_hooks_only is set in $sys/requirements.toml"
  doctor_json
  assert_warning grok_hooks_managed_only
  [ "$(jget hooks.grok)" = false ]

  # A save trigger in /etc/grok's managed_config.toml runs all the same.
  grok_toml_trigger > "$sys/managed_config.toml"
  run tap doctor
  assert_contains "$output" "ok    Grok save trigger installed in $sys/managed_config.toml, a file your organization manages"
  doctor_json
  [ "$(jget hooks.grok)" = true ]
  refute_contains " $(jcodes warnings) " " grok_hooks_managed_only "

  # So does one in /etc/grok's requirements.toml.
  rm "$sys/managed_config.toml"
  { printf 'allow_managed_hooks_only = true\n'; grok_toml_trigger; } > "$sys/requirements.toml"
  doctor_json
  [ "$(jget hooks.grok)" = true ]
}

@test "doctor counts a Grok save trigger in ~/.grok/managed_config.toml until a managed file sets allow_managed_hooks_only" {
  mkdir -p "$HOME/.grok" "$(SNAPSHOT_DIR)"
  grok_toml_trigger > "$HOME/.grok/managed_config.toml"
  run tap doctor
  assert_contains "$output" "ok    Grok save trigger installed in ~/.grok/managed_config.toml"
  doctor_json
  [ "$(jget hooks.grok)" = true ]

  # Grok's hooks guide accepts the camelCase name, and a value that isn't a
  # Boolean turns the policy on.
  { printf 'allowManagedHooksOnly = "yes"\n'; grok_toml_trigger; } > "$HOME/.grok/managed_config.toml"
  doctor_json
  assert_warning grok_hooks_managed_only
  assert_contains "$(jmessage warnings grok_hooks_managed_only)" "allow_managed_hooks_only is set in ~/.grok/managed_config.toml"
  [ "$(jget hooks.grok)" = false ]

  # false leaves it off.
  { printf 'allow_managed_hooks_only = false\n'; grok_toml_trigger; } > "$HOME/.grok/managed_config.toml"
  doctor_json
  [ "$(jget hooks.grok)" = true ]

  # Claude Code's managed-settings.json turns it on for Grok too, so neither
  # this trigger nor the one in Claude Code's settings runs.
  printf '{"hooks":{"SessionStart":[{"hooks":[{"type":"command","command":"%s save"}]}]}}\n' \
    "$TOOL" > "$HOME/.claude/settings.json"
  mkdir -p "$TMUX_AGENT_PANES_CLAUDE_MANAGED_DIR"
  printf '{"allowManagedHooksOnly": true}\n' > "$TMUX_AGENT_PANES_CLAUDE_MANAGED_DIR/managed-settings.json"
  doctor_json
  assert_warning grok_hooks_managed_only
  refute_contains " $(jcodes warnings) " " grok_hook_via_claude "
  [ "$(jget hooks.grok)" = false ]
}

@test "doctor follows allow_managed_hooks_only in the requirements.toml in Grok's home directory, and names the file Grok names" {
  sys="$TMUX_AGENT_PANES_GROK_SYSTEM_DIR"
  mkdir -p "$HOME/.grok/hooks" "$(SNAPSHOT_DIR)"
  printf '{"hooks":{"SessionStart":[{"hooks":[{"type":"command","command":"%s save"}]}]}}\n' \
    "$TOOL" > "$HOME/.grok/hooks/save.json"
  # Grok's deployment writes and signs this file, and Grok applies the setting
  # from it whether or not the signature verifies. There is no signature here.
  printf 'allow_managed_hooks_only = true\n' > "$HOME/.grok/requirements.toml"
  doctor_json
  assert_warning grok_hooks_managed_only
  assert_contains "$(jmessage warnings grok_hooks_managed_only)" "allow_managed_hooks_only is set in ~/.grok/requirements.toml"
  [ "$(jget hooks.grok)" = false ]

  # GROK_HOME moves the file.
  export GROK_HOME="$HOME/grok-elsewhere"
  mkdir -p "$GROK_HOME/hooks"
  cp "$HOME/.grok/hooks/save.json" "$GROK_HOME/hooks/"
  doctor_json
  [ "$(jget hooks.grok)" = true ]
  printf 'allowManagedHooksOnly = 1\n' > "$GROK_HOME/requirements.toml"
  doctor_json
  assert_contains "$(jmessage warnings grok_hooks_managed_only)" "allow_managed_hooks_only is set in ~/grok-elsewhere/requirements.toml"
  [ "$(jget hooks.grok)" = false ]

  # When several files set it, doctor names the file Grok names: one in
  # /etc/grok, then Claude Code's managed-settings.json, then the
  # requirements.toml in Grok's home directory, then its managed_config.toml.
  printf 'allow_managed_hooks_only = true\n' > "$GROK_HOME/managed_config.toml"
  doctor_json
  assert_contains "$(jmessage warnings grok_hooks_managed_only)" "allow_managed_hooks_only is set in ~/grok-elsewhere/requirements.toml"
  mkdir -p "$TMUX_AGENT_PANES_CLAUDE_MANAGED_DIR" "$sys"
  printf '{"allowManagedHooksOnly": true}\n' > "$TMUX_AGENT_PANES_CLAUDE_MANAGED_DIR/managed-settings.json"
  doctor_json
  assert_contains "$(jmessage warnings grok_hooks_managed_only)" "allow_managed_hooks_only is set in $TMUX_AGENT_PANES_CLAUDE_MANAGED_DIR/managed-settings.json"
  printf 'allow_managed_hooks_only = true\n' > "$sys/managed_config.toml"
  doctor_json
  assert_contains "$(jmessage warnings grok_hooks_managed_only)" "allow_managed_hooks_only is set in $sys/managed_config.toml"
}

@test "doctor counts a Grok save trigger in the requirements.toml in Grok's home directory, but not under allow_managed_hooks_only" {
  sys="$TMUX_AGENT_PANES_GROK_SYSTEM_DIR"
  mkdir -p "$HOME/.grok" "$(SNAPSHOT_DIR)" "$sys"
  # Without allow_managed_hooks_only, Grok runs this file's hooks whether or
  # not the file matches the signature that Grok's deployment sent. There is
  # no signature here.
  grok_toml_trigger > "$HOME/.grok/requirements.toml"
  run tap doctor
  assert_contains "$output" "ok    Grok save trigger installed in ~/.grok/requirements.toml"
  doctor_json
  [ "$(jget hooks.grok)" = true ]
  refute_contains " $(jcodes warnings) " " grok_hook_missing "

  # With it on, Grok runs them only while the file matches its signature,
  # which doctor can't check, so doctor doesn't count the trigger and says
  # why. The setting in /etc/grok:
  printf 'allow_managed_hooks_only = true\n' > "$sys/requirements.toml"
  doctor_json
  assert_warning grok_hooks_managed_only
  [ "$(jget hooks.grok)" = false ]
  assert_contains "$(jmessage warnings grok_hooks_managed_only)" "The save trigger in ~/.grok/requirements.toml runs only while that file matches the signature that Grok's deployment sent, which doctor can't check — without that, a grok pane is snapshotted only by the timer"

  # The setting in the same file as the trigger:
  rm "$sys/requirements.toml"
  { printf 'allow_managed_hooks_only = true\n'; grok_toml_trigger; } > "$HOME/.grok/requirements.toml"
  doctor_json
  assert_warning grok_hooks_managed_only
  [ "$(jget hooks.grok)" = false ]
  assert_contains "$(jmessage warnings grok_hooks_managed_only)" "allow_managed_hooks_only is set in ~/.grok/requirements.toml, and none in $sys is a save trigger. The save trigger in ~/.grok/requirements.toml runs only while"

  # Without a trigger there, the message says the timer alone saves.
  printf 'allow_managed_hooks_only = true\n' > "$HOME/.grok/requirements.toml"
  doctor_json
  refute_contains "$(jmessage warnings grok_hooks_managed_only)" "signature"
  assert_contains "$(jmessage warnings grok_hooks_managed_only)" "is a save trigger — a grok pane is then snapshotted only by the timer"
}

# A SessionStart hook that runs a save, in the JSON shape Grok reads.
grok_json_trigger() {
  printf '{"hooks":{"SessionStart":[{"hooks":[{"type":"command","command":"%s save"}]}]}}\n' "$TOOL"
}

@test "doctor counts a save hook in ~/.claude/settings.local.json for Grok, which reads only its hooks" {
  mkdir -p "$HOME/.grok" "$(SNAPSHOT_DIR)"
  # Grok reads the hooks of Claude Code's settings files, and neither
  # disableAllHooks nor a hook's if field, which Claude Code follows.
  python3 - "$HOME/.claude/settings.local.json" "$TOOL" <<'PY'
import json, sys
path, tool = sys.argv[1:3]
json.dump({"disableAllHooks": True, "hooks": {"SessionStart": [{"hooks": [
    {"type": "command", "command": tool + " save", "if": "Bash(git *)"}]}]}}, open(path, "w"))
PY
  doctor_json
  assert_warning grok_hook_via_claude
  [ "$(jget hooks.grok)" = true ]
  assert_contains "$(jmessage warnings grok_hook_via_claude)" "it runs the save hook in Claude Code's settings, in ~/.claude/settings.local.json"

  # After Grok imports Claude Code's settings, it reads none of these files.
  printf '[claude_compat]\nimported = true\n' > "$HOME/.grok/config.toml"
  doctor_json
  assert_warning grok_hook_missing
  [ "$(jget hooks.grok)" = false ]
}

@test "doctor doesn't count Claude Code's managed settings, or settings outside the checkout's root, for Grok" {
  mkdir -p "$HOME/.grok" "$(SNAPSHOT_DIR)" "$TMUX_AGENT_PANES_CLAUDE_MANAGED_DIR"
  # Claude Code runs a save hook in its managed settings. Grok doesn't read
  # that file's hooks.
  grok_json_trigger > "$TMUX_AGENT_PANES_CLAUDE_MANAGED_DIR/managed-settings.json"
  run tap doctor
  assert_contains "$output" "save hook installed in $TMUX_AGENT_PANES_CLAUDE_MANAGED_DIR/managed-settings.json"
  doctor_json
  assert_warning grok_hook_missing
  [ "$(jget hooks.grok)" = false ]
  rm "$TMUX_AGENT_PANES_CLAUDE_MANAGED_DIR/managed-settings.json"

  # Claude Code reads the settings of the directory it starts in. Grok reads
  # a project's files only at the root of its git checkout.
  project="$BATS_TEST_TMPDIR/project"
  mkdir -p "$project/sub/.claude" "$project/sub/.grok/hooks" "$project/.grok/hooks"
  project="$(cd "$project" && pwd -P)"
  grok_json_trigger > "$project/sub/.claude/settings.json"
  grok_json_trigger > "$project/sub/.grok/hooks/save.json"
  cd "$project/sub"
  doctor_json
  assert_warning grok_hook_missing
  [ "$(jget hooks.grok)" = false ]
  # Outside a git checkout there is no project.
  cd "$project"
  grok_json_trigger > "$project/.grok/hooks/save.json"
  doctor_json
  assert_warning grok_hook_missing
  git -C "$project" init -q
  run tap doctor
  assert_contains "$output" "ok    Grok save trigger found in $project/.grok/hooks/save.json, a project's hooks"
}

@test "doctor counts only a Grok hook file that Grok can parse, in the shape it parses" {
  mkdir -p "$HOME/.grok/hooks" "$HOME/.cursor" "$(SNAPSHOT_DIR)"
  # Cursor's own flat entries have no inner hooks list, which Grok's parser
  # requires, so Grok loads nothing from the file.
  printf '{"version":1,"hooks":{"sessionStart":[{"command":"%s save"}]}}\n' "$TOOL" > "$HOME/.cursor/hooks.json"
  # One malformed group under an event Grok knows drops the whole file.
  printf '{"hooks":{"Stop":[{"matcher":""}],"SessionStart":[{"hooks":[{"type":"command","command":"%s save"}]}]}}\n' \
    "$TOOL" > "$HOME/.grok/hooks/broken.json"
  # A handler needs a type.
  printf '{"hooks":{"SessionStart":[{"hooks":[{"command":"%s save"}]}]}}\n' "$TOOL" > "$HOME/.grok/hooks/untyped.json"
  # In TOML, a group needs its inner hooks too.
  printf '[[hooks.SessionStart]]\ncommand = "%s save"\n' "$TOOL" > "$HOME/.grok/config.toml"
  doctor_json
  assert_warning grok_hook_missing
  [ "$(jget hooks.grok)" = false ]

  # An event Grok doesn't know is skipped, and the rest of the file loads.
  printf '{"hooks":{"FutureEvent":7,"sessionStart":[{"hooks":[{"type":"command","command":"%s save"}]}]}}\n' \
    "$TOOL" > "$HOME/.cursor/hooks.json"
  doctor_json
  assert_warning grok_hook_via_cursor
}

@test "doctor finds a Grok save trigger in a hook directory or file that ~/.grok/hooks-paths names" {
  mkdir -p "$HOME/.grok/custom" "$(SNAPSHOT_DIR)"
  grok_json_trigger > "$HOME/.grok/custom/save.json"
  # Grok reads each absolute path on its own line, and skips a relative one.
  printf '  custom\n\n' > "$HOME/.grok/hooks-paths"
  doctor_json
  assert_warning grok_hook_missing
  printf 'custom\n  %s/.grok/custom  \n' "$HOME" > "$HOME/.grok/hooks-paths"
  run tap doctor
  assert_contains "$output" "ok    Grok save trigger installed in ~/.grok/custom/save.json"
  doctor_json
  [ "$(jget hooks.grok)" = true ]

  # A path that names a file is read as a hook file.
  mv "$HOME/.grok/custom/save.json" "$HOME/.grok/one.json"
  printf '%s/.grok/one.json\n' "$HOME" > "$HOME/.grok/hooks-paths"
  run tap doctor
  assert_contains "$output" "ok    Grok save trigger installed in ~/.grok/one.json"
}

@test "doctor doesn't count a Grok save trigger that ~/.grok/disabled-hooks turns off" {
  sys="$TMUX_AGENT_PANES_GROK_SYSTEM_DIR"
  mkdir -p "$HOME/.grok/hooks" "$(SNAPSHOT_DIR)" "$sys"
  grok_json_trigger > "$HOME/.grok/hooks/tmux-agent-panes.json"
  # Grok names a hook by its source, its file's name, the event, and the
  # positions of its group and of the hook in that group.
  printf '# a comment\nglobal/tmux-agent-panes:session_start[0].hooks[1]\n' > "$HOME/.grok/disabled-hooks"
  doctor_json
  [ "$(jget hooks.grok)" = true ]
  printf '  global/tmux-agent-panes:session_start[0].hooks[0]  \n' > "$HOME/.grok/disabled-hooks"
  run tap doctor
  assert_contains "$output" "Grok SessionStart save trigger not installed (~/.grok/hooks) — the one in ~/.grok/hooks/tmux-agent-panes.json is turned off in ~/.grok/disabled-hooks"
  doctor_json
  assert_warning grok_hook_missing
  [ "$(jget hooks.grok)" = false ]

  # Grok loads one copy of a hook it finds in several files, the first, so the
  # same hook in Claude Code's settings is turned off too.
  grok_json_trigger > "$HOME/.claude/settings.json"
  doctor_json
  assert_warning grok_hook_missing

  # A hook in Grok's config file is named after the file's tier.
  rm "$HOME/.grok/hooks/tmux-agent-panes.json" "$HOME/.claude/settings.json"
  grok_toml_trigger > "$HOME/.grok/config.toml"
  doctor_json
  [ "$(jget hooks.grok)" = true ]
  printf 'user:session_start[0].hooks[0]\n' > "$HOME/.grok/disabled-hooks"
  doctor_json
  assert_warning grok_hook_missing

  # A hook in /etc/grok can't be turned off.
  rm "$HOME/.grok/config.toml"
  grok_toml_trigger > "$sys/managed_config.toml"
  printf 'system_managed:session_start[0].hooks[0]\n' > "$HOME/.grok/disabled-hooks"
  doctor_json
  [ "$(jget hooks.grok)" = true ]
}

# Install this repository as a Claude Code plugin, in directory $PLUGIN, as
# Claude Code records an install from the picnicai marketplace, and enable it
# in Claude Code's settings, or set it to $1. With PLUGIN_COMMAND set, the
# plugin's hooks.json runs that command instead of the repository's.
install_claude_plugin() {
  mkdir -p "$PLUGIN/.claude-plugin" "$PLUGIN/hooks"
  cp "$REPO/.claude-plugin/plugin.json" "$PLUGIN/.claude-plugin/"
  cp "$REPO/hooks/hooks.json" "$PLUGIN/hooks/"
  if [ -n "${PLUGIN_COMMAND:-}" ]; then
    python3 -c '
import json, sys
path, command = sys.argv[1:3]
h = json.load(open(path))
h["hooks"]["SessionStart"][0]["hooks"][0]["command"] = command
json.dump(h, open(path, "w"))' "$PLUGIN/hooks/hooks.json" "$PLUGIN_COMMAND"
  fi
  python3 -c 'import json, sys; json.dump({"version": 2, "plugins": {"tmux-agent-panes@picnicai": [{"scope": "user", "installPath": sys.argv[1], "version": "0.4.0"}]}}, open(sys.argv[2], "w"))' \
    "$PLUGIN" "$HOME/.claude/plugins/installed_plugins.json"
  printf '{"enabledPlugins": {"tmux-agent-panes@picnicai": %s}}\n' "${1:-true}" > "$HOME/.claude/settings.json"
}

@test "doctor counts the Claude Code plugin's save hook for Grok, which runs its command through a shell" {
  mkdir -p "$HOME/.grok" "$(SNAPSHOT_DIR)"
  # Grok runs the plugins Claude Code enables. The plugin's command holds a
  # space, so Grok runs it through sh -c.
  PLUGIN="$HOME/.claude/plugins/cache/picnicai/tmux-agent-panes/0.4.0"
  install_claude_plugin
  run tap doctor
  assert_contains "$output" "ok    Grok save trigger installed in the tmux-agent-panes plugin (~/.claude/plugins/cache/picnicai/tmux-agent-panes/0.4.0/hooks/hooks.json)"
  doctor_json
  [ "$(jget hooks.grok)" = true ]

  # A command with no space or shell character is run as a path, without a
  # shell, so "<root>"/scripts/session-start keeps its quotes, and no file has
  # that path.
  rm -r "$HOME/.claude/plugins/cache"
  PLUGIN_COMMAND='"${CLAUDE_PLUGIN_ROOT}"/scripts/session-start' install_claude_plugin
  doctor_json
  assert_warning grok_hook_missing
  [ "$(jget hooks.grok)" = false ]

  # From a directory whose path holds a space, Grok runs that command through
  # a shell too.
  rm -r "$HOME/.claude/plugins/cache"
  PLUGIN="$HOME/.claude/plugins/cache/pic nic/tmux-agent-panes/0.4.0"
  PLUGIN_COMMAND='"${CLAUDE_PLUGIN_ROOT}"/scripts/session-start' install_claude_plugin
  run tap doctor
  assert_contains "$output" "ok    Grok save trigger installed in the tmux-agent-panes plugin (~/.claude/plugins/cache/pic nic/tmux-agent-panes/0.4.0/hooks/hooks.json)"
  doctor_json
  [ "$(jget hooks.grok)" = true ]

  # Grok's own list wins over Claude Code's settings.
  printf '[plugins]\ndisabled = ["tmux-agent-panes"]\n' > "$HOME/.grok/config.toml"
  doctor_json
  assert_warning grok_hook_missing
  rm "$HOME/.grok/config.toml"

  # A plugin Claude Code's settings turn off, or don't name, isn't enabled.
  install_claude_plugin false
  doctor_json
  assert_warning grok_hook_missing
  printf '{}\n' > "$HOME/.claude/settings.json"
  doctor_json
  assert_warning grok_hook_missing

  # After Grok imports Claude Code's settings, it doesn't read their list.
  install_claude_plugin
  printf '[claude_compat]\nimported = true\n' > "$HOME/.grok/config.toml"
  doctor_json
  assert_warning grok_hook_missing

  # The disabled-hooks file names a plugin's hook by the plugin.
  printf '[plugins]\nenabled = ["tmux-agent-panes"]\n' > "$HOME/.grok/config.toml"
  doctor_json
  [ "$(jget hooks.grok)" = true ]
  printf 'plugin/tmux-agent-panes/hooks:session_start[0].hooks[0]\n' > "$HOME/.grok/disabled-hooks"
  doctor_json
  assert_warning grok_hook_missing
}

@test "doctor counts the save hook of a plugin installed with Grok once Grok's config enables it" {
  mkdir -p "$HOME/.grok/installed-plugins/saver-1234abcd/hooks" "$(SNAPSHOT_DIR)"
  repo="$HOME/.grok/installed-plugins/saver-1234abcd"
  printf '{"name": "saver"}\n' > "$repo/plugin.json"
  grok_json_trigger > "$repo/hooks/hooks.json"
  printf '{"version": 1, "repos": {"saver-1234abcd": {"kind": {"type": "Local", "source_path": "/src/saver"}, "installed_at": "2026-12-01T00:00:00Z", "updated_at": "2026-12-01T00:00:00Z", "path": "%s", "plugins": {"saver": {}}}}}\n' \
    "$repo" > "$HOME/.grok/installed-plugins/registry.json"
  # Grok discovers a plugin disabled until a list enables it.
  doctor_json
  assert_warning grok_hook_missing
  printf '[plugins]\nenabled = [\n  "saver", # the save hook\n]\n' > "$HOME/.grok/config.toml"
  run tap doctor
  assert_contains "$output" "ok    Grok save trigger installed in the saver plugin (~/.grok/installed-plugins/saver-1234abcd/hooks/hooks.json)"

  # A later file's list replaces the earlier one's.
  printf '[plugins]\nenabled = []\n' > "$HOME/.grok/requirements.toml"
  doctor_json
  assert_warning grok_hook_missing
}
