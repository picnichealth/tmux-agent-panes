#!/usr/bin/env bats
# The tool's command line itself, apart from what any subcommand does.

load helpers

setup() { isolate; }
teardown() { cleanup; }

# The release workflow compares this output with the tag, so its shape is part
# of the release process.
@test "--version prints the tool's name and a semantic version" {
  run tap --version
  [ "$status" -eq 0 ]
  semver='^tmux-agent-panes [0-9]+\.[0-9]+\.[0-9]+(-[0-9A-Za-z.]+)?$'
  [[ "$output" =~ $semver ]]
}

@test "--help after a subcommand prints usage and doesn't run the subcommand" {
  run tap save --help
  [ "$status" -eq 0 ]
  assert_contains "$output" "snapshot the whole tmux state"
  [ ! -e "$HOME/.claude/tmux-snapshots/state.json" ]
}

@test "the timer prints usage for --help anywhere, and doesn't start" {
  for args in "--help" "-h" "start --help" "restart -h"; do
    # shellcheck disable=SC2086
    run "$DAEMON" $args
    [ "$status" -eq 0 ]
    assert_contains "$output" "start|stop|status|restart"
  done
  [ ! -e "$HOME/.local/state/tmux-agent-panes/daemon.pid" ]
}

@test "the timer still rejects an unknown subcommand" {
  run "$DAEMON" nonsense
  [ "$status" -eq 2 ]
  assert_contains "$output" "start|stop|status|restart"
}

@test "test/manual-check and test/run-in-docker print usage for --help" {
  run "$REPO/test/manual-check" --help
  [ "$status" -eq 0 ]
  assert_contains "$output" "Save and restore a window of real"
  run "$REPO/test/run-in-docker" --help
  [ "$status" -eq 0 ]
  assert_contains "$output" "Run the test suite inside a Linux container"
}

@test "--help prints the usage, not the design notes" {
  run tap --help
  [ "$status" -eq 0 ]
  assert_contains "$output" "tmux-agent-panes restore [opts]"
  assert_contains "$output" "--continue-busy"
  refute_contains "$output" "PORTABILITY"
  # The usage, the options, and the codes doctor --json reports, which grow
  # with the agent kinds.
  [ "${#lines[@]}" -lt 40 ]
}

# A json.py that records each run in HOME, then hands back the real module, so
# the tool works the same whether or not it ran. A cloned repository can hold
# one at its top level.
plant_json_py() {
  mkdir -p "$1"
  cat > "$1/json.py" <<'PY'
import os, sys
open(os.path.join(os.environ["HOME"], "json-py-ran." + str(os.getpid())), "w").write("ran\n")
from importlib import import_module
sys.path = [p for p in sys.path if p not in ("", os.getcwd())]
del sys.modules["json"]
real = import_module("json")
sys.modules["json"] = real
globals().update(real.__dict__)
PY
}
json_py_runs() { find "$HOME" -maxdepth 1 -name 'json-py-ran.*' | wc -l | tr -d ' '; }

@test "a json.py in the directory the tool runs in isn't imported" {
  start_server
  a="$(new_uuid)"; write_transcript "$a" "$HOME"
  claude_window one "$a"
  plant_json_py "$BATS_TEST_TMPDIR/cloned"
  # Only the tool's own Python runs from here on. The panes run in HOME.
  cd "$BATS_TEST_TMPDIR/cloned"
  run tap save
  [ "$status" -eq 0 ]
  run tap list
  [ "$status" -eq 0 ]
  run tap doctor
  tx kill-server
  run tap restore
  [ "$status" -eq 0 ]
  [ "$(json_py_runs)" -eq 0 ]
}

# A static check, because the timer's own Python imports only modules that
# load before the current directory is searched, so no planted file shows that
# a call there lacks -I.
@test "every Python call in the scripts runs in isolated mode" {
  run grep -nE '("\$PY_BIN"|python3)[[:space:]]+-([^I]|$)' "$TOOL" "$DAEMON" "$REPO/scripts/session-start"
  [ "$status" -eq 1 ]
  [ -z "$output" ]
}
