# Contributing

Issues and pull requests are welcome. For a larger change, open an issue first, so we can agree on the approach before you write it.

Everyone taking part is expected to follow the [code of conduct](CODE_OF_CONDUCT.md).

Contributions are licensed under the repository's [MIT license](LICENSE).

## Before you open a pull request

- **Run the test suite, and add a test for what you change.** The README's [Testing](README.md#testing) section says how to run it.
- **To run the suite on another tmux,** set `TMUX_VERSION` for [`test/run-in-docker`](test/run-in-docker), as in `TMUX_VERSION=3.8 test/run-in-docker`. The container then builds that tmux from its release on GitHub, and the build fails unless the release's tarball matches the SHA-256 digest that [`test/Dockerfile`](test/Dockerfile) holds for it. It holds digests for 3.6b, 3.7 and 3.8. To add a version, add its digest there, as GitHub's release API reports it: `gh api repos/tmux/tmux/releases/tags/<version> --jq '.assets[].digest'`. CI runs the suite on tmux 3.8 this way.
- **Add a line under "Unreleased" in [`CHANGELOG.md`](CHANGELOG.md) for a change a user would notice,** such as a new command, a changed message or exit status, or a fix. Say what changes for someone who upgrades, not how the code changed.
- **Try a change by hand in a throwaway tmux server, never against your own:** set `TMUX_AGENT_PANES_SOCKET` to a server name of your own choosing and `TMUX_AGENT_PANES_DIR` to an empty directory, so the tool can't reach your real server or snapshots. To try the timer, also point `HOME` at an empty directory and unset `XDG_STATE_HOME`: its pidfile and log live under `${XDG_STATE_HOME:-$HOME/.local/state}`, and its opt-out marker under `$HOME`, so without that `tmux-agent-panes-daemon` acts on your real timer. If you start a real `claude` in the throwaway server with the plugin installed, also set `TMUX_AGENT_PANES_NO_TIMER=1` in the environment you start that server from, so the plugin's hook leaves your timer alone. Without it, the hook starts a timer that watches the throwaway server when yours isn't running, and replaces yours with one when yours runs an older version.
- **Run shellcheck** the way the workflow does, with ShellCheck 0.11.0, the version the workflow pins: `shellcheck -e SC2016 bin/tmux-agent-panes lib/tmux-agent-panes/*.sh bin/tmux-agent-panes-daemon scripts/session-start test/helpers.bash test/setup_suite.bash test/stubs/claude test/stubs/codex test/stubs/grok test/stubs/agy test/run-in-docker test/manual-check .github/scripts/changelog-section`.
- **Keep the scripts working under bash 3.2,** the version macOS ships. That rules out `mapfile`, and an array expanded under `set -u` needs a guard for the empty case. In a test, bash 3.2 doesn't stop at a failing `[[ ]]` before the test's last line, and no bash stops at a failing command with `!` in front of it. So write `[[ … ]] || return 1` or `[ ]`, and `run ! …`. A test in [`test/cli.bats`](test/cli.bats) checks for both.
- **Changing what a snapshot holds:** adding an optional field needs no version change, because every reader looks a field up with a default. Renaming or removing a field, or changing what one means, bumps `SNAPSHOT_VERSION` in [`bin/tmux-agent-panes`](bin/tmux-agent-panes), and the same pull request teaches every reader the previous version. So does a new field that an older copy must not ignore, and `save` then writes the new version only for a snapshot that holds the field. The comment above the code that writes the snapshot, in `cmd_save` in [`lib/tmux-agent-panes/save.sh`](lib/tmux-agent-panes/save.sh), has the full rules.
- **Keep Linux and macOS both working.** Code that reads `/proc` goes behind the existing shims, which have a branch for each platform.
- **To try a change to the Claude Code plugin,** start Claude Code with `claude --plugin-dir .` from your clone. It loads the plugin from the clone for that session only, without installing it. Start it outside tmux, or with the opt-out marker `~/.claude/no-tmux-agent-panes` present: inside tmux, the clone's hook saves your own tmux server to your own snapshots, and replaces your running timer with one from the clone when your timer runs an older version. `claude plugin validate .` checks the manifests and [`hooks/hooks.json`](hooks/hooks.json). With `--strict` it exits 1, because it also counts the expected warning that [`CLAUDE.md`](CLAUDE.md) at the plugin root isn't loaded as project context. That file is there for contributors' agents.

## How the code is laid out

- **[`bin/tmux-agent-panes`](bin/tmux-agent-panes) is the command.** It holds the usage text, `VERSION`, `SNAPSHOT_VERSION` and the dispatch to each subcommand. `VERSION` stays in this file, because the timer reads it from the copy beside its own script, and the release workflow checks it.
- **The rest of the bash is in [`lib/tmux-agent-panes/`](lib/tmux-agent-panes), one file for each area,** such as `save.sh`, `restore.sh` and `doctor.sh`. `bin/tmux-agent-panes` finds its own real location, following a symlink to it, and sources these files from the `lib/` directory beside its `bin/` directory. So an install has to keep `lib/` beside `bin/`.
- **Sourcing `bin/tmux-agent-panes` defines every function and runs no subcommand,** which is how a test calls one function directly. Sourcing a file under `lib/` defines its functions and sets its settings. `common.sh` also checks for `python3` and finds the interpreter, so it is sourced first.
- **Python that takes more than one line is in [`lib/tmux-agent-panes/py/`](lib/tmux-agent-panes/py),** in a file named after the bash function that runs it. The function runs it as `"$PY_BIN" -I "$PY_DIR/<file>.py"`. `-I` keeps Python from loading a module from the current directory, and a test checks that every call has it. Under `-I`, Python also leaves the file's own directory off its module path, so each file imports only from the standard library. A one-line Python call stays inline.
- **[`lib/tmux-agent-panes/run-limited.sh`](lib/tmux-agent-panes/run-limited.sh) is also used by the timer and by the plugin's hook,** which are scripts of their own. So it depends on no other file under `lib/`. It defines `run_limited`, which the tool and the test suite use in place of GNU `timeout` to limit how long a command runs.
- **ShellCheck checks each file under `lib/` on its own.** It can't see that a variable set in one file is read in another, so the files that set such variables turn off its SC2034 check, which reports unused variables.

## Adding an agent

[`lib/tmux-agent-panes/kinds.sh`](lib/tmux-agent-panes/kinds.sh) keeps how a pane's session is identified, and how its launch line is built, in one place: the section headed "agent kinds", with the table of kinds and the Claude and Codex kinds. The Grok and Antigravity kinds each have a file of their own, [`grok.sh`](lib/tmux-agent-panes/grok.sh) and [`antigravity.sh`](lib/tmux-agent-panes/antigravity.sh). `save`, `restore` and the check for running sessions ask a pane's kind through the functions there. To add an agent:

- **Add the kind.** Add its `<kind>:<process name>` entry to `AGENT_KINDS`, and its `agent_<kind>_…` functions in a file of its own under `lib/tmux-agent-panes/`, which `bin/tmux-agent-panes` sources with the others. The comment above the table says what each function answers.
- **Teach `doctor` the kind.** `doctor` has its own checks for each CLI, such as whether its save hook is installed and whether each live session is in a snapshot.
- **Add a stand-in and tests.** A stub under [`test/stubs/`](test/stubs) plays the CLI, as [`test/stubs/claude`](test/stubs/claude) and [`test/stubs/codex`](test/stubs/codex) do. Add the stub to the shellcheck command above and to [`.github/workflows/shellcheck.yml`](.github/workflows/shellcheck.yml).
- **Teach the test helpers the kind.** `isolate` in [`test/helpers.bash`](test/helpers.bash) unsets a shell function named after the CLI, makes the copy of bash named after it that the stub runs as, and checks that the CLI's name resolves to the stub.
- **List what the kind depends on.** A kind reads the CLI's own files, which are not a public contract. Add them to the list under [Testing](README.md#testing) in the README, so a release of the CLI that changes one is easy to trace.

## Releasing

Releases are cut by maintainers, from `main`:

1. In a pull request, set `VERSION` near the top of [`bin/tmux-agent-panes`](bin/tmux-agent-panes), `version` in [`.claude-plugin/plugin.json`](.claude-plugin/plugin.json) and `version` in [`package.json`](package.json) to the new version, following [semantic versioning](https://semver.org), and set `ref` in [`.claude-plugin/marketplace.json`](.claude-plugin/marketplace.json) and the tag in the README's `git clone --branch` line to the new tag, such as `v0.2.0`. Set `version` in the README's `doctor --json` example to the new version too. A test fails while the six differ. In [`CHANGELOG.md`](CHANGELOG.md), rename the "Unreleased" heading to the new version and the date, such as `## 0.2.0 (2026-11-17)`, and start an empty "Unreleased" section above it. A test fails while `VERSION` has no section there. Merge it.
2. Tag the release pull request's merge commit, by its SHA, and push the tag right away. Tagging `origin/main` instead would tag whatever merged after it too. Claude Code reads the marketplace from `main` and installs the plugin from the tag it names, so until the tag exists, installing or updating the plugin fails. `-s` signs the tag, so use `-a` instead if you don't sign.

   ```bash
   git fetch origin
   sha="$(gh pr view <release PR number> --json mergeCommit --jq .mergeCommit.oid)"
   git tag -s v0.2.0 -m v0.2.0 "$sha"
   git push origin v0.2.0
   ```

3. The release workflow checks that `tmux-agent-panes --version`, the plugin manifest and `package.json` report the tag's version, that the marketplace installs the plugin from the tag unless the tag is a pre-release, that `CHANGELOG.md` has a section for the version, and that the commit is on `main`. It then runs the test suite and shellcheck, and publishes a GitHub release. The release's notes start with the version's section of `CHANGELOG.md`, which [`.github/scripts/changelog-section`](.github/scripts/changelog-section) prints, followed by notes generated from the merged pull requests. The release also has a `.tar.gz` archive, the archive's SHA-256 checksum, and a provenance attestation for the archive, which `gh attestation verify` checks.
4. After the GitHub release, the workflow's `npm` job publishes the package to npm as `@picnicai/tmux-agent-panes`, with a provenance statement from npm. It skips a version that is already on npm, so a re-run doesn't fail, and it skips a pre-release.

**The npm package is published through npm's [trusted publishing](https://docs.npmjs.com/trusted-publishers),** so the repository holds no npm token. The trusted publisher is set on the package's settings page on npmjs.com: GitHub Actions, the repository `picnichealth/tmux-agent-panes`, and the workflow file `release.yml`. npm expires a new trusted publisher that no publish uses within 2 days, and an expired one has to be deleted and created again. So create it shortly before pushing the tag of the first release the workflow should publish. If the workflow's file name changes, change the trusted publisher too, or the `npm` job fails to publish. `repository.url` in `package.json` has to name this repository, because npm checks it against the workflow's repository.

A tag with a hyphen, such as `v0.2.0-rc.1`, is published as a pre-release. For a pre-release, leave `ref` in [`.claude-plugin/marketplace.json`](.claude-plugin/marketplace.json) and the README's clone tag at the last full release, because every installed plugin follows that `ref`. The README's `doctor --json` example follows `VERSION`, so it shows the pre-release's version. A pre-release with no section of its own in `CHANGELOG.md` gets the "Unreleased" section as its notes. A pre-release isn't published to npm. It can be tried from a clone. If the workflow refuses a tag, delete it on GitHub with `git push origin :refs/tags/v0.2.0` and locally with `git tag -d v0.2.0`, fix the cause, and tag again.

## AI-assisted contributions

Changes written with an AI assistant are welcome, on the same terms as any other change: you have read every line, you understand what it does, and you have tested it. Say in the pull request that an assistant helped, for example with a `Co-authored-by:` trailer.

## Security problems

Report them privately, as [SECURITY.md](SECURITY.md) describes, not in an issue or a pull request.
