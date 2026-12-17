#!/usr/bin/env bats
# The npm package, @picnicai/tmux-agent-panes: what `npm pack` puts in it, and
# that the commands it installs run through the links npm makes for them.

load helpers

setup() {
  # isolate cuts PATH down to the system directories, and npm and node often
  # live elsewhere, as under nvm or Homebrew. So both are found first. Only
  # the npm calls below get node's directory on PATH, so that the tool itself
  # runs with the test's PATH, where no other copy of it can be found.
  NPM="$(type -P npm 2>/dev/null || true)"
  NODE_DIR="$(dirname "$(type -P node 2>/dev/null || echo /none/node)")"
  isolate
  # npm reads its settings from npm_config_* variables, which `npm test` and
  # a developer's shell can set.
  local var
  for var in $(compgen -v | grep -iE '^npm_config_'); do unset "$var"; done
}

teardown() { cleanup; }

# npm with the test's HOME, kept off the network, and with nothing printed
# about audits, funding or a newer npm.
npm_offline() {
  PATH="$NODE_DIR:$PATH" "$NPM" --offline --no-audit --no-fund --no-update-notifier "$@"
}

@test "npm pack holds only bin/, lib/, package.json and the docs, and the installed commands run through npm's links" {
  [ -n "$NPM" ] || skip "no npm on PATH"
  pack="$BATS_TEST_TMPDIR/pack" prefix="$BATS_TEST_TMPDIR/prefix"
  mkdir -p "$pack"
  run npm_offline pack --pack-destination "$pack" "$REPO"
  [ "$status" -eq 0 ]
  version="$(sed -n 's/^VERSION="\(.*\)"$/\1/p' "$TOOL")"
  tarball="$pack/picnicai-tmux-agent-panes-$version.tgz"
  [ -f "$tarball" ]

  # The tarball's files, against the tracked files under bin/ and lib/ and the
  # four that npm adds or `files` names. A test, .github or .claude-plugin
  # would show up here, and so would a file left in lib/ that git doesn't track.
  tar -tzf "$tarball" | sed 's|^package/||' | sort > "$BATS_TEST_TMPDIR/packed"
  { git -C "$REPO" ls-files bin lib; printf '%s\n' package.json README.md LICENSE CHANGELOG.md; } |
    sort > "$BATS_TEST_TMPDIR/expected"
  run diff "$BATS_TEST_TMPDIR/expected" "$BATS_TEST_TMPDIR/packed"
  [ "$status" -eq 0 ]

  run npm_offline install -g --prefix "$prefix" "$tarball"
  [ "$status" -eq 0 ]
  [ -L "$prefix/bin/tmux-agent-panes" ]
  [ -L "$prefix/bin/tmux-agent-panes-daemon" ]

  # The link on PATH, followed to the files under lib/ in the installed package.
  run "$prefix/bin/tmux-agent-panes" --version
  [ "$status" -eq 0 ]
  [ "$output" = "tmux-agent-panes $version" ]

  # doctor exits non-zero here, because the test's HOME has no save hook. It
  # runs every check, so it reaches most files under lib/.
  run run_limited 60 "$prefix/bin/tmux-agent-panes" doctor
  assert_contains "$output" "running from: $prefix/bin/tmux-agent-panes"
  assert_contains "$output" "python3 present"
  refute_contains "$output" "can't find lib/tmux-agent-panes"
  run run_limited 60 "$prefix/bin/tmux-agent-panes" doctor --json
  [ "$(printf '%s\n' "$output" | python3 -c 'import json, sys; print(json.load(sys.stdin)["version"])')" = "$version" ]

  # The timer finds run-limited.sh through its own link, and the tool beside it.
  start_server
  run "$prefix/bin/tmux-agent-panes-daemon" start
  [ "$status" -eq 0 ]
  run "$prefix/bin/tmux-agent-panes-daemon" status
  assert_contains "$output" "Daemon is running"
  assert_contains "$output" "Tool:   $prefix/bin/tmux-agent-panes"
  run "$prefix/bin/tmux-agent-panes-daemon" stop
  [ "$status" -eq 0 ]
}
