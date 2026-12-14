# shellcheck shell=bash
# tmux-agent-panes: what a session's transcript says: whether it has a
# prompt, and where the session was launched. bin/tmux-agent-panes sources
# this file.

# True when session id $1 has a transcript on this machine.
#
# `restore` needs this because `claude --resume <id>` fails hard on an id with
# no transcript — the pane is left sitting at a shell showing "No conversation
# found with session ID: ...". A snapshot can hold a session that never
# persisted a transcript, and without this check its pane would come back empty
# instead of falling back to the picker the tool already has for panes with no id.
#
# Globs across project directories rather than deriving the single directory
# Claude would look in from the pane's cwd. That cwd-to-directory mapping is a
# Claude Code internal, and a snapshot records the session's OWN cwd anyway, so
# a transcript that exists at all is one that `--resume` will find.
session_has_transcript() {
  [ -n "$(compgen -G "$PROJECTS_DIR/*/$1.jsonl" 2>/dev/null | head -1 || true)" ]
}

# A session counts as "active" once its transcript exists and contains a user
# message. A fresh, never-prompted session has no transcript file, so this is
# the emptiness signal for the skip-save rule. grep -m1 exits at the first match, so large files are cheap.
session_has_activity() {
  local f
  f="$(compgen -G "$PROJECTS_DIR/*/$1.jsonl" 2>/dev/null | head -1 || true)"
  [ -n "$f" ] && grep -m1 -q '"type": *"user"' "$f"
}

# The codex twins of the two helpers above. A rollout on disk is what makes
# `codex resume <id>` work at all, and a rollout that has received a prompt
# carries a response_item line with "role": "user" — a never-prompted session
# has none, which is the same emptiness signal session_has_activity reads.
codex_session_has_transcript() {
  [ -n "$(codex_rollout_for_session "$1")" ]
}

codex_session_has_activity() {
  local f
  f="$(codex_rollout_for_session "$1")"
  [ -n "$f" ] && grep -m1 -q '"role": *"user"' "$f"
}

# Print the directory codex session $1 was LAUNCHED from, or nothing.
#
# Line 1 of a rollout is a session_meta record whose payload.cwd is where codex
# was started. Same exit-status contract as launch_cwd_for_session below — 1 no
# transcript, 2 transcript but no cwd, 3 unreadable — so cmd_save reports a
# codex pane and a claude one the same way.
codex_launch_cwd_for_session() {
  local f cwd
  f="$(codex_rollout_for_session "$1")"
  [ -n "$f" ] || return 1
  cwd="$(head -n 1 "$f" 2>/dev/null | "$PY_BIN" -I "$PY_DIR/codex_launch_cwd_for_session.py" 2>/dev/null)" || return 3
  [ -n "$cwd" ] || return 2
  printf '%s\n' "$cwd"
}

# Print the directory session $1 was LAUNCHED from, or nothing.
#
# The registry's cwd is where the session is NOW, which is not where it started:
# `EnterWorktree` moves a session into a worktree and chdirs the claude process
# itself, so the registry cwd, the process cwd, and the project directory the
# transcript lives in all follow it. Restoring a pane into the directory a
# session wandered to is wrong under either way of working with worktrees:
# someone who launches from the main checkout and enters a worktree per session
# gets a pane in the worktree, and a shell that refuses to start claude there
# leaves the pane at a prompt.
#
# The transcript's first entry carries the launch directory, because it is
# written before any move. That is also true for a session launched IN a
# worktree, which is why this is the one signal that serves both conventions:
# it records where claude was started and takes no view on where that should be.
#
# Reads a bounded head of the file rather than streaming it, because the first
# entry that carries a cwd is normally within the first few dozen lines.
#
# One case the rule does not reach: /clear mints a new session id mid-process
# and the registry tracks it, so a session cleared AFTER it moved gets a fresh
# transcript whose first entry already records the worktree. That pane is
# restored into the worktree. The registry's cwd would name the worktree too,
# and closing the gap would mean following /clear's session-id chain backwards,
# which nothing here records.
#
# Exit status distinguishes the empty answers, because they mean different
# things to the caller and two of them are something going wrong rather than
# nothing being there: 1 is "no transcript for this session", which is ordinary
# and expected; 2 is "there is a transcript but no cwd within the bound"; 3 is
# "the transcript could not be read at all". The caller reports 2 and 3 rather
# than quietly recording the session's current directory, so a cap that trips
# and a read that fails are never mistaken for a launch directory that matched.
launch_cwd_for_session() {
  local f cwd
  f="$(compgen -G "$PROJECTS_DIR/*/$1.jsonl" 2>/dev/null | head -1 || true)"
  [ -n "$f" ] || return 1
  # Reads every line `head` hands over rather than stopping at the first match.
  # Breaking early closes the pipe while `head` is still writing, and under
  # `set -o pipefail` the SIGPIPE that follows becomes the pipeline's status —
  # which would report a read failure on exactly the long transcripts the bound
  # exists for. The scan is over at most 200 lines either way.
  cwd="$(head -n 200 "$f" 2>/dev/null | "$PY_BIN" -I "$PY_DIR/launch_cwd_for_session.py" 2>/dev/null)" || return 3
  [ -n "$cwd" ] || return 2
  printf '%s\n' "$cwd"
}
