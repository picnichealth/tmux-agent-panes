# shellcheck shell=bash
# tmux-agent-panes: the save command. bin/tmux-agent-panes sources this file.

# Replace with a space each control character in $1, which would corrupt the
# rows file cmd_save builds: it is tab-delimited and newline-separated, Python
# reads a carriage return in it as a newline, and the rows restore reads are
# \x1f-joined and \x1e-separated. A value that reaches a row without this
# shifts every field after itself, or splits one pane into two. The Python that
# reads the rows replaces the Unicode line separators too, because a bash
# pattern can't be relied on to match a multibyte character.
sanitize_field() {
  printf '%s' "${1//[[:cntrl:]]/ }"
}

# Print the main checkout that directory $1 belongs to, or nothing.
#
# A linked worktree and a subdirectory both report the checkout's own git dir as
# their common one, so this maps either back to a single directory that outlives
# them. Saved next to the cwd so `restore` has somewhere sensible to land when
# the saved directory is gone by the time it runs, usually a worktree deleted
# after the snapshot was written. $HOME is not a directory anyone wants a
# resumed session to open in.
#
# NOT a normalization of the saved cwd: an engineer who launches claude from a
# worktree means it, and rewriting their cwd to the main checkout would break
# them to fix the other convention.
repo_root_for_dir() {
  local common
  [ -n "$1" ] && [ -d "$1" ] || return 0
  common="$(cd "$1" 2>/dev/null && git rev-parse --git-common-dir 2>/dev/null)" || return 0
  [ -n "$common" ] || return 0
  # git answers with a path relative to the directory it was asked about unless
  # told otherwise, and the flag that tells it otherwise — --path-format —
  # arrived in git 2.31. Resolving the relative answer here instead keeps this
  # working on the older git a macOS machine may still ship, where the flag
  # would be rejected and every pane would silently record no checkout.
  #
  # Resolving it means collapsing it, not just joining it. Inside a main
  # checkout git answers relative to where it was asked: `.git` at the root but
  # `../.git` one directory down, so joining alone yields `<dir>/..` — a path
  # that works while <dir> exists and fails the moment it does not, which is the
  # one case the recorded checkout is here for. `pwd -P` collapses it while the
  # directory is still there to collapse against.
  case "$common" in /*) ;; *) common="$1/$common" ;; esac
  common="$(cd "$(dirname "$common")" 2>/dev/null && pwd -P)" || return 0
  [ -n "$common" ] || return 0
  # A checkout, not merely a directory git named. Inside a submodule the common
  # dir is <superproject>/.git/modules/<name>, and in a bare repo it is the repo
  # itself — both exist, so restore's own [ -d ] test would accept either and
  # open a pane inside .git/modules.
  [ -e "$common/.git" ] || return 0
  printf '%s\n' "$common"
}

cmd_save() {
  # save always records the whole server, so an argument such as --session
  # would be ignored, and the save would replace the snapshot all the same.
  [ $# -eq 0 ] || die "save takes no arguments — it records the whole tmux server, got '$(printable "$1")'"
  # Checked before it is used, because a value that isn't a number would read
  # as "still settling" on every save after a restore, and nothing would say so.
  case "$RESTORE_SETTLE_MINUTES" in
    '' | *[!0-9]*) die "TMUX_AGENT_PANES_RESTORE_SETTLE_MINUTES must be a whole number of minutes, got '$RESTORE_SETTLE_MINUTES'" ;;
  esac
  # Checked before anything is written. prune_generations keeps this many, so
  # 0, which can read as "no limit", would delete every generation, the one
  # this save writes included.
  case "$KEEP_GENERATIONS" in
    '' | *[!0-9]*) die "TMUX_AGENT_PANES_KEEP_GENERATIONS must be a whole number of 1 or more, got '$(printable "$KEEP_GENERATIONS")'" ;;
  esac
  [ "$((10#$KEEP_GENERATIONS))" -ge 1 ] ||
    die "TMUX_AGENT_PANES_KEEP_GENERATIONS must be a whole number of 1 or more, got '$KEEP_GENERATIONS'"
  # Without its leading zeros, because the array slice in prune_generations
  # reads 08 as an octal number and fails.
  KEEP_GENERATIONS="$((10#$KEEP_GENERATIONS))"
  mkdir -p "$SNAP_DIR"
  load_config_dirs

  # A restore is still bringing windows up, so the state is halfway to being
  # itself. Saving now would record the half-built version over the thing being
  # restored from.
  if restore_settling "$STATE_NAME"; then
    echo "skip: restored moments ago and still settling — leaving the snapshot untouched"
    return 0
  fi

  # The walk below sends its errors to /dev/null, so a server that is not there
  # reads as a server holding nothing. Neither one touches the snapshot, so
  # this probe doesn't decide what gets recorded: it only separates a loud
  # error from a quiet skip. Typing `save` on a machine with no tmux server at
  # all is a mistake worth an error, while a live server holding no agent panes
  # is an ordinary thing for the daemon to find and is reported as a skip.
  tmux_cmd list-panes -a >/dev/null 2>&1 ||
    die "no tmux server is running — nothing to snapshot"

  # Every agent pane on the server, in one walk. Panes that run no agent in
  # the table of kinds are skipped, and a window left with none is not recorded — the tool
  # maps agent sessions to panes, and a plain shell has nothing to resume.
  #
  # Captured before the loop rather than piped into it, so a walk that fails is
  # distinguishable from a server holding nothing. Inside a process substitution
  # the exit status never reaches the loop, so a server that stops answering
  # between the probe above and this call would otherwise be reported as a
  # server holding no agent panes.
  #
  # The pane's directory isn't in this listing. pane_path_of reads it for each
  # agent pane, and says why. A window name keeps its tabs, so it is read from
  # the layouts below instead. tmux escapes a session name and refuses a title
  # with a control character, so the title can come last, where `read` gives
  # it the rest of the line.
  #
  # The title can be empty, and `read` treats two tabs in a row as one, which
  # would move a field after it. So the title comes with an `x` in front of
  # it, which the loop strips. The session's group, empty for a session in no
  # group, comes with a `g` in front for the same reason.
  local panes_raw
  panes_raw="$(tmux_cmd list-panes -a -F '#{session_name}	#{window_index}	#{pane_id}	#{pane_pid}	g#{session_group}	x#{pane_title}' 2>/dev/null)" ||
    die "could not read panes from the tmux server — leaving the snapshot untouched"

  # tmux lists a pane once for each session that shows its window: each
  # session of a group, such as one `tmux new-session -t work` makes for a
  # second view of `work`, and each session a window is linked into. A pane
  # recorded under two sessions is restored twice, and the second copy opens
  # the /resume picker on a session the first copy resumed. So the loop keeps
  # each pane once. It keeps the pane under the session its group is named
  # after, which is the session the others were made from, when that session
  # lists it. Otherwise it keeps the pane under the first session that lists
  # it. Strings rather than arrays, because bash 3.2 has no associative ones.
  local owned=" " seen=" " sess widx pane_id pane_pid group
  while IFS=$'\t' read -r sess widx pane_id pane_pid group _; do
    [ "$sess" != "${group#g}" ] || owned+="$pane_id "
  done <<<"$panes_raw"

  # What the previous snapshot recorded, as "<session id><tab><checkout>" lines.
  # A session launched inside a worktree that has since been deleted has no
  # surviving directory to ask git about — its launch directory and the one it
  # is in now are the same missing path — so this save would resolve no checkout
  # for it and restore would drop the pane in $HOME, which is the outcome the
  # field exists to avoid. Reading the snapshot this save is about to replace
  # lets the field only ever improve across saves rather than degrade, and the
  # daemon re-saving every five minutes is what makes that the common path
  # rather than a corner.
  #
  # Read outside the snapshot lock, deliberately. That lock is taken after the
  # pane walk, and hoisting it above this read would hold it across the whole
  # walk — around a second for a handful of panes, on a path the SessionStart
  # hook allows ten. What an unlocked read can cost is bounded to losing an
  # improvement: a save that read a superseded snapshot carries an older
  # checkout forward, and only for a pane where nothing fresh resolved at all.
  # It cannot overwrite a checkout this save did resolve.
  local prev_repos=""
  prev_repos="$(snapshot_repos "$SNAP_DIR/$STATE_NAME.json" 2>/dev/null || true)"

  local rows="" total=0 unresolved=0 unidentified=0 substantive=0 isolated=0 ambiguous=0
  # The session id of each Claude pane, so that a background session one of
  # them attaches to isn't recorded again as a background session.
  local pane_sids=" "
  local pane_path pane_title agent cpid tool uuid sname scwd sstatus cfg info info_rc active lcwd lcwd_rc live_cwd srepo
  while IFS=$'\t' read -r sess widx pane_id pane_pid group pane_title; do
    [ -n "$pane_pid" ] || continue
    case "$seen" in *" $pane_id "*) continue ;; esac
    if [ "$sess" != "${group#g}" ]; then
      case "$owned" in *" $pane_id "*) continue ;; esac
    fi
    seen+="$pane_id "
    pane_title="${pane_title#x}"
    agent="$(agent_pid_for_pane "$pane_pid" || true)"
    [ -n "$agent" ] || continue
    IFS=$'\t' read -r cpid tool <<<"$agent"
    pane_path="$(pane_path_of "$pane_id")"
    uuid="" sname="" scwd="" sstatus="" cfg="" info="" info_rc=0
    info="$("agent_${tool}_session_for_pid" "$cpid" "$pane_title" "$pane_path")" || info_rc=$?
    [ "$tool" != claude ] || [ -z "${info%%$'\x1f'*}" ] || pane_sids+="${info%%$'\x1f'*} "
    # Only the Claude kind returns 3 and 4 today, for a pane on a config
    # directory that is neither the default nor listed, and for one that two
    # config directories hold.
    if [ "$info_rc" -eq 3 ]; then
      isolated=$((isolated + 1))
      continue
    fi
    # Recording the pane under either directory would be a guess, and a
    # wrong one brings the pane back on another account.
    if [ "$info_rc" -eq 4 ]; then
      ambiguous=$((ambiguous + 1))
      echo "  warn: pane $pane_id ('$(printable "$pane_title")') runs a session whose registry entry more than one config directory holds, because they share one sessions folder — not saved" >&2
      continue
    fi
    total=$((total + 1))
    [ -z "$info" ] || IFS=$'\x1f' read -r uuid sname scwd sstatus cfg <<<"$info"
    # Settle the fallbacks BEFORE the launch directory replaces them. The
    # warnings below have to name the directory actually recorded rather than
    # an empty string, and srepo needs a directory that still exists to ask git
    # about. The pane path is the weakest of the three: it is the pane's SHELL
    # cwd, which a failed restore leaves sitting in the directory it tried.
    [ -n "$scwd" ] || scwd="$pane_path"
    live_cwd="$scwd"
    # The registry's cwd is where the session is now; the transcript's first
    # entry is where it was launched, which is what a restore has to reproduce.
    # See launch_cwd_for_session.
    lcwd="" lcwd_rc=0
    if [ -n "$uuid" ]; then
      lcwd="$("agent_${tool}_launch_cwd" "$uuid" "$cfg")" || lcwd_rc=$?
    fi
    if [ -n "$lcwd" ]; then
      scwd="$(sanitize_field "$lcwd")"
    elif [ "$lcwd_rc" -eq 2 ]; then
      echo "  warn: pane $pane_id ('$(printable "${sname:-$pane_title}")') has a transcript with no cwd in its first 200 lines — recording $(printable "$scwd"), which is where the session is now rather than where it was launched" >&2
    elif [ "$lcwd_rc" -eq 3 ]; then
      echo "  warn: pane $pane_id ('$(printable "${sname:-$pane_title}")') has a transcript that could not be read — recording $(printable "$scwd"), which is where the session is now rather than where it was launched" >&2
    fi
    # A launch directory is recorded even when it has been deleted, because a
    # worktree is recreated under the same path often enough that a restore
    # should prefer it. The checkout below is what keeps that case working, so
    # ask about the launch directory first and fall back to the directory the
    # session is in now once the launch one is gone: git answers nothing about a
    # path that no longer exists, and an empty checkout field drops restore back
    # to $HOME, which is the outcome this field exists to avoid.
    srepo="$(sanitize_field "$(repo_root_for_dir "$scwd")")"
    [ -n "$srepo" ] || srepo="$(sanitize_field "$(repo_root_for_dir "$live_cwd")")"
    if [ -z "$srepo" ] && [ -n "$uuid" ] && [ -n "$prev_repos" ]; then
      srepo="$(sanitize_field "$(awk -F'\t' -v id="$uuid" '$1 == id { print $2; exit }' <<<"$prev_repos")")"
      # A carried value clears the same bar a fresh one does. repo_root_for_dir
      # refuses to produce a <superproject>/.git/modules path, and without this
      # check an older snapshot holding one would carry it forward on every
      # save. It is also the only way a carried value can be dropped: re-testing lets
      # a later save clear one whose directory has since stopped being a
      # checkout, instead of keeping it for as long as the pane lives.
      { [ -d "$srepo" ] && [ -e "$srepo/.git" ]; } || srepo=""
    fi
    if [ -z "$uuid" ] && [ -z "$sname" ]; then
      unresolved=$((unresolved + 1))
      echo "  warn: pane $pane_id ('$(printable "$pane_title")') $("agent_${tool}_unresolved_note")" >&2
    fi
    # A pane whose session id would not resolve is recorded, but it does not
    # count toward `substantive`, so on its own it cannot carry a save past the
    # fresh-session skip below. A claude that started a second or two ago is
    # such a pane, because it has not written its registry entry yet, and
    # counting it would let that one pane, which restore cannot resume, replace
    # the whole snapshot. An unidentified pane is no evidence that anything is
    # worth keeping, which is the same call the no-agent-panes skip below makes.
    # `active` stays 1 because nothing shows the session was never prompted.
    active=0
    if [ -z "$uuid" ]; then
      unidentified=$((unidentified + 1)); active=1
    elif "agent_${tool}_has_activity" "$uuid" "$cfg"; then
      substantive=$((substantive + 1)); active=1
    fi
    # Every field goes through sanitize_field, which the row's format needs.
    local field row=""
    for field in "$sess" "$widx" "$uuid" "$sname" "$scwd" "$srepo" "$pane_title" "$active" "$tool" "$sstatus" "$cfg"; do
      row+="${row:+$'\t'}$(sanitize_field "$field")"
    done
    rows+="$row"$'\n'
  done <<<"$panes_raw"

  # A save that found no agent panes is ignored, whatever the reason. A zero
  # can mean you closed them all, or that this tmux server came up after a
  # reboot and nothing has been restored into it yet, and nothing here tells
  # those apart reliably. The zero that costs something is the second one,
  # because recording it replaces the snapshot the restore was going to read.
  #
  # So the snapshot never shrinks to empty. Closing every agent pane on purpose
  # leaves the last non-empty snapshot in place, and the next save that finds at
  # least one agent pane replaces it. That is the accepted cost of never losing
  # a snapshot to a zero that meant "not restored yet".
  if [ "$total" -eq 0 ]; then
    if [ "$isolated" -gt 0 ]; then
      echo "skip: the only claude pane(s) run against a private CLAUDE_CONFIG_DIR and are never snapshotted — leaving the snapshot untouched"
    elif [ "$ambiguous" -gt 0 ]; then
      echo "skip: the only claude pane(s) run against config directories that share one sessions folder, so none was saved — leaving the snapshot untouched"
    else
      echo "skip: no agent panes — leaving the snapshot untouched"
    fi
    return 0
  fi

  # Every pane is a brand-new, never-prompted session or one this save could not
  # identify. That is what a workspace looks like just after a reboot has
  # auto-started one, and recording it would replace the snapshot you are about
  # to restore from.
  if [ "$total" -gt 0 ] && [ "$substantive" -eq 0 ]; then
    if [ "$unidentified" -gt 0 ]; then
      echo "skip: $unidentified of $total agent pane(s) could not be identified, and none holds a prompted session — leaving the snapshot untouched"
    else
      echo "skip: all $total agent pane(s) are fresh, empty sessions — leaving the snapshot untouched"
    fi
    return 0
  fi

  # Each live Claude background session that no pane of the server attaches
  # to, such as a /fork whose pane never opened. tmux lists no pane for it, so
  # the walk above can't find it. It is recorded beside the sessions, as a
  # tab-delimited row of its own, and restore opens a window for it. It
  # doesn't count toward the skips above: a server with no agent pane, or only
  # fresh ones, is skipped as before.
  local bg_rows="" bg_count=0 bg_line bg_sid bg_job bg_name bg_cwd bg_cfg
  while IFS= read -r bg_line; do
    [ -n "$bg_line" ] || continue
    IFS=$'\x1f' read -r bg_sid bg_job bg_name bg_cwd bg_cfg <<<"$bg_line"
    row=""
    for field in "$bg_sid" "$bg_job" "$bg_name" "$bg_cwd" "$bg_cfg"; do
      row+="${row:+$'\t'}$(sanitize_field "$field")"
    done
    bg_rows+="$row"$'\n'
    bg_count=$((bg_count + 1))
  done < <(paneless_bg_sessions "$pane_sids")

  acquire_snapshot_lock "$STATE_NAME" ||
    die "timed out waiting for the snapshot lock ($SNAP_DIR/$STATE_NAME.lock) — remove it if no save is running"

  local primary="$SNAP_DIR/$STATE_NAME.json"
  # Saves are serialised by the lock we now hold, so any staged file still here
  # belongs to a save that was killed before it could rename or delete its own.
  # The glob covers both dot-prefixed shapes a save can leave: the staged file
  # this function names itself, and the mkstemp scratch file the python below
  # renames onto it. Nothing ever reads either, and GEN_GLOB matches neither,
  # because a generation carries no leading dot — but without this sweep a
  # killed save leaks one permanently.
  rm -f "$SNAP_DIR/.$STATE_NAME".*.json
  local staged="$SNAP_DIR/.$STATE_NAME.staged.$$.json"
  # Held in a script-level variable so the EXIT trap clears it. Removing it only
  # on the success path would leave one copy of the pane-to-session map behind
  # per failed save, and the timer runs a save every few minutes.
  SAVE_ROWSFILE="$(mktemp)"
  local rowsfile="$SAVE_ROWSFILE"
  printf '%s' "$rows" > "$rowsfile"

  # Layouts are fetched for every window in one call, rather than for each
  # pane. Its failure is fatal for the same reason the walk's is: an empty
  # result reads as every window having no layout, and every window would then
  # be written with an empty one, costing the geometry of a restore.
  local layouts
  # The window's name comes last, because tmux prints it with any tab in it,
  # and the Python below splits each line into four fields at most.
  layouts="$(tmux_cmd list-windows -a -F '#{session_name}	#{window_index}	#{window_layout}	#{window_name}' 2>/dev/null)" ||
    die "could not read window layouts from the tmux server — leaving the snapshot untouched"

  # The snapshot records its format as "version", SNAPSHOT_VERSION. The rules
  # for changing the format:
  # - Adding an optional field keeps the version. Every reader looks a field up
  #   with a default, so an older copy ignores the new field, and a newer copy
  #   reads a snapshot written without it.
  # - Renaming or removing a field, or changing what one means, bumps the
  #   version, and the same change teaches every reader the version before it,
  #   so a snapshot written before an upgrade still restores.
  # - A new field that an older copy must not ignore also takes a new version,
  #   written only for a snapshot that holds the field. Format 2 is format 1
  #   plus a pane's `config_dir`. A copy that reads only format 1 would ignore
  #   the field and bring the pane back on the default config directory, which
  #   can be another account, so it has to refuse the snapshot. A snapshot with
  #   no such pane is still written as format 1, and every copy reads it.
  # - The same goes for a pane of a kind that formats 1 and 2 don't have. A
  #   copy that reads only those knows Claude and Codex, and can start any
  #   other pane as Claude. So a snapshot with a pane of a later kind is
  #   format 3.
  # - Format 4 adds "background", a list of the Claude background sessions
  #   that no pane attaches to. A copy that reads only formats 1 to 3 would
  #   ignore it and leave those sessions out of a restore without a word, so
  #   a snapshot that holds one is format 4.
  # - A snapshot with no "version" is version 1. Every snapshot written before
  #   the field existed has that format.
  # - restore and list refuse a snapshot newer than this copy reads, and say to
  #   update. save still writes over one, deliberately: the newer copy wrote a
  #   generation of each change it saved, so the newer file isn't lost, and a
  #   save that refused would leave the timer saving nothing.
  TAP_LAYOUTS="$layouts" TAP_SNAPSHOT_VERSION="$SNAPSHOT_VERSION" TAP_BACKGROUND="$bg_rows" \
    "$PY_BIN" -I "$PY_DIR/cmd_save.py" "$staged" "$rowsfile"
  cleanup_save_rowsfile

  local win_count pane_count
  win_count="$("$PY_BIN" -I -c 'import json,sys; d=json.load(open(sys.argv[1])); print(sum(len(s["windows"]) for s in d["sessions"]))' "$staged")"
  pane_count="$("$PY_BIN" -I -c 'import json,sys; d=json.load(open(sys.argv[1])); print(sum(len(w["panes"]) for s in d["sessions"] for w in s["windows"]))' "$staged")"

  local bg_note=""
  [ "$bg_count" -eq 0 ] || bg_note=", and $bg_count background session(s) with no pane"
  if [ -f "$primary" ] && cmp -s "$staged" "$primary"; then
    rm -f "$staged"; release_snapshot_lock
    echo "saved $pane_count pane(s) in $win_count window(s)$bg_note -> $primary"
    echo "  (content unchanged — no new generation)"
    return 0
  fi

  # The snapshot keeps the fresher status, because that is what restore
  # --continue-busy reads. A generation is not written for it: a status flips
  # every few minutes, and a generation per flip would push the newest 30
  # layouts out of the undo history within hours.
  if [ -f "$primary" ] && snapshots_match_except_status "$staged" "$primary"; then
    mv -f "$staged" "$primary"; release_snapshot_lock
    echo "saved $pane_count pane(s) in $win_count window(s)$bg_note -> $primary"
    echo "  (only a pane status changed — no new generation)"
    return 0
  fi

  mv -f "$staged" "$primary"
  write_generation "$primary" "$STATE_NAME" >/dev/null ||
    die "could not write a generation for the snapshot"
  release_snapshot_lock
  echo "saved $pane_count pane(s) in $win_count window(s)$bg_note -> $primary"
  [ "$unresolved" -eq 0 ] || echo "  ($unresolved pane(s) saved without a session id — see warnings)"
  prune_generations "$STATE_NAME"
}
