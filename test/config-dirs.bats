#!/usr/bin/env bats
# Panes on an extra Claude config directory: the list that opts a directory
# in, and what save, restore, list and doctor do with a pane on one.

load helpers

# For `run !`, which checks that a command fails.
bats_require_minimum_version 1.5.0

setup() {
  isolate; start_server
  WORK="$HOME/.claude-work"
  SECOND="$HOME/.claude-second"
}
teardown() { cleanup; }

launches() { cat "$HOME/stub-launches.log"; }
# What CLAUDE_CONFIG_DIR each launch ran with: "<directory> :: <arguments>".
config_dirs() { cat "$HOME/stub-config-dirs.log"; }
list_file() { echo "$XDG_CONFIG_HOME/tmux-agent-panes/claude-config-dirs"; }

# The config directory saved for session $1: its path, "none" for a pane saved
# without one, and nothing when no pane holds the session.
saved_config_dir() {
  python3 - "$(snapshot)" "$1" <<'PY'
import json, sys
d = json.load(open(sys.argv[1]))
for s in d["sessions"]:
    for w in s["windows"]:
        for p in w["panes"]:
            if p.get("session_id") == sys.argv[2]:
                print(p.get("config_dir", "none"))
PY
}

# True once the background session that start_bg_session started is gone.
bg_session_gone() { ! kill -0 "$BG_PID" 2>/dev/null; }

# Run one of the tool's functions as a platform that can't read another
# process's environment does, which is macOS. The lookup then searches the
# registries, and on Linux nothing else reaches that path.
without_environment() {
  local run_it='source "$1"; shift; claude_env_config_dir() { return 1; }; load_config_dirs; "$@"'
  if [ -n "$TIMEOUT_BIN" ]; then
    "$TIMEOUT_BIN" 60 bash -c "$run_it" _ "$TOOL" "$@"
  else
    bash -c "$run_it" _ "$TOOL" "$@"
  fi
}

# A prompted session on a listed directory and one on the default directory,
# each in a window of its own, saved.
save_two_accounts() {
  A="$(new_uuid)"; B="$(new_uuid)"
  list_config_dirs "$WORK"
  CLAUDE_DIR="$WORK" write_transcript "$A" "$HOME"
  write_transcript "$B" "$HOME"
  claude_window_on "$WORK" extra "$A"
  claude_window main "$B"
  run tap save
}

@test "a pane on a listed config directory is saved with its directory" {
  save_two_accounts
  [ "$status" -eq 0 ]
  assert_contains "$output" "saved 2 pane(s)"
  [ "$(saved_config_dir "$A")" = "$WORK" ]
  [ "$(saved_config_dir "$B")" = none ]
}

@test "a snapshot with a pane on a listed directory is format 2, and a copy that reads only format 1 refuses it" {
  save_two_accounts
  [ "$(python3 -c 'import json, sys; print(json.load(open(sys.argv[1]))["version"])' "$(snapshot)")" = 2 ]
  tx kill-server
  : > "$HOME/stub-launches.log"

  # A copy from before config directories reads up to format 1. It would
  # ignore the directory and bring the pane back on the default one.
  run bash -c 'source "$1"; SNAPSHOT_VERSION=1; cmd_restore' _ "$TOOL"
  [ "$status" -ne 0 ]
  assert_contains "$output" "written by a newer tmux-agent-panes (snapshot format 2; this copy reads up to 1)"
  [ ! -s "$HOME/stub-launches.log" ]
}

@test "save reads a listed directory's own transcripts for the launch directory and the prompt" {
  a="$(new_uuid)"
  list_config_dirs "$WORK"
  mkdir -p "$HOME/launch"
  # Only the listed directory holds the transcript, so a save that read the
  # default one would skip this pane as a fresh, empty session.
  CLAUDE_DIR="$WORK" write_transcript "$a" "$HOME/launch"
  claude_window_on "$WORK" extra "$a"

  run tap save
  [ "$status" -eq 0 ]
  assert_contains "$(snapshot_panes)" "claude $a session-${a%%-*} $HOME/launch"
}

@test "restore brings each pane back on its own config directory" {
  save_two_accounts
  tx kill-server
  : > "$HOME/stub-config-dirs.log"

  run tap restore
  [ "$status" -eq 0 ]
  assert_contains "$(config_dirs)" "$WORK :: --resume $A"
  grep -qx " :: --resume $B" "$HOME/stub-config-dirs.log"
  CLAUDE_DIR="$WORK" wait_until 10 claude_running "$A"
  wait_until 10 claude_running "$B"
}

@test "a save after a restore records the same config directories as before" {
  save_two_accounts
  before="$(snapshot_panes | sort)"
  tx kill-server
  tap restore >/dev/null
  CLAUDE_DIR="$WORK" wait_until 10 claude_running "$A"
  wait_until 10 claude_running "$B"
  clear_settling

  run tap save
  [ "$status" -eq 0 ]
  [ "$(saved_config_dir "$A")" = "$WORK" ]
  [ "$(saved_config_dir "$B")" = none ]
  [ "$(snapshot_panes | sort)" = "$before" ]
}

@test "a pane on a config directory that the list doesn't name is still not saved (Linux)" {
  [ "$(uname)" = Linux ] || skip "the check reads /proc, which macOS doesn't have"
  a="$(new_uuid)"
  list_config_dirs "$WORK"
  CLAUDE_DIR="$SECOND" write_transcript "$a" "$HOME"
  claude_window_on "$SECOND" other "$a"

  run tap save
  assert_contains "$output" "skip: the only claude pane(s) run against a private CLAUDE_CONFIG_DIR"
  [ ! -e "$(snapshot)" ]
}

@test "a session running on a config directory the list doesn't name is never resumed (Linux)" {
  [ "$(uname)" = Linux ] || skip "the check reads /proc, which macOS doesn't have"
  a="$(new_uuid)"; b="$(new_uuid)"
  list_config_dirs "$WORK"
  write_transcript "$a" "$HOME"
  mkdir -p "$(SNAPSHOT_DIR)"
  python3 - "$(snapshot)" "$a" "$HOME" <<'PY'
import json, sys
path, a, home = sys.argv[1:4]
json.dump({"version": 1, "sessions": [{"name": "work", "windows": [{
    "index": "1", "name": "main", "layout": "",
    "panes": [{"session_id": a, "name": "saved", "cwd": home, "title": "saved", "active": True}],
}]}]}, open(path, "w"))
PY
  # A claude on a directory that isn't listed, which now runs session a, as it
  # does after the /resume picker opened it: its registry entry names a, and
  # its command line names another session.
  CLAUDE_DIR="$SECOND" write_transcript "$b" "$HOME"
  claude_window_on "$SECOND" other "$b"
  CLAUDE_DIR="$SECOND" set_registry_field "$b" sessionId "$a"
  : > "$HOME/stub-launches.log"

  run tap restore
  [ "$status" -eq 0 ]
  assert_contains "$output" "already restored — all 1 session(s) in the snapshot are running"
  refute_contains "$(launches)" "$a"
}

@test "a session on a relative config directory that names the default one is never resumed (Linux)" {
  [ "$(uname)" = Linux ] || skip "the check reads /proc, which macOS doesn't have"
  a="$(new_uuid)"; b="$(new_uuid)"
  write_transcript "$a" "$HOME"
  write_transcript "$b" "$HOME"
  mkdir -p "$(SNAPSHOT_DIR)"
  python3 - "$(snapshot)" "$a" "$HOME" <<'PY'
import json, sys
path, a, home = sys.argv[1:4]
json.dump({"version": 1, "sessions": [{"name": "work", "windows": [{
    "index": "1", "name": "main", "layout": "",
    "panes": [{"session_id": a, "name": "saved", "cwd": home, "title": "saved", "active": True}],
}]}]}, open(path, "w"))
PY
  # Started from HOME with CLAUDE_CONFIG_DIR=.claude, so it writes the default
  # registry, though the environment names a relative directory that save
  # treats as private. It starts on session b, and its registry entry is then
  # pointed at session a, as the /resume picker would point it. The stub keeps
  # no session id on its command line, so nothing but the registry names a.
  tx new-window -d -t work -n other -c "$HOME" "CLAUDE_CONFIG_DIR=.claude claude --resume $b"
  wait_until 10 claude_running "$b"
  set_registry_field "$b" sessionId "$a"
  : > "$HOME/stub-launches.log"

  run tap restore
  [ "$status" -eq 0 ]
  assert_contains "$output" "already restored — all 1 session(s) in the snapshot are running"
  refute_contains "$(launches)" "$a"

  # Only the check for running sessions reads the default registry for this
  # pane. save still skips it.
  clear_settling
  run tap save
  assert_contains "$output" "skip: the only claude pane(s) run against a private CLAUDE_CONFIG_DIR"
}

@test "with no list, a snapshot holds no config directory" {
  b="$(new_uuid)"; write_transcript "$b" "$HOME"
  claude_window main "$b"

  run tap save
  [ "$status" -eq 0 ]
  [ "$(saved_config_dir "$b")" = none ]
  run ! grep -q config_dir "$(snapshot)"
  [ "$(python3 -c 'import json, sys; print(json.load(open(sys.argv[1]))["version"])' "$(snapshot)")" = 1 ]
}

@test "a session running on a listed config directory is never resumed twice" {
  save_two_accounts
  : > "$HOME/stub-launches.log"

  run tap restore
  [ "$status" -eq 0 ]
  assert_contains "$output" "already restored — all 2 session(s) in the snapshot are running"
  [ ! -s "$HOME/stub-launches.log" ]
}

@test "a snapshot written before config directories restores on the default directory" {
  a="$(new_uuid)"; write_transcript "$a" "$HOME"
  list_config_dirs "$WORK"
  mkdir -p "$(SNAPSHOT_DIR)"
  python3 - "$(snapshot)" "$a" "$HOME" <<'PY'
import json, sys
path, a, home = sys.argv[1:4]
json.dump({"sessions": [{"name": "work", "windows": [{
    "index": "1", "name": "main", "layout": "",
    "panes": [{"session_id": a, "name": "old", "cwd": home, "title": "old", "active": True}],
}]}]}, open(path, "w"))
PY
  tx kill-server

  run tap restore
  [ "$status" -eq 0 ]
  grep -qx " :: --resume $a" "$HOME/stub-config-dirs.log"
}

@test "restore skips a pane whose config directory left the list, and says how to start it" {
  save_two_accounts
  tx kill-server
  rm "$(list_file)"
  : > "$HOME/stub-launches.log"

  run tap restore
  [ "$status" -eq 0 ]
  assert_contains "$output" "skip: pane 'session-${A%%-*}' was saved on config directory $WORK"
  assert_contains "$output" "start it yourself: cd $HOME && env CLAUDE_CONFIG_DIR=$WORK claude --resume $A"
  assert_contains "$output" "(1 pane(s) skipped for a config directory that is no longer listed)"
  refute_contains "$(launches)" "$A"
  assert_contains "$(launches)" "--resume $B"
}

@test "a restore that skipped a pane doesn't attach over the line that names it" {
  command -v script >/dev/null || skip "no script command"
  save_two_accounts
  tx kill-server
  rm "$(list_file)"

  run restore_on_a_terminal
  assert_contains "$output" "skip: pane"
  assert_contains "$output" "(1 pane(s) skipped for a config directory that is no longer listed)"
  assert_contains "$output" "attach with: tmux"
  refute_contains "$output" "attaching to"
}

@test "restore says when the rest of the snapshot is running and a pane's directory left the list" {
  save_two_accounts
  tx kill-window -t work:extra
  rm "$(list_file)"
  : > "$HOME/stub-launches.log"

  run tap restore
  [ "$status" -eq 0 ]
  assert_contains "$output" "skip: pane 'session-${A%%-*}' was saved on config directory $WORK"
  assert_contains "$output" "already restored — 1 session(s) in the snapshot are running"
  assert_contains "$output" "skipped for a config directory that is no longer listed"
  [ ! -s "$HOME/stub-launches.log" ]
}

@test "restore fails when every pane it could start is on a directory that left the list" {
  a="$(new_uuid)"
  list_config_dirs "$WORK"
  CLAUDE_DIR="$WORK" write_transcript "$a" "$HOME"
  claude_window_on "$WORK" extra "$a"
  tap save >/dev/null
  tx kill-server
  rm "$(list_file)"
  : > "$HOME/stub-launches.log"

  run tap restore
  [ "$status" -ne 0 ]
  assert_contains "$output" "nothing to restore: 1 pane(s) are on a config directory that is no longer listed"
  [ ! -s "$HOME/stub-launches.log" ]
}

@test "an edited snapshot can't put a pane on a directory the list doesn't name" {
  save_two_accounts
  tx kill-server
  python3 - "$(snapshot)" "$A" "$HOME/elsewhere; touch $HOME/typed" <<'PY'
import json, sys
path, a, config = sys.argv[1:4]
d = json.load(open(path))
for s in d["sessions"]:
    for w in s["windows"]:
        for p in w["panes"]:
            if p.get("session_id") == a:
                p["config_dir"] = config
json.dump(d, open(path, "w"))
PY
  : > "$HOME/stub-launches.log"

  run tap restore
  [ "$status" -eq 0 ]
  assert_contains "$output" "skip: pane"
  # The line to start the pane by hand quotes the directory, so pasting it
  # runs one command.
  assert_contains "$output" "env CLAUDE_CONFIG_DIR='$HOME/elsewhere; touch $HOME/typed' claude --resume $A"
  refute_contains "$(launches)" "$A"
  refute_contains "$(config_dirs)" "elsewhere"
  [ ! -e "$HOME/typed" ]
}

@test "a listed directory with a space in its name is saved, and restore quotes it" {
  a="$(new_uuid)"
  spaced="$HOME/.claude work"
  list_config_dirs "$spaced"
  CLAUDE_DIR="$spaced" write_transcript "$a" "$HOME"
  claude_window_on "$spaced" extra "$a"

  run tap save
  [ "$status" -eq 0 ]
  [ "$(saved_config_dir "$a")" = "$spaced" ]
  tx kill-server
  : > "$HOME/stub-config-dirs.log"

  run tap restore
  [ "$status" -eq 0 ]
  assert_contains "$(config_dirs)" "$spaced :: --resume $a"
  CLAUDE_DIR="$spaced" wait_until 10 claude_running "$a"
}

@test "a pane whose CLAUDE_CONFIG_DIR is a symlink to a listed directory is on that directory (Linux)" {
  [ "$(uname)" = Linux ] || skip "the check reads /proc, which macOS doesn't have"
  a="$(new_uuid)"
  list_config_dirs "$WORK"
  CLAUDE_DIR="$WORK" write_transcript "$a" "$HOME"
  ln -s "$WORK" "$HOME/work-link"
  claude_window_on "$HOME/work-link" extra "$a"

  run tap save
  [ "$status" -eq 0 ]
  [ "$(saved_config_dir "$a")" = "$WORK" ]
}

@test "a saved directory matches a list that names it through a symlink, and restore types the list's spelling" {
  a="$(new_uuid)"
  list_config_dirs "$WORK"
  CLAUDE_DIR="$WORK" write_transcript "$a" "$HOME"
  claude_window_on "$WORK" extra "$a"
  tap save >/dev/null
  tx kill-server
  ln -s "$WORK" "$HOME/work-link"
  list_config_dirs "$HOME/work-link"
  : > "$HOME/stub-config-dirs.log"

  run tap restore
  [ "$status" -eq 0 ]
  assert_contains "$(config_dirs)" "$HOME/work-link :: --resume $a"
}

@test "a line's launch command is typed in place of the env form" {
  a="$(new_uuid)"
  mkdir -p "$HOME/bin"
  cat > "$HOME/bin/second-account" <<EOF
#!/usr/bin/env bash
printf '%s\n' "\$*" >> "$HOME/wrapper.log"
CLAUDE_CONFIG_DIR="$WORK" exec claude "\$@"
EOF
  chmod +x "$HOME/bin/second-account"
  list_config_dirs "$WORK = second-account"
  CLAUDE_DIR="$WORK" write_transcript "$a" "$HOME"
  claude_window_on "$WORK" extra "$a"
  tap save >/dev/null
  [ "$(saved_config_dir "$a")" = "$WORK" ]
  tx kill-server
  # The server that restore starts gives its panes this PATH.
  export PATH="$HOME/bin:$PATH"

  run tap restore
  [ "$status" -eq 0 ]
  assert_contains "$(cat "$HOME/wrapper.log")" "--resume $a"
  CLAUDE_DIR="$WORK" wait_until 10 claude_running "$a"
  # The snapshot holds the directory only. The command comes from the list.
  ! grep -q second-account "$(snapshot)"
}

@test "a pane on a listed directory with no transcript is resumed by name, on that directory" {
  a="$(new_uuid)"
  list_config_dirs "$WORK"
  CLAUDE_DIR="$WORK" write_transcript "$a" "$HOME"
  # A transcript of the same session under the default directory doesn't count.
  write_transcript "$a" "$HOME"
  claude_window_on "$WORK" extra "$a"
  tap save >/dev/null
  tx kill-server
  rm "$WORK/projects/-fixture/$a.jsonl"
  : > "$HOME/stub-config-dirs.log"

  run tap restore
  [ "$status" -eq 0 ]
  assert_contains "$output" "has no transcript for session $a"
  assert_contains "$(config_dirs)" "$WORK :: --resume session-${a%%-*}"
}

@test "a /fork pane on a listed config directory is saved, and restore attaches on that directory" {
  a="$(new_uuid)"; job="${a:0:8}"
  list_config_dirs "$WORK"
  CLAUDE_DIR="$WORK" write_transcript "$a" "$HOME"
  # A background session's entry is in the registry of the directory its
  # client runs under.
  CLAUDE_DIR="$WORK" start_bg_session "$a" "$job"
  tx new-window -d -t work -n forked -c "$HOME" "CLAUDE_CONFIG_DIR=$WORK claude attach $job"
  wait_until 10 attach_running "$job"

  run tap save
  [ "$status" -eq 0 ]
  [ "$(saved_config_dir "$a")" = "$WORK" ]
  tx kill-server
  : > "$HOME/stub-config-dirs.log"

  run tap restore
  [ "$status" -eq 0 ]
  assert_contains "$(config_dirs)" "$WORK :: attach $job"
  refute_contains "$(config_dirs)" "--resume"
}

@test "a session that moved to another config directory is saved under the one it runs on now" {
  a="$(new_uuid)"
  list_config_dirs "$WORK"
  # One transcripts folder for both directories, so the session resumes on either.
  mkdir -p "$WORK"
  ln -s "$HOME/.claude/projects" "$WORK/projects"
  write_transcript "$a" "$HOME"
  claude_window_on "$WORK" moved "$a"
  tap save >/dev/null
  [ "$(saved_config_dir "$a")" = "$WORK" ]

  tx kill-window -t work:moved
  stopped() { ! CLAUDE_DIR="$WORK" claude_running "$a"; }
  wait_until 10 stopped
  claude_window moved "$a"

  run tap save
  [ "$status" -eq 0 ]
  [ "$(saved_config_dir "$a")" = none ]
}

@test "where a process's environment can't be read, the registry that holds its entry names the directory" {
  A="$(new_uuid)"; B="$(new_uuid)"
  list_config_dirs "$WORK"
  CLAUDE_DIR="$WORK" write_transcript "$A" "$HOME"
  write_transcript "$B" "$HOME"
  claude_window_on "$WORK" extra "$A"
  claude_window main "$B"

  run without_environment cmd_save
  [ "$status" -eq 0 ]
  [ "$(saved_config_dir "$A")" = "$WORK" ]
  [ "$(saved_config_dir "$B")" = none ]
}

@test "where the environment can't be read and no registry holds a pane's entry, a list means the pane gets no id" {
  a="$(new_uuid)"; b="$(new_uuid)"
  list_config_dirs "$WORK"
  write_transcript "$a" "$HOME"; write_transcript "$b" "$HOME"
  # A claude that has not written its registry entry yet. Its command line has
  # an id, and nothing says which config directory it runs on.
  argv_claude_window early --resume "$a"
  claude_window main "$b"

  run without_environment cmd_save
  [ "$status" -eq 0 ]
  assert_contains "$(snapshot_panes)" "claude None"
  refute_contains "$(snapshot_panes)" "$a"

  # It still counts as running, so restore doesn't resume it a second time.
  run without_environment live_agent_panes
  assert_contains "$output" "$a"
}

@test "doctor reports a pane whose config directory is unknown, and doesn't expect a snapshot to hold it" {
  a="$(new_uuid)"; write_transcript "$a" "$HOME"
  mkdir -p "$WORK" "$(SNAPSHOT_DIR)"
  list_config_dirs "$WORK"
  argv_claude_window early --resume "$a"

  run without_environment cmd_doctor
  [ "$status" -ne 0 ]
  assert_contains "$output" "WARN  1 live Claude pane(s) are on a config directory that can't be told"
  refute_contains "$output" "no live agent sessions"
  refute_contains "$output" "are in NO snapshot"
  refute_contains "$output" "${a:0:8}"
  doctor_json without_environment cmd_doctor
  assert_problem claude_pane_unknown_config
}

@test "doctor reports an attached pane with no session id once, where its config directory is unknown too" {
  a="$(new_uuid)"; job="${a:0:8}"
  write_transcript "$a" "$HOME"
  mkdir -p "$WORK" "$(SNAPSHOT_DIR)"
  list_config_dirs "$WORK"
  start_bg_session "$a" "$job"
  tx new-window -d -t work -n forked -c "$HOME" "claude attach $job"
  wait_until 10 attach_running "$job"
  kill "$BG_PID"
  wait_until 10 bg_session_gone

  run without_environment cmd_doctor
  assert_contains "$output" "WARN  1 live Claude pane(s) attached to a background session have no session id"
  refute_contains "$output" "config directory that can't be told"
}

@test "where the environment can't be read and there is no list, the id in a command line is recorded as before" {
  a="$(new_uuid)"; write_transcript "$a" "$HOME"
  argv_claude_window early --resume "$a"

  run without_environment cmd_save
  [ "$status" -eq 0 ]
  assert_contains "$(snapshot_panes)" "claude $a"
}

@test "two listed directories with one sessions folder: the environment says which one a pane is on (Linux)" {
  [ "$(uname)" = Linux ] || skip "the check reads /proc, which macOS doesn't have"
  a="$(new_uuid)"
  mkdir -p "$WORK/sessions" "$SECOND"
  ln -s "$WORK/sessions" "$SECOND/sessions"
  list_config_dirs "$WORK" "$SECOND"
  CLAUDE_DIR="$SECOND" write_transcript "$a" "$HOME"
  claude_window_on "$SECOND" second "$a"

  run tap save
  [ "$status" -eq 0 ]
  [ "$(saved_config_dir "$a")" = "$SECOND" ]
}

@test "two listed directories with one sessions folder: save skips the pane where it can't read the environment" {
  a="$(new_uuid)"
  mkdir -p "$WORK/sessions" "$SECOND"
  ln -s "$WORK/sessions" "$SECOND/sessions"
  list_config_dirs "$WORK" "$SECOND"
  CLAUDE_DIR="$SECOND" write_transcript "$a" "$HOME"
  claude_window_on "$SECOND" second "$a"

  run without_environment cmd_save
  [ "$status" -eq 0 ]
  assert_contains "$output" "they share one sessions folder — not saved"
  assert_contains "$output" "skip: the only claude pane(s) run against config directories that share one sessions folder"
  [ ! -e "$(snapshot)" ]
}

@test "a session on two directories with one sessions folder still counts as running" {
  a="$(new_uuid)"
  mkdir -p "$WORK/sessions" "$SECOND"
  ln -s "$WORK/sessions" "$SECOND/sessions"
  list_config_dirs "$WORK" "$SECOND"
  CLAUDE_DIR="$SECOND" write_transcript "$a" "$HOME"
  claude_window_on "$SECOND" second "$a"

  run without_environment live_agent_panes
  [ "$status" -eq 0 ]
  assert_contains "$output" "$a"
}

@test "a comment, a blank line, a trailing slash, a ~ and a repeated line in the list are fine" {
  a="$(new_uuid)"
  list_config_dirs "# the second account" "" "~/.claude-work/" "$WORK"
  CLAUDE_DIR="$WORK" write_transcript "$a" "$HOME"
  claude_window_on "$WORK" extra "$a"

  run tap save
  [ "$status" -eq 0 ]
  [ "$(saved_config_dir "$a")" = "$WORK" ]
}

@test "TMUX_AGENT_PANES_CLAUDE_CONFIG_DIRS_FILE names another list" {
  a="$(new_uuid)"
  echo "$WORK" > "$HOME/accounts"
  export TMUX_AGENT_PANES_CLAUDE_CONFIG_DIRS_FILE="$HOME/accounts"
  CLAUDE_DIR="$WORK" write_transcript "$a" "$HOME"
  claude_window_on "$WORK" extra "$a"

  run tap save
  [ "$status" -eq 0 ]
  [ "$(saved_config_dir "$a")" = "$WORK" ]
}

@test "list shows the config directory of a pane that has one" {
  save_two_accounts
  run tap list
  [ "$status" -eq 0 ]
  assert_contains "$output" "session-${A%%-*}  (config ~/.claude-work)"
  refute_contains "$output" "session-${B%%-*}  (config"
}

@test "doctor names each listed config directory, and says when one doesn't exist" {
  mkdir -p "$WORK" "$(SNAPSHOT_DIR)"
  list_config_dirs "$WORK" "$SECOND=claude-second" "relative/dir" "$HOME/.claude"

  run tap doctor
  assert_contains "$output" "ok    config directory ~/.claude-work is listed — its panes are saved, and restored with: env CLAUDE_CONFIG_DIR=$WORK claude"
  assert_contains "$output" "WARN  config directory ~/.claude-second is listed in ~/.config/tmux-agent-panes/claude-config-dirs, but it doesn't exist"
  assert_contains "$output" "WARN  ~/.config/tmux-agent-panes/claude-config-dirs: line 3 is not an absolute path — the line is ignored"
  assert_contains "$output" "--    ~/.config/tmux-agent-panes/claude-config-dirs: line 4 names the default config directory, which needs no line — the line is ignored"
  doctor_json
  assert_problem config_dir_missing
  assert_problem config_dirs_line_invalid
  assert_warning config_dirs_line_unneeded
}

@test "doctor's warning for a background session with no pane leaves out a listed directory's launch command" {
  local a b job_a job_b warning
  a="$(new_uuid)"; job_a="${a:0:8}"
  b="$(new_uuid)"; job_b="${b:0:8}"
  mkdir -p "$WORK" "$SECOND" "$(SNAPSHOT_DIR)"
  # A launch command can hold a secret, which doctor --json mustn't print.
  list_config_dirs "$WORK" "$SECOND=claude-second --api-key=example-secret-text"
  CLAUDE_DIR="$WORK" write_transcript "$a" "$HOME"
  CLAUDE_DIR="$WORK" start_bg_session "$a" "$job_a"
  CLAUDE_DIR="$SECOND" write_transcript "$b" "$HOME"
  CLAUDE_DIR="$SECOND" start_bg_session "$b" "$job_b"

  run tap doctor
  # The warning, and the lines under it.
  warning="$(printf '%s\n' "$output" | awk '/have no pane/ {on = 1; print; next} on && /^          / {print; next} {on = 0}')"
  assert_contains "$warning" "2 live Claude background session(s) have no pane"
  assert_contains "$warning" "env CLAUDE_CONFIG_DIR=$WORK claude attach $job_a"
  assert_contains "$warning" "<the launch command listed for ~/.claude-second> attach $job_b"
  refute_contains "$warning" "example-secret-text"

  doctor_json
  assert_warning background_session_no_pane
  assert_contains "$(jmessage warnings background_session_no_pane)" "<the launch command listed for ~/.claude-second> attach $job_b"
  refute_contains "$JSON" "example-secret-text"
}

@test "doctor shows a listed directory's launch command" {
  mkdir -p "$SECOND" "$(SNAPSHOT_DIR)"
  list_config_dirs "$SECOND=claude-second --verbose"

  run tap doctor
  assert_contains "$output" "config directory ~/.claude-second is listed — its panes are saved, and restored with: claude-second --verbose"
  # The line that shows it isn't a finding, so doctor --json leaves it out.
  doctor_json
  refute_contains "$JSON" "--verbose"
}

@test "doctor says when a listed config directory has no save hook, and finds one in its settings" {
  mkdir -p "$WORK" "$(SNAPSHOT_DIR)"
  list_config_dirs "$WORK"

  # A hook in the default directory's settings doesn't serve the listed one.
  printf '{"hooks":{"SessionStart":[{"hooks":[{"type":"command","command":"%s save"}]}]}}\n' \
    "$TOOL" > "$HOME/.claude/settings.json"
  run tap doctor
  assert_contains "$output" "save hook installed in ~/.claude/settings.json"
  assert_contains "$output" "no SessionStart hook or plugin found for it"
  # Under --json the line stands alone, so its message names the directory.
  doctor_json
  assert_warning config_dir_no_save_hook
  assert_contains "$(jmessage warnings config_dir_no_save_hook)" "config directory ~/.claude-work: no SessionStart hook or plugin found for it"

  cp "$HOME/.claude/settings.json" "$WORK/settings.json"
  run tap doctor
  assert_contains "$output" "config directory ~/.claude-work is listed"
  refute_contains "$output" "no SessionStart hook or plugin found for it"
}

@test "a listed config directory's save hook follows the last managed allowManagedHooksOnly" {
  mkdir -p "$WORK" "$(SNAPSHOT_DIR)" "$TMUX_AGENT_PANES_CLAUDE_MANAGED_DIR/managed-settings.d"
  list_config_dirs "$WORK"
  printf '{"hooks":{"SessionStart":[{"hooks":[{"type":"command","command":"%s save"}]}]}}\n' \
    "$TOOL" > "$WORK/settings.json"
  printf '{"allowManagedHooksOnly": true}\n' > "$TMUX_AGENT_PANES_CLAUDE_MANAGED_DIR/managed-settings.d/10-a.json"
  doctor_json
  assert_warning config_dir_no_save_hook

  printf '{"allowManagedHooksOnly": false}\n' > "$TMUX_AGENT_PANES_CLAUDE_MANAGED_DIR/managed-settings.d/20-b.json"
  doctor_json
  refute_contains " $(jcodes warnings) " " config_dir_no_save_hook "
}

@test "doctor warns when panes inherit a CLAUDE_CONFIG_DIR, because a default pane then comes back on it" {
  mkdir -p "$WORK" "$(SNAPSHOT_DIR)"
  list_config_dirs "$WORK"
  tx set-environment -g CLAUDE_CONFIG_DIR "$WORK"

  run tap doctor
  assert_contains "$output" "WARN  CLAUDE_CONFIG_DIR is set to ~/.claude-work where panes start"
  doctor_json
  assert_problem claude_config_dir_inherited

  # A running server gives a new pane the server's environment, so the
  # variable in doctor's own shell says nothing.
  tx set-environment -g -u CLAUDE_CONFIG_DIR
  CLAUDE_CONFIG_DIR="$WORK" run tap doctor
  assert_contains "$output" "tmux-agent-panes doctor"
  refute_contains "$output" "where panes start"

  # With no server, restore starts one from the shell that runs it.
  tx kill-server
  CLAUDE_CONFIG_DIR="$WORK" run tap doctor
  assert_contains "$output" "WARN  CLAUDE_CONFIG_DIR is set to ~/.claude-work where panes start"
}

@test "doctor reports a listed directory's settings file that isn't valid JSON" {
  mkdir -p "$WORK" "$(SNAPSHOT_DIR)"
  list_config_dirs "$WORK"
  echo "not json" > "$WORK/settings.json"

  run tap doctor
  assert_contains "$output" "WARN  ~/.claude-work/settings.json is not valid JSON"
  refute_contains "$output" "no SessionStart hook or plugin found for it"
  doctor_json
  assert_problem config_dir_settings_unreadable
}

@test "doctor reports a list line that holds a control character" {
  mkdir -p "$(SNAPSHOT_DIR)"
  list_config_dirs "$WORK"$'\x1b'"[2J"

  run tap doctor
  assert_contains "$output" "WARN  ~/.config/tmux-agent-panes/claude-config-dirs: line 1 holds a control character — the line is ignored"
  refute_contains "$output" "is listed —"
}

@test "doctor notes a list line that names the default directory or repeats another" {
  mkdir -p "$(SNAPSHOT_DIR)" "$WORK"
  list_config_dirs "$WORK" "~/.claude" "$WORK/"

  run tap doctor
  assert_contains "$output" "--    ~/.config/tmux-agent-panes/claude-config-dirs: line 2 names the default config directory, which needs no line — the line is ignored"
  assert_contains "$output" "--    ~/.config/tmux-agent-panes/claude-config-dirs: line 3 names a directory that an earlier line names — the line is ignored"
  refute_contains "$output" "WARN  ~/.config/tmux-agent-panes/claude-config-dirs"
}

@test "doctor finds the plugin in a listed config directory's own install record" {
  mkdir -p "$WORK/plugins" "$(SNAPSHOT_DIR)"
  list_config_dirs "$WORK"
  printf '{"plugins":{"tmux-agent-panes@tmux-agent-panes":[{"scope":"user","version":"0.2.1"}]}}\n' \
    > "$WORK/plugins/installed_plugins.json"

  run tap doctor
  assert_contains "$output" "config directory ~/.claude-work is listed"
  refute_contains "$output" "no SessionStart hook or plugin found for it"
}

@test "doctor counts a live session on a listed config directory" {
  save_two_accounts
  run tap doctor
  assert_contains "$output" "all 2 live session(s) appear in a snapshot"
}

@test "doctor reports a saved pane whose config directory left the list" {
  save_two_accounts
  rm "$(list_file)"

  run tap doctor
  [ "$status" -ne 0 ]
  assert_contains "$output" "WARN  1 saved pane(s) are on a config directory that is no longer listed, so restore skips them:"
  assert_contains "$output" "          $WORK"
  doctor_json
  assert_problem snapshot_unlisted_config_dir
}

@test "doctor says when two listed directories share one sessions folder" {
  mkdir -p "$WORK/sessions" "$SECOND" "$(SNAPSHOT_DIR)"
  ln -s "$WORK/sessions" "$SECOND/sessions"
  list_config_dirs "$WORK" "$SECOND"

  run tap doctor
  if [ "$(uname)" = Darwin ]; then
    assert_contains "$output" "WARN  config directories ~/.claude-work and ~/.claude-second share one sessions folder"
  else
    assert_contains "$output" "it shares one sessions folder with ~/.claude-work"
  fi
  doctor_json
  if [ "$(uname)" = Darwin ]; then
    assert_problem config_dirs_share_sessions
  else
    assert_warning config_dirs_share_sessions_told_apart
    assert_contains "$(jmessage warnings config_dirs_share_sessions_told_apart)" "config directory ~/.claude-second: it shares one sessions folder with ~/.claude-work"
  fi
}

@test "restore doesn't resume a session that runs outside tmux on a listed config directory" {
  list_config_dirs "$WORK"
  A="$(new_uuid)"; CLAUDE_DIR="$WORK" write_transcript "$A" "$HOME"
  claude_window_on "$WORK" one "$A"
  tap save >/dev/null
  tx kill-server
  ( cd "$HOME" && CLAUDE_CONFIG_DIR="$WORK" claude --resume "$A" >/dev/null 2>&1 3>&- & )
  CLAUDE_DIR="$WORK" wait_until 10 claude_running "$A"
  : > "$HOME/stub-launches.log"

  run tap restore
  [ "$status" -eq 0 ]
  assert_contains "$output" "already restored — all 1 session(s) in the snapshot are running"
  refute_contains "$(launches)" "--resume $A"
}
