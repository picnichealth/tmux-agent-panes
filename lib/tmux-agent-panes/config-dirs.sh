# shellcheck shell=bash
# tmux-agent-panes: the list of extra Claude config directories, and the
# config directory a Claude process runs on. bin/tmux-agent-panes sources
# this file.
#
# Functions in the other files read variables this file sets. ShellCheck
# checks each file on its own, so it would report them as unused.
# shellcheck disable=SC2034

# The extra Claude config directories, read from CONFIG_DIRS_FILE by
# load_config_dirs. Element i of each array describes one listed directory:
# its path as the list spells it, its launch command or an empty string, and
# its canonical path. CONFIG_DIRS_NOTES holds one line for each line of the
# file that was left out, for doctor to print: "warn" or "info", a tab, and
# the reason. A line that can't name a directory is a warning. One that names
# a directory the tool already reads is not.
EXTRA_DIRS=() EXTRA_CMDS=() EXTRA_CANON=()
CONFIG_DIRS_NOTES=""
# Set by live_agent_panes, the check for running sessions, so that
# claude_session_for_pid also reads the registry of a directory that is
# neither the default nor listed. save and doctor leave it empty.
READ_UNLISTED_CONFIG_DIRS=""

# $1 without the whitespace at either end.
trim() {
  local s="$1"
  s="${s#"${s%%[![:space:]]*}"}"
  printf '%s' "${s%"${s##*[![:space:]]}"}"
}

# The canonical path of directory $1, or $1 itself when it can't be entered.
canonical_dir() {
  (cd "$1" 2>/dev/null && pwd -P) || printf '%s\n' "$1"
}

# Read the list of extra config directories. A person with two Claude accounts
# on one machine keeps each one in its own config directory, and names the
# second one here so that its panes are saved and restored as well. A config
# directory that isn't listed stays out of every snapshot, which is what
# someone who uses one to isolate a session wants.
#
# Each line is an absolute path, or `<path>=<launch command>`. A `~/` at the
# start of a path stands for the home directory. A blank line and a line that
# starts with `#` are skipped. The path ends at the first `=`, so a directory
# with one in its name can't be listed.
#
# restore types `env CLAUDE_CONFIG_DIR=<path> claude ...` into a pane on a
# listed directory. With a launch command, it types `<launch command> ...`
# instead, for a directory whose sessions need more than the variable. The
# command is typed as the line gives it, so it has to select the config
# directory itself. It is the user's own text in the user's own file, and it is
# never read from a snapshot.
#
# The list is a file because save runs from the timer, from a hook and by hand,
# and a running timer keeps the environment it started with. Saves that
# disagree about the list would rewrite each other's snapshot.
#
# Called by each subcommand that reads the list, before anything runs in a
# subshell, because a subshell can't hand the arrays back.
load_config_dirs() {
  EXTRA_DIRS=() EXTRA_CMDS=() EXTRA_CANON=()
  CONFIG_DIRS_NOTES=""
  [ -f "$CONFIG_DIRS_FILE" ] || return 0
  local line dir cmd canon default_canon n=0 i dup
  default_canon="$(canonical_dir "$HOME/.claude")"
  while IFS= read -r line || [ -n "$line" ]; do
    n=$((n + 1))
    line="$(trim "$line")"
    case "$line" in '' | '#'*) continue ;; esac
    dir="$line" cmd=""
    case "$line" in
      *=*) dir="$(trim "${line%%=*}")"; cmd="$(trim "${line#*=}")" ;;
    esac
    case "$dir" in \~/*) dir="${HOME%/}/${dir:2}" ;; esac
    while [ "${dir%/}" != "$dir" ]; do dir="${dir%/}"; done
    # A control character can't be typed into a shell the same way by every
    # shell, and save replaces each one in a field with a space.
    case "$dir$cmd" in
      *[[:cntrl:]]*)
        CONFIG_DIRS_NOTES+="warn"$'\t'"line $n holds a control character"$'\n'
        continue ;;
    esac
    case "$dir" in
      /*) ;;
      *)
        CONFIG_DIRS_NOTES+="warn"$'\t'"line $n is not an absolute path"$'\n'
        continue ;;
    esac
    canon="$(canonical_dir "$dir")"
    if [ "$dir" = "${HOME%/}/.claude" ] || [ "$canon" = "$default_canon" ]; then
      CONFIG_DIRS_NOTES+="info"$'\t'"line $n names the default config directory, which needs no line"$'\n'
      continue
    fi
    dup=0
    for ((i = 0; i < ${#EXTRA_DIRS[@]}; i++)); do
      [ "${EXTRA_CANON[$i]}" != "$canon" ] || dup=1
    done
    if [ "$dup" -eq 1 ]; then
      CONFIG_DIRS_NOTES+="info"$'\t'"line $n names a directory that an earlier line names"$'\n'
      continue
    fi
    EXTRA_DIRS+=("$dir"); EXTRA_CMDS+=("$cmd"); EXTRA_CANON+=("$canon")
  done < "$CONFIG_DIRS_FILE"
}

# Run "$2"... against the registry and the transcripts of config directory $1.
# An empty $1 is the default directory, which the settings near the top name.
# The two variables are local to this function, and every function it calls
# reads them in place of the script's own.
in_claude_dir() {
  local dir="$1"; shift
  if [ -n "$dir" ]; then
    local REGISTRY_DIR="$dir/sessions" PROJECTS_DIR="$dir/projects"
    "$@"
  else
    "$@"
  fi
}

# The config directory a Claude process runs against, read from its
# environment. Prints an empty line for the default directory, or a listed
# directory as the list spells it. Returns 2 for any other directory, and
# prints it when it is an absolute path, without trailing slashes. Returns 1
# when the environment can't be read.
#
# A directory that is neither the default nor listed is one way to keep a
# session isolated from your everyday one. Its pane is never snapshotted: one
# that does not come back beats one that comes back on the wrong account.
#
# An unreadable environment says nothing, so a pane is only ever skipped on
# positive evidence. That means NO SKIPPING ON DARWIN, where reading another
# process's environment needs elevated privileges. On macOS a pane on a
# directory that isn't listed is snapshotted as an ordinary one, and this is
# the known limit of the check rather than an oversight. README.md states it
# too, because a limit recorded only here is one nobody finds.
#
# The value is compared by its canonical path when the directories exist, so
# that spelling a directory another way, with a trailing slash, a doubled one
# or through a symlink, does not read as private. Getting that wrong for the
# default is quiet and expensive: every pane would count as isolated, none
# would be recorded, and save would skip on every run while the snapshot
# silently froze.
claude_env_config_dir() {
  local envfile="/proc/$1/environ" dump line val canon i
  { [ "$UNAME" != "Darwin" ] && [ -r "$envfile" ]; } || return 1
  dump="$(tr '\0' '\n' < "$envfile" 2>/dev/null || true)"
  while IFS= read -r line; do
    case "$line" in
      CLAUDE_CONFIG_DIR=*)
        val="${line#CLAUDE_CONFIG_DIR=}"
        while [ "${val%/}" != "$val" ]; do val="${val%/}"; done
        if [ -z "$val" ] || [ "$val" = "${HOME%/}/.claude" ]; then echo; return 0; fi
        # Only an absolute path is canonicalised. A relative one is relative to
        # the Claude process's directory, not this one, so it stays private.
        case "$val" in /*) ;; *) return 2 ;; esac
        canon="$(canonical_dir "$val")"
        if [ "$canon" = "$(canonical_dir "$HOME/.claude")" ]; then echo; return 0; fi
        for ((i = 0; i < ${#EXTRA_DIRS[@]}; i++)); do
          if [ "$val" = "${EXTRA_DIRS[$i]}" ] || [ "$canon" = "${EXTRA_CANON[$i]}" ]; then
            printf '%s\n' "${EXTRA_DIRS[$i]}"; return 0
          fi
        done
        printf '%s\n' "$val"
        return 2
        ;;
    esac
  done <<<"$dump"
  echo
}
