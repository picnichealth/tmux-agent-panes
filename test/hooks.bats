#!/usr/bin/env bats
# The save-hook commands that README.md tells people to install.

load helpers

setup() { isolate; start_server; }
teardown() { cleanup; }

# The Nth hook command in README.md, pointed at this checkout.
readme_hook() {
  python3 - "$REPO/README.md" "$1" "$REPO" <<'PY'
import json, re, sys
readme, n, repo = sys.argv[1], int(sys.argv[2]), sys.argv[3]
blocks = re.findall(r"```json\n(.*?)```", open(readme).read(), re.S)
cmds = [h["command"] for b in blocks for e in json.loads(b)["hooks"]["SessionStart"] for h in e["hooks"]]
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
  touch "$HOME/.claude/no-tmux-claude-panes"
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
