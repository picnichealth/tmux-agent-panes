# shellcheck shell=bash
# tmux-agent-panes: the Antigravity kind. bin/tmux-agent-panes sources this
# file.

agy_home() { printf '%s\n' "$HOME/.gemini/antigravity-cli"; }

# The id of each conversation whose lock process $1 holds open, one on each
# line, and each id once however many descriptors hold its lock. Matched by the
# end of the path, because the home directory can reach an open file's path
# through a symlink.
agy_conversations_for_pid() {
  local path base
  while IFS= read -r path; do
    case "$path" in */antigravity-cli/presence/*.lock) ;; *) continue ;; esac
    base="$(basename "$path" .lock)"
    if [[ "$base" =~ ^$UUID_RE$ ]]; then printf '%s\n' "$base"; fi
  done < <(open_paths_of "$1") | sort -u
  return 0
}

# Of the conversations given, print the ones that are not a sub-agent's. The
# summaries database records a sub-agent's conversation with its parent's id.
# A conversation it doesn't list, or a database that can't be read, leaves the
# conversation in.
agy_top_level_conversations() {
  "$PY_BIN" -I "$PY_DIR/agy_top_level_conversations.py" "$(agy_home)/conversation_summaries.db" "$@"
}

# The title the summaries database has for conversation $1, or nothing. It
# becomes the pane's name, because agy leaves the pane's title alone, and list
# would otherwise show the same host name for every agy pane.
agy_conversation_title() {
  "$PY_BIN" -I "$PY_DIR/agy_conversation_title.py" "$(agy_home)/conversation_summaries.db" "$1" 2>/dev/null || true
}

# The conversation is the one whose lock the process holds. A process that
# holds more than one is running sub-agents, and its own conversation is the
# one that has no parent. When that leaves more than one, the lookup fails and
# the pane is recorded with no id, because resuming the wrong conversation is
# worse than a fresh agy.
#
# A process with no lock has no conversation yet. That is a known state and no
# failure, so it prints an empty id and succeeds. The id in a restored pane's
# command line, `agy --conversation <id>`, is not used here: it goes stale
# once the pane runs `/new`, and a resumed agy holds its lock from the start.
agent_antigravity_session_for_pid() {
  local ids us=$'\x1f'
  ids="$(agy_conversations_for_pid "$1")"
  if [ -z "$ids" ]; then
    printf '%s\n' "$us$us$us$us"
    return 0
  fi
  # shellcheck disable=SC2086
  [ "$(printf '%s\n' "$ids" | wc -l)" -eq 1 ] || ids="$(agy_top_level_conversations $ids)"
  { [ -n "$ids" ] && [ "$(printf '%s\n' "$ids" | wc -l)" -eq 1 ]; } || return 1
  printf '%s\n' "$ids$us$(agy_conversation_title "$ids")$us$us$us"
}

# Every conversation the process holds a lock for is running, a sub-agent's
# included. With no lock, the id in the command line counts: a stale one can
# only stop a resume, which is the safe direction.
agent_antigravity_live_sessions() {
  local ids
  ids="$(agy_conversations_for_pid "$1")"
  if [ -n "$ids" ]; then
    printf '%s\n' "$ids"
  else
    uuid_from_pid "$1" --conversation
  fi
}

# The summaries database records each conversation's workspace, as a list of
# file:// URIs. The first one is where agy was started.
agent_antigravity_launch_cwd() {
  local db
  db="$(agy_home)/conversation_summaries.db"
  [ -f "$db" ] || return 1
  "$PY_BIN" -I "$PY_DIR/agent_antigravity_launch_cwd.py" "$db" "$1" 2>/dev/null
}

# A conversation's file holds one step for each message. `/new` makes the file
# before the first prompt, so the file alone doesn't show a prompt. A file
# whose steps can't be counted counts as prompted, so a change to Antigravity's
# internals doesn't make every pane look fresh.
agent_antigravity_has_activity() {
  local file
  file="$(agy_home)/conversations/$1.db"
  [ -f "$file" ] || return 1
  "$PY_BIN" -I "$PY_DIR/agent_antigravity_has_activity.py" "$file" 2>/dev/null
}

agent_antigravity_unresolved_note() {
  echo "has no conversation yet, or none that can be told from its sub-agents' — restore will open a fresh agy"
}

# True when the file of Antigravity conversation $1 exists. `agy --conversation
# <id>` opens a conversation by its file.
agy_conversation_exists() { [ -f "$(agy_home)/conversations/$1.db" ]; }

agent_antigravity_plan_launch() {
  plan_launch_by_id "$2" "$3" agy agy --conversation "agy conversation" "conversation file" agy_conversation_exists
}
