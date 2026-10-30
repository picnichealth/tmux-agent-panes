# Contributing

Issues and pull requests are welcome. For a larger change, open an issue first, so we can agree on the approach before you write it.

Everyone taking part is expected to follow the [code of conduct](CODE_OF_CONDUCT.md).

## Before you open a pull request

- **Run the test suite, and add a test for what you change.** Install [bats-core](https://github.com/bats-core/bats-core), then run `bats test/` from the repository root. Each test isolates itself from your own tmux server and files, as the README's Testing section describes, so it is safe to run on your machine. `test/run-in-docker` runs the suite in a Linux container instead.
- **Run shellcheck** the way the workflow does: `shellcheck -e SC2016 bin/tmux-agent-panes bin/tmux-agent-panes-daemon test/helpers.bash test/setup_suite.bash test/stubs/claude test/stubs/codex test/run-in-docker`.
- **Keep the scripts working under bash 3.2,** the version macOS ships. That rules out `mapfile`, and an array expanded under `set -u` needs a guard for the empty case.
- **Keep Linux and macOS both working.** Code that reads `/proc` goes behind the existing shims, which have a branch for each platform.

## AI-assisted contributions

Changes written with an AI assistant are welcome, on the same terms as any other change: you have read every line, you understand what it does, and you have tested it. Say in the pull request that an assistant helped, for example with a `Co-authored-by:` trailer.

## Security problems

Report them privately, as [SECURITY.md](SECURITY.md) describes, not in an issue or a pull request.
