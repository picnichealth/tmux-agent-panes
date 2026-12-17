#!/usr/bin/env bats
# The Claude Code plugin: its manifests, and scripts/session-start, its hook.

load helpers

HOOK="$REPO/scripts/session-start"

setup() {
  isolate
  start_server
  # The hook does nothing outside tmux. Inside the test, TMUX names the test's
  # own server, so anything that follows it reaches that server and no other.
  TEST_TMUX="$(tx display-message -p '#{socket_path}'),0,0"
  export TMUX_AGENT_PANES_SYNC_INTERVAL=300
}

teardown() {
  # The hook leaves a save and a timer start running in the background. Let
  # them finish before cleanup removes the directories they write to.
  wait_until 20 no_hook_children || true
  cleanup
}

# Processes the hook left behind in this test: the backgrounded hook itself,
# and the save it started. Found by the HOME in their environment, as
# test_timer_pids does, because a real save could be running from this checkout.
hook_child_pids() {
  local pid
  for pid in $(pgrep -f "scripts/session-start|tmux-agent-panes save" 2>/dev/null); do
    command_and_env "$pid" | grep -q "HOME=$HOME " && echo "$pid"
  done
  return 0
}
no_hook_children() { [ -z "$(hook_child_pids)" ]; }

# Run the hook the way Claude Code does, inside tmux, and record how long it
# took and what it printed. fd 3 is closed so that the processes it leaves in
# the background can't hold bats open.
run_hook() {
  local start; start="$(date +%s)"
  HOOK_OUT="$(TMUX="$TEST_TMUX" "$@" "$HOOK" 3>&- 2>&1)"
  HOOK_STATUS=$?
  HOOK_SECONDS=$(( $(date +%s) - start ))
}

# The script path of the running timer, from its process arguments.
timer_script() {
  local pid; pid="$(cat "${XDG_STATE_HOME:-$HOME/.local/state}/tmux-agent-panes/daemon.pid" 2>/dev/null)" || return 1
  ps -ww -p "$pid" -o args= 2>/dev/null
}
timer_runs_from() { case "$(timer_script)" in *"$1/bin/tmux-agent-panes-daemon _run") return 0 ;; esac; return 1; }

# A copy of the repository's scripts in directory $1, standing in for another
# install of the plugin. With $2, the copy's VERSION is $2, so it stands in for
# another version.
copy_plugin() {
  mkdir -p "$1"
  cp -R "$REPO/bin" "$REPO/lib" "$REPO/scripts" "$1/"
  if [ -n "${2:-}" ]; then
    sed "s/^VERSION=\".*\"\$/VERSION=\"$2\"/" "$REPO/bin/tmux-agent-panes" > "$1/bin/tmux-agent-panes"
    grep -qx "VERSION=\"$2\"" "$1/bin/tmux-agent-panes"
  fi
}

# The version in the README's `doctor --json` example.
readme_example_version() {
  python3 - "$REPO/README.md" <<'PY'
import json, re, sys
section = open(sys.argv[1]).read().split("### `doctor --json`", 1)[1]
print(json.loads(re.search(r"```json\n(.*?)\n```", section, re.S).group(1))["version"])
PY
}

@test "the manifests parse, and plugin.json, package.json, the marketplace's release tag, the README's clone and its doctor --json example have the script's version" {
  for f in .claude-plugin/plugin.json .claude-plugin/marketplace.json hooks/hooks.json package.json; do
    python3 -c 'import json, sys; json.load(open(sys.argv[1]))' "$REPO/$f"
  done
  script="$(sed -n 's/^VERSION="\(.*\)"$/\1/p' "$REPO/bin/tmux-agent-panes")"
  manifest="$(python3 -c 'import json, sys; print(json.load(open(sys.argv[1]))["version"])' "$REPO/.claude-plugin/plugin.json")"
  package="$(python3 -c 'import json, sys; print(json.load(open(sys.argv[1]))["version"])' "$REPO/package.json")"
  [ -n "$script" ]
  [ "$manifest" = "$script" ]
  [ "$package" = "$script" ]
  [ "$(readme_example_version)" = "$script" ]
  # The marketplace installs the plugin over HTTPS from a release tag, never
  # from main. A pre-release leaves it on the last full release.
  run python3 -c '
import json, sys
m = json.load(open(sys.argv[1]))
s = m["plugins"][0]["source"]
print(m["name"], [p["name"] for p in m["plugins"]], s["source"], s["url"])
print(s["ref"])' "$REPO/.claude-plugin/marketplace.json"
  [ "${lines[0]}" = "picnicai ['tmux-agent-panes'] url https://github.com/picnichealth/tmux-agent-panes.git" ]
  # The README's clone follows the marketplace's tag.
  grep -qF -- "git clone --branch ${lines[1]} https://" "$REPO/README.md"
  case "$script" in
    *-*) [[ "${lines[1]}" == v[0-9]* ]] && [[ "${lines[1]}" != *-* ]] ;;
    *) [ "${lines[1]}" = "v$script" ] ;;
  esac
}

@test "CHANGELOG.md has a section for the script's version, which the release workflow's script prints" {
  script="$(sed -n 's/^VERSION="\(.*\)"$/\1/p' "$REPO/bin/tmux-agent-panes")"
  run "$REPO/.github/scripts/changelog-section" "$script"
  [ "$status" -eq 0 ]
  [ -n "$output" ]

  # A section ends at the next heading, and has no blank lines at either end.
  # A pre-release with no section of its own gets the Unreleased one.
  printf '# Changelog\n\n## Unreleased\n\n- next\n\n## 1.2.0 (2026-01-01)\n\n- one\n- two\n\n## 1.1.0\n\n- old\n' \
    > "$BATS_TEST_TMPDIR/CHANGELOG.md"
  run "$REPO/.github/scripts/changelog-section" 1.2.0 "$BATS_TEST_TMPDIR/CHANGELOG.md"
  [ "$status" -eq 0 ]
  [ "$output" = $'- one\n- two' ]
  run "$REPO/.github/scripts/changelog-section" 1.3.0-rc.1 "$BATS_TEST_TMPDIR/CHANGELOG.md"
  [ "$status" -eq 0 ]
  [ "$output" = "- next" ]
  run "$REPO/.github/scripts/changelog-section" 1.3.0 "$BATS_TEST_TMPDIR/CHANGELOG.md"
  [ "$status" -eq 1 ]
  [ -z "$output" ]
}

@test "hooks.json has one SessionStart entry, with no matcher" {
  run python3 -c '
import json, sys
h = json.load(open(sys.argv[1]))["hooks"]
print(sorted(h))
entries = h["SessionStart"]
print(len(entries), "matcher" in entries[0])
c = entries[0]["hooks"]
print(len(c), c[0]["command"], c[0]["timeout"])' "$REPO/hooks/hooks.json"
  [ "$status" -eq 0 ]
  [ "${lines[0]}" = "['SessionStart']" ]
  [ "${lines[1]}" = "1 False" ]
  [ "${lines[2]}" = '1 bash "${CLAUDE_PLUGIN_ROOT}/scripts/session-start" 10' ]
}

@test "the hooks.json command runs the hook through a shell, from a plugin root whose path holds a space" {
  # Claude Code runs a hook's command through sh -c, and Grok runs a command
  # that holds a space through sh -c too, once it has put the plugin's root in
  # place of the variable.
  root="$BATS_TEST_TMPDIR/pic nic/tmux-agent-panes"
  copy_plugin "$root"
  a="$(new_uuid)"; write_transcript "$a" "$HOME"
  claude_window one "$a"
  command="$(python3 -c 'import json, sys; print(json.load(open(sys.argv[1]))["hooks"]["SessionStart"][0]["hooks"][0]["command"])' "$REPO/hooks/hooks.json")"
  run_hook env CLAUDE_PLUGIN_ROOT="$root" TMUX_AGENT_PANES_NO_TIMER=1 sh -c "$command"
  [ "$HOOK_STATUS" -eq 0 ]
  wait_until 20 no_hook_children
  assert_contains "$(snapshot_panes)" "claude $a"
  # Grok's form of the same command, with the root put in place.
  rm "$(snapshot)"
  run_hook env TMUX_AGENT_PANES_NO_TIMER=1 sh -c "${command//'${CLAUDE_PLUGIN_ROOT}'/$root}"
  [ "$HOOK_STATUS" -eq 0 ]
  wait_until 20 no_hook_children
  assert_contains "$(snapshot_panes)" "claude $a"
}

@test "the hook does nothing outside tmux" {
  a="$(new_uuid)"; write_transcript "$a" "$HOME"
  claude_window one "$a"
  run_hook env -u TMUX CLAUDE_PLUGIN_ROOT="$REPO"
  [ "$HOOK_STATUS" -eq 0 ]
  [ -z "$HOOK_OUT" ]
  wait_until 20 no_hook_children
  [ ! -e "$(snapshot)" ]
  [ ! -e "$HOME/.local/state/tmux-agent-panes/daemon.pid" ]
}

@test "the hook does nothing with the opt-out marker" {
  a="$(new_uuid)"; write_transcript "$a" "$HOME"
  claude_window one "$a"
  touch "$HOME/.claude/no-tmux-agent-panes"
  run_hook env CLAUDE_PLUGIN_ROOT="$REPO"
  [ "$HOOK_STATUS" -eq 0 ]
  [ -z "$HOOK_OUT" ]
  wait_until 20 no_hook_children
  [ ! -e "$(snapshot)" ]
  [ ! -e "$HOME/.local/state/tmux-agent-panes/daemon.pid" ]
}

@test "the hook saves and starts the timer, from its own directory when CLAUDE_PLUGIN_ROOT is unset" {
  a="$(new_uuid)"; write_transcript "$a" "$HOME"
  claude_window one "$a"
  run_hook env
  [ "$HOOK_STATUS" -eq 0 ]
  [ -z "$HOOK_OUT" ]
  wait_until 20 grep -q "$a" "$(snapshot)"
  wait_until 15 timer_runs_from "$REPO"
}

@test "the hook saves but starts no timer with TMUX_AGENT_PANES_NO_TIMER set" {
  a="$(new_uuid)"; write_transcript "$a" "$HOME"
  claude_window one "$a"
  run_hook env CLAUDE_PLUGIN_ROOT="$REPO" TMUX_AGENT_PANES_NO_TIMER=1
  [ "$HOOK_STATUS" -eq 0 ]
  [ -z "$HOOK_OUT" ]
  wait_until 20 grep -q "$a" "$(snapshot)"
  wait_until 20 no_hook_children
  [ ! -e "$HOME/.local/state/tmux-agent-panes/daemon.pid" ]
  [ -z "$(test_timer_pids)" ]
}

@test "the hook leaves a timer from an older copy running with TMUX_AGENT_PANES_NO_TIMER set" {
  old="$BATS_TEST_TMPDIR/old version"
  copy_plugin "$old" 0.0.1
  "$old/bin/tmux-agent-panes-daemon" start >/dev/null
  before="$(cat "$HOME/.local/state/tmux-agent-panes/daemon.pid")"
  run_hook env CLAUDE_PLUGIN_ROOT="$REPO" TMUX_AGENT_PANES_NO_TIMER=1
  [ "$HOOK_STATUS" -eq 0 ]
  wait_until 20 no_hook_children
  [ "$(cat "$HOME/.local/state/tmux-agent-panes/daemon.pid")" = "$before" ]
  timer_runs_from "$old"
}

@test "the hook limits its save, with no timeout or gtimeout on PATH" {
  copy="$BATS_TEST_TMPDIR/copy"
  copy_plugin "$copy"
  # A save that records its pid, then hangs, under a limit of 2 seconds in
  # place of 60, so that the test waits seconds rather than a minute.
  printf '#!/bin/sh\necho "$$" > "%s/save.pid"\nexec "%s" 60\n' "$HOME" "$(type -P sleep)" > "$copy/bin/tmux-agent-panes"
  sed 's/ 60 "\$tool" save/ 2 "$tool" save/' "$REPO/scripts/session-start" > "$copy/scripts/session-start"
  grep -q ' 2 "\$tool" save' "$copy/scripts/session-start"
  HOOK="$copy/scripts/session-start"
  run_hook env CLAUDE_PLUGIN_ROOT="$copy" TMUX_AGENT_PANES_NO_TIMER=1 PATH="$(path_without timeout gtimeout)"
  [ "$HOOK_STATUS" -eq 0 ]
  [ "$HOOK_SECONDS" -le 2 ]
  wait_until 10 test -s "$HOME/save.pid"
  wait_until 10 bash -c "! kill -0 $(cat "$HOME/save.pid") 2>/dev/null"
}

@test "the hook returns at once while another save holds the snapshot lock" {
  a="$(new_uuid)"; write_transcript "$a" "$HOME"
  claude_window one "$a"
  mkdir -p "$(SNAPSHOT_DIR)/state.lock"
  run_hook env CLAUDE_PLUGIN_ROOT="$REPO"
  rmdir "$(SNAPSHOT_DIR)/state.lock"
  [ "$HOOK_STATUS" -eq 0 ]
  [ -z "$HOOK_OUT" ]
  [ "$HOOK_SECONDS" -le 2 ]
}

@test "the hook exits 0 when the save fails" {
  root="$BATS_TEST_TMPDIR/broken"
  copy_plugin "$root"
  printf '#!/usr/bin/env bash\necho "save failed" >&2\nexit 1\n' > "$root/bin/tmux-agent-panes"
  run_hook env CLAUDE_PLUGIN_ROOT="$root"
  [ "$HOOK_STATUS" -eq 0 ]
  [ -z "$HOOK_OUT" ]
}

@test "two hooks at once leave one timer running" {
  ( TMUX="$TEST_TMUX" CLAUDE_PLUGIN_ROOT="$REPO" "$HOOK" 3>&- ) &
  ( TMUX="$TEST_TMUX" CLAUDE_PLUGIN_ROOT="$REPO" "$HOOK" 3>&- ) &
  wait
  wait_until 15 timer_runs_from "$REPO"
  wait_until 20 no_hook_children
  [ "$(test_timer_pids | wc -l | tr -d ' ')" -eq 1 ]
}

@test "the hook leaves a timer from its own directory running" {
  "$DAEMON" start >/dev/null
  before="$(cat "$HOME/.local/state/tmux-agent-panes/daemon.pid")"
  run_hook env CLAUDE_PLUGIN_ROOT="$REPO"
  wait_until 20 no_hook_children
  [ "$(cat "$HOME/.local/state/tmux-agent-panes/daemon.pid")" = "$before" ]
  [ "$(test_timer_pids | wc -l | tr -d ' ')" -eq 1 ]
}

@test "the hook replaces a timer running from an older copy, without waiting for it" {
  old="$BATS_TEST_TMPDIR/old version"
  copy_plugin "$old" 0.0.1
  "$old/bin/tmux-agent-panes-daemon" start >/dev/null
  timer_runs_from "$old"
  run_hook env CLAUDE_PLUGIN_ROOT="$REPO"
  [ "$HOOK_STATUS" -eq 0 ]
  [ -z "$HOOK_OUT" ]
  [ "$HOOK_SECONDS" -le 2 ]
  wait_until 20 timer_runs_from "$REPO"
  wait_until 20 no_hook_children
  [ "$(test_timer_pids | wc -l | tr -d ' ')" -eq 1 ]
}

@test "the hook finds the timer under a non-default XDG_STATE_HOME, and replaces one from an older copy" {
  # If the hook read the pidfile from the default place, it would see no timer
  # and run `start`, which leaves the other copy's timer running.
  export XDG_STATE_HOME="$HOME/xdg-state"
  old="$BATS_TEST_TMPDIR/old version"
  copy_plugin "$old" 0.0.1
  "$old/bin/tmux-agent-panes-daemon" start >/dev/null
  timer_runs_from "$old"
  run_hook env CLAUDE_PLUGIN_ROOT="$REPO"
  [ "$HOOK_STATUS" -eq 0 ]
  wait_until 20 timer_runs_from "$REPO"
  wait_until 20 no_hook_children
  [ "$(test_timer_pids | wc -l | tr -d ' ')" -eq 1 ]
  [ ! -e "$HOME/.local/state/tmux-agent-panes" ]
}

# A session still loaded with a version before this one runs its own hook when
# it is cleared or compacts. If that hook could replace this version's timer,
# the older timer's saves would drop the panes that version doesn't know. Two
# copies of one version, such as one for each config directory, would replace
# each other's timer.
@test "the hook leaves a timer from another copy of the same version running" {
  other="$BATS_TEST_TMPDIR/same version"
  copy_plugin "$other"
  "$other/bin/tmux-agent-panes-daemon" start >/dev/null
  before="$(cat "$HOME/.local/state/tmux-agent-panes/daemon.pid")"
  run_hook env CLAUDE_PLUGIN_ROOT="$REPO"
  [ "$HOOK_STATUS" -eq 0 ]
  wait_until 20 no_hook_children
  [ "$(cat "$HOME/.local/state/tmux-agent-panes/daemon.pid")" = "$before" ]
  timer_runs_from "$other"
  [ "$(test_timer_pids | wc -l | tr -d ' ')" -eq 1 ]
}

@test "the hook leaves a timer from a newer copy running" {
  newer="$BATS_TEST_TMPDIR/newer version"
  copy_plugin "$newer" 999.0.0
  "$newer/bin/tmux-agent-panes-daemon" start >/dev/null
  before="$(cat "$HOME/.local/state/tmux-agent-panes/daemon.pid")"
  run_hook env CLAUDE_PLUGIN_ROOT="$REPO"
  wait_until 20 no_hook_children
  [ "$(cat "$HOME/.local/state/tmux-agent-panes/daemon.pid")" = "$before" ]
  timer_runs_from "$newer"
}

@test "the hook leaves a timer running when its copy's version isn't one it can compare" {
  other="$BATS_TEST_TMPDIR/unknown version"
  copy_plugin "$other" dev
  "$other/bin/tmux-agent-panes-daemon" start >/dev/null
  before="$(cat "$HOME/.local/state/tmux-agent-panes/daemon.pid")"
  run_hook env CLAUDE_PLUGIN_ROOT="$REPO"
  wait_until 20 no_hook_children
  [ "$(cat "$HOME/.local/state/tmux-agent-panes/daemon.pid")" = "$before" ]
  timer_runs_from "$other"
}

@test "the hook replaces a timer whose directory has been deleted" {
  old="$BATS_TEST_TMPDIR/old"
  copy_plugin "$old"
  "$old/bin/tmux-agent-panes-daemon" start >/dev/null
  rm -rf "$old"
  run_hook env CLAUDE_PLUGIN_ROOT="$REPO"
  wait_until 20 timer_runs_from "$REPO"
  wait_until 20 no_hook_children
  [ "$(test_timer_pids | wc -l | tr -d ' ')" -eq 1 ]
}

@test "session-start --help prints usage and does nothing" {
  a="$(new_uuid)"; write_transcript "$a" "$HOME"
  claude_window one "$a"
  run env TMUX="$TEST_TMUX" CLAUDE_PLUGIN_ROOT="$REPO" "$HOOK" --help
  [ "$status" -eq 0 ]
  assert_contains "$output" "SessionStart hook"
  wait_until 20 no_hook_children
  [ ! -e "$(snapshot)" ]
}

@test "the timer keeps working after the directory a session started in is deleted" {
  a="$(new_uuid)"; write_transcript "$a" "$HOME"
  claude_window one "$a"
  mkdir "$BATS_TEST_TMPDIR/worktree"
  ( cd "$BATS_TEST_TMPDIR/worktree" &&
    TMUX="$TEST_TMUX" TMUX_AGENT_PANES_SYNC_INTERVAL=1 CLAUDE_PLUGIN_ROOT="$REPO" "$HOOK" 3>&- )
  wait_until 15 timer_runs_from "$REPO"
  rm -rf "$BATS_TEST_TMPDIR/worktree"
  : > "$HOME/.local/state/tmux-agent-panes/daemon.log"
  wait_until 15 grep -q "saved\|unchanged\|no change" "$HOME/.local/state/tmux-agent-panes/daemon.log" || true
  sleep 2
  run cat "$HOME/.local/state/tmux-agent-panes/daemon.log"
  refute_contains "$output" "getcwd"
  refute_contains "$output" "shell-init"
  refute_contains "$output" "failed"
  [ -n "$output" ]
}

@test "hooks at once replace a timer from an older copy once, not once each" {
  old="$BATS_TEST_TMPDIR/old version"
  copy_plugin "$old" 0.0.1
  "$old/bin/tmux-agent-panes-daemon" start >/dev/null
  for i in 1 2 3 4; do
    ( TMUX="$TEST_TMUX" CLAUDE_PLUGIN_ROOT="$REPO" "$HOOK" 3>&- ) &
  done
  wait
  wait_until 20 timer_runs_from "$REPO"
  wait_until 40 no_hook_children
  # The old copy's timer, and one from this copy.
  [ "$(daemon_log | grep -c 'Daemon started')" -eq 2 ]
  [ "$(test_timer_pids | wc -l | tr -d ' ')" -eq 1 ]
}

@test "the timer the hook starts doesn't follow the pane's tmux server" {
  # A timer started from a pane would otherwise send every bare tmux call to
  # that pane's server, rather than the default one.
  run_hook env CLAUDE_PLUGIN_ROOT="$REPO" TMUX_PANE=%0
  wait_until 15 timer_runs_from "$REPO"
  pid="$(cat "$HOME/.local/state/tmux-agent-panes/daemon.pid")"
  env_of_timer="$(command_and_env "$pid")"
  refute_contains "$env_of_timer" " TMUX="
  refute_contains "$env_of_timer" " TMUX_PANE="
}

@test "the timer the hook starts watches the server TMUX_AGENT_PANES_SOCKET names" {
  # The README tells someone whose tmux server runs on a named socket to set
  # the variable in the environment Claude Code runs in, which the hook passes
  # on to the timer.
  run_hook env CLAUDE_PLUGIN_ROOT="$REPO" TMUX_AGENT_PANES_SOCKET=tap-named
  wait_until 15 timer_runs_from "$REPO"
  pid="$(cat "$HOME/.local/state/tmux-agent-panes/daemon.pid")"
  wait_until 10 grep -qx "$pid" "$HOME/.local/state/tmux-agent-panes/daemon.server"
  [ "$(sed -n 2p "$HOME/.local/state/tmux-agent-panes/daemon.server")" = tap-named ]
}
