# shellcheck shell=bash
# tmux-agent-panes: the restore command, its lock, and the check for running
# sessions. bin/tmux-agent-panes sources this file.
#
# Functions in the other files read variables this file sets. ShellCheck
# checks each file on its own, so it would report them as unused.
# shellcheck disable=SC2034

restore_marker() { printf '%s/.%s.restoring' "$SNAP_DIR" "$1"; }

# --- restore locking ------------------------------------------------------
# One restore runs at a time. A restore reads which sessions are already
# running before it launches anything, and its agents take some seconds to
# register, so a second restore started meanwhile would resume the same
# sessions again: two processes writing one transcript. The lock is a
# directory, like the snapshot lock, holding the restore's pid. A restore
# can run for minutes while it waits for its panes, so a lock is judged
# abandoned by whether its owner is still alive, not by its age. The one
# exception is a lock with no owner stamp yet, which the restore that made it
# writes straight after making it, so only a stamp-less lock older than a few
# seconds counts as abandoned. The directory is made with make_lock_dir, for
# the reason given there.
RESTORE_LOCK_HELD=""

# The session ids this restore has resumed so far, space-delimited with a space
# at each end. Two panes can hold one id: two `claude attach` clients of the
# same background session save as that session. Once the background process is
# gone, only the first may resume it.
RESTORE_RESUMED_IDS=" "

# True, after recording it, the first time id $1 is resumed in this restore.
claim_resume_id() {
  case "$RESTORE_RESUMED_IDS" in *" $1 "*) return 1 ;; esac
  RESTORE_RESUMED_IDS="$RESTORE_RESUMED_IDS$1 "
}

cleanup_restore_lock() {
  [ -n "$RESTORE_LOCK_HELD" ] || return 0
  if [ "$(cat "$RESTORE_LOCK_HELD/owner" 2>/dev/null || true)" = "$$" ]; then
    rm -f "$RESTORE_LOCK_HELD/owner" 2>/dev/null || true
    rmdir "$RESTORE_LOCK_HELD" 2>/dev/null || true
  fi
  RESTORE_LOCK_HELD=""
}

# Take the restore lock for snapshot $1, or print why not and fail.
acquire_restore_lock() {
  local lock="$SNAP_DIR/$1.restore.lock" owner age args
  mkdir -p "$SNAP_DIR"
  if ! make_lock_dir "$lock"; then
    # No directory there means the lock couldn't be made at all, not that
    # another restore holds it.
    if [ ! -d "$lock" ]; then
      echo "can't create the restore lock ($lock)" >&2
      return 1
    fi
    owner="$(cat "$lock/owner" 2>/dev/null || true)"
    case "$owner" in
      '' | *[!0-9]*)
        age="$(age_seconds "$lock")"
        if [ -z "$age" ] || [ "$age" -le 10 ]; then
          echo "another restore is starting ($lock)" >&2
          return 1
        fi ;;
      *)
        # The lock is on the home volume, so it outlives a restart, after
        # which its pid can belong to an unrelated process. A restore is one
        # whose command line names this tool.
        args=""
        ! kill -0 "$owner" 2>/dev/null || args="$(ps -ww -p "$owner" -o args= 2>/dev/null || true)"
        case "$args" in *tmux-agent-panes*)
          echo "another restore is running (pid $owner) — wait for it to finish, or remove $lock if it isn't" >&2
          return 1 ;;
        esac ;;
    esac
    # Abandoned. Claimed by renaming, as the snapshot lock is, so two
    # restores that both find it abandoned can't both remove it. As with the
    # snapshot lock, that doesn't close every race: if another restore takes
    # the lock over between this one reading the dead owner and renaming,
    # this rename moves that restore's new lock, and both run. That needs a
    # restore killed while it held the lock, which the EXIT trap rules out
    # for any other exit, and then two restores within milliseconds.
    mv "$lock" "$lock.stale.$$" 2>/dev/null && rm -rf "$lock.stale.$$" 2>/dev/null
    if ! make_lock_dir "$lock"; then
      echo "another restore is starting ($lock)" >&2
      return 1
    fi
  fi
  printf '%s' "$$" > "$lock/owner" 2>/dev/null || true
  RESTORE_LOCK_HELD="$lock"
}

# True while a restore of $1 is still settling (see RESTORE_SETTLE_MINUTES).
restore_settling() {
  local m age; m="$(restore_marker "$1")"
  [ -f "$m" ] || return 1
  age="$(age_seconds "$m")"
  [ -n "$age" ] && [ "$age" -lt $((10#$RESTORE_SETTLE_MINUTES * 60)) ]
}

# The pane title without the decorations that aren't part of a session's name,
# for use as a /resume filter: status tags in front, such as `[done] `, and the
# glyph Claude Code puts before its title (✳ when idle, a braille spinner frame
# while working). Left on, the filter matches no session, and the pane sits in
# an empty picker.
title_for_resume() {
  "$PY_BIN" -I "$PY_DIR/title_for_resume.py" "$1"
}

# Value $1 written so that tmux takes it as one argument. tmux ends a command
# at an argument that ends in `;`, and starts the next command with the
# argument after it. It also turns a final `\;` into `;`. So a final ; is
# written as \;, which tmux turns back into ;. Every argument restore passes to
# tmux that ends in text from the snapshot goes through this, and so do the
# line send-keys types and the target of the attach command restore prints.
tmux_arg() {
  case "$1" in
    *';') printf '%s\\;' "${1%;}" ;;
    *) printf '%s' "$1" ;;
  esac
}

# Value $1 written so that tmux takes it as is. tmux expands formats in the
# values of -c, -s, -n and -T, and before 3.5 a #(command) in one runs the
# command. A directory, a name or a title comes from the snapshot, and a
# directory name can hold anything, so each # is doubled, which tmux expands
# back to one #. A final ; is escaped too, as tmux_arg says.
tmux_literal() { tmux_arg "${1//\#/##}"; }

# Session or window name $1, as tmux reports it, with tmux's escapes undone.
# tmux 3.2 and later escape a session name when they store it, as vis(3) does
# with C-style escapes and octal: a backslash becomes \\, a tab \t, and a byte
# that isn't printable, or isn't part of a UTF-8 character, \ooo. So does
# rename-window, and, from tmux 3.7, new-window -n. The name tmux reports,
# which save records, is that escaped form, and new-session would escape it
# again. A backslash that starts none of those escapes is left as it is.
# Prints the name and then an x, so a caller's $(...) keeps a final newline,
# and the caller removes the x.
name_unescaped() {
  "$PY_BIN" -I "$PY_DIR/name_unescaped.py" "$1"
}

quote_resume_arg() {
  local q
  q="$(shell_quote "$1")"
  # Two patterns rather than [=~]*: inside a bracket expression `[=` opens a
  # POSIX equivalence class, so `[=~]` is ambiguous.
  case "$q" in
    "="* | "~"*) q="\\$q" ;;
  esac
  printf '%s' "$q"
}

# "sessionId<TAB>session:window" for every live agent pane on the tmux server,
# resolved the same way `save` resolves a pane: walk the pane's process tree,
# then ask the pane's agent kind which sessions the process is running.
#
# restore subtracts these, so a session that is already up is never resumed a
# second time: two `claude --resume <same id>` means two processes writing one
# transcript. Matching on the session id rather than on the window is what makes
# this survive renumbering — an id is stable, a `session:index` is not.
#
# Prints nothing when no tmux server is running, which is the normal case for a
# recovery after a reboot: nothing is live, so nothing is skipped.
live_agent_panes() {
  local pane_id pane_pid win pane_title pane_path agent cpid tool sid
  # A session on a config directory that save skips is running all the same,
  # so its directory's registry is read too. See claude_session_for_pid.
  local READ_UNLISTED_CONFIG_DIRS=1
  # The title comes last and carries an `x` in front, and the directory is
  # read for each agent pane, for the reasons cmd_save's pane walk gives.
  while IFS=$'\t' read -r pane_id pane_pid win pane_title; do
    [ -n "$pane_pid" ] || continue
    pane_title="${pane_title#x}"
    agent="$(agent_pid_for_pane "$pane_pid" || true)"
    [ -n "$agent" ] || continue
    IFS=$'\t' read -r cpid tool <<<"$agent"
    pane_path="$(pane_path_of "$pane_id")"
    while IFS= read -r sid; do
      [ -z "$sid" ] || printf '%s\t%s\n' "$sid" "$win"
    done < <("agent_${tool}_live_sessions" "$cpid" "$pane_title" "$pane_path" || true)
  done < <(tmux_cmd list-panes -a -F '#{pane_id}	#{pane_pid}	#{session_name}:#{window_index}	x#{pane_title}' 2>/dev/null || true)
  return 0
}

# The id of each session that a registry, or a lock, says a live process
# runs, wherever the process runs: in a pane of another tmux server, or in a
# plain terminal. One on each line. restore subtracts these too, because a
# session that runs anywhere must not be resumed a second time.
#
# Claude Code keeps an entry for each of its processes in the registry of its
# config directory, which is read for the default directory and each listed
# one. Grok keeps one for each session in active_sessions.json. An entry counts
# only when it describes a live process, by its pid and its start time, so an
# entry left by a process that was killed doesn't count, even after its pid
# goes to another process. Nor does the entry of a process that exited and
# wasn't reaped, or of one that exits while pids_running waits for it after
# the tmux server it ran in died. pids_running has the rule, which doctor
# follows too.
#
# Antigravity keeps no registry, but an agy process holds a lock file open
# for each conversation it runs, ~/.gemini/antigravity-cli/presence/<id>.lock,
# which agy_conversations_for_pid reads. So each agy process of this user is
# read, and every conversation it holds counts, a sub-agent's included, as in
# a pane. A lock file can stay on disk after its process exits, so only a file
# that a live process holds open counts. On macOS that is read with lsof, and
# without lsof nothing is found. Antigravity has no background sessions that
# restore attaches to, so none is left out.
#
# Codex keeps no registry of running sessions, so a Codex session outside this
# tmux server's panes isn't seen. Nor is a Claude session on a config
# directory that isn't listed, whose registry isn't known here.
#
# A background session, such as a /fork, is left out: restore attaches a
# client to one that is still running, as agent_claude_plan_launch says, and
# a second client doesn't write the transcript a second time. So is the entry
# of a client whose conversation was moved into a background session, because
# its session id is the one from before the move.
registry_live_sessions() {
  local cdir rdir rf pid start info file sid rows="" running
  # Each line of rows is a pid and a session id that its entry names, joined
  # by a tab. Which pids still run is asked once, after every registry is
  # read, so the processes on their way out are waited for together.
  for cdir in "" ${EXTRA_DIRS[@]+"${EXTRA_DIRS[@]}"}; do
    rdir="$REGISTRY_DIR"
    [ -z "$cdir" ] || rdir="$cdir/sessions"
    for rf in "$rdir"/*.json; do
      [ -f "$rf" ] || continue
      pid="$(basename "$rf" .json)"
      case "$pid" in '' | *[!0-9]*) continue ;; esac
      start="$(proc_start_of "$pid")"
      [ -n "$start" ] || continue
      info="$(registry_entry_info "$rf" "$pid" "$start" 2>/dev/null)" || continue
      # The second line names the background job of a moved conversation.
      case "$info" in *$'\n'?*) continue ;; esac
      ! registry_entry_is_bg "$rf" || continue
      info="${info%%$'\n'*}"
      sid="${info%%$'\x1f'*}"
      [ -z "$sid" ] || rows="$rows$pid	$sid"$'\n'
    done
  done
  file="$(grok_home)/active_sessions.json"
  if [ -f "$file" ]; then
    for pid in $("$PY_BIN" -I "$PY_DIR/registry_live_sessions.py" "$file" 2>/dev/null || true); do
      while IFS= read -r info; do
        sid="${info%%$'\x1f'*}"
        [ -z "$sid" ] || rows="$rows$pid	$sid"$'\n'
      done < <(grok_sessions_for_pid "$pid" || true)
    done
  fi
  for pid in $(user_pids_named agy); do
    while IFS= read -r sid; do
      [ -z "$sid" ] || rows="$rows$pid	$sid"$'\n'
    done < <(agy_conversations_for_pid "$pid")
  done
  [ -n "$rows" ] || return 0
  running=" $(printf '%s' "$rows" | cut -f1 | sort -u | pids_running | tr '\n' ' ') "
  while IFS=$'\t' read -r pid sid; do
    case "$running" in *" $pid "*) printf '%s\n' "$sid" ;; esac
  done <<<"${rows%$'\n'}"
  return 0
}

# restore_one_window <continue-busy> <session id> <window-name> <layout> <saved-panes> <pane-row>...
# — build one window and launch its panes. <continue-busy> is 1 to give a pane
# saved as busy CONTINUE_PROMPT, 0 otherwise. <session id> is tmux's id for the
# session, such as $3, which cmd_restore explains. <saved-panes> is how many
# panes the saved window had, which is more than the rows when some are
# already running elsewhere. Prints the window on success.
#
# It works in four steps: decide each pane's launch line, build every pane,
# apply the layout, then type the launch lines and confirm them. Building every
# pane before launching any means a window tmux has no room for is found while
# its panes are still empty shells, and each agent starts at its final size.
restore_one_window() {
  local continue_busy="$1" sess_id="$2" wname="$3" layout="$4" saved_panes="$5"; shift 5
  local target where id sname cwd repo title tool status cfg label shown pid pickers=0 continued=0 attached=0
  local launches=() cwds=() titles=() tools=() panes=() unbuilt=()

  local row
  for row in "$@"; do
    IFS=$'\x1f' read -r id sname cwd repo title tool status cfg <<<"$row"
    # A snapshot written before panes carried a tool is a Claude-only one.
    [ -n "$tool" ] || tool="claude"
    label="${sname:-$title}"
    shown="$(printable "$label")"
    # A saved directory that no longer exists is usually a deleted worktree, so
    # try the checkout it belonged to before falling back to $HOME. Snapshots
    # written before the repo field existed simply have nothing here.
    if [ ! -d "$cwd" ]; then
      if [ -n "$repo" ] && [ -d "$repo" ]; then
        echo "  note: pane '$shown' saved cwd $(printable "$cwd") is gone — opening in $(printable "$repo")" >&2
        cwd="$repo"
      else
        cwd="$HOME"
      fi
    fi
    # The pane's kind decides its launch line. The tool is read from a
    # snapshot, which anyone can edit, so it has to be a kind in the table
    # before it becomes part of a function's name. restore_plan leaves out a
    # pane whose tool is no kind, with a line that says so. The check is made
    # again here, where the name is built, because a row is text from the
    # snapshot too.
    is_agent_kind "$tool" || continue
    "agent_${tool}_plan_launch" "$continue_busy" "$shown" "$id" "$sname" "$title" "$status" "$cfg"
    case "$LAUNCH_NOTE" in
      picker) pickers=$((pickers + 1)) ;;
      continued) continued=$((continued + 1)) ;;
      attached) attached=$((attached + 1)) ;;
    esac
    launches+=("$LAUNCH"); cwds+=("$cwd"); titles+=("$label"); tools+=("$tool")
  done
  [ "${#launches[@]}" -gt 0 ] || return 1

  # Build every pane. new-window and split-window get the pane's directory
  # with -c, so the shells start where their sessions belong. tmux's error
  # names the session, so it is printed through printable. The window is
  # targeted by its id from here on, and `where` names it in messages, as
  # session:index.
  if ! target="$(tmux_cmd new-window -P -F '#{window_id}	#{session_name}:#{window_index}' -t "$sess_id:" \
      -n "$(tmux_literal "${wname:-claude}")" -c "$(tmux_literal "${cwds[0]}")" 2>&1)"; then
    printf '%s\n' "$(printable "$target")" >&2
    return 1
  fi
  where="${target#*$'\t'}"
  target="${target%%$'\t'*}"
  # The window's name as save recorded it. tmux 3.7 and later escape the name
  # new-window -n gives, as rename-window does, so a name that tmux stored
  # escaped gains a backslash for each one on every restore. Earlier versions
  # store the name new-window -n gives as it is. So when the name tmux reports
  # differs, the window is renamed to the name with its escapes undone, which
  # tmux escapes back to the saved one. tmux 3.7 and later refuse a tab or a
  # control character in a name, which an escape in a name saved under an
  # earlier tmux can stand for, and the window then keeps the name tmux gave.
  case "$wname" in
    *\\*)
      local got given
      got="$(tmux_cmd display-message -p -t "$target" '#{window_name}' 2>/dev/null || true)"
      if [ -n "$got" ] && [ "$got" != "$wname" ]; then
        given="$(name_unescaped "$wname")"; given="${given%x}"
        tmux_cmd rename-window -t "$target" "$(tmux_literal "$given")" 2>/dev/null || true
      fi
      ;;
  esac
  panes+=("$(tmux_cmd list-panes -t "$target" -F '#{pane_id}' | head -1)")
  # Build at the size the window was saved at, which a saved layout starts
  # with ("cdd3,178x47,..."). A restore after the server died runs in a
  # detached session, which tmux makes 80x24, too small for the panes that
  # fit before. resize-window sets the window's size by hand, so the option
  # is unset again before anything launches, and tmux sizes the window from
  # the client from then on.
  local lw lh resized=0 i
  read -r lw lh <<<"$(printf '%s' "$layout" | sed -n 's/^[0-9a-fA-F]*,\([0-9][0-9]*\)x\([0-9][0-9]*\),.*/\1 \2/p')"
  if [ -n "$lw" ] && [ "$lw" -le 10000 ] && [ "$lh" -le 10000 ] \
     && tmux_cmd resize-window -t "$target" -x "$lw" -y "$lh" 2>/dev/null; then
    resized=1
  fi
  for ((i = 1; i < ${#launches[@]}; i++)); do
    # split-window splits the active pane, which is the one just made, so
    # without rebalancing every split halves the newest pane until tmux
    # answers "no space for new pane" — six panes in a detached 80-column
    # window. Retiling first gives the split the room of an even share.
    tmux_cmd select-layout -t "$target" tiled 2>/dev/null || true
    pid="$(tmux_cmd split-window -h -t "$target" -c "$(tmux_literal "${cwds[$i]}")" -P -F '#{pane_id}' 2>/dev/null || true)"
    # A failed split must stop here, not leave an empty id for send-keys:
    # `-t ""` resolves to tmux's current pane, so the launch line would be
    # typed into whichever agent already runs there, and the check below would
    # find that agent and report the pane as up. This function runs under
    # `if`, where set -e does not stop a failed command.
    [ -n "$pid" ] || break
    panes+=("$pid")
  done
  for ((; i < ${#launches[@]}; i++)); do
    unbuilt+=("$(printable "${titles[$i]}"): cd $(shell_quote "${cwds[$i]}") && ${launches[$i]}")
  done

  # The saved layout only fits when every saved pane was built. tmux applies
  # a layout with more cells than the window has panes without complaint, as
  # a trimmed copy, so a window rebuilt with fewer panes because some are
  # already live gets an even split instead. One that ran out of room keeps
  # the tiled layout the splits were made in, because an even split puts
  # every pane in one row, and in a window that small each pane would be
  # about a column wide.
  if [ "${#panes[@]}" -gt 1 ]; then
    if [ "${#unbuilt[@]}" -gt 0 ]; then
      tmux_cmd select-layout -t "$target" tiled 2>/dev/null || true
    elif [ -z "$layout" ] || [ "${#panes[@]}" != "$saved_panes" ] ||
         ! tmux_cmd select-layout -t "$target" "$(tmux_arg "$layout")" 2>/dev/null; then
      tmux_cmd select-layout -t "$target" even-horizontal 2>/dev/null || true
    fi
  fi
  [ "$resized" -eq 0 ] || tmux_cmd set-option -w -u -t "$target" window-size 2>/dev/null || true
  tmux_cmd set-option -t "$target" pane-border-status bottom 2>/dev/null || true

  for i in "${!panes[@]}"; do
    tmux_cmd select-pane -t "${panes[$i]}" -T "$(tmux_literal "${titles[$i]}")"
    tmux_cmd send-keys -t "${panes[$i]}" "$(tmux_arg "${launches[$i]}")" C-m
  done

  # Confirm the launches instead of assuming them. send-keys is fire-and-forget
  # into an interactive shell, so whatever that shell resolves `claude` or
  # `codex` to is what runs — a wrapper function, an alias, a PATH without it.
  # The tool has to match too: a pane told to start codex that comes up running
  # claude has not launched what was asked for.
  local waited=0 found pending=() live=() still=()
  pending=("${!panes[@]}")
  while [ "${#pending[@]}" -gt 0 ] && [ "$waited" -lt 20 ]; do
    still=()
    for i in "${pending[@]}"; do
      found="$(agent_pid_for_pane "$(tmux_cmd display-message -p -t "${panes[$i]}" '#{pane_pid}' 2>/dev/null)" 2>/dev/null || true)"
      if [ -n "$found" ] && [ "${found#*$'\t'}" = "${tools[$i]}" ]; then
        live+=("$i")
      else
        still+=("$i")
      fi
    done
    pending=()
    [ "${#still[@]}" -eq 0 ] || pending=("${still[@]}")
    [ "${#pending[@]}" -gt 0 ] || break
    sleep 0.25
    waited=$((waited + 1))
  done

  if [ "${#unbuilt[@]}" -gt 0 ]; then
    echo "  $where: tmux had no room for ${#unbuilt[@]} more pane(s); start each yourself:" >&2
    for i in "${unbuilt[@]}"; do echo "      $i" >&2; done
  fi
  if [ "${#pending[@]}" -eq 0 ] && [ "${#unbuilt[@]}" -eq 0 ]; then
    local note=""
    [ "$pickers" -eq 0 ] || note=" ($pickers via the /resume picker)"
    [ "$continued" -eq 0 ] || note="$note ($continued prompted to continue)"
    [ "$attached" -eq 0 ] || note="$note ($attached attached to a background session)"
    echo "  $where: ${#panes[@]} pane(s)$note"
    return 0
  fi
  if [ "${#pending[@]}" -gt 0 ]; then
    echo "  $where: ${#live[@]} of ${#panes[@]} pane(s) came up; no agent in:" >&2
    for i in "${pending[@]}"; do echo "      $(printable "${titles[$i]}")" >&2; done
  fi
  return 1
}

# Plans a restore from the snapshot file $1, leaving out every pane whose
# session is in the live_agent_panes output $2, and every session but the one
# named $3 when $3 is set. Each pane left out as running is described on a line
# of its own, for cmd_restore to name it. $4 is the listed config directories,
# one on each line. A pane saved on a config directory that is no longer listed
# is left out too, and reported on stderr with the line that starts it by hand.
# So is a pane whose tool is no kind in the table, which a newer copy of this
# tool saved, or someone edited in. A function rather than inline in
# cmd_restore's $(...) for the bash 3.2 reason at snapshot_repos.
restore_plan() {
  local entry kinds=""
  for entry in $AGENT_KINDS; do kinds="$kinds ${entry%%:*}"; done
  TAP_LIVE_PANES="$2" TAP_ONLY_SESSION="$3" TAP_CONFIG_DIRS="$4" TAP_CONFIG_DIRS_FILE="$CONFIG_DIRS_FILE" \
    TAP_AGENT_KINDS="$kinds" \
    "$PY_BIN" -I "$PY_DIR/restore_plan.py" "$1"
}

# Print the sessions restore leaves out because they run, which restore_plan
# described, one on each line of $1. A process that was still exiting when
# restore looked counts as running, so a second restore resumes its session
# once it has gone, while the snapshot still holds it.
#
# $2 is the generation restore read, from --at, or empty for the snapshot.
# A generation doesn't change, so the advice for one holds until the
# generation is pruned. The snapshot is replaced by the next save that runs
# after the restore settles, and it then holds only what runs in this
# server. Every restore that gets this far starts the settle time,
# RESTORE_SETTLE_MINUTES, during which saves leave the snapshot alone, one
# that builds no window included. With no settle time, the next save can come
# at once.
print_running_sessions() {
  local settle="$RESTORE_SETTLE_MINUTES" unit=minutes
  printf '%s' "$1"
  if [ -n "$2" ]; then
    echo "If one of them was still exiting, run tmux-agent-panes restore --at $2 again to resume it."
    return 0
  fi
  case "$settle" in '' | *[!0-9]*) settle=0 ;; *) settle="$((10#$settle))" ;; esac
  if [ "$settle" -gt 0 ]; then
    [ "$settle" -ne 1 ] || unit=minute
    echo "If one of them was still exiting, run tmux-agent-panes restore again within $settle $unit to resume it."
    echo "After that, a save replaces the snapshot. Then use restore --at with the newest generation from before this restore, which list --all shows."
  else
    echo "If one of them was still exiting, run tmux-agent-panes restore again to resume it, before the next save."
    echo "After that save, which replaces the snapshot, use restore --at with the newest generation from before this restore, which list --all shows."
  fi
}

cmd_restore() {
  local only_session="" at="" flag_value continue_busy=0
  while [ $# -gt 0 ]; do
    case "$1" in
      --continue-busy) continue_busy=1 ;;
      --at|--session)
        [ $# -ge 2 ] || die "$1 requires a value"
        case "$2" in
          -*) die "$1 requires a value, got the flag '$2'" ;;
          "") die "$1 requires a value, got an empty one" ;;
        esac
        flag_value="$2"
        case "$1" in
          --at)      at="$flag_value" ;;
          --session) only_session="$flag_value" ;;
        esac
        shift ;;
      -*) die "unknown flag $1" ;;
      *) die "restore takes no snapshot name — it puts back the whole saved state (narrow it with --session <name>)" ;;
    esac
    shift
  done

  if [ -n "$at" ] && ! printf '%s' "$at" | grep -qE '^[0-9]{8}-[0-9]{6}$'; then
    die "--at expects a YYYYMMDD-HHMMSS generation timestamp, got '$at' — try: tmux-agent-panes list"
  fi
  # A save that changes only a status writes no generation, so a generation
  # keeps the statuses from when it was written, which can be days old.
  [ -z "$at" ] || [ "$continue_busy" -eq 0 ] \
    || die "--continue-busy cannot be combined with --at: a generation's pane statuses can be days old"
  local file="$SNAP_DIR/$STATE_NAME.json"
  [ -z "$at" ] || file="$SNAP_DIR/$STATE_NAME.$at.json"
  if [ ! -f "$file" ]; then
    # With nothing saved, say how to start a session instead, such as after a
    # first install. Not inside tmux, where a session already runs, and not for
    # --at, where the snapshot itself may exist. The socket is named and quoted
    # as in the attach command at the end of this function.
    local start_hint=""
    if [ -z "$at" ] && [ -z "${TMUX:-}" ]; then
      start_hint=$'\n'"To start a session: tmux"
      [ -z "$TMUX_SOCKET" ] || start_hint="$start_hint -L $(shell_quote "$TMUX_SOCKET")"
      start_hint="$start_hint new-session"
    fi
    die "no snapshot${at:+ at generation $at} ($file) — nothing has been saved yet$start_hint"
  fi
  # Before anything is read or built from it.
  refuse_newer_snapshot "$file"

  # Sessions already running are subtracted before anything is built: two
  # `claude --resume` on one id means two processes writing one transcript.
  # They are read under the restore lock, so a restore running at the same
  # time can't be resuming them too.
  acquire_restore_lock "$STATE_NAME" || exit 1
  RESTORE_RESUMED_IDS=" "
  load_config_dirs
  local listed="" i
  for ((i = 0; i < ${#EXTRA_DIRS[@]}; i++)); do listed+="${EXTRA_DIRS[$i]}"$'\n'; done
  # The sessions running in this server's panes, then those a registry says
  # run anywhere else, which have no window here.
  local live_map sid
  live_map="$(live_agent_panes
    registry_live_sessions | while IFS= read -r sid; do printf '%s\t\n' "$sid"; done)"
  local plan
  plan="$(restore_plan "$file" "$live_map" "$only_session" "$listed")"
  local skipped unlisted unknown background left_note=""
  read -r skipped unlisted unknown background <<<"${plan%%$'\n'*}" || true
  case "$skipped" in ''|*[!0-9]*) skipped=0 ;; esac
  case "$unlisted" in ''|*[!0-9]*) unlisted=0 ;; esac
  case "$unknown" in ''|*[!0-9]*) unknown=0 ;; esac
  case "$background" in ''|*[!0-9]*) background=0 ;; esac
  [ "$unlisted" -eq 0 ] || left_note="$unlisted pane(s) skipped for a config directory that is no longer listed"
  [ "$unknown" -eq 0 ] || left_note="${left_note:+$left_note, }$unknown pane(s) skipped for an agent this copy doesn't know"
  local plan_rows="" running="" n=0
  case "$plan" in *$'\n'*) plan_rows="${plan#*$'\n'}" ;; esac
  # The first $skipped rows describe the sessions left out as running.
  while [ "$n" -lt "$skipped" ] && [ -n "$plan_rows" ]; do
    running="$running  ${plan_rows%%$'\n'*}"$'\n'
    case "$plan_rows" in *$'\n'*) plan_rows="${plan_rows#*$'\n'}" ;; *) plan_rows="" ;; esac
    n=$((n + 1))
  done

  if [ -z "$plan_rows" ]; then
    # Nothing is built, but the settle time starts all the same, so that a
    # session left out because its process was still exiting can be resumed
    # by running restore again within it. Without it, the next save would
    # replace the snapshot with one that no longer holds the session.
    if [ "$skipped" -gt 0 ]; then
      mkdir -p "$SNAP_DIR"
      : > "$(restore_marker "$STATE_NAME")"
    fi
    if [ "$skipped" -gt 0 ] && [ -n "$left_note" ]; then
      echo "already restored — $skipped session(s) in the snapshot are running ($left_note):"
      print_running_sessions "$running" "$at"
      return 0
    fi
    if [ "$skipped" -gt 0 ]; then
      echo "already restored — all $skipped session(s) in the snapshot are running:"
      print_running_sessions "$running" "$at"
      return 0
    fi
    [ "$unlisted" -eq 0 ] ||
      die "nothing to restore${only_session:+ for session '$only_session'}: $unlisted pane(s) are on a config directory that is no longer listed"
    [ "$unknown" -eq 0 ] ||
      die "nothing to restore${only_session:+ for session '$only_session'}: $unknown pane(s) were saved as an agent this copy doesn't know"
    die "nothing to restore${only_session:+ for session '$only_session'}"
  fi
  # Named before any window is built, because outside tmux restore attaches
  # at the end and doesn't print its summary.
  if [ "$skipped" -gt 0 ]; then
    echo "already running, so not resumed:"
    print_running_sessions "$running" "$at"
  fi

  # Mark the restore in flight so the saves the next few seconds will trigger —
  # one per pane that comes up — do not record a half-rebuilt state. The mark
  # is made again before each window below, because a restore of many windows
  # can outlast the settle time that one mark gives.
  mkdir -p "$SNAP_DIR"

  # Each session is targeted by tmux's id for it, such as $3, not by its name.
  # tmux escapes a name when it stores it, so the name a command gives tmux
  # isn't always the name tmux matches. The ids of the sessions this restore
  # found or made are kept beside their saved names.
  local line sess sess_id widx wname layout saved_panes first_sess="" first_id="" placeholders="" made j given got
  local built=0 failed=0 sess_names=() sess_ids=()
  # The windows for background sessions are the last $background rows, and
  # bg_built counts those built, for the summary.
  local rows_left bg_built=0
  rows_left="$(printf '%s\n' "$plan_rows" | grep -c . || true)"
  while IFS= read -r line; do
    [ -n "$line" ] || continue
    rows_left=$((rows_left - 1))
    # Split the whole row at once. Piping the tail through `tr` into a
    # `while read` doesn't work, because `printf '%s'` emits no trailing
    # newline, so `read` hits EOF and the loop body never runs.
    local fields=()
    IFS=$'\x1e' read -r -a fields <<<"$line"
    [ "${#fields[@]}" -gt 5 ] || continue
    sess="${fields[0]}"; widx="${fields[1]}"; wname="${fields[2]}"; layout="${fields[3]}"
    saved_panes="${fields[4]}"
    local panes=("${fields[@]:5}")
    : > "$(restore_marker "$STATE_NAME")"

    sess_id=""
    for ((j = 0; j < ${#sess_names[@]}; j++)); do
      [ "${sess_names[$j]}" != "$sess" ] || { sess_id="${sess_ids[$j]}"; break; }
    done
    if [ -z "$sess_id" ]; then
      sess_id="$(tmux_cmd display-message -p -t "=$sess:" '#{session_id}' 2>/dev/null || true)"
      if [ -z "$sess_id" ]; then
        # Detached, and remember the window tmux makes with it: an empty shell
        # that would otherwise sit in front of the restored windows. tmux's
        # error names the session, so it is printed through printable.
        # The name is given with tmux's escapes undone, so that tmux, which
        # escapes it again, stores the name save recorded. tmux 3.7 and later
        # refuse a name that holds a control character, which an escape in a
        # name saved under an earlier tmux can stand for. That name is given as
        # saved. So is one that tmux before 3.2, which stores a name as given,
        # finds taken by another session. Only those two answers, an invalid
        # session name and a duplicate session, are retried. Any other failure
        # stops the restore, because tmux 3.2 to 3.6 would escape the saved
        # name again and double its backslashes.
        given="$(name_unescaped "$sess")"; given="${given%x}"
        if ! made="$(tmux_cmd new-session -d -P -F '#{session_id}	#{window_id}' -s "$(tmux_literal "$given")" 2>&1)"; then
          case "$made" in *"invalid session name"* | *"duplicate session"*) ;; *) given="$sess" ;; esac
          if [ "$given" = "$sess" ] ||
            ! made="$(tmux_cmd new-session -d -P -F '#{session_id}	#{window_id}' -s "$(tmux_literal "$sess")" 2>&1)"; then
            printf '%s\n' "$(printable "$made")" >&2
            exit 1
          fi
          given="$sess"
        fi
        sess_id="${made%%$'\t'*}"
        placeholders="${placeholders}${made#*$'\t'}"$'\n'
        # tmux before 3.2 stores a name as given, so there the undone escapes
        # change it. The saved name, as it was, is what that tmux stores.
        if [ "$given" != "$sess" ]; then
          got="$(tmux_cmd display-message -p -t "$sess_id" '#{session_name}' 2>/dev/null || true)"
          [ -z "$got" ] || [ "$got" = "$sess" ] ||
            tmux_cmd rename-session -t "$sess_id" "$(tmux_literal "$sess")" 2>/dev/null || true
        fi
      fi
      sess_names+=("$sess"); sess_ids+=("$sess_id")
    fi
    [ -n "$first_sess" ] || { first_sess="$sess"; first_id="$sess_id"; }

    if restore_one_window "$continue_busy" "$sess_id" "$wname" "$layout" "$saved_panes" "${panes[@]}"; then
      built=$((built + 1))
      [ "$rows_left" -ge "$background" ] || bg_built=$((bg_built + 1))
    else
      failed=$((failed + 1))
      echo "  (incomplete: $(printable "$sess"):$widx '$(printable "$wname")')" >&2
    fi
  done <<<"$plan_rows"

  while IFS= read -r ph; do
    [ -n "$ph" ] || continue
    tmux_cmd kill-window -t "$ph" 2>/dev/null || true
  done <<<"$placeholders"

  local summary="restored $built window(s)"
  if [ "$bg_built" -eq 1 ]; then
    summary="$summary (1 for a background session)"
  elif [ "$bg_built" -gt 1 ]; then
    summary="$summary ($bg_built for background sessions)"
  fi
  [ "$skipped" -eq 0 ] || summary="$summary ($skipped session(s) already running)"
  [ -z "$left_note" ] || summary="$summary ($left_note)"
  [ "$failed" -eq 0 ] || summary="$summary, $failed failed"

  if [ -n "${TMUX:-}" ]; then
    echo "$summary"
    [ "$failed" -eq 0 ] || return 1
    return 0
  fi
  # `exec` replaces the shell, so it takes the real command rather than the
  # tmux_cmd wrapper — a shell function cannot be exec'd. The socket flag and
  # tmux_cmd's -u are therefore spelled out here. On attach, -u also has tmux
  # draw to the terminal in UTF-8 when the locale does not name it.
  local socket_flag=""
  [ -z "$TMUX_SOCKET" ] || socket_flag=" -L $(shell_quote "$TMUX_SOCKET")"
  # An incomplete restore doesn't attach: the panes it couldn't build or start
  # are printed above, and tmux would cover them and replace this process's exit
  # status with its own. The same holds for a pane skipped because its config
  # directory left the list, or because this copy doesn't know its agent: the
  # line about it is printed above, and the next save drops the pane from the
  # snapshot.
  if [ -t 1 ] && [ "$failed" -eq 0 ] && [ -z "$left_note" ]; then
    echo "attaching to $(printable "$first_sess")"
    # exec skips the EXIT trap, so the lock is released here.
    cleanup_restore_lock
    if [ -n "$TMUX_SOCKET" ]; then
      exec tmux -u -L "$TMUX_SOCKET" attach -t "$first_id"
    fi
    exec tmux -u attach -t "$first_id"
  fi
  # The name as tmux has it now, which can differ from the saved one, quoted
  # for a shell to read back, because the line is printed for you to paste. A
  # final ; is escaped for tmux first, as tmux_arg says.
  local attach_name
  attach_name="$(tmux_cmd display-message -p -t "$first_id" '#{session_name}' 2>/dev/null || true)"
  echo "$summary — attach with: tmux${socket_flag} attach -t $(shell_quote "$(tmux_arg "${attach_name:-$first_sess}")")"
  [ "$failed" -eq 0 ] || return 1
}
