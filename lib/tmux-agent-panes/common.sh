# shellcheck shell=bash
# tmux-agent-panes: settings, output helpers, the tmux wrapper and the Python
# interpreter. It checks that python3 is on PATH when it is sourced.
# bin/tmux-agent-panes sources this file.
#
# Functions in the other files read variables this file sets. ShellCheck
# checks each file on its own, so it would report them as unused.
# shellcheck disable=SC2034

SNAP_DIR="${TMUX_AGENT_PANES_DIR:-$HOME/.claude/tmux-snapshots}"
# Overridable so the resolution logic can be exercised against a fixture
# directory without writing into the live registry.
REGISTRY_DIR="${TMUX_AGENT_PANES_CLAUDE_SESSIONS_DIR:-$HOME/.claude/sessions}"
# Same reason, for the transcripts that decide whether a session is active.
PROJECTS_DIR="${TMUX_AGENT_PANES_CLAUDE_PROJECTS_DIR:-$HOME/.claude/projects}"
# The list of extra Claude config directories whose panes are saved and
# restored too, one absolute path on each line. The two settings above are for
# the default directory only: a listed directory is read at <dir>/sessions and
# <dir>/projects. load_config_dirs has the format.
CONFIG_DIRS_FILE="${TMUX_AGENT_PANES_CLAUDE_CONFIG_DIRS_FILE:-${XDG_CONFIG_HOME:-$HOME/.config}/tmux-agent-panes/claude-config-dirs}"
# Where Codex writes its rollout transcripts, which are to a codex pane what the
# registry and the transcript together are to a claude one. Overridable for the
# same reason as the two above: so the resolution logic can be exercised against
# fixtures without reading anybody's real sessions.
CODEX_SESSIONS_DIR="${TMUX_AGENT_PANES_CODEX_SESSIONS_DIR:-${CODEX_HOME:-$HOME/.codex}/sessions}"
# Which tmux server to talk to. Empty means the default one, which is what
# most everyday use wants. Set it to a name and every tmux call below goes to
# that socket instead, which is how a tmux server on a named socket is saved
# from outside it, by the timer, and how a test run gets a
# throwaway server to exercise against. Without it a test run has no isolation at
# all: a bare tmux call reaches the server named in $TMUX when it runs inside a
# pane, and the default one otherwise, so any step run outside tmux — the
# restore-after-a-dead-server step, above all — lands on the engineer's own.
TMUX_SOCKET="${TMUX_AGENT_PANES_SOCKET:-}"
UUID_RE='[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}'
UNAME="$(uname -s)"
# The first message `restore --continue-busy` sends a session saved as busy. A
# restart can land in the middle of a tool call, so the prompt asks for a check
# before any step is repeated: repeating a push, a Slack post or a migration
# without looking can do more harm than stopping. It is typed into a shell by
# send-keys, so keep it free of `!`, which interactive zsh expands.
CONTINUE_PROMPT="The workspace restarted while you were working, so your last step may not have finished. Before you redo any step, check the current state of the files, git, and anything outside this machine that the step touched. Then continue the task if it is not finished."

die() { echo "tmux-agent-panes: $*" >&2; exit 1; }

# Value $1 as it is safe to print to a terminal. A directory name or a session
# name can hold an escape sequence, which the terminal would act on, so a value
# with a control character in it is printed the way printf %q quotes it, which
# shows each one as a visible escape. Any other value is printed as is.
printable() {
  case "$1" in
    *[[:cntrl:]]*) printf '%q' "$1" ;;
    *) printf '%s' "$1" ;;
  esac
}

# Value $1 quoted for a shell to read back, as in the line restore types into a
# pane, or a command printed for you to paste. printf %q alone isn't enough.
# For a value holding a byte that bash counts as unprintable, %q writes the
# $'…' form, and leaves each ! in it bare. Bash 4.0 and older, which includes
# macOS's /bin/bash, don't know that form when they look for a ! to expand
# from history. To them, the ' in a \' ends the quoted part, so a later !# is
# expanded. It puts a copy of the line into the line, which ends the quoted
# value early, and the rest of the value runs as shell code. So each ! in that
# form is written as \041, which $'…' turns back into a !.
shell_quote() {
  local q
  q="$(printf '%q' "$1")"
  case "$q" in
    "\$'"*) q="${q//!/\\041}" ;;
  esac
  printf '%s' "$q"
}

# NOTHING here may define a shell function named `tmux`, which is why the
# wrapper below is `tmux_cmd`.
#
# A caller that wants this tool pointed at a private server exports a `tmux()`
# of its own. A function of the same name defined in this script SHADOWS that,
# and every tmux call then goes to the default server — the engineer's real
# one, where a test run would create sessions and fire saves. A
# differently-named wrapper cannot shadow anything,
# and it resolves the socket from TMUX_AGENT_PANES_SOCKET rather than leaving
# isolation to whoever is calling.
#
# Bounding a save's runtime belongs at the call site that needs it — the
# periodic daemon runs each save under run_limited — not in a wrapper that
# renames a command other callers rely on.
#
# Every call passes -u. Without a UTF-8 locale (LANG and LC_ALL unset, or C),
# tmux replaces each tab and each non-ASCII character in a client's output with
# `_`. The listings below separate their fields with tabs, so every field after
# the first would run together and save would find no panes. -u tells tmux the
# client handles UTF-8, which is all it changes for a command whose output is
# read by this script.
tmux_cmd() {
  if [ -n "$TMUX_SOCKET" ]; then
    tmux -u -L "$TMUX_SOCKET" "$@"
  else
    tmux -u "$@"
  fi
}

# The current directory of pane $1, by its pane id, or nothing when the pane
# has closed. Read for one pane at a time, never in a listing of every pane.
# tmux prints a newline in a directory's name as is, so in a listing of one
# pane per line, a directory named with a newline and tabs ends its pane's row
# and adds a row of its own. That row would name any session, title and
# process it liked, and save would record the agent it found there, even one
# running outside tmux. A directory is someone else's content when it comes
# from a cloned repository or an unpacked archive.
pane_path_of() {
  tmux_cmd display-message -p -t "$1" '#{pane_current_path}' 2>/dev/null || true
}

# Every subcommand shells out to python3 for JSON work. Without this check the
# first call is swallowed by a `|| true` and the failure surfaces much later as
# a bare "python3: command not found", after the tool has already walked every
# pane's process tree.
command -v python3 >/dev/null 2>&1 || die "requires python3, which is not on PATH"

# Checked per subcommand rather than at load: `list` reads snapshot files and
# `doctor` reports on what is missing, so both stay useful on a machine with no
# tmux at all — which is a normal state for a workspace that has never used it,
# not an error.
require_tmux() {
  command -v tmux >/dev/null 2>&1 ||
    die "requires tmux, which is not on PATH — '$1' has nothing to work with"
}

# Resolve the interpreter ONCE, then call it directly everywhere below.
#
# Where `python3` is a pyenv shim, each spawn through the shim costs many times
# what the interpreter it resolves to does. This script spawns several python3
# processes per pane on save, so going through the shim each time would cost
# more than the work. A `python3` that is not a shim resolves to itself, so
# this costs one extra spawn and changes nothing.
#
# Every call runs Python with -I, its isolated mode. Without it, Python puts
# the directory the tool runs in first on its module path. A file there named
# after a standard module, such as a json.py at the top of a cloned
# repository, would then run in place of that module. -I also ignores the
# PYTHON* environment variables. test/cli.bats checks that every call has it.
PY_BIN="$(python3 -I -c 'import sys; print(sys.executable)' 2>/dev/null || true)"
{ [ -n "$PY_BIN" ] && [ -x "$PY_BIN" ]; } || PY_BIN="python3"

# The Python that takes more than one line is in a file of its own under
# PY_DIR, named after the bash function that runs it. Under -I, Python leaves
# the script's own directory off the module path as well, so one of these
# files can't import another. Each file is self-contained for that reason.
# Sharing a module would mean adding PY_DIR to the path by hand, and the
# import would write a __pycache__ directory into the install.
PY_DIR="$LIB_DIR/py"

# A restore is "settling" for this long after it starts building panes. The
# panes it creates launch Claude asynchronously, so their SessionStart hooks —
# and the layout change from each split — land after restore has returned.
# Saves are skipped for that window meanwhile, because a half-rebuilt window is
# not a truthful snapshot of anything. A restore that finds every saved
# session running, and builds nothing, starts it too, so that running restore
# again within it resumes a session whose process was still exiting.
RESTORE_SETTLE_MINUTES="${TMUX_AGENT_PANES_RESTORE_SETTLE_MINUTES:-2}"

# How many generations to keep per snapshot. Age is deliberately NOT part of
# this: an age rule can only ever delete a generation a count cap would have
# kept, which means it fires precisely when you have few, old generations —
# after time away from the machine, when losing the history is worst. A count
# cap alone bounds the directory and never punishes an absence.
KEEP_GENERATIONS="${TMUX_AGENT_PANES_KEEP_GENERATIONS:-30}"

# One snapshot, describing the whole tmux state: sessions -> windows -> panes.
#
# A file per window would be a standing claim that its window exists, and
# nothing would retract the claim when the window closed, so `restore` would
# rebuild it. Recording the whole state means a window that is gone is absent
# from the next snapshot. There is nothing to retire, no need to tell a close
# from a reboot, and `save` and `restore` are exact inverses.
STATE_NAME="state"
