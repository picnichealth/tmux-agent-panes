#!/usr/bin/env bats
# isolate itself, in test/helpers.bash. These tests call it from the test body,
# after setting up what a developer's own environment can hold.

load helpers

setup() { :; }
teardown() { cleanup; }

@test "isolate leaves the directory bats ran from and the developer's PATH behind" {
  # A checkout that enables this plugin for itself, and another copy of the
  # tool on PATH. doctor reads both when they reach it.
  checkout="$BATS_TEST_TMPDIR/developer-checkout"
  mkdir -p "$checkout/.claude" "$BATS_TEST_TMPDIR/developer-bin"
  printf '{"enabledPlugins": {"tmux-agent-panes@picnicai": true}}\n' > "$checkout/.claude/settings.local.json"
  printf '#!/bin/sh\necho another copy\n' > "$BATS_TEST_TMPDIR/developer-bin/tmux-agent-panes"
  chmod +x "$BATS_TEST_TMPDIR/developer-bin/tmux-agent-panes"
  cd "$checkout"
  PATH="$BATS_TEST_TMPDIR/developer-bin:$PATH"

  isolate

  [[ "$PWD" == "$BATS_TEST_TMPDIR"/* ]]
  [ "$PWD" != "$checkout" ]
  [ -z "$(type -P tmux-agent-panes)" ]
  run tap doctor
  refute_contains "$output" "Claude Code plugin"
  refute_contains "$output" "PATH resolves tmux-agent-panes"
}

@test "cleanup leaves a TMUX_TMPDIR alone when isolate hasn't run" {
  # A fixture that fails before isolate leaves the developer's own settings in
  # place, which teardown's cleanup then sees. These stand in for them.
  export HOME="$BATS_TEST_TMPDIR/developer-home" XDG_STATE_HOME="$BATS_TEST_TMPDIR/developer-home/.local/state"
  export TMUX_TMPDIR="$BATS_TEST_TMPDIR/developer-tmux"
  mkdir -p "$TMUX_TMPDIR" "$HOME"

  cleanup

  [ -d "$TMUX_TMPDIR" ]
}

@test "isolate clears a STANDIN exported in the developer's shell" {
  # cleanup kills the pid in STANDIN, so one the developer exported would name
  # a process of theirs. This sleep stands in for it.
  sleep 60 3>&- &
  sleeper=$!
  export STANDIN="$sleeper"

  isolate
  cleanup

  killed=0
  kill -0 "$sleeper" 2>/dev/null || killed=1
  kill "$sleeper" 2>/dev/null || true
  [ "$killed" -eq 0 ]
}

@test "isolate keeps the bash that was first on PATH first" {
  # CI picks the bash a run uses by putting it first on PATH, so the scripts'
  # `#!/usr/bin/env bash` has to keep finding it.
  mkdir -p "$BATS_TEST_TMPDIR/chosen-bash"
  ln -s "$(command -v bash)" "$BATS_TEST_TMPDIR/chosen-bash/bash"
  PATH="$BATS_TEST_TMPDIR/chosen-bash:$PATH"

  isolate

  [ "$(command -v bash)" = "$BATS_TEST_TMPDIR/chosen-bash/bash" ]
}
