# shellcheck shell=bash
# run_limited, which runs a command with a time limit. It needs only bash, sh
# and ps, so the tool needs no `timeout` from GNU coreutils, which macOS doesn't
# ship. bin/tmux-agent-panes sources this file with the others. The timer and
# the plugin's hook are scripts of their own, and source it from here too.
#
#   run_limited <seconds> <command> [args...]
#
# When the command finishes within <seconds>, run_limited returns its exit
# status. A command that a signal ended returns 128 plus the signal's number,
# as bash reports it. When the command runs over, its process group gets TERM,
# then KILL up to two seconds later, and run_limited returns 124, as GNU
# timeout does. A limit that isn't a whole number of 1 or more, or a missing
# command, returns 125 with a message.
#
# The command keeps the caller's working directory, environment, stdin, stdout
# and stderr. The exception is file descriptors 7, 8 and 9: run_limited uses
# them, and the command gets them closed.
#
# How it works. Three kinds of process share a process group of their own:
#
#   - a subshell that runs the command, then writes its exit status to a pipe;
#   - the command, and the children it starts;
#   - a watcher, which reads that pipe one second at a time.
#
# The process group comes from job control. With `set -m`, bash starts each
# background job in a new process group, which is what setsid would do, and
# macOS has no setsid. Job control is turned on only inside a command
# substitution, so the caller's shell keeps its own settings.
#
# Both the job-control shell and the new process call setpgid, and on macOS
# the new process's call sometimes fails with EPERM. bash then prints "child
# setpgid (<pid> to <pgid>): Operation not permitted" from the new process,
# before the process applies its own redirections, to the stderr it inherited
# from the job-control shell. So that shell's stderr goes to /dev/null, and
# the command gets the caller's stderr from fd 7. The parent's call usually
# succeeds, but nothing promises that it does, or that it lands before the
# subshell starts the command. So the subshell checks with ps that it leads a
# process group of its own before it starts the command. When ps reports that
# it doesn't, it starts nothing and reports that, and run_limited sets the
# whole thing up again, up to three times in all. After three failures it
# returns 125 with a message, without running the command. The check costs one
# sh and one ps on each call.
#
# When the status arrives in time, the watcher passes it on and exits. When
# <seconds> reads have passed without it, the watcher sends TERM to its own
# process group with `kill 0`, then CONT, which a stopped process needs before
# it can act on the TERM. It waits up to two seconds for the status, then sends
# KILL to the group, which ends the watcher too. The watcher ignores TERM, so
# it outlives the TERM it sends. The subshell that runs the command traps TERM,
# so it waits for the command to exit before it writes the status.
#
# Every signal goes to the group through `kill 0`, sent by a member of the
# group. So the group exists when it is signaled, and the signal can't reach a
# process that was given a pid after the command's exited. Before it sends
# one, the watcher checks that its group isn't the one its parent is in. That
# would mean job control made no group, and `kill 0` would reach the caller.
# In that case it sends nothing, and run_limited waits for the command and
# returns 125.
#
# The watcher also checks every second that the process that called
# run_limited is alive. When that process is killed, such as the timer's
# background save when `stop` ends the timer, the command is stopped within
# about a second.
#
# Nothing the helper starts outlives the call. The watcher waits in `read -t`,
# so there is no sleep to clean up. What the command itself leaves behind is
# another matter:
#
#   - A child the command starts in the background, and leaves running when it
#     exits in time, keeps running, as it does under GNU timeout.
#   - A child that leaves the process group, as setsid does on Linux, isn't
#     stopped on an overrun, because the signals go to the group.
#
# If the subshell that writes the status is killed, the pipe ends without one.
# bash 3.2's `read -t` returns the same status at the end of a pipe as at a
# timeout, so the reads count down at once, and run_limited stops the group and
# returns 124.
#
# Like GNU timeout without --foreground, the command runs in a background
# process group, so a command that reads from the terminal is stopped there.
# The tool runs no such command this way.

# How long the command has to exit after TERM, before KILL.
RUN_LIMITED_GRACE_SECONDS=2

run_limited() {
  local limit="${1:-}" caller
  case "$limit" in '' | *[!0-9]*) limit=0 ;; esac
  if [ "$#" -lt 2 ] || [ "$limit" -lt 1 ]; then
    echo "run_limited: usage: run_limited <seconds> <command> [args...], with a whole number of seconds of 1 or more" >&2
    return 125
  fi
  shift
  # The pid of the shell that called run_limited, which the watcher checks is
  # alive. bash 3.2 has no BASHPID, and $$ names the top-level shell even in a
  # subshell. The command substitution's own process becomes sh, whose parent
  # is this shell.
  caller="$(exec sh -c 'echo "$PPID"')"
  (
    # A caller's `set -e` would end this subshell at the watcher's first read
    # that times out, and an ERR or DEBUG trap that a caller like bats set with
    # -E or -T would run in each process here.
    set +eET +o pipefail
    trap - ERR DEBUG RETURN
    exec 7>&2 8<&0 9>&1
    local verdict tries=0
    while :; do
      verdict="$(
        exec 2>/dev/null
        set -m
        {
          trap : TERM
          if run_limited_leads_group; then
            ( "$@" ) <&8 >&9 2>&7 7>&- 8<&- 9>&-
            printf '\n%s\n' "$?"
          else
            printf '\nnogroup\n'
          fi
        } | run_limited_watch "$limit" "$caller" 7>&- 8<&- 9>&- &
        wait
      )"
      [ "$verdict" = nogroup ] || break
      tries=$((tries + 1))
      if [ "$tries" -ge 3 ]; then
        echo "run_limited: job control didn't give the command a process group of its own, so it wasn't run" >&2
        exit 125
      fi
    done
    case "$verdict" in
      overrun) exit 124 ;;
      '' | *[!0-9]*) exit 125 ;;
      *) exit "$verdict" ;;
    esac
  )
}

# The watcher, which run_limited runs at the end of the pipe. It prints the
# command's exit status, or "overrun" when the command ran over and was
# stopped, or nothing when the caller is gone or the group can't be signaled
# safely. It passes on "nogroup" from the subshell the same way. Its stderr,
# and the subshell's, are the job-control shell's, which goes to /dev/null, so
# that bash's "Terminated" and "Killed" notices for the command don't reach the
# caller. The command's own stderr does.
#
# The subshell writes an empty line, then the status on a line of its own.
# A read can time out partway through a line, as when the status arrives just
# as the second ends: bash 5 then keeps the characters it read in the
# variable, and bash 3.2 drops them, so the next read gets the rest of the
# line. An empty line can't be split, so the watcher waits for it with
# `read -t`, then reads the status line without a timeout, since it is
# already in the pipe. If a timeout drops the empty line itself, the next
# line read is the status.
run_limited_watch() {
  local limit="$1" caller="$2" status ticks=0 overrun=0
  trap '' TERM PIPE
  while :; do
    if read -r -t 1 status; then
      [ -n "$status" ] || read -r status
      printf '%s\n' "$status"
      return 0
    fi
    ticks=$((ticks + 1))
    kill -0 "$caller" 2>/dev/null || break
    if [ "$ticks" -ge "$limit" ]; then
      overrun=1
      break
    fi
  done
  run_limited_in_own_group || return 0
  [ "$overrun" -eq 0 ] || printf 'overrun\n'
  kill -TERM 0
  kill -CONT 0
  read -r -t "$RUN_LIMITED_GRACE_SECONDS" status
  kill -KILL 0
}

# True when the subshell that calls it leads its own process group, so that
# the command it starts, and the children the command starts, are in that
# group. The first process of a job leads its group. Also true when ps can't
# tell, such as a ps that has no -o, so the command runs as it did before this
# check. The watcher's own check then can't tell either, so it sends no
# signal, and the command runs without a time limit.
run_limited_leads_group() {
  local me group
  me="$(exec sh -c 'echo "$PPID"')"
  group="$(ps -o pgid= -p "$me" 2>/dev/null)"
  group="${group// /}"
  [ -z "$group" ] || [ "$group" = "$me" ]
}

# True when the watcher's process group differs from its parent's, so that
# `kill 0` reaches only the command's group. False when ps can't tell.
run_limited_in_own_group() {
  local me parent mine theirs
  me="$(exec sh -c 'echo "$PPID"')"
  parent="$(ps -o ppid= -p "$me" 2>/dev/null)"
  mine="$(ps -o pgid= -p "$me" 2>/dev/null)"
  theirs="$(ps -o pgid= -p "${parent// /}" 2>/dev/null)"
  mine="${mine// /}" theirs="${theirs// /}"
  [ -n "$mine" ] && [ -n "$theirs" ] && [ "$mine" != "$theirs" ]
}
