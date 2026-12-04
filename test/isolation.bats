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

  [[ "$PWD" == "$BATS_TEST_TMPDIR"/* ]] || return 1
  [ "$PWD" != "$checkout" ]
  [ -z "$(type -P tmux-agent-panes)" ]
  run tap doctor
  assert_contains "$output" "tmux-agent-panes doctor"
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
  # a process of theirs. This value names no process, so nothing is killed if
  # isolate keeps it.
  export STANDIN=not-a-pid

  isolate

  [ -z "${STANDIN:-}" ]
}

@test "isolate clears a CLAUDE_DIR exported in the developer's shell" {
  # The fixture helpers write transcripts and registry entries under
  # CLAUDE_DIR when it is set, so one the developer exported would name a
  # config directory of theirs.
  export CLAUDE_DIR="$BATS_TEST_TMPDIR/developer-claude"

  isolate

  [ -z "${CLAUDE_DIR:-}" ]
}

@test "isolate keeps the bash that was first on PATH first" {
  # CI picks the bash a run uses by putting it first on PATH, so the scripts'
  # `#!/usr/bin/env bash` has to keep finding it.
  mkdir -p "$BATS_TEST_TMPDIR/chosen-bash"
  ln -s "$(command -v bash)" "$BATS_TEST_TMPDIR/chosen-bash/bash"
  PATH="$BATS_TEST_TMPDIR/chosen-bash:$PATH"

  isolate

  [ "$(readlink "$(command -v bash)")" = "$BATS_TEST_TMPDIR/chosen-bash/bash" ]
}

@test "isolate hides another copy of the tool installed beside tmux" {
  # Homebrew's bin, or ~/.local/bin, can hold tmux and another copy of the
  # tool side by side. This directory stands in for one.
  beside="$BATS_TEST_TMPDIR/beside-tmux"
  mkdir -p "$beside"
  ln -s "$(type -P tmux)" "$beside/tmux"
  printf '#!/bin/sh\necho another copy\n' > "$beside/tmux-agent-panes"
  chmod +x "$beside/tmux-agent-panes"
  PATH="$beside:$PATH"

  isolate

  # A copy in a system directory stays visible, so this checks only that the
  # one beside tmux is hidden.
  [ "$(type -P tmux-agent-panes)" != "$beside/tmux-agent-panes" ]
  run tap doctor
  assert_contains "$output" "tmux-agent-panes doctor"
  refute_contains "$output" "$beside"
  # The tests still run the tmux that was found there.
  [ "$(readlink "$(type -P tmux)")" = "$beside/tmux" ]
  tmux -V
}

@test "isolate clears git's variables, so a test's git init can't reach the developer's repository" {
  # A repository with a linked worktree. git exports GIT_DIR, naming the
  # worktree's git directory, to a hook it runs there, such as a pre-push hook
  # that runs this suite. A git init with it set re-initializes that repository
  # rather than making a new one, and writes core.bare = true into the main
  # checkout's config.
  main="$BATS_TEST_TMPDIR/developer-repo"
  (
    for var in $(compgen -v | grep -E '^GIT_'); do unset "$var"; done
    export HOME="$BATS_TEST_TMPDIR/git-home" GIT_CONFIG_NOSYSTEM=1
    mkdir -p "$HOME"
    git init -q "$main"
    git -C "$main" -c user.name=test -c user.email=test@example.invalid -c commit.gpgsign=false \
      commit -q --allow-empty -m init
    git -C "$main" worktree add -q "$BATS_TEST_TMPDIR/developer-worktree" -b worktree
  )
  export GIT_DIR="$main/.git/worktrees/developer-worktree"

  isolate

  [ -z "$(compgen -v | grep -E '^GIT_' || true)" ]
  make_checkout
  [ -d "$CHECKOUT/.git" ]
  [ "$(git --git-dir="$main/.git" config core.bare)" = false ]
}
