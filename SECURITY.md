# Security

Please don't report a security problem in a public issue. Report it privately instead: on this repository's **Security** tab, choose **Report a vulnerability**. Only the maintainers can see the report.

Snapshots record session ids, working directories and conversation titles, and are written with mode 0600. Reports we especially want include a way to read or change another user's snapshot, or a way to make `restore` run something other than the agent that was saved.

As the README's Maintenance section says, there is no promised response time.
