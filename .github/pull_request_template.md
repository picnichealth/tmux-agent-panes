<!-- What this changes and why. Link the issue it fixes, if there is one. -->

### Checklist

From [CONTRIBUTING.md](https://github.com/picnichealth/tmux-agent-panes/blob/main/CONTRIBUTING.md#before-you-open-a-pull-request). Remove the lines that don't apply.

- [ ] I ran the test suite, and added a test for what I changed.
- [ ] I tried the change by hand in a throwaway tmux server, with `TMUX_AGENT_PANES_SOCKET` and `TMUX_AGENT_PANES_DIR` set, not against my own.
- [ ] shellcheck 0.11.0 passes, with the command in CONTRIBUTING.md.
- [ ] The scripts still work under bash 3.2.
- [ ] The change works on both Linux and macOS, or the pull request says which one I couldn't try.
- [ ] A change to what a snapshot holds follows CONTRIBUTING.md's rules for `SNAPSHOT_VERSION`.
- [ ] A change to the Claude Code plugin passes `claude plugin validate .`.
- [ ] A change a user would notice has a line under "Unreleased" in [CHANGELOG.md](https://github.com/picnichealth/tmux-agent-panes/blob/main/CHANGELOG.md).
- [ ] I read every line, and the pull request says if an AI assistant helped.
