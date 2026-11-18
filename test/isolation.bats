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

@test "isolate keeps the bash that was first on PATH first" {
  # CI picks the bash a run uses by putting it first on PATH, so the scripts'
  # `#!/usr/bin/env bash` has to keep finding it.
  mkdir -p "$BATS_TEST_TMPDIR/chosen-bash"
  ln -s "$(command -v bash)" "$BATS_TEST_TMPDIR/chosen-bash/bash"
  PATH="$BATS_TEST_TMPDIR/chosen-bash:$PATH"

  isolate

  [ "$(command -v bash)" = "$BATS_TEST_TMPDIR/chosen-bash/bash" ]
}
