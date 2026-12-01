#!/usr/bin/env bats
# The save-hook commands that README.md tells people to install.

load helpers

setup() { isolate; start_server; }
teardown() { cleanup; }

# The Nth hook command in README.md, pointed at this checkout. Claude Code and
# Codex put their hooks under a `hooks` key, in groups. Antigravity gives each
# hook a name of its own, and lists its handlers directly.
readme_hook() {
  python3 - "$REPO/README.md" "$1" "$REPO" <<'PY'
import json, re, sys
readme, n, repo = sys.argv[1], int(sys.argv[2]), sys.argv[3]
# Only the blocks that hold SessionStart hooks, in either shape: the README
# shows other JSON too, such as doctor --json's output, which has a `hooks` key.
blocks = re.findall(r"```json\n(.*?)```", open(readme).read(), re.S)
cmds = []
for b in blocks:
    d = json.loads(b)
    hooks = d.get("hooks")
    if isinstance(hooks, dict) and "SessionStart" in hooks:
        cmds += [h["command"] for e in hooks["SessionStart"] for h in e["hooks"]]
    elif "hooks" not in d and d and all(isinstance(v, dict) and "SessionStart" in v for v in d.values()):
        cmds += [h["command"] for named in d.values() for h in named["SessionStart"]]
print(cmds[n].replace("$HOME/src/tmux-agent-panes", repo))
PY
}

saved_pane() {
  a="$(new_uuid)"; write_transcript "$a" "$HOME"
  claude_window one "$a"
}

@test "the README's Claude Code hook saves inside tmux" {
  saved_pane
  TMUX=/test/socket,1,0 run bash -c "$(readme_hook 0)"
  [ "$status" -eq 0 ]
  assert_contains "$(snapshot_panes)" "$a"
}

@test "the README's Claude Code hook does nothing outside tmux" {
  saved_pane
  run bash -c "$(readme_hook 0)"
  [ "$status" -eq 0 ]
  [ ! -e "$(snapshot)" ]
}

@test "the README's Claude Code hook honours the opt-out marker" {
  saved_pane
  touch "$HOME/.claude/no-tmux-agent-panes"
  TMUX=/test/socket,1,0 run bash -c "$(readme_hook 0)"
  [ "$status" -eq 0 ]
  [ ! -e "$(snapshot)" ]
}

@test "the README's Codex hook saves in the background" {
  saved_pane
  TMUX=/test/socket,1,0 run bash -c "$(readme_hook 1)"
  [ "$status" -eq 0 ]
  wait_until 15 test -e "$(snapshot)"
  assert_contains "$(snapshot_panes)" "$a"
}

# Antigravity runs a hook with `sh -c`, and reads its reply from its stdout.
@test "the README's Antigravity hook saves in the background, and prints an empty reply" {
  saved_pane
  TMUX=/test/socket,1,0 run sh -c "$(readme_hook 2)"
  [ "$status" -eq 0 ]
  [ "$output" = "{}" ]
  wait_until 15 test -e "$(snapshot)"
  assert_contains "$(snapshot_panes)" "$a"
}

@test "the README's Antigravity hook does nothing outside tmux, and still replies" {
  saved_pane
  run sh -c "$(readme_hook 2)"
  [ "$status" -eq 0 ]
  [ "$output" = "{}" ]
  [ ! -e "$(snapshot)" ]
}

@test "the README's Antigravity hook honours the opt-out marker, and still replies" {
  saved_pane
  touch "$HOME/.claude/no-tmux-agent-panes"
  TMUX=/test/socket,1,0 run sh -c "$(readme_hook 2)"
  [ "$status" -eq 0 ]
  [ "$output" = "{}" ]
  [ ! -e "$(snapshot)" ]
}
