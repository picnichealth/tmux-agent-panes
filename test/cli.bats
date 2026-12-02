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
