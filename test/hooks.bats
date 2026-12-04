#!/usr/bin/env bats
# The save-hook commands that README.md tells people to install.

load helpers

setup() { isolate; start_server; }
teardown() { cleanup; }

# The hook command in the first JSON block under the README.md heading $1,
# pointed at this checkout. Claude Code and Codex put their hooks under a
# `hooks` key, in groups. Antigravity gives each hook a name of its own, and
# lists its handlers directly. A section with no such block fails the test.
readme_hook() {
  python3 - "$REPO/README.md" "$1" "$REPO" <<'PY'
import json, re, sys
readme, heading, repo = sys.argv[1], sys.argv[2], sys.argv[3]
sections = re.split(r"^#+ ", open(readme).read(), flags=re.M)
section = next(s for s in sections if s.split("\n", 1)[0] == heading)
d = json.loads(re.search(r"```json\n(.*?)```", section, re.S).group(1))
hooks = d.get("hooks")
if isinstance(hooks, dict):
    cmds = [h["command"] for e in hooks["SessionStart"] for h in e["hooks"]]
else:
    cmds = [h["command"] for named in d.values() for h in named["SessionStart"]]
assert len(cmds) == 1, cmds
print(cmds[0].replace("$HOME/src/tmux-agent-panes", repo))
PY
}
CLAUDE_HOOK="Save when a Claude Code session starts, without the plugin"
CODEX_HOOK="Save when a Codex session starts"
AGY_HOOK="Save when an Antigravity conversation starts"

saved_pane() {
  a="$(new_uuid)"; write_transcript "$a" "$HOME"
  claude_window one "$a"
}

@test "the README's Claude Code hook saves inside tmux" {
  saved_pane
  TMUX=/test/socket,1,0 run bash -c "$(readme_hook "$CLAUDE_HOOK")"
  [ "$status" -eq 0 ]
  assert_contains "$(snapshot_panes)" "$a"
}

@test "the README's Claude Code hook does nothing outside tmux" {
  saved_pane
  run bash -c "$(readme_hook "$CLAUDE_HOOK")"
  [ "$status" -eq 0 ]
  [ ! -e "$(snapshot)" ]
}

@test "the README's Claude Code hook honours the opt-out marker" {
  saved_pane
  touch "$HOME/.claude/no-tmux-agent-panes"
  TMUX=/test/socket,1,0 run bash -c "$(readme_hook "$CLAUDE_HOOK")"
  [ "$status" -eq 0 ]
  [ ! -e "$(snapshot)" ]
}

@test "the README's Codex hook saves in the background" {
  saved_pane
  TMUX=/test/socket,1,0 run bash -c "$(readme_hook "$CODEX_HOOK")"
  [ "$status" -eq 0 ]
  wait_until 15 test -e "$(snapshot)"
  assert_contains "$(snapshot_panes)" "$a"
}

# Antigravity runs a hook with `sh -c`, and reads its reply from its stdout.
@test "the README's Antigravity hook saves in the background, and prints an empty reply" {
  saved_pane
  TMUX=/test/socket,1,0 run sh -c "$(readme_hook "$AGY_HOOK")"
  [ "$status" -eq 0 ]
  [ "$output" = "{}" ]
  wait_until 15 test -e "$(snapshot)"
  assert_contains "$(snapshot_panes)" "$a"
}

@test "the README's Antigravity hook does nothing outside tmux, and still replies" {
  saved_pane
  run sh -c "$(readme_hook "$AGY_HOOK")"
  [ "$status" -eq 0 ]
  [ "$output" = "{}" ]
  [ ! -e "$(snapshot)" ]
}

@test "the README's Antigravity hook honours the opt-out marker, and still replies" {
  saved_pane
  touch "$HOME/.claude/no-tmux-agent-panes"
  TMUX=/test/socket,1,0 run sh -c "$(readme_hook "$AGY_HOOK")"
  [ "$status" -eq 0 ]
  [ "$output" = "{}" ]
  [ ! -e "$(snapshot)" ]
}
