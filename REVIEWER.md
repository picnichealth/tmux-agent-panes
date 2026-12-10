# Review Bot guidance: tmux-agent-panes

These rules apply to every pull request in this repository.

## Private information

This repository is meant to be public, and PicnicAI maintains it alongside private systems. Treat anything that exposes private information as a blocking finding, on every surface a pull request publishes: code, comments, tests, fixtures, documentation, commit messages, the pull request's title and description, and review comments. Commit messages and pull request text stay readable after the code merges, so review them as carefully as the diff.

Flag these:

- **Private code and systems:** the name or path of a private repository, internal service, hostname, cluster, or development environment.
- **Private work tracking:** a ticket ID, or a link to an issue tracker, chat, internal document, or dashboard.
- **People:** a work email address, or a person's name outside a commit's authorship. New commits use GitHub `noreply` addresses. The older commits listed as accepted below are the exceptions.
- **Customers and the business:** anything about patients, studies, sponsors, customers, or unreleased plans.
- **Credentials:** tokens, keys, private notification topics, or anything that grants access.
- **Real local data:** a real session ID, transcript, pane title, or snapshot in a fixture or an example. Use invented values.

These are public, so don't flag them: the `picnichealth` GitHub organization and this repository's URLs, the copyright line in `LICENSE`, the contact in `CODE_OF_CONDUCT.md`, the Maintenance section of the README, and this repository's automated review comments, with their hidden markers and the labels the review adds.

The maintainers have accepted these, so don't flag them either:

- **The maintainer's work address:** in the author field of commits GitHub created when merging, before 2026-11-18.
- **A contributor's former work address:** as the author and committer of four commits that force-pushes replaced on 2026-11-25. They were early pushes of the branches of [#17](https://github.com/picnichealth/tmux-agent-panes/pull/17) to [#20](https://github.com/picnichealth/tmux-agent-panes/pull/20), and those branches' Actions runs refer to them.
- **The same contributor's personal address:** in the author field of the squash commits GitHub created when merging [#17](https://github.com/picnichealth/tmux-agent-panes/pull/17) to [#20](https://github.com/picnichealth/tmux-agent-panes/pull/20). It is the address on the contributor's public GitHub profile.
- **The replaced commits on the first pull request's branch:** the commits that force-pushes replaced on the branch of [#1](https://github.com/picnichealth/tmux-agent-panes/pull/1) name an internal tool and the development environment. The maintainers reviewed them.
- **Review comments:** the "Ben/Claude:" prefix on disposition lines in this repository's review comments, with the question codes beside it.
- **The attribution in `AGENTS.md`:** it names the maintainer's GitHub account and his public writing guide, and mentions PicnicAI's internal style guide without linking to it.

These are not private on their own, so don't flag them: generic file paths, such as a home directory or the layout of a checkout; the names of tools; and links to third-party services that only their owner can open, such as an agent-session link. A path, name, or link is still private when it shows something in the list above, such as an internal hostname, a private repository, or a work email.

Commits that force-pushes replaced before this repository was published stay reachable on GitHub. The maintainers reviewed their contents and judged them not sensitive, so don't flag them.

When you report one of these, give the file and line and describe the kind of information. Don't repeat the private text, because the review comment is published too. Don't add private examples to this file for the same reason.

## Real tmux servers

- The tool can be pointed at a test server, and a call that misses that setting reaches the developer's real server. Flag any tmux call in `bin/tmux-agent-panes` or `lib/tmux-agent-panes/` that doesn't go through `tmux_cmd`, and any function named `tmux`, which would shadow the override a caller set. Three calls are expected: the `exec` that attaches after a restore spells out `tmux_cmd`'s flags, because a function can't be `exec`'d; the timer in `bin/tmux-agent-panes-daemon` selects the socket the same way in `tmux_server_visible`; and `doctor`'s `timer_watches_another_server` lists the panes of the server the timer recorded, read-only, and only while `TMUX_AGENT_PANES_SOCKET` is unset.
- Flag a test or script that could reach a real tmux server, real snapshots, or a running timer. Tests isolate themselves first, and a check on real sessions runs on a tmux server and snapshot directory of its own. Two exceptions are expected:
  - `test/setup_suite.bash` lists the sessions on the server a bare `tmux` reaches, before and after the run, to catch a test that escaped its isolation. It only reads, and prints no session names.
  - In `test/manual-check`, the real Codex CLI runs its hooks in its shared server, outside the check's settings, so an installed Codex save hook can save the real tmux server to the real snapshots, as any Codex session does. The README says so.

## Identifying sessions

- Restoring the wrong conversation is worse than opening a fresh one. Flag any lookup that guesses when more than one session could match. It should record no id and warn.
- A session must not be resumed twice. A change to how panes are identified has to reach all of `save`, `restore`'s check for sessions already running, and `doctor`.
- The tool reads Claude Code and Codex internals that aren't a public contract. When a change depends on a new one, check that it fails toward no id, and that the README's list of what the suite doesn't cover names it.

## Portability

- Scripts run under bash 3.2, which macOS ships. Flag `mapfile`, and an array expanded under `set -u` with no guard for the empty case.
- Flag code that works on only one of Linux and macOS. `/proc` reads go behind the existing shims, and `ps`, `sed`, `find`, and `stat` differ between the two.

## Scripts

- Every runnable script prints usage and exits on `-h` or `--help` before it does anything, wherever the flag appears among its arguments. The stand-ins in `test/stubs/` are exempt, because only the test suite runs them.
- A new script belongs in the shellcheck workflow, and in the command in `CONTRIBUTING.md`, which has to match it.

## Commits and pull requests

- Flag a session link, a session-ID trailer, or other agent metadata in a commit message, or in the pull request's title or description. `AGENTS.md` allows only a `Co-Authored-By:` trailer. The Private information section's exception for agent-session links is about privacy only, so it doesn't apply here. A plain sentence saying that an assistant helped, which `CONTRIBUTING.md` asks for, isn't agent metadata.

## Documentation

- Flag documentation the change made false.
- The README says what the tool does and how to run it. Reasoning for one function belongs in a comment at that code. Flag incident history and ticket or pull request numbers in either place.
