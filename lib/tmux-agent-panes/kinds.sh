# shellcheck shell=bash
# tmux-agent-panes: the table of agent kinds, the functions they share, and
# the Claude and Codex kinds. bin/tmux-agent-panes sources this file.
#
# Functions in the other files read variables this file sets. ShellCheck
# checks each file on its own, so it would report them as unused.
# shellcheck disable=SC2034

# --- agent kinds ----------------------------------------------------------
# How a pane's session is identified and how its launch line is built differs
# between the agent CLIs, and that is here: a table of kinds, and a set of
# functions that each kind supplies under its own name. save, restore and the
# check for running sessions ask a pane's kind through those functions. bash
# 3.2 has no associative arrays, so the table is a list and the functions are
# found by name.
#
# Not everything about an agent is in the table. doctor has its own checks for
# each CLI's hooks and registry, and a Claude pane's config directory is also
# handled in restore_plan.
#
# AGENT_KINDS holds one "<kind>:<process name>" entry for each kind. The
# process name is what marks a pane as that kind's: see agent_pid_for_pane.
#
# Each kind defines these functions:
#
#   agent_<kind>_session_for_pid <pid> <pane title> <pane directory>
#       Which session the process holds. Prints
#       "session id<US>name<US>directory<US>status<US>config directory", with
#       an empty field for what the kind doesn't have. Returns 1, or prints an
#       empty session id, when nothing identifies a session. Returns 3 for a
#       pane that must never be snapshotted, and 4 for one whose session can't
#       be placed. save skips both.
#   agent_<kind>_live_sessions <pid> <pane title> <pane directory>
#       The id of each session the process is running, one on each line.
#       restore never resumes a session that is listed here.
#   agent_<kind>_launch_cwd <session id> <config directory>
#       Where the session was launched. The exit status follows
#       launch_cwd_for_session: 1 for no transcript, 2 for a transcript with
#       no directory, 3 for one that can't be read.
#   agent_<kind>_has_activity <session id> <config directory>
#       True when the session received a prompt. save skips a snapshot of
#       nothing but fresh sessions.
#   agent_<kind>_unresolved_note
#       What save warns about a pane with no session id and no name.
#   agent_<kind>_plan_launch <continue-busy> <shown name> <session id> <name>
#                            <title> <status> <config directory's position>
#       How restore brings the pane back. Sets LAUNCH to the line restore
#       types: the one that resumes the session, or the one that starts a
#       fresh agent when the session is gone. Sets LAUNCH_NOTE to "picker",
#       "continued", "attached" or nothing, which restore counts in its
#       summary. It runs in restore's own shell, because it claims the id.
#       Every argument but the first comes from the snapshot, which anyone
#       can edit. Put an id on LAUNCH only after usable_session_id, a name
#       only through quote_resume_arg and never one that starts with a dash,
#       and nothing else from the snapshot. Quote any other value on LAUNCH
#       with shell_quote, not printf %q.
#
# To add a kind, add its entry and its functions, a stub and tests under
# test/, and its internals to the list in README.md.
AGENT_KINDS="claude:claude codex:codex grok:grok antigravity:agy"
LAUNCH="" LAUNCH_NOTE=""

# True when $1 is a kind in the table.
is_agent_kind() {
  local entry
  for entry in $AGENT_KINDS; do
    [ "${entry%%:*}" != "$1" ] || return 0
  done
  return 1
}

# Print session id $1 when it is a UUID. Otherwise warn that pane $2 gets $3
# instead, and print nothing.
#
# The id is typed into a shell by send-keys, so it has to be a UUID and nothing
# else — a corrupt or hand-edited snapshot would otherwise put arbitrary text
# on a command line for the shell to interpret. Matched by bash, not grep,
# because grep matches a line at a time, so a value with a UUID on one of its
# lines would pass.
usable_session_id() {
  [ -n "$1" ] || return 0
  if [[ "$1" =~ ^$UUID_RE$ ]]; then
    printf '%s\n' "$1"
  else
    echo "  warn: pane '$2' has a session id that is not a UUID — $3" >&2
  fi
}

# plan_launch for a kind that resumes a session by its id and has no other way
# back to it: the resume line when the session's files are still there, and a
# fresh agent otherwise. $1 is the pane's name as restore prints it and $2 the
# saved id. $3 is the agent's name in the messages, $4 the command that starts
# it, $5 the words between the command and the id, $6 what the agent calls a
# session, $7 what it keeps one in, and $8 a function that is true when the
# files of session $2 exist.
plan_launch_by_id() {
  local shown="$1" id="$2" name="$3" command="$4" resume="$5" session="$6" files="$7" exists="$8"
  LAUNCH="" LAUNCH_NOTE=""
  id="$(usable_session_id "$id" "$shown" "starting a fresh $name")"
  if [ -n "$id" ] && ! "$exists" "$id"; then
    echo "  warn: pane '$shown' has no $files for $session $id — starting a fresh $name" >&2
    id=""
  fi
  if [ -n "$id" ] && ! claim_resume_id "$id"; then
    echo "  warn: pane '$shown' holds $session $id, which another pane is resuming — starting a fresh $name" >&2
    id=""
  fi
  if [ -n "$id" ]; then
    LAUNCH="$command $resume $(shell_quote "$id")"
  else
    LAUNCH="$command"
  fi
  return 0
}

# The Claude kind. The registry supplies the id, the name, the directory and
# the status, and the config directory is the one whose registry holds the
# entry. A pane with no registry entry is identified by the id in its command
# line. Not when the pane's config directory is unknown, which is
# claude_session_for_pid's status 5: that id would be resumed on the default
# directory, which can be the wrong account.
agent_claude_session_for_pid() {
  local info rc=0 id us=$'\x1f'
  info="$(claude_session_for_pid "$1")" || rc=$?
  case "$rc" in
    3) return 3 ;;
    5) return 1 ;;
  esac
  if [ -z "${info%%"$us"*}" ]; then
    id="$(uuid_from_pid "$1")"
    if [ -n "$id" ]; then
      [ -n "$info" ] || info="$us$us$us$us"
      info="$id$info"
      [ "$rc" -ne 1 ] || rc=0
    fi
  fi
  [ -z "$info" ] || printf '%s\n' "$info"
  return "$rc"
}

# The id in the command line counts here whatever save does with the pane: a
# pane that save skips, or records with no id, still runs its session, and
# restore must not resume it.
agent_claude_live_sessions() {
  local info id us=$'\x1f'
  info="$(claude_session_for_pid "$1" || true)"
  id="${info%%"$us"*}"
  [ -n "$id" ] || id="$(uuid_from_pid "$1")"
  [ -z "$id" ] || printf '%s\n' "$id"
}

agent_claude_launch_cwd() { in_claude_dir "$2" launch_cwd_for_session "$1"; }

agent_claude_has_activity() { in_claude_dir "$2" session_has_activity "$1"; }

agent_claude_unresolved_note() {
  echo "has no recoverable session id or name — restore will use its pane title as a /resume filter (or open fresh)"
}

agent_claude_plan_launch() {
  local continue_busy="$1" shown="$2" id="$3" sname="$4" title="$5" status="$6" cfg="$7"
  local cdir="" prefix="claude" job="" filter
  LAUNCH="" LAUNCH_NOTE=""
  id="$(usable_session_id "$id" "$shown" "resuming by name instead")"
  # A pane on a listed config directory. restore_plan gives the directory's
  # position in the list, and the directory and its launch command are
  # taken from the list here. So a snapshot, which anyone can edit, chooses
  # among the directories the user listed and supplies no text of its own.
  case "$cfg" in
    '' | *[!0-9]* | ??????*) ;;
    *)
      if [ "$cfg" -lt "${#EXTRA_DIRS[@]}" ]; then
        cdir="${EXTRA_DIRS[$cfg]}"
        prefix="${EXTRA_CMDS[$cfg]}"
        # `env` rather than an assignment in front of the command, because
        # bash, zsh and fish all run it the same way.
        [ -n "$prefix" ] || prefix="env CLAUDE_CONFIG_DIR=$(shell_quote "$cdir") claude"
      fi ;;
  esac
  [ -z "$id" ] || job="$(in_claude_dir "$cdir" live_bg_job_for_session "$id")"
  # A well-formed id with no transcript resumes into an error, not a session.
  if [ -n "$id" ] && [ -z "$job" ] && ! in_claude_dir "$cdir" session_has_transcript "$id"; then
    echo "  warn: pane '$shown' has no transcript for session $id — resuming by name instead" >&2
    id=""
  fi
  # Attaching twice is fine, because both panes are clients of the one
  # background process. Resuming twice would start two processes.
  if [ -n "$id" ] && [ -z "$job" ] && ! claim_resume_id "$id"; then
    echo "  warn: pane '$shown' holds session $id, which another pane is resuming — resuming by name instead" >&2
    id=""
  fi
  if [ -n "$job" ]; then
    # Still running in the background, as a /fork does: attach to it
    # rather than start a second process on the same transcript.
    LAUNCH="$prefix attach $job"
    LAUNCH_NOTE="attached"
  elif [ -n "$id" ]; then
    LAUNCH="$prefix --resume $(shell_quote "$id")"
    # Only an exact resume gets the prompt. A by-name resume opens the
    # picker, and a prompt there would go to whichever session you pick.
    if [ "$continue_busy" -eq 1 ] && [ "$status" = "busy" ]; then
      LAUNCH="$LAUNCH $(shell_quote "$CONTINUE_PROMPT")"
      LAUNCH_NOTE="continued"
    fi
  else
    # by-name resume opens the /resume picker pre-filtered to this name. A
    # title made only of decorations leaves nothing to filter on, and
    # `claude --resume ''` would open the picker unfiltered, so that pane
    # starts a fresh claude.
    filter="${sname:-}"
    [ -n "$filter" ] || [ -z "$title" ] || filter="$(title_for_resume "$title")"
    # claude reads a filter that starts with a dash as an option, and a
    # pane's title is set by whatever runs in it, so such a filter could
    # turn off permission checks. That pane starts a fresh claude instead.
    case "$filter" in -*)
      echo "  warn: pane '$shown' would be searched for by a name that starts with '-' — starting a fresh claude" >&2
      filter="" ;;
    esac
    if [ -n "$filter" ]; then
      LAUNCH="$prefix --resume $(quote_resume_arg "$filter")"
      LAUNCH_NOTE="picker"
    else
      LAUNCH="$prefix"
    fi
  fi
  return 0
}

# The Codex kind. Codex keeps no registry, so there is no name, current
# directory or status to read: codex_session_for_pid supplies the id, and the
# first line of the rollout the launch directory.
agent_codex_session_for_pid() {
  local info us=$'\x1f'
  info="$(codex_session_for_pid "$1" "$2" "$3")" || return 1
  printf '%s\n' "${info%%"$us"*}$us$us$us$us"
}

agent_codex_live_sessions() {
  local info candidate us=$'\x1f'
  info="$(codex_session_for_pid "$1" "$2" "$3" || true)"
  if [ -n "$info" ]; then
    printf '%s\n' "${info%%"$us"*}"
    return 0
  fi
  # A process holding more than one session's rollout is saved with no id,
  # but every one of those sessions is running, so none may be resumed.
  local found=0
  while IFS= read -r candidate; do
    # A second read can find one session left, printed with its rollout
    # path after a unit separator, and that session is running too.
    candidate="${candidate%%"$us"*}"
    [ -n "$candidate" ] || continue
    printf '%s\n' "$candidate"
    found=1
  done < <(codex_session_from_open_files "$1" || true)
  # With neither, the id in the command line counts, as it does for the other
  # kinds. save leaves it out when the lookup by name fails with 2, because it
  # can be stale. Here a stale id can only stop a resume, which is the safe
  # direction, and the id of a client that restore started with `codex resume`
  # stops the next restore from resuming that session a second time.
  [ "$found" -eq 1 ] || uuid_from_pid "$1" resume
}

agent_codex_launch_cwd() { codex_launch_cwd_for_session "$1"; }

agent_codex_has_activity() { codex_session_has_activity "$1"; }

agent_codex_unresolved_note() {
  echo "has no recoverable codex session id — restore will open a fresh codex"
}

# `codex resume <id>` against a rollout that is no longer on this machine dies
# at a shell prompt, and Codex has no name-based picker to fall back to, so an
# id we cannot use means a fresh codex instead.
agent_codex_plan_launch() {
  plan_launch_by_id "$2" "$3" codex "$(codex_command)" resume "codex session" rollout codex_session_has_transcript
}

# The command that starts Codex. A CODEX_HOME in this tool's own environment
# decided which rollouts and state database were read, so the launch carries
# it, as grok_command does for GROK_HOME.
codex_command() {
  if [ -n "${CODEX_HOME:-}" ] && [ "${CODEX_HOME%/}" != "${HOME%/}/.codex" ]; then
    printf 'env CODEX_HOME=%s codex' "$(shell_quote "$CODEX_HOME")"
  else
    printf 'codex'
  fi
}
