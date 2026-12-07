#!/usr/bin/env bats
# What `save` records, and when it leaves the snapshot alone.

load helpers

setup() { isolate; start_server; }
teardown() { cleanup; }

@test "save records each prompted Claude pane with its session id and name" {
  a="$(new_uuid)"; b="$(new_uuid)"
  write_transcript "$a" "$HOME"; write_transcript "$b" "$HOME"
  claude_window pair "$a"
  claude_split pair "$b"

  run tap save
  [ "$status" -eq 0 ]
  assert_contains "$output" "saved 2 pane(s) in 1 window(s)"
  panes="$(snapshot_panes)"
  assert_contains "$panes" "claude $a"
  assert_contains "$panes" "claude $b"

  run tap list
  [ "$status" -eq 0 ]
  assert_contains "$output" "${a:0:8}"
  assert_contains "$output" "${b:0:8}"
}

@test "save waits for a held snapshot lock where mkdir doesn't fail on an existing directory" {
  a="$(new_uuid)"
  write_transcript "$a" "$HOME"
  claude_window solo "$a"
  # Another save holds the lock: a fresh lock directory, so not abandoned.
  lock="${HOME}/.claude/tmux-snapshots/state.lock"
  mkdir -p "$lock"
  printf '%s' "$$" > "$lock/owner"
  racy="$(racy_mkdir)"

  PATH="$racy:$PATH" run tap save
  [ "$status" -ne 0 ]
  assert_contains "$output" "timed out waiting for the snapshot lock"
  [ ! -e "$(snapshot)" ]
}

@test "save ignores a registry entry whose procStart is another process's start" {
  a="$(new_uuid)"; b="$(new_uuid)"
  write_transcript "$a" "$HOME"; write_transcript "$b" "$HOME"
  claude_window pair "$a"
  claude_split pair "$b"
  # What an entry left by an exited process looks like once its pid is reused.
  set_registry_field "$b" procStart "$(other_proc_start "$b")"

  tap save >/dev/null 2>&1
  panes="$(snapshot_panes)"
  assert_contains "$panes" "claude $a"
  refute_contains "$panes" "$b"
}

@test "save takes a session id from a claude command line only after its resume flag" {
  a="$(new_uuid)"; b="$(new_uuid)"; c="$(new_uuid)"; d="$(new_uuid)"
  for s in "$a" "$b" "$c" "$d"; do write_transcript "$s" "$HOME"; done
  claude_window registered "$a"
  argv_claude_window flagged --resume "$b"
  argv_claude_window config --mcp-config "$HOME/$c.json"
  argv_claude_window forked --resume "$d" --fork-session

  tap save >/dev/null 2>&1
  panes="$(snapshot_panes)"
  assert_contains "$panes" "claude $a"
  assert_contains "$panes" "claude $b"
  refute_contains "$panes" "$c"
  refute_contains "$panes" "$d"
}

@test "save doesn't take a session id from a prompt's words (Linux)" {
  [ "$(uname)" = Linux ] || skip "macOS reads arguments from ps, which joins them with spaces"
  a="$(new_uuid)"; b="$(new_uuid)"
  write_transcript "$a" "$HOME"; write_transcript "$b" "$HOME"
  # A prompt that mentions a resume flag, and one that holds --fork-session on a
  # line of its own before the real resume flag.
  argv_claude_window mentions "'look at -r $a for me'"
  argv_claude_window lines "'first line"$'\n'"--fork-session' --resume $b"

  tap save >/dev/null 2>&1
  panes="$(snapshot_panes)"
  refute_contains "$panes" "$a"
  assert_contains "$panes" "claude $b"
}

@test "save skips a state where every agent pane is a fresh, empty session" {
  tx new-window -d -t work -n fresh "claude"
  wait_until 10 pane_runs work:fresh claude

  run tap save
  [ "$status" -eq 0 ]
  assert_contains "$output" "skip: all 1 agent pane(s) are fresh, empty sessions"
  [ ! -e "$(snapshot)" ]
}

@test "closing a pane is recorded by the next save" {
  a="$(new_uuid)"; b="$(new_uuid)"
  write_transcript "$a" "$HOME"; write_transcript "$b" "$HOME"
  claude_window pair "$a"
  claude_split pair "$b"
  tap save
  [ "$(snapshot_panes | wc -l | tr -d ' ')" -eq 2 ]

  tx kill-pane -t "work:pair.1"
  run tap save
  [ "$status" -eq 0 ]
  [ "$(snapshot_panes | wc -l | tr -d ' ')" -eq 1 ]
}

@test "a save that finds no agent panes leaves the snapshot alone" {
  a="$(new_uuid)"; write_transcript "$a" "$HOME"
  claude_window kept "$a"
  tap save
  before="$(file_hash "$(snapshot)")"

  tx kill-window -t work:kept
  run tap save
  assert_contains "$output" "skip: no agent panes — leaving the snapshot untouched"
  [ "$(file_hash "$(snapshot)")" = "$before" ]

  # The reboot case: a fresh server that never held the pane.
  tx kill-server
  start_server
  run tap save
  assert_contains "$output" "skip: no agent panes — leaving the snapshot untouched"
  [ "$(file_hash "$(snapshot)")" = "$before" ]
}

@test "a save that cannot identify any pane leaves the snapshot alone" {
  a="$(new_uuid)"; write_transcript "$a" "$HOME"
  claude_window kept "$a"
  tap save
  before="$(file_hash "$(snapshot)")"

  # A process named claude with no registry entry: what a pane looks like in
  # the moments after a restart auto-starts claude.
  tx kill-window -t work:kept
  tx new-window -d -t work -n starting "$HOME/.stub/sleepers/claude $HOME/.stub/sleep-for 900"
  wait_until 10 pane_runs work:starting claude
  run tap save
  assert_contains "$output" "skip: 1 of 1 agent pane(s) could not be identified"
  [ "$(file_hash "$(snapshot)")" = "$before" ]
}

@test "a pane is saved in the directory its session was launched in" {
  make_checkout
  a="$(new_uuid)"
  # Launched in the checkout, then moved into a worktree.
  write_transcript "$a" "$CHECKOUT" prompted "$WORKTREE"
  claude_window moved "$a" "$WORKTREE"
  set_registry_field "$a" cwd "$WORKTREE"

  run tap save
  [ "$status" -eq 0 ]
  python3 - "$(snapshot)" "$CHECKOUT" <<'PY'
import json, os, sys
d = json.load(open(sys.argv[1]))
p = d["sessions"][0]["windows"][0]["panes"][0]
want = os.path.realpath(sys.argv[2])
assert os.path.realpath(p["cwd"]) == want, p
assert os.path.realpath(p["repo"]) == want, p
PY
}

@test "retention keeps the newest 30 generations" {
  a="$(new_uuid)"; write_transcript "$a" "$HOME"
  claude_window gen "$a"
  written=()
  for i in $(seq 1 35); do
    tx select-pane -t work:gen -T "title-$i"
    tap save >/dev/null
    # The generation this save wrote, which is the newest by its name.
    written+=("$(ls "$(SNAPSHOT_DIR)" | grep '^state\.[0-9]\{8\}-[0-9]\{6\}\.json$' | sort | tail -1)")
  done
  [ "$(generation_count)" -eq 30 ]
  for i in 0 1 2 3 4; do [ ! -e "$(SNAPSHOT_DIR)/${written[$i]}" ]; done
  for ((i = 5; i < 35; i++)); do [ -e "$(SNAPSHOT_DIR)/${written[$i]}" ]; done
}

@test "save refuses a generation count that isn't a whole number of 1 or more" {
  a="$(new_uuid)"; write_transcript "$a" "$HOME"
  claude_window gen "$a"
  tap save >/dev/null
  tx select-pane -t work:gen -T renamed
  for keep in 0 -1 ten; do
    TMUX_AGENT_PANES_KEEP_GENERATIONS="$keep" run tap save
    [ "$status" -ne 0 ]
    assert_contains "$output" "TMUX_AGENT_PANES_KEEP_GENERATIONS must be a whole number of 1 or more"
    [ "$(generation_count)" -eq 1 ]
  done
}

@test "a generation count with a leading zero is read as a decimal number" {
  a="$(new_uuid)"; write_transcript "$a" "$HOME"
  claude_window gen "$a"
  for i in $(seq 1 10); do
    tx select-pane -t work:gen -T "title-$i"
    TMUX_AGENT_PANES_KEEP_GENERATIONS=08 run tap save
    [ "$status" -eq 0 ]
  done
  [ "$(generation_count)" -eq 8 ]
}

@test "save takes no arguments, and list takes only --all" {
  a="$(new_uuid)"; write_transcript "$a" "$HOME"
  claude_window args "$a"
  run tap save --session other
  [ "$status" -ne 0 ]
  assert_contains "$output" "save takes no arguments"
  [ ! -e "$(snapshot)" ]
  tap save >/dev/null
  run tap list --all extra
  [ "$status" -ne 0 ]
  assert_contains "$output" "list takes only --all"
}

@test "the snapshot, its generations and the timer's log are readable only by their owner" {
  a="$(new_uuid)"; write_transcript "$a" "$HOME"
  claude_window private "$a"
  tap save >/dev/null
  generation="$(ls "$(SNAPSHOT_DIR)" | grep '^state\.[0-9]\{8\}-[0-9]\{6\}\.json$' | head -1)"
  TMUX_AGENT_PANES_SYNC_INTERVAL=300 "$DAEMON" start >/dev/null
  wait_until 10 test -s "$HOME/.local/state/tmux-agent-panes/daemon.log"

  [ "$(mode_of "$(snapshot)")" = 600 ]
  [ "$(mode_of "$(SNAPSHOT_DIR)/$generation")" = 600 ]
  [ "$(mode_of "$HOME/.local/state/tmux-agent-panes/daemon.log")" = 600 ]
}

@test "a save whose only change is a pane's status writes no generation" {
  a="$(new_uuid)"; write_transcript "$a" "$HOME"
  claude_window status "$a"
  tap save
  before="$(generation_count)"

  set_registry_field "$a" status busy
  run tap save
  [ "$status" -eq 0 ]
  [ "$(generation_count)" -eq "$before" ]
  assert_contains "$(snapshot_panes)" " busy"
}

@test "list prints the current tree, and --all prints every generation" {
  a="$(new_uuid)"; write_transcript "$a" "$HOME"
  claude_window listed "$a"
  tap save
  tx select-pane -t work:listed -T renamed
  tap save

  run tap list
  [ "$status" -eq 0 ]
  assert_contains "$output" "work"
  assert_contains "$output" "generation"
  run tap list --all
  [ "$status" -eq 0 ]
  [ "$(printf '%s\n' "$output" | grep -c '^generation ')" -eq 2 ]
}

@test "a pane whose claude runs with a private CLAUDE_CONFIG_DIR is not saved (Linux)" {
  [ "$(uname)" = Linux ] || skip "the check reads /proc, which macOS doesn't have"
  a="$(new_uuid)"; CLAUDE_DIR="$BATS_TEST_TMPDIR/private" write_transcript "$a" "$HOME"
  claude_window_on "$BATS_TEST_TMPDIR/private" private "$a"

  run tap save
  assert_contains "$output" "skip: the only claude pane(s) run against a private CLAUDE_CONFIG_DIR"
}

@test "list shows control characters in names and directories as escapes" {
  write_snapshot_with_escapes "" every
  run tap list
  [ "$status" -eq 0 ]
  refute_contains "$output" $'\033'
  assert_contains "$output" 'se\x1b]0;set-by-a-name\x07'
  assert_contains "$output" ':1\x1b]0;set-by-a-name\x07  wi\x1b]0;set-by-a-name\x07'
  assert_contains "$output" '\x1b]0;set-  na\x1b]0;set-by-a-name\x07'
  assert_contains "$output" '[to\x1b]0;set-by-a-name\x07]'
  assert_contains "$output" 'di\x1b]0;set-by-a-name\x07'
}

@test "save's warnings show control characters in a name as escapes" {
  a="$(new_uuid)"
  # No cwd in the transcript, so save warns, naming the session.
  write_transcript "$a" ""
  claude_window escaped "$a"
  set_registry_field "$a" name $'na\033]0;set-by-a-name\007'
  run tap save
  assert_contains "$output" "has a transcript with no cwd"
  refute_contains "$output" $'\033'
}

@test "a tab in a pane's directory or its window's name doesn't move values into other saved fields" {
  a="$(new_uuid)"
  d="$HOME/t"$'\t'"X"$'\t'"Y"$'\t'"codex"
  mkdir -p "$d"
  write_transcript "$a" "$d"
  # tmux prints a window name given with -n with its tabs, as it does a
  # directory. tmux 3.7 and later refuse such a name, so there only the
  # directory is checked.
  wname="ta b bed"
  pane="$(tx new-window -d -P -F '#{pane_id}' -t work -n "ta"$'\t'"b"$'\t'"bed" -c "$d" "claude --resume $a" 2>/dev/null)" ||
    { wname="tabbed"; pane="$(tx new-window -d -P -F '#{pane_id}' -t work -n tabbed -c "$d" "claude --resume $a")"; }
  wait_until 10 claude_running "$a"
  title="$(tx display-message -p -t "$pane" '#{pane_title}')"

  run tap save
  [ "$status" -eq 0 ]
  python3 - "$(snapshot)" "$a" "$HOME/t X Y codex" "$title" "$wname" <<'PY'
import json, sys
path, sid, cwd, title, wname = sys.argv[1:6]
windows = [w for s in json.load(open(path))["sessions"] for w in s["windows"]]
assert [w["name"] for w in windows] == [wname], windows
panes = [p for w in windows for p in w["panes"]]
assert len(panes) == 1, panes
p = panes[0]
assert (p["session_id"], p["tool"], p["active"], p["status"]) == (sid, "claude", True, "idle"), p
assert p["cwd"] == cwd, p
assert p["title"] == title, p
PY
}

# tmux prints a newline in a pane's directory as is. A directory name holding
# a newline and tab-separated fields would end the pane's row in a listing of
# one pane per line, and add a row of its own. The forged row here names a
# Claude session that runs outside tmux, by the pid of its process.
@test "a directory name holding a newline and tabs adds no pane to the snapshot" {
  a="$(new_uuid)"; write_transcript "$a" "$HOME"
  b="$(new_uuid)"; write_transcript "$b" "$HOME"
  ( cd "$HOME" && claude --resume "$b" >/dev/null 2>&1 3>&- & )
  wait_until 10 claude_running "$b"
  outside="$(basename "$(registry_file "$b")" .json)"
  d="$HOME/repo"$'\n'"forged"$'\t'"7"$'\t'"%99"$'\t'"$outside"$'\t'"g"$'\t'"xForged title"$'\t'"/tmp"
  mkdir -p "$d"
  tx new-window -d -t work -n nl -c "$d" "claude --resume $a"
  wait_until 10 claude_running "$a"

  run tap save
  [ "$status" -eq 0 ]
  python3 - "$(snapshot)" "$a" "$d" <<'PY2'
import json, sys
path, sid, cwd = sys.argv[1:4]
d = json.load(open(path))
panes = [(s["name"], p["session_id"]) for s in d["sessions"] for w in s["windows"] for p in w["panes"]]
assert panes == [("work", sid)], panes
PY2
}

@test "a line or record separator in a session name stays inside its own pane" {
  a="$(new_uuid)"; b="$(new_uuid)"
  write_transcript "$a" "$HOME"; write_transcript "$b" "$HOME"
  claude_window one "$a"
  claude_window two "$b"
  # A record separator followed by the other session's id, a Unicode line
  # separator, a carriage return and a tab.
  set_registry_field "$b" name "nice"$'\x1e'"$a"$'\xe2\x80\xa8'"tail"$'\r'"cr"$'\t'"tab"

  run tap save
  [ "$status" -eq 0 ]
  python3 - "$(snapshot)" "$a" "$b" "$HOME" <<'PY'
import json, sys
path, a, b, home = sys.argv[1:5]
d = json.load(open(path))
assert [s["name"] for s in d["sessions"]] == ["work"], d
panes = {p["session_id"]: p for s in d["sessions"] for w in s["windows"] for p in w["panes"]}
assert set(panes) == {a, b}, panes
assert panes[b]["name"] == f"nice {a} tail cr tab", panes[b]
assert panes[b]["cwd"] == home, panes[b]
PY

  tx kill-window -t work:two
  : > "$HOME/stub-launches.log"
  run tap restore
  [ "$status" -eq 0 ]
  assert_contains "$(cat "$HOME/stub-launches.log")" "--resume $b"
  refute_contains "$(cat "$HOME/stub-launches.log")" "--resume $a"
}

@test "a CLAUDE_CONFIG_DIR that names the default directory another way is not private (Linux)" {
  [ "$(uname)" = Linux ] || skip "the check reads /proc, which macOS doesn't have"
  a="$(new_uuid)"; b="$(new_uuid)"
  write_transcript "$a" "$HOME"; write_transcript "$b" "$HOME"
  ln -s "$HOME/.claude" "$HOME/claude-link"
  tx new-window -d -t work -n linked "CLAUDE_CONFIG_DIR=$HOME/claude-link claude --resume $a"
  tx new-window -d -t work -n doubled "CLAUDE_CONFIG_DIR=$HOME//.claude claude --resume $b"
  wait_until 10 claude_running "$a"
  wait_until 10 claude_running "$b"

  run tap save
  [ "$status" -eq 0 ]
  assert_contains "$output" "saved 2 pane(s)"
}

@test "a save runs once a restore has settled for its whole minutes, not a minute later" {
  a="$(new_uuid)"; write_transcript "$a" "$HOME"
  claude_window settled "$a"
  mkdir -p "$(SNAPSHOT_DIR)"
  # A restore that started 70 seconds ago, with a one-minute settle time.
  : > "$(SNAPSHOT_DIR)/.state.restoring"
  python3 -c 'import os, sys, time; t = time.time() - 70; os.utime(sys.argv[1], (t, t))' \
    "$(SNAPSHOT_DIR)/.state.restoring"

  # find's -mmin rounds an age to whole minutes, up on macOS and down in some
  # Linux builds, such as bfs, which reads 70 seconds as one minute, not more.
  # The settle time doesn't depend on find, so a find that matches nothing
  # changes nothing.
  mkdir -p "$HOME/rounding-find"
  printf '#!/bin/sh\nexit 0\n' > "$HOME/rounding-find/find"
  chmod +x "$HOME/rounding-find/find"

  PATH="$HOME/rounding-find:$PATH" TMUX_AGENT_PANES_RESTORE_SETTLE_MINUTES=1 run tap save
  [ "$status" -eq 0 ]
  refute_contains "$output" "still settling"
  assert_contains "$output" "saved 1 pane(s)"
}

@test "save refuses a settle time that isn't a whole number of minutes" {
  a="$(new_uuid)"; write_transcript "$a" "$HOME"
  claude_window settled "$a"
  mkdir -p "$(SNAPSHOT_DIR)"
  : > "$(SNAPSHOT_DIR)/.state.restoring"
  touch -t 202001010000 "$(SNAPSHOT_DIR)/.state.restoring"

  TMUX_AGENT_PANES_RESTORE_SETTLE_MINUTES=2m run tap save
  [ "$status" -ne 0 ]
  assert_contains "$output" "TMUX_AGENT_PANES_RESTORE_SETTLE_MINUTES must be a whole number of minutes"
}

@test "list --all shows a generation it can't read as unreadable, and lists the rest" {
  a="$(new_uuid)"; write_transcript "$a" "$HOME"
  claude_window listed "$a"
  tap save >/dev/null
  printf '{"version": 1, "sess' > "$(SNAPSHOT_DIR)/state.20200101-000000.json"

  run tap list --all
  [ "$status" -eq 0 ]
  assert_contains "$output" "generation 20200101-000000  ·  unreadable"
  assert_contains "$output" "${a:0:8}"
}

@test "an empty pane title doesn't move the pane's directory into its title" {
  a="$(new_uuid)"; write_transcript "$a" "$HOME"
  claude_window one "$a"
  # No registry entry, so the pane's own directory is what save records.
  argv_claude_window two
  tx select-pane -t work:two -T ''

  run tap save
  [ "$status" -eq 0 ]
  python3 - "$(snapshot)" "$HOME" <<'PY'
import json, os, sys
path, home = sys.argv[1:3]
panes = [p for s in json.load(open(path))["sessions"] for w in s["windows"] for p in w["panes"]
         if not p["session_id"]]
assert len(panes) == 1, panes
# Compared with symlinks resolved, because macOS's temporary directory is
# under a symlink.
assert os.path.realpath(panes[0]["cwd"]) == os.path.realpath(home), panes[0]
assert panes[0]["title"] == "", panes[0]
PY
}

@test "a relative CLAUDE_CONFIG_DIR stays private, whatever directory save runs in (Linux)" {
  [ "$(uname)" = Linux ] || skip "the check reads /proc, which macOS doesn't have"
  a="$(new_uuid)"; CLAUDE_DIR="$HOME/project/.claude" write_transcript "$a" "$HOME"
  tx new-window -d -t work -n relative -c "$HOME/project" "CLAUDE_CONFIG_DIR=.claude claude --resume $a"
  CLAUDE_DIR="$HOME/project/.claude" wait_until 10 claude_running "$a"

  # The timer runs save from HOME, where .claude names the default directory.
  cd "$HOME"
  run tap save
  assert_contains "$output" "skip: the only claude pane(s) run against a private CLAUDE_CONFIG_DIR"
}

@test "a Unicode line separator in a session's name keeps its window's layout and name" {
  a="$(new_uuid)"; write_transcript "$a" "$HOME"
  tx new-session -d -s "lin"$'\xe2\x80\xa8'"sep" -n named -c "$HOME" "claude --resume $a"
  wait_until 10 claude_running "$a"

  run tap save
  [ "$status" -eq 0 ]
  python3 - "$(snapshot)" <<'PY'
import json, sys
windows = [w for s in json.load(open(sys.argv[1]))["sessions"] for w in s["windows"]]
assert len(windows) == 1, windows
assert windows[0]["name"] == "named" and windows[0]["layout"], windows[0]
PY
}

# The sessions of a group show the same windows, and tmux lists each pane once
# for every session that shows it. `tmux new-session -t work` makes such a
# session, for a second view of `work`, and puts both in a group named `work`.
@test "a pane that grouped sessions share is saved once, under the session the group is named after, and resumed once" {
  a="$(new_uuid)"; write_transcript "$a" "$HOME"
  claude_window one "$a"
  # Listed before `work` and after it.
  tx new-session -d -s grp -t work
  tx new-session -d -s xtra -t work

  run tap save
  [ "$status" -eq 0 ]
  assert_contains "$output" "saved 1 pane(s) in 1 window(s)"
  python3 - "$(snapshot)" "$a" <<'PY'
import json, sys
d = json.load(open(sys.argv[1]))
found = [(s["name"], w["name"]) for s in d["sessions"] for w in s["windows"]
         for p in w["panes"] if p["session_id"] == sys.argv[2]]
assert found == [("work", "one")], found
PY

  tx kill-server
  : > "$HOME/stub-launches.log"
  run tap restore
  [ "$status" -eq 0 ]
  wait_until 10 grep -q -- "--resume $a" "$HOME/stub-launches.log"
  sleep 1
  [ "$(grep -c -- '--resume' "$HOME/stub-launches.log")" -eq 1 ]
}

@test "a grouped pane is saved under the first session that lists it once its group's own session is gone" {
  a="$(new_uuid)"; write_transcript "$a" "$HOME"
  claude_window one "$a"
  tx new-session -d -s grp -t work
  tx new-session -d -s xtra -t work
  tx kill-session -t work

  run tap save
  [ "$status" -eq 0 ]
  assert_contains "$output" "saved 1 pane(s) in 1 window(s)"
  python3 - "$(snapshot)" <<'PY'
import json, sys
d = json.load(open(sys.argv[1]))
assert [s["name"] for s in d["sessions"]] == ["grp"], d["sessions"]
PY
}

# A ps that answers `-o lstart=` as Apple's does: in the language of the
# locale that LC_ALL, LC_TIME or LANG selects, here German, and in English
# under the C locale. Python reads only the English form.
german_lstart_ps() {
  mkdir -p "$BATS_TEST_TMPDIR/german-ps"
  cat > "$BATS_TEST_TMPDIR/german-ps/ps" <<'SH'
#!/bin/sh
case "${LC_ALL:-${LC_TIME:-${LANG:-}}}" in
  '' | C | POSIX) echo "Sat Jan 31 12:00:00 2026" ;;
  *) echo "Sa 31 Jan 12:00:00 2026" ;;
esac
SH
  chmod +x "$BATS_TEST_TMPDIR/german-ps/ps"
}

@test "on macOS in a German locale, a registry entry still matches its process" {
  german_lstart_ps
  a="$(new_uuid)"
  printf '{"pid": 4242, "sessionId": "%s", "name": "n", "cwd": "/w", "procStart": "Sat Jan 31 12:00:00 2026", "status": "idle"}\n' \
    "$a" > "$HOME/.claude/sessions/4242.json"
  run env -u LC_ALL TZ=UTC LANG=de_DE.UTF-8 LC_TIME=de_DE.UTF-8 PATH="$BATS_TEST_TMPDIR/german-ps:$PATH" bash -c '
    source "$1"
    UNAME=Darwin
    registry_session_for_pid 4242' _ "$TOOL"
  [ "$status" -eq 0 ]
  assert_contains "$output" "$a"
}

# The same on a real Mac, where ps is Apple's. A pane whose registry entry
# names another session than its command line, as after /clear, shows which
# of the two save used.
@test "on macOS in a German locale, save reads a pane's session from its registry entry" {
  [ "$(uname)" = Darwin ] || skip "only macOS reads a process's start time from ps"
  a="$(new_uuid)"; b="$(new_uuid)"
  write_transcript "$a" "$HOME"; write_transcript "$b" "$HOME"
  claude_window one "$a"
  set_registry_field "$a" sessionId "$b"
  run env -u LC_ALL LANG=de_DE.UTF-8 LC_TIME=de_DE.UTF-8 "$TOOL" save
  [ "$status" -eq 0 ]
  assert_contains "$(snapshot_panes)" "claude $b"
}

# A wrapper script named claude, which runs the CLI as a child rather than
# exec'ing it, with lines $1... as its body. On Linux a script's process is
# named after the script, so the wrapper is the shallowest process named
# claude in its pane. It has no registry entry, and its command line keeps the
# --resume id it started with.
claude_wrapper() {
  mkdir -p "$HOME/wrap"
  { echo '#!/bin/bash'; printf '%s\n' "$@"; } > "$HOME/wrap/claude"
  chmod +x "$HOME/wrap/claude"
}

@test "a wrapper named claude that runs the CLI as a child is saved with the child's session" {
  claude_wrapper "$(printf '%q' "$REPO/test/stubs/claude") \"\$@\""
  a="$(new_uuid)"; b="$(new_uuid)"
  write_transcript "$a" "$HOME"; write_transcript "$b" "$HOME"
  tx new-window -d -t work -n wrapped -c "$HOME" "$HOME/wrap/claude --resume $a"
  wait_until 10 claude_running "$a"
  # What /clear or /resume does: the entry names another session than the
  # command line.
  set_registry_field "$a" sessionId "$b"

  run tap save
  [ "$status" -eq 0 ]
  assert_contains "$(snapshot_panes)" "claude $b"
  refute_contains "$(snapshot_panes)" "claude $a"
}

@test "a wrapper named claude with two Claude children is saved by its own command line" {
  [ "$(uname)" = Linux ] || skip "macOS names a script's process after its interpreter, so the wrapper isn't taken for Claude"
  a="$(new_uuid)"; b="$(new_uuid)"; c="$(new_uuid)"
  write_transcript "$a" "$HOME"; write_transcript "$b" "$HOME"; write_transcript "$c" "$HOME"
  stub="$(printf '%q' "$REPO/test/stubs/claude")"
  claude_wrapper "$stub --resume $b &" "$stub --resume $c &" "wait"
  tx new-window -d -t work -n wrapped -c "$HOME" "$HOME/wrap/claude --resume $a"
  wait_until 10 claude_running "$b"
  wait_until 10 claude_running "$c"

  run tap save
  [ "$status" -eq 0 ]
  # Either child could be the session the pane shows, so neither is taken.
  assert_contains "$(snapshot_panes)" "claude $a"
  refute_contains "$(snapshot_panes)" "$b"
  refute_contains "$(snapshot_panes)" "$c"
}
