# shellcheck shell=bash
# tmux-agent-panes: the doctor command. bin/tmux-agent-panes sources this
# file.

# The JSON that `doctor --json` prints, built from what cmd_doctor collected.
# Every value arrives as an argument or in the environment, never pasted into
# source, so a path or a name with quotes, newlines or control characters
# can't break the output. The arguments are the findings, three to a finding:
# problem or warning, its code, its message. A finding of kind `snapshot`
# marks where the snapshot check's own findings, in TAP_DOCTOR_SNAPSHOT, go.
doctor_json() {
  "$PY_BIN" -I "$PY_DIR/doctor_json.py" "$@"
}

# How many of this user's timers this process can see, or nothing when ps
# fails. A timer is matched by the command line the timer's own
# timer_script_of matches. A timer's forked subshells carry its command line
# until they exec, so a match whose parent also matches is one of those.
# Another user's timer saves that user's tmux server to that user's
# snapshots, so it isn't counted.
timer_count() {
  local rows
  rows="$(ps -A -ww -o uid= -o pid= -o ppid= -o args= 2>/dev/null)" || return 0
  printf '%s\n' "$rows" | "$PY_BIN" -I "$PY_DIR/timer_count.py" || true
}

# Whether the copy of the tool whose script is $1 has the same files in its
# lib/tmux-agent-panes as this copy, found the way the entry point finds its
# own, through any symlink. A copy whose script matches this one sources the
# same list of files, so only this copy's files are compared, and a file only
# the other copy has, such as a stray .DS_Store, doesn't count. A missing
# directory or file makes cmp fail, so that copy differs.
lib_matches_copy() {
  local theirs f
  theirs="$(lib_dir_of "$1")" || return 1
  for f in "$LIB_DIR"/*.sh "$LIB_DIR"/py/*.py; do
    cmp -s "$f" "$theirs/${f#"$LIB_DIR"/}" 2>/dev/null || return 1
  done
}

cmd_doctor() {
  local problems=0 as_json=0 arg
  for arg in "$@"; do
    case "$arg" in
      --json) as_json=1 ;;
      *) die "doctor: unknown option '$(printable "$arg")' (use --json)" ;;
    esac
  done
  load_config_dirs
  # Every finding has a code, which --json reports and the README lists. A
  # problem is a WARN line, and makes doctor exit non-zero. A warning is an
  # info line about a state worth knowing. The info lines that only give a
  # count have no code, because the JSON carries the count in a field. With
  # --json nothing is printed: each finding goes into `found`, three entries
  # to a finding, for doctor_json.
  local found=() found_last=0
  doctor_note() {
    found+=("$1" "$2" "$3")
    found_last=1
  }
  say_ok() {
    found_last=0
    [ "$as_json" -eq 1 ] || printf '  ok    %s\n' "$*"
  }
  # say_warn <code> <message>
  say_warn() {
    local code="$1"; shift
    problems=$((problems + 1))
    if [ "$as_json" -eq 1 ]; then doctor_note problem "$code" "$*"
    else printf '  WARN  %s\n' "$*"; fi
  }
  # say_warn_uncounted <code> <message>: printed as a WARN line, but recorded as
  # a warning, not a problem, so it leaves the exit status alone.
  say_warn_uncounted() {
    local code="$1"; shift
    if [ "$as_json" -eq 1 ]; then doctor_note warning "$code" "$*"
    else found_last=0; printf '  WARN  %s\n' "$*"; fi
  }
  # say_info <code> <message>
  say_info() {
    local code="$1"; shift
    found_last=0
    if [ "$as_json" -eq 0 ]; then printf '  --    %s\n' "$*"
    elif [ -n "$code" ]; then doctor_note warning "$code" "$*"; fi
  }
  # A line that continues the finding above it. It is printed indented, or,
  # with --json, added to that finding's message as a line of its own.
  say_more() {
    if [ "$as_json" -eq 0 ]; then printf '          %s\n' "$*"
    elif [ "$found_last" -eq 1 ]; then found[${#found[@]} - 1]="${found[${#found[@]} - 1]}"$'\n'"$*"; fi
  }
  # say_info_under <code> <subject> <message>: an info line that continues the
  # line above it, printed indented. With --json it is a warning of its own,
  # so its message starts with the subject the line above named.
  say_info_under() {
    local code="$1" subject="$2"; shift 2
    found_last=0
    if [ "$as_json" -eq 0 ]; then printf '  --      %s\n' "$*"
    else doctor_note warning "$code" "$subject: $*"; fi
  }
  # The same, printed as an info line under a WARN line is.
  say_more_info() {
    if [ "$as_json" -eq 0 ]; then printf '  --      %s\n' "$*"
    elif [ "$found_last" -eq 1 ]; then found[${#found[@]} - 1]="${found[${#found[@]} - 1]}"$'\n'"$*"; fi
  }
  # The `~` that stands in for $HOME in the paths below comes from a variable.
  # Written into the replacement as `\~`, bash 3.2 prints the backslash too,
  # and a bare `~` is expanded back to $HOME by later versions.
  local tilde='~'

  local self; self="$(cd "$(dirname "$0")" && pwd)/$(basename "$0")"
  if [ "$as_json" -eq 0 ]; then
    echo "tmux-agent-panes doctor"
    echo
    echo "running from: $self"
  fi

  # 1. Preconditions. A missing python3 is the one that breaks everything.
  # The script stops at load without it, so this check can't fail here.
  if command -v python3 >/dev/null 2>&1; then say_ok "python3 present"
  else say_warn python3_missing "python3 missing — every subcommand will fail"; fi
  if command -v tmux >/dev/null 2>&1; then say_ok "tmux present"
  else say_warn tmux_missing "tmux missing"; fi
  # Without pgrep, save can't walk a pane's processes to its agent, so every
  # save finds no agent panes and skips.
  if command -v pgrep >/dev/null 2>&1; then say_ok "pgrep present"
  else say_warn pgrep_missing "pgrep missing — save can't find the agent in a pane, so it saves nothing (install procps)"; fi

  # 2. Shadowing. Another copy earlier on PATH runs instead of this one, and
  # nothing says so.
  # Only a copy whose CONTENT differs, in its script or in its lib/ files, is
  # a problem. Running this from a git worktree while PATH points at the main
  # checkout resolves to a different path but the same files, which is
  # routine and not worth a warning.
  local onpath
  onpath="$(type -P tmux-agent-panes 2>/dev/null || true)"
  if [ -z "$onpath" ]; then
    say_info not_on_path "tmux-agent-panes is not on PATH (running by explicit path is fine)"
  elif [ "$onpath" -ef "$self" ] 2>/dev/null; then
    say_ok "PATH resolves tmux-agent-panes to this same script"
  elif cmp -s "$onpath" "$self" 2>/dev/null && lib_matches_copy "$onpath"; then
    say_info path_identical_copy "PATH resolves tmux-agent-panes to an identical copy at $onpath"
  # Not `grep -q`: stopping at the match closes the pipe while `head` may still
  # be writing, and under pipefail its SIGPIPE would fail a marked hand-off.
  elif head -n 20 "$onpath" 2>/dev/null | grep '^# tmux-agent-panes-handoff' >/dev/null; then
    # A small script that runs an installed release, such as one a team keeps
    # on PATH while it switches to releases. Its content differs by design, so
    # what matters is the version it runs. The marker decides whether doctor
    # runs that script at all: a copy without it is never run.
    local theirs tbin
    tbin="$(command -v timeout || command -v gtimeout || true)"
    if [ -n "$tbin" ]; then
      theirs="$("$tbin" 10 "$onpath" --version 2>/dev/null || true)"
    else
      theirs="$("$onpath" --version 2>/dev/null || true)"
    fi
    if [ "$theirs" = "tmux-agent-panes $VERSION" ]; then
      say_ok "PATH resolves tmux-agent-panes to a hand-off at $onpath, which runs this version ($VERSION)"
    else
      say_warn path_handoff_version "PATH resolves tmux-agent-panes to a hand-off at $onpath that runs ${theirs:-a copy that reported no version}, not $VERSION"
      say_more_info "that one, not this, is what your shell runs"
    fi
  else
    say_warn path_shadowed "PATH resolves tmux-agent-panes to a copy with DIFFERENT content: $onpath"
    say_more_info "that one, not this, is what your shell runs"
    say_more_info "(a hook that calls this script by its full path is unaffected)"
  fi

  # 3. Is the save hook wired up at all? Either a hook written into a settings
  # file, or the Claude Code plugin, which carries its own. Checked in the
  # settings files that a session started in this directory loads, as Claude
  # Code's settings page describes them, so doctor answers for sessions
  # started where it runs. A hook in some other project's settings only fires
  # there, and is not looked for. The files, with later ones taking
  # precedence:
  #   - the user settings file.
  #   - the shared project file, .claude/settings.json, from this directory
  #     only. A session started in a subdirectory doesn't read the one at the
  #     root of its checkout.
  #   - the local project file, .claude/settings.local.json, in this
  #     directory. Versions of Claude Code before 2.1.211 kept it there, and
  #     later ones still read it.
  #   - the local project file at the root of the git checkout, or in a linked
  #     worktree at the root of the main checkout. Only Claude Code 2.1.211
  #     and later read it there. doctor doesn't check the version, so it reads
  #     the file either way. Outside git, and when that root is $HOME, the
  #     local file is read from this directory only.
  #   - the managed settings files, which take precedence over the rest:
  #     see claude_managed_files.
  # The page also keeps the local file in the starting directory when the
  # root, or its .git or .claude entry, belongs to another user. doctor
  # doesn't check that.
  local hook_found=0 kind a b c d plugin_installed="" plugin_here="" plugin_enabled="" plugin_enabled_in="" plugin_forced=""
  # The settings files whose SessionStart hooks save, the ones of those whose
  # matcher leaves out a session start, and disableAllHooks as the last file
  # that sets it leaves it. They are reported once every file is read, because
  # a later file can turn every hook off.
  local hook_files="" narrow_hooks="" conditional_hooks="" hooks_off="" hooks_off_in=""
  # The same for managed settings: the files whose save hooks run, whether
  # the disableAllHooks above comes from one, and the one that sets
  # allowManagedHooksOnly.
  local managed_hook_files="" hooks_off_managed=0 managed_only_in="" managed_files=()
  while IFS= read -r a; do managed_files+=("$a"); done < <(claude_managed_files)
  local git_out top="" common="" main_root="" local_root="$PWD" projects
  local settings_files=("$HOME/.claude/settings.json" "$PWD/.claude/settings.json" "$PWD/.claude/settings.local.json")
  # git prints the checkout's top, then its shared git directory, relative to
  # this one. In a linked worktree that directory is the main checkout's .git.
  git_out="$(git -C "$PWD" rev-parse --show-toplevel --git-common-dir 2>/dev/null || true)"
  top="${git_out%%$'\n'*}"
  case "$git_out" in *$'\n'*) common="$(cd "$PWD" && cd "${git_out#*$'\n'}" 2>/dev/null && pwd -P || true)" ;; esac
  if [ -n "$top" ]; then
    main_root="$top"
    case "$common" in */.git) main_root="${common%/.git}" ;; esac
    [ "$main_root" -ef "$HOME" ] || local_root="$main_root"
  fi
  [ "$local_root" -ef "$PWD" ] || settings_files+=("$local_root/.claude/settings.local.json")
  # The directories whose project installs of the plugin count here. Claude
  # Code's worktrees page says a project install from the main checkout also
  # loads in its worktrees.
  projects="$PWD"$'\n'"$top"$'\n'"$main_root"
  while IFS=$'\t' read -r kind a b c d; do
    case "$kind" in
      hook) hook_files+="$a"$'\n' ;;
      managed-hook) managed_hook_files+="$a"$'\n' ;;
      narrow) narrow_hooks+="$a"$'\t'"$b"$'\t'"$c"$'\n' ;;
      conditional) conditional_hooks+="$a"$'\n' ;;
      disable) hooks_off="$b"; hooks_off_in="$a"; hooks_off_managed=0 ;;
      managed-disable) hooks_off="$b"; hooks_off_in="$a"; hooks_off_managed=1 ;;
      managed-only) if [ "$b" = true ]; then managed_only_in="$a"; else managed_only_in=""; fi ;;
      unreadable) say_warn settings_unreadable "${a/#$HOME/$tilde} is not valid JSON — its hooks and plugin settings can't be checked, and Claude Code may not apply them" ;;
      # Later files take precedence, as they do in Claude Code: local over
      # project over user.
      enabled) plugin_enabled="$b"; plugin_enabled_in="$a"; plugin_forced="" ;;
      managed-enabled) plugin_enabled="$b"; plugin_enabled_in="$a"; plugin_forced="$b" ;;
      installed) plugin_installed="$a${b:+ $b}${c:+, $c scope}"; plugin_here="$d" ;;
    esac
  done < <(claude_hook_sources "${CLAUDE_CODE_PLUGIN_CACHE_DIR:-$HOME/.claude/plugins}/installed_plugins.json" "$projects" "${settings_files[@]}" \
    --managed ${managed_files[@]+"${managed_files[@]}"})
  # Claude Code's settings reference says disableAllHooks in managed settings
  # turns off every hook, managed ones included. In any other file it turns
  # off the hooks in user, project and local settings and the plugins' hooks,
  # and leaves the managed hooks and a plugin that managed settings enable.
  # allowManagedHooksOnly, which only managed settings can set, leaves the
  # same ones. others_off is 1 when only those run, and all_off when none do.
  local all_off=0 others_off=0
  if [ "$hooks_off" = true ]; then
    others_off=1
    [ "$hooks_off_managed" -eq 0 ] || all_off=1
  fi
  [ -z "$managed_only_in" ] || others_off=1
  if [ "$all_off" -eq 0 ]; then
    while IFS= read -r a; do
      [ -n "$a" ] || continue
      hook_found=1
      say_ok "save hook installed in $a, a managed settings file"
    done <<<"$managed_hook_files"
  fi
  if [ "$others_off" -eq 0 ]; then
    while IFS= read -r a; do
      [ -n "$a" ] || continue
      hook_found=1
      say_ok "save hook installed in ${a/#$HOME/$tilde}"
    done <<<"$hook_files"
  fi
  local plugin_on=0 plugin_off=0
  if plugin_counts "$plugin_installed" "$plugin_here" "$plugin_enabled"; then
    if [ "$all_off" -eq 0 ] && { [ "$others_off" -eq 0 ] || [ "$plugin_forced" = true ]; }; then
      plugin_on=1
      say_ok "Claude Code plugin installed ($plugin_installed) — it saves when a session starts, and starts the timer"
    else
      plugin_off=1
    fi
  elif [ -n "$plugin_installed" ] && [ "$plugin_enabled" = false ]; then
    say_info plugin_disabled "Claude Code plugin installed ($plugin_installed) but disabled in ${plugin_enabled_in/#$HOME/$tilde}"
  elif [ -n "$plugin_installed" ]; then
    say_info plugin_other_project "Claude Code plugin installed ($plugin_installed) for another project, not enabled here"
  elif [ "$plugin_enabled" = true ]; then
    say_warn plugin_not_installed "Claude Code plugin enabled in ${plugin_enabled_in/#$HOME/$tilde} but not installed on this machine, so its hook doesn't run"
  fi
  if [ "$plugin_on" -eq 1 ] && [ "$hook_found" -eq 1 ]; then
    say_warn duplicate_save_hooks "both the plugin and a save hook in a settings file are installed — every session start saves twice; remove the hook from the settings file"
  fi
  if [ "$all_off" -eq 0 ]; then
    while IFS= read -r a; do
      [ -n "$a" ] || continue
      say_info save_hook_has_if "the save hook in ${a/#$HOME/$tilde} has an \`if\` field, so it doesn't run — Claude Code evaluates \`if\` only on tool events, and on any other event it skips a hook that has one"
    done <<<"$conditional_hooks"
  fi
  # The plugin's hook has no matcher, so with the plugin on, every start saves.
  # claude_hook_sources reports a narrow matcher only among the hooks that run.
  if [ "$plugin_on" -eq 0 ]; then
    while IFS=$'\t' read -r a b c; do
      [ -n "$a" ] || continue
      say_info save_hook_matcher_narrow "the save hook in ${a/#$HOME/$tilde} has the matcher '$(printable "$b")', which leaves out $c — no save runs on those session starts until the timer's next one"
    done <<<"$narrow_hooks"
  fi
  # What disableAllHooks or allowManagedHooksOnly keeps from running, and what
  # still runs.
  local off_files="$hook_files" what="no save hook would run" still_runs="a save then depends on the timer, or on you running \`save\` yourself"
  [ "$all_off" -eq 0 ] || off_files+="$managed_hook_files"
  if [ "$plugin_off" -eq 1 ] && [ -n "$off_files" ]; then
    what="neither the plugin's save hook nor the one in a settings file runs"
  elif [ "$plugin_off" -eq 1 ]; then
    what="the plugin's save hook doesn't run"
  elif [ -n "$off_files" ]; then
    what="the save hook in a settings file doesn't run"
  fi
  if [ "$plugin_on" -eq 1 ]; then
    still_runs="the plugin's hook still runs, because managed settings enable it"
  elif [ "$hook_found" -eq 1 ]; then
    still_runs="the save hook in managed settings still runs"
  fi
  if [ "$hooks_off" = true ]; then
    say_info hooks_disabled "disableAllHooks is true in ${hooks_off_in/#$HOME/$tilde}, so $what — $still_runs"
  elif [ -n "$managed_only_in" ] && { [ -n "$hook_files" ] || [ "$plugin_off" -eq 1 ]; }; then
    say_info hooks_managed_only "allowManagedHooksOnly is true in $managed_only_in, which leaves only managed hooks and the plugins managed settings enable, so $what — $still_runs"
  elif [ "$hook_found" -eq 0 ] && [ "$plugin_on" -eq 0 ]; then
    say_info no_save_hook "no SessionStart hook found — a save then depends on the timer, or on you running \`save\` yourself"
  fi

  # The extra config directories. A session on one of them runs the save hook
  # only when that directory has the hook or the plugin, because each directory
  # has its own user settings file and its own install record. The timer
  # records the pane within one interval either way.
  local level note cfg_i cfg_j cfg_dir cfg_launch cfg_triggers cfg_sessions cfg_other
  while IFS=$'\t' read -r level note; do
    [ -n "$note" ] || continue
    if [ "$level" = warn ]; then
      say_warn config_dirs_line_invalid "${CONFIG_DIRS_FILE/#$HOME/$tilde}: $note — the line is ignored"
    else
      say_info config_dirs_line_unneeded "${CONFIG_DIRS_FILE/#$HOME/$tilde}: $note — the line is ignored"
    fi
  done <<<"$CONFIG_DIRS_NOTES"
  # restore types a plain `claude` into a pane saved on the default directory,
  # so a CLAUDE_CONFIG_DIR that the pane's shell inherits moves that pane to
  # another directory. A new pane gets its environment from the tmux server. A
  # server that is not running yet is started by restore, from the shell that
  # runs it, so only then does this shell's own variable count. A variable set
  # in a shell's startup files isn't seen here.
  local cfg_inherited=""
  if [ "${#EXTRA_DIRS[@]}" -gt 0 ]; then
    if tmux_cmd list-sessions >/dev/null 2>&1; then
      cfg_inherited="$(tmux_cmd show-environment -g CLAUDE_CONFIG_DIR 2>/dev/null | sed -n 's/^CLAUDE_CONFIG_DIR=//p' || true)"
    else
      cfg_inherited="${CLAUDE_CONFIG_DIR:-}"
    fi
    if [ -n "$cfg_inherited" ] && [ "$(canonical_dir "$cfg_inherited")" != "$(canonical_dir "$HOME/.claude")" ]; then
      say_warn claude_config_dir_inherited "CLAUDE_CONFIG_DIR is set to $(printable "${cfg_inherited/#$HOME/$tilde}") where panes start — restore brings a pane saved on the default config directory back on that one"
    fi
  fi
  for ((cfg_i = 0; cfg_i < ${#EXTRA_DIRS[@]}; cfg_i++)); do
    cfg_dir="${EXTRA_DIRS[$cfg_i]}"
    cfg_launch="${EXTRA_CMDS[$cfg_i]}"
    [ -n "$cfg_launch" ] || cfg_launch="env CLAUDE_CONFIG_DIR=$(shell_quote "$cfg_dir") claude"
    if [ ! -d "$cfg_dir" ]; then
      say_warn config_dir_missing "config directory $(printable "${cfg_dir/#$HOME/$tilde}") is listed in ${CONFIG_DIRS_FILE/#$HOME/$tilde}, but it doesn't exist"
      continue
    fi
    say_ok "config directory $(printable "${cfg_dir/#$HOME/$tilde}") is listed — its panes are saved, and restored with: $(printable "$cfg_launch")"
    cfg_triggers=" $(claude_save_triggers "$cfg_dir/plugins/installed_plugins.json" "$projects" \
      "$cfg_dir/settings.json" "${settings_files[@]:1}" --managed ${managed_files[@]+"${managed_files[@]}"} | tr '\n' ' ')"
    case "$cfg_triggers" in
      *" unreadable "*)
        say_warn config_dir_settings_unreadable "$(printable "${cfg_dir/#$HOME/$tilde}")/settings.json is not valid JSON — its hooks and plugin settings can't be checked, and Claude Code may not apply them" ;;
      *" hook "* | *" plugin "*) ;;
      *)
        say_info_under config_dir_no_save_hook "config directory $(printable "${cfg_dir/#$HOME/$tilde}")" "no SessionStart hook or plugin found for it — a save of its panes then depends on the timer, or on you running \`save\` yourself" ;;
    esac
    # Two directories with one sessions folder hold the same registry entries.
    # A process's environment says which one a pane runs under, where it can
    # be read.
    cfg_sessions="$(canonical_dir "$cfg_dir/sessions")"
    for ((cfg_j = -1; cfg_j < cfg_i; cfg_j++)); do
      cfg_other="$HOME/.claude"
      [ "$cfg_j" -lt 0 ] || cfg_other="${EXTRA_DIRS[$cfg_j]}"
      [ "$(canonical_dir "$cfg_other/sessions")" = "$cfg_sessions" ] || continue
      if [ "$UNAME" = "Darwin" ]; then
        say_warn config_dirs_share_sessions "config directories $(printable "${cfg_other/#$HOME/$tilde}") and $(printable "${cfg_dir/#$HOME/$tilde}") share one sessions folder, so nothing says which one a pane runs under — save skips their panes"
      else
        say_info_under config_dirs_share_sessions_told_apart "config directory $(printable "${cfg_dir/#$HOME/$tilde}")" "it shares one sessions folder with $(printable "${cfg_other/#$HOME/$tilde}") — a pane's environment says which of the two it runs under"
      fi
    done
  done

  # Codex has a save trigger of its own, a SessionStart entry in its hooks.json
  # or under [hooks] in its config.toml. That entry can run `save` directly or
  # call a script that does, so a script under hooks/ that the entry names is
  # searched too, following symlinks. Codex runs a hook only once you trust it,
  # which doctor can't see, so the trigger is reported as found, not as
  # installed. Only asked about on a machine that has Codex at all.
  #
  # A missing trigger for Codex, Grok or Antigravity is a warning, as one for
  # Claude Code is: the timer records the panes all the same.
  local codex_home="${CODEX_HOME:-$HOME/.codex}" codex_hook=""
  if [ -d "$codex_home" ]; then
    codex_hook="$(save_trigger_in hooks-json "$codex_home/hooks.json" || true)"
    [ -n "$codex_hook" ] || codex_hook="$(save_trigger_in toml "$codex_home/config.toml" || true)"
    [ -n "$codex_hook" ] || [ ! -d "$codex_home/hooks" ] ||
      codex_hook="$(save_trigger_in scripts "$codex_home/hooks" "$codex_home/hooks.json" "$codex_home/config.toml" || true)"
    if [ -n "$codex_hook" ]; then
      say_ok "Codex save trigger found in ${codex_hook/#$HOME/$tilde} — Codex runs it once you trust it, under /hooks"
    else
      say_info codex_hook_missing "Codex SessionStart save trigger not installed (${codex_home/#$HOME/$tilde}/hooks.json) — a codex pane is then snapshotted only by the timer"
    fi
  fi

  # Grok runs SessionStart hooks from its config files, its hooks directory,
  # the files its hooks-paths file names, Claude Code's and Cursor's hook
  # files unless that compatibility is off, a project's own files once you
  # trust the project, and its plugins. grok_save_triggers reads them as
  # Grok does, and says which of them hold a save hook that Grok runs.
  #
  # Grok always runs the hooks in /etc/grok. Grok's deployment writes the
  # requirements.toml in Grok's home directory and signs it, and Grok loads
  # its hooks whether or not the signature verifies. With
  # allow_managed_hooks_only, Grok runs only the hooks in /etc/grok, and
  # those in that requirements.toml while it matches its signature. doctor
  # can't check the signature, so it then counts only a save trigger in
  # /etc/grok, and says when that requirements.toml holds one.
  # Only asked about on a machine that has Grok at all.
  # hook_grok and hook_agy are for --json: whether a save trigger runs for a
  # session of that kind.
  local grok_dir grok_rows="" grok_enforced="" grok_signed="" grok_hook="" grok_plugin="" grok_plugin_name=""
  local grok_project="" grok_cursor="" grok_claude="" grok_disabled="" grok_pin="" grok_claude_on=1 grok_cursor_on=1
  local hook_grok=0 hook_agy=0 grok_kind grok_file grok_name
  grok_dir="$(grok_home)"
  if [ -d "$grok_dir" ]; then
    grok_pin="$(grok_managed_only_file "$grok_dir" || true)"
    ! grok_compat_off claude "$grok_dir" || grok_claude_on=0
    ! grok_compat_off cursor "$grok_dir" || grok_cursor_on=0
    grok_rows="$(grok_save_triggers "$grok_dir" "$(grok_system_dir)" "$top" "$grok_claude_on" "$grok_cursor_on" || true)"
    # The first file of each category.
    while IFS=$'\t' read -r grok_kind grok_file grok_name; do
      case "$grok_kind" in
        enforced) [ -n "$grok_enforced" ] || grok_enforced="$grok_file" ;;
        signed) grok_signed="$grok_file" ;;
        own) [ -n "$grok_hook" ] || grok_hook="$grok_file" ;;
        plugin) [ -n "$grok_plugin" ] || { grok_plugin="$grok_file"; grok_plugin_name="$grok_name"; } ;;
        project) [ -n "$grok_project" ] || grok_project="$grok_file" ;;
        cursor) [ -n "$grok_cursor" ] || grok_cursor="$grok_file" ;;
        claude) [ -n "$grok_claude" ] || grok_claude="$grok_file" ;;
        disabled) [ -n "$grok_disabled" ] || grok_disabled="$grok_file" ;;
      esac
    done <<<"$grok_rows"
    if [ -n "$grok_enforced" ]; then
      hook_grok=1
      say_ok "Grok save trigger installed in $grok_enforced, a file your organization manages"
    elif [ -n "$grok_pin" ]; then
      local grok_pin_msg
      grok_pin_msg="Grok runs only the hooks your organization manages, because allow_managed_hooks_only is set in ${grok_pin/#$HOME/$tilde}, and none in $(grok_system_dir) is a save trigger"
      if [ -n "$grok_signed" ]; then
        grok_pin_msg="$grok_pin_msg. The save trigger in ${grok_signed/#$HOME/$tilde} runs only while that file matches the signature that Grok's deployment sent, which doctor can't check — without that, a grok pane is snapshotted only by the timer"
      else
        grok_pin_msg="$grok_pin_msg — a grok pane is then snapshotted only by the timer"
      fi
      say_info grok_hooks_managed_only "$grok_pin_msg"
    elif [ -n "$grok_hook" ]; then
      hook_grok=1
      say_ok "Grok save trigger installed in ${grok_hook/#$HOME/$tilde}"
    elif [ -n "$grok_plugin" ]; then
      hook_grok=1
      say_ok "Grok save trigger installed in the $grok_plugin_name plugin (${grok_plugin/#$HOME/$tilde})"
    elif [ -n "$grok_project" ]; then
      hook_grok=1
      say_ok "Grok save trigger found in ${grok_project/#$HOME/$tilde}, a project's hooks — Grok runs them once you trust the project, with /hooks-trust"
    elif [ -n "$grok_cursor" ]; then
      hook_grok=1
      say_info grok_hook_via_cursor "Grok has no save trigger of its own (${grok_dir/#$HOME/$tilde}/hooks) — it runs the save hook in ${grok_cursor/#$HOME/$tilde}, Cursor's hooks file"
    elif [ -n "$grok_claude" ]; then
      hook_grok=1
      say_info grok_hook_via_claude "Grok has no save trigger of its own (${grok_dir/#$HOME/$tilde}/hooks) — it runs the save hook in Claude Code's settings, in ${grok_claude/#$HOME/$tilde}"
    elif [ -n "$grok_disabled" ]; then
      say_info grok_hook_missing "Grok SessionStart save trigger not installed (${grok_dir/#$HOME/$tilde}/hooks) — the one in ${grok_disabled/#$HOME/$tilde} is turned off in ${grok_dir/#$HOME/$tilde}/disabled-hooks, so a grok pane is snapshotted only by the timer"
    else
      say_info grok_hook_missing "Grok SessionStart save trigger not installed (${grok_dir/#$HOME/$tilde}/hooks) — a grok pane is then snapshotted only by the timer"
    fi
  fi

  # Antigravity runs a SessionStart hook from the hooks.json in its config
  # directory, when a conversation starts. Its hooks page also names a
  # workspace's .agents/hooks.json, "at your project root", and an installed
  # plugin's hooks.json, which doctor doesn't read. The page doesn't say how
  # the files combine, or what the root is for a conversation started in a
  # subdirectory, so doctor reads the file in this directory and at the root
  # of its git checkout, and counts a save hook in any of them. Only asked
  # about on a machine that has Antigravity at all.
  local agy_hooks="$HOME/.gemini/config/hooks.json" agy_found
  if [ -d "$(agy_home)" ]; then
    agy_found="$(save_trigger_in agy-json "$agy_hooks" "$PWD/.agents/hooks.json" ${top:+"$top/.agents/hooks.json"} || true)"
    if [ -n "$agy_found" ]; then
      hook_agy=1
      say_ok "Antigravity save trigger installed in ${agy_found/#$HOME/$tilde}"
    else
      say_info antigravity_hook_missing "Antigravity SessionStart save trigger not installed (${agy_hooks/#$HOME/$tilde}) — an agy pane is then snapshotted only by the timer"
    fi
  fi

  # The timer is what records a pane you CLOSE, so a stopped daemon is the first
  # thing to suspect when snapshots stop keeping up. Reported here because doctor
  # is what an engineer runs at that moment.
  # The pid alone is not enough. The pidfile sits on the persistent home volume,
  # so it outlives the process across a workspace restart and the kernel is free
  # to hand that number to something unrelated — the daemon's own pid_is_daemon
  # says so and checks the process arguments for the same reason. Reporting a
  # dead timer as running is the one answer that sends the reader elsewhere.
  local daemon_pid_file="${XDG_STATE_HOME:-$HOME/.local/state}/tmux-agent-panes/daemon.pid" daemon_pid="" daemon_args=""
  [ ! -f "$daemon_pid_file" ] || daemon_pid="$(cat "$daemon_pid_file" 2>/dev/null || true)"
  if [ -n "$daemon_pid" ] && kill -0 "$daemon_pid" 2>/dev/null; then
    daemon_args="$(ps -ww -p "$daemon_pid" -o args= 2>/dev/null || true)"
  fi
  # A timer's command line is exactly `bash <path>/tmux-agent-panes-daemon
  # _run`, as the timer's own pid_is_daemon matches it. The script the timer
  # runs is what lies between `bash ` and ` _run`. A plugin update deletes the
  # directory an older timer runs from, and every save that timer starts then
  # fails while it keeps running.
  local daemon_script=""
  case "$daemon_args" in
    "bash "*" _run")
      daemon_script="${daemon_args#bash }"
      daemon_script="${daemon_script% _run}" ;;
  esac
  case "$daemon_script" in
    tmux-agent-panes-daemon | */tmux-agent-panes-daemon) ;;
    *) daemon_pid="" daemon_script="" ;;
  esac
  # A live process with the right argv is still not a working timer. The
  # Kubernetes pod shares its PID namespace across containers while giving each
  # its own /tmp, so a daemon started in a sidecar answers `kill -0` and `ps` from here while
  # being unable to reach the tmux server this container runs, and would save
  # nothing while this check reported it running. Mount namespaces tell the two
  # apart. An unreadable link has to read as
  # "same": macOS has no /proc, and warning every Mac about a healthy daemon
  # would be the worse error. TMUX_AGENT_PANES_PROC_DIR stands in for /proc,
  # as it does in the timer, for the tests.
  local ns_self="" ns_daemon="" proc_dir="${TMUX_AGENT_PANES_PROC_DIR:-/proc}"
  if [ -n "$daemon_pid" ]; then
    ns_self="$(readlink "$proc_dir/self/ns/mnt" 2>/dev/null || true)"
    ns_daemon="$(readlink "$proc_dir/$daemon_pid/ns/mnt" 2>/dev/null || true)"
  fi
  # A timer watches one tmux server: the one TMUX_AGENT_PANES_SOCKET named in
  # the environment it started with, else the one TMUX named there, which is a
  # timer started by hand inside a pane, else the default server. The plugin's
  # hook starts it without TMUX, so where the tmux server runs on a named
  # socket and the variable wasn't set for the timer, the timer saves nothing.
  # The timer records the server it watches in daemon.server beside its
  # pidfile. doctor's own environment can differ from the timer's, which keeps
  # the one it started with. A timer that recorded nothing, or a doctor run
  # outside tmux, is not checked.
  #
  # The two servers are compared by socket path: the one the timer recorded,
  # and the one tmux reports for doctor's own server. With
  # TMUX_AGENT_PANES_SOCKET set, doctor reaches only the server it names, as
  # every other call here does, so a timer that watches any other server is
  # reported without asking that server anything. With it unset, doctor's
  # server is the pane's, and the timer's server is asked whether it has
  # panes, which is the one tmux call in this file that bypasses tmux_cmd on
  # purpose: it reads, and only a server the timer itself already talks to.
  local timer_server_file="${XDG_STATE_HOME:-$HOME/.local/state}/tmux-agent-panes/daemon.server"
  local timer_label="" timer_path="" doctor_path="" timer_same_name=0 timer_server_checked=0 timer_server_differs=0
  # True when the timer watches another server than the one doctor checks, and
  # doctor's server has panes. With TMUX_AGENT_PANES_SOCKET unset, also only
  # when the timer's server has none.
  timer_watches_another_server() {
    local name out probe_bin
    [ -n "$daemon_pid" ] && [ -n "${TMUX:-}" ] && [ -f "$timer_server_file" ] || return 1
    [ "$(sed -n 1p "$timer_server_file" 2>/dev/null)" = "$daemon_pid" ] || return 1
    name="$(sed -n 2p "$timer_server_file" 2>/dev/null)"
    timer_path="$(sed -n 3p "$timer_server_file" 2>/dev/null)"
    [ -n "$timer_path" ] || return 1
    # A name the same as TMUX_AGENT_PANES_SOCKET's means the two sockets are
    # in different directories, so the warning names the paths instead.
    if [ -n "$name" ] && [ "$name" = "$TMUX_SOCKET" ]; then
      timer_same_name=1
    fi
    if [ -n "$name" ] && [ "$timer_same_name" -eq 0 ]; then
      timer_label="the tmux server named '$(printable "$name")'"
    else
      timer_label="the tmux server at $(printable "$timer_path")"
    fi
    # The first pane's socket path, which is also whether doctor's server has
    # a pane. sed rather than head, so tmux isn't cut off mid-write.
    doctor_path="$(tmux_cmd list-panes -a -F '#{socket_path}' 2>/dev/null | sed -n 1p)" || return 1
    [ -n "$doctor_path" ] || return 1
    # From here the answer is known either way, which --json reports.
    timer_server_checked=1
    [ "$timer_path" != "$doctor_path" ] || return 1
    timer_server_differs=1
    [ -z "$TMUX_SOCKET" ] || return 0
    # Bounded where timeout or gtimeout exists, because a server that has
    # stopped answering would otherwise hold doctor.
    probe_bin="$(command -v timeout || command -v gtimeout || true)"
    if [ -n "$probe_bin" ]; then
      out="$("$probe_bin" 10 env -u TMUX -u TMUX_PANE tmux -u -S "$timer_path" list-panes -a 2>/dev/null)" || out=""
    else
      out="$(env -u TMUX -u TMUX_PANE tmux -u -S "$timer_path" list-panes -a 2>/dev/null)" || out=""
    fi
    [ -z "$out" ]
  }
  # Whether the timer can reach the tmux server it should: yes, no, or empty
  # when that wasn't checked, which --json reports as null.
  local timer_reachable=""
  # The command the hints below tell you to run. An absolute path rather than
  # a bare name: doctor runs from wherever you are standing, and the daemon
  # need not be on PATH. It sits beside this script. Quoted as the shell reads
  # it back, so a path with a space or a quote still pastes as one word.
  local daemon_cmd
  daemon_cmd="$(shell_quote "$(dirname "$self")/tmux-agent-panes-daemon")"
  if [ -n "$daemon_pid" ] && [ -n "$ns_self" ] && [ -n "$ns_daemon" ] && [ "$ns_self" != "$ns_daemon" ]; then
    timer_reachable=no
    say_warn timer_other_container "timer running (pid $daemon_pid) in ANOTHER container — it cannot reach this container's tmux server, so nothing is being snapshotted on a timer"
    say_more "replace it: $daemon_cmd start"
  elif [ -n "$daemon_pid" ] && [ "${daemon_script#/}" != "$daemon_script" ] && [ ! -e "$daemon_script" ]; then
    say_warn timer_script_deleted "timer running (pid $daemon_pid) from ${daemon_script/#$HOME/$tilde}, which no longer exists — every save it starts fails"
    say_more "replace it: $daemon_cmd restart"
  elif timer_watches_another_server; then
    timer_reachable=no
    if [ -n "$TMUX_SOCKET" ] && [ "$timer_same_name" -eq 1 ]; then
      say_warn timer_other_server "timer running (pid $daemon_pid), but it watches $timer_label, not the one TMUX_AGENT_PANES_SOCKET names here ('$(printable "$TMUX_SOCKET")', at $(printable "$doctor_path")) — the two have the same name in different socket directories, set by TMUX_TMPDIR, and the timer doesn't snapshot this one"
      say_more "a running timer keeps the environment it started with; from a shell with the variable and TMUX_TMPDIR set as here, run: $daemon_cmd restart"
    elif [ -n "$TMUX_SOCKET" ]; then
      say_warn timer_other_server "timer running (pid $daemon_pid), but it watches $timer_label, not the one TMUX_AGENT_PANES_SOCKET names here ('$(printable "$TMUX_SOCKET")') — the timer doesn't snapshot that server"
      say_more "a running timer keeps the environment it started with; from a shell with the variable set, run: $daemon_cmd restart"
    else
      say_warn timer_other_server "timer running (pid $daemon_pid), but it watches $timer_label, which has no panes, while the server this pane runs in ($(printable "$doctor_path")) has some — the timer snapshots nothing"
      # A server started with `tmux -L <name>` listens on a socket named <name>.
      say_more "where the timer starts, set TMUX_AGENT_PANES_SOCKET to this server's name, '$(printable "${doctor_path##*/}")' if it was started with tmux -L $(printable "${doctor_path##*/}"), then run: $daemon_cmd restart"
    fi
  elif [ -n "$daemon_pid" ]; then
    # A timer that watches another server with panes gets no warning, because
    # that server may be the one you mean. It still doesn't snapshot this one.
    if [ "$timer_server_differs" -eq 1 ]; then timer_reachable=no
    elif [ "$timer_server_checked" -eq 1 ]; then timer_reachable=yes; fi
    say_ok "timer running (pid $daemon_pid) from ${daemon_script/#$HOME/$tilde} — a closed pane is recorded within its interval"
  elif [ "$plugin_on" -eq 1 ] && [ ! -e "$HOME/.claude/no-tmux-agent-panes" ]; then
    # The plugin's hook starts the timer, and sends what `start` prints to
    # /dev/null, so a timer that can't start has no symptom but this. The
    # checks are made in this shell, whose environment can differ from the one
    # Claude Code runs the hook in.
    local interval="${TMUX_AGENT_PANES_SYNC_INTERVAL:-300}"
    if ! command -v timeout >/dev/null 2>&1 && ! command -v gtimeout >/dev/null 2>&1; then
      say_warn timer_no_timeout_command "timer not running, and the plugin can't start it: neither timeout nor gtimeout is on PATH (install GNU coreutils)"
    elif case "$interval" in '' | *[!0-9]*) true ;; *) [ "$interval" -lt 1 ] ;; esac; then
      say_warn timer_bad_interval "timer not running, and the plugin can't start it: TMUX_AGENT_PANES_SYNC_INTERVAL is '$interval', not a whole number of seconds of 1 or more"
    else
      say_info timer_not_running "timer not running — the plugin starts it the next time a Claude Code session starts in a tmux pane"
    fi
  else
    say_info timer_not_running "timer not running — start it with tmux-agent-panes-daemon start, or a pane you close stays in the snapshot until a session starts"
  fi

  # Every timer of this user in this PID namespace, from any copy. A second
  # one is usually a timer that another copy, or another XDG_STATE_HOME,
  # started, and it saves beside the one in the pidfile.
  local timers
  timers="$(timer_count)"
  case "$timers" in
    '' | *[!0-9]*) ;;
    *) [ "$timers" -le 1 ] ||
      say_info "" "$timers timers are running, counting every copy of the tool — a second one is usually from another copy, or another XDG_STATE_HOME, and saves beside this one" ;;
  esac

  [ ! -e "$HOME/.claude/no-tmux-agent-panes" ] ||
    say_info opted_out "opt-out marker present (~/.claude/no-tmux-agent-panes) — the hook and the timer are both disabled on purpose"

  # 4. Snapshots, and whether they are keeping up. The useful question is not
  # "how old is the file" — the timer's interval already bounds that, and a hook
  # save fires only on a session start — but
  # "is every live Claude session represented in some snapshot?". A live session
  # that appears in no snapshot means saves are not landing.
  [ "$as_json" -eq 1 ] || echo
  # With --json, the live sessions are counted even before anything has been
  # saved, so a monitor sees them. Their absence from a snapshot is then not
  # reported, as plain doctor doesn't report it.
  local snap_dir_exists=0 snapshot_json="" locks=0
  [ ! -d "$SNAP_DIR" ] || snap_dir_exists=1
  [ "$snap_dir_exists" -eq 1 ] ||
    say_info no_snapshot_dir "no snapshot directory yet ($SNAP_DIR) — nothing has been saved"
  if [ "$snap_dir_exists" -eq 1 ] || [ "$as_json" -eq 1 ]; then
    # Live sessions are resolved through registry_session_for_pid rather than a bare
    # /proc check, so a registry file left behind by a process that has exited,
    # whether or not its PID was since reused, is not counted as live — the same
    # guard `save` already relies on. A workspace restart leaves one such file
    # for every Claude that was running. Nor is a process that has exited and
    # wasn't reaped, or one that exits while pids_running waits for it after
    # its tmux server died. That is the rule restore follows. A background
    # session's process, such as a /fork's, runs under Claude Code's
    # background service, outside every pane, and can outlive the tmux server
    # that started it. So neither its terminal nor that server says anything
    # about it, and only whether it still runs is asked, by its pid and start
    # time, after pids_running's wait for the others. Such a process may
    # have a controlling terminal of the service's own, and may start without
    # TMUX in its environment. Either one would keep process_leaving false for
    # it, so doctor wouldn't wait for it even without this rule. Neither is
    # verified, so the rule exempts the process from the wait. A test gives
    # such a process no terminal and the TMUX of a server that died, and
    # checks that doctor counts it without waiting.
    # They are then split by whether the process is inside tmux, because the hook
    # skips a session that is not and its absence from a snapshot is not a fault.
    # A background session is the exception. It is set aside, and once the
    # panes are read it is either a session that a pane attaches to, which
    # the pane already counts, or one that no pane attaches to, which save
    # records wherever its process runs.
    # The socket of the tmux server doctor checks. A live session whose own
    # TMUX names another server is on a server that save doesn't record.
    local doctor_socket live_elsewhere="" pid_socket
    doctor_socket="$(tmux_cmd list-panes -a -F '#{socket_path}' 2>/dev/null | sed -n 1p || true)"
    local live_in_tmux="" live_outside="" unidentified_codex=0 unidentified_attach=0 unidentified_other="" rf pid info sid name cxpane_id cxpane cxpath cxtitle cxagent cxtool cxpid cxinfo
    local clpane clagent clpid cltool clrc rdir cdir live_rows="" live_pids bg start
    # bg_live holds a line for each live background session: its session id,
    # its job, its name and its config directory, joined by tabs. pane_sids
    # holds the session id of each Claude pane, with a space at each end.
    local bg_live="" pane_sids=" " bgjob
    # The default registry, then the registry of each listed config directory.
    # The guard on the array is for bash 3.2, as in cmd_list. Each line of
    # live_rows is a pid, 1 for a background session's entry or else 0, the
    # process's start time, the session id and its name, joined by tabs.
    for cdir in "" ${EXTRA_DIRS[@]+"${EXTRA_DIRS[@]}"}; do
      rdir="$REGISTRY_DIR"
      [ -z "$cdir" ] || rdir="$cdir/sessions"
      for rf in "$rdir"/*.json; do
        [ -f "$rf" ] || continue
        pid="$(basename "$rf" .json)"
        case "$pid" in *[!0-9]*) continue ;; esac
        start="$(proc_start_of "$pid")"
        [ -n "$start" ] || continue
        info="$(in_claude_dir "$cdir" registry_session_for_pid "$pid" 2>/dev/null)" || continue
        sid="${info%%$'\x1f'*}"
        [ -n "$sid" ] || continue
        name="${info#*$'\x1f'}"; name="${name%%$'\x1f'*}"
        bg=0 bgjob=""
        if bgjob="$(bg_entry_job "$rf" "$pid")"; then
          bg=1
        elif ! registry_entry_is_bg "$rf"; then
          bg=0
        else
          # A background entry whose job can't be read, or that is in the file
          # of another pid, which no attach command can name.
          bg=2
        fi
        live_rows="${live_rows}${pid}	${bg}	${start}	${sid}	${name:-(unnamed)}	${bgjob}	${cdir}"$'\n'
      done
    done
    live_pids=" $(printf '%s' "$live_rows" | awk -F '\t' '$2 == 0 { print $1 }' | sort -u | pids_running | tr '\n' ' ') "
    while IFS=$'\t' read -r pid bg start sid name bgjob cdir; do
      [ -n "$pid" ] || continue
      if [ "$bg" != 0 ]; then
        # Asked after pids_running's wait, by the start time read before it,
        # so a process that exited or lost its pid during the wait doesn't
        # count.
        pid_runs_as "$pid" "$start" || continue
        if [ "$bg" = 1 ]; then
          bg_live="${bg_live}${sid}	${bgjob}	${name}	${cdir}"$'\n'
          continue
        fi
      else
        case "$live_pids" in *" $pid "*) ;; *) continue ;; esac
      fi
      if pid_in_tmux "$pid"; then
        live_in_tmux="${live_in_tmux}${sid}	${name:-(unnamed)}"$'\n'
        pid_socket="$(tmux_socket_of_pid "$pid")"
        if [ -n "$pid_socket" ] && [ -n "$doctor_socket" ] && [ "$pid_socket" != "$doctor_socket" ]; then
          live_elsewhere="${live_elsewhere}${sid}"$'\n'
        fi
      else
        live_outside="${live_outside}${sid}	${name:-(unnamed)}"$'\n'
      fi
    done <<<"$live_rows"

    # Codex sessions, which have no registry to enumerate, so the panes of this
    # tmux server are the index. That also leaves out a codex in a plain shell,
    # for the same reason as above: it is in no pane and can never reach a
    # snapshot. As in save, only the shallowest agent in a pane counts, so a
    # `codex exec` run inside a Claude session isn't taken for a session of its
    # own. Claude panes attached to a background session are found here too.
    # The title comes last and carries an `x` in front, and the directory is
    # read for each agent pane, for the reasons cmd_save's pane walk gives.
    while IFS=$'\t' read -r cxpane_id cxpane cxtitle; do
      [ -n "$cxpane" ] || continue
      cxtitle="${cxtitle#x}"
      cxagent="$(agent_pid_for_pane "$cxpane" || true)"
      [ -n "$cxagent" ] || continue
      IFS=$'\t' read -r cxpid cxtool <<<"$cxagent"
      cxpath="$(pane_path_of "$cxpane_id")"
      if [ "$cxtool" = "claude" ]; then
        # A /fork's `claude attach` client has no registry entry of its own, so
        # the loop over the registry never reaches it. Its background session's
        # entry is found there, but that process runs outside tmux.
        [ -n "$(attach_job_of_pid "$cxpid")" ] || continue
        clrc=0
        cxinfo="$(claude_session_for_pid "$cxpid" 2>/dev/null)" || clrc=$?
        # A client on a config directory that save skips is skipped here too.
        [ "$clrc" -ne 3 ] || continue
        if [ -z "${cxinfo%%$'\x1f'*}" ]; then
          unidentified_attach=$((unidentified_attach + 1))
          continue
        fi
        name="${cxinfo#*$'\x1f'}"; name="${name%%$'\x1f'*}"
        live_in_tmux="${live_in_tmux}${cxinfo%%$'\x1f'*}	${name:-(unnamed)}"$'\n'
        continue
      fi
      if [ "$cxtool" != "codex" ]; then
        # A pane of any other kind counts once its session is known. A kind
        # that can't say which session a pane holds returns a failure, and the
        # pane is reported. A kind that knows the pane has no session yet
        # prints an empty id and succeeds, and that is no fault.
        clrc=0
        cxinfo="$("agent_${cxtool}_session_for_pid" "$cxpid" "$cxtitle" "$cxpath" 2>/dev/null)" || clrc=$?
        sid="${cxinfo%%$'\x1f'*}"
        if [ -n "$sid" ]; then
          live_in_tmux="${live_in_tmux}${sid}	${cxtool}"$'\n'
        elif [ "$clrc" -ne 0 ]; then
          unidentified_other="${unidentified_other}${cxtool}"$'\n'
        fi
        continue
      fi
      cxinfo="$(codex_session_for_pid "$cxpid" "$cxtitle" "$cxpath" 2>/dev/null || true)"
      if [ -z "$cxinfo" ]; then
        unidentified_codex=$((unidentified_codex + 1))
        continue
      fi
      sid="${cxinfo%%$'\x1f'*}"
      live_in_tmux="${live_in_tmux}${sid}	codex"$'\n'
    done < <(tmux_cmd list-panes -a -F '#{pane_id}	#{pane_pid}	x#{pane_title}' 2>/dev/null || true)

    # A Claude process whose registry entry gives no session id, or that no
    # entry describes, which save and restore identify by the session id in its
    # command line. Without this, doctor wouldn't see a session the other two
    # record. A pane that save skips because it runs under its own
    # CLAUDE_CONFIG_DIR is skipped here too, or doctor would report it missing
    # from every snapshot.
    local unknown_config=0
    while IFS= read -r clpane; do
      [ -n "$clpane" ] || continue
      clagent="$(agent_pid_for_pane "$clpane" || true)"
      [ -n "$clagent" ] || continue
      IFS=$'\t' read -r clpid cltool <<<"$clagent"
      [ "$cltool" = "claude" ] || continue
      clrc=0
      info="$(claude_session_for_pid "$clpid" 2>/dev/null)" || clrc=$?
      [ "$clrc" -ne 3 ] || continue
      [ -z "${info%%$'\x1f'*}" ] || pane_sids+="${info%%$'\x1f'*} "
      # Status 5 is a pane whose config directory is unknown, which save
      # records with no id. No snapshot is expected to hold its session, so it
      # is counted by itself. A registry that Claude Code moved leaves every
      # pane like this, and this count is then the only sign of it.
      if [ "$clrc" -eq 5 ]; then
        # A client attached to a background session that ended is counted
        # above, with the attached panes that have no session id.
        [ -n "$(attach_job_of_pid "$clpid")" ] || unknown_config=$((unknown_config + 1))
        continue
      fi
      [ -z "${info%%$'\x1f'*}" ] || continue
      sid="$(uuid_from_pid "$clpid")"
      [ -n "$sid" ] || continue
      live_in_tmux="${live_in_tmux}${sid}	(unnamed)"$'\n'
    done < <(tmux_cmd list-panes -a -F '#{pane_pid}' 2>/dev/null || true)

    # The live background sessions that no pane attaches to, as save finds
    # them: one line each, of the session id, its name and the command that
    # opens it in a pane, joined by tabs. save records each one, so each is
    # expected in the snapshot, wherever its process runs. The command names
    # the config directory as restore does, from the list. A directory's
    # launch command can hold a secret, such as an API key, and the command is
    # printed into `doctor --json`, which people paste into public issues. So
    # for a directory with a launch command, the command names the directory
    # and leaves a placeholder where the launch command goes.
    local paneless="" bgline bgsid bgname bgcfg bgprefix
    while IFS=$'\t' read -r bgsid bgjob bgname bgcfg; do
      [ -n "$bgsid" ] || continue
      case "$pane_sids" in *" $bgsid "*) continue ;; esac
      bgprefix="claude"
      if [ -n "$bgcfg" ]; then
        for ((cfg_i = 0; cfg_i < ${#EXTRA_DIRS[@]}; cfg_i++)); do
          [ "${EXTRA_DIRS[$cfg_i]}" = "$bgcfg" ] || continue
          if [ -n "${EXTRA_CMDS[$cfg_i]}" ]; then
            bgprefix="<the launch command listed for $(printable "${bgcfg/#$HOME/$tilde}")>"
          else
            bgprefix="env CLAUDE_CONFIG_DIR=$(shell_quote "$bgcfg") claude"
          fi
        done
      fi
      bgline="${bgsid}	${bgname:-(unnamed)}	${bgprefix} attach ${bgjob}"
      case $'\n'"$paneless" in *$'\n'"$bgsid	"*) continue ;; esac
      paneless="${paneless}${bgline}"$'\n'
    done <<<"$bg_live"

    # `|| py_rc=$?` matters: without it `set -e` ends the whole command at the
    # exit below, skipping the lock check and the summary in the one case doctor
    # exists to report.
    # With --json the check prints one JSON object, which doctor_json takes in,
    # and where its findings belong among the others is marked in `found`.
    local py_rc=0 listed=""
    for ((cfg_i = 0; cfg_i < ${#EXTRA_DIRS[@]}; cfg_i++)); do listed+="${EXTRA_DIRS[$cfg_i]}"$'\n'; done
    snapshot_check() {
      TAP_LIVE_IN_TMUX="$live_in_tmux" TAP_LIVE_OUTSIDE="$live_outside" \
        TAP_UNIDENTIFIED_CODEX="$unidentified_codex" TAP_UNIDENTIFIED_ATTACH="$unidentified_attach" \
        TAP_UNIDENTIFIED_OTHER="$unidentified_other" TAP_LIVE_ELSEWHERE="$live_elsewhere" \
        TAP_OPTED_OUT="$([ -e "$HOME/.claude/no-tmux-agent-panes" ] && echo 1 || echo 0)" \
        TAP_SNAPSHOT_VERSION="$SNAPSHOT_VERSION" TAP_CONFIG_DIRS="$listed" \
        TAP_UNKNOWN_CONFIG="$unknown_config" TAP_DOCTOR_JSON="$as_json" \
        TAP_SNAP_DIR_EXISTS="$snap_dir_exists" TAP_PANELESS="$paneless" \
        "$PY_BIN" -I "$PY_DIR/snapshot_check.py" "$SNAP_DIR"
    }
    if [ "$as_json" -eq 1 ]; then
      found+=(snapshot "" "")
      # Its stderr too, so a traceback can't follow the JSON out.
      snapshot_json="$(snapshot_check 2>/dev/null)" || py_rc=$?
    else
      snapshot_check || py_rc=$?
    fi
    case "$py_rc" in
      0) ;;
      3) problems=$((problems + 1)) ;;
      *)
        snapshot_json=""
        say_warn snapshot_check_failed "the snapshot check itself failed (python exited $py_rc)" ;;
    esac

    # 5. Leftover locks. A save holds its lock while it writes, and the next
    # save reclaims one only once it is older than LOCK_STALE_SECONDS, so only
    # an older lock is one a save died holding. A younger one belongs to a save
    # in progress, and counting it would fail a scheduled doctor that happened
    # to run during a save. A restore's lock is left out: it is held for the
    # whole of a running restore, and no save reclaims it.
    # There are none to find before the snapshot directory exists.
    if [ "$snap_dir_exists" -eq 1 ]; then
      # A find that fails, as it does when the directory vanishes or turns
      # unreadable while doctor runs, leaves the count unknown, not zero. It
      # runs as an `if` condition, because under set -e and pipefail a failed
      # scan would otherwise end doctor before the report, or the JSON.
      if ! find "$SNAP_DIR" -maxdepth 1 -name '*.lock' ! -name '*.restore.lock' -type d >/dev/null 2>&1; then
        locks=""
        say_warn_uncounted lock_scan_failed "couldn't list the lock directories in $(printable "$SNAP_DIR") — whether a save left one behind is unknown"
      else
        # The same test a save makes before it reclaims a lock. A lock gone
        # since the scan was released, and isn't counted either way. The locks
        # are read through a glob rather than from find's output, so a newline
        # in the directory's path can't split one.
        local lk lk_age stale="" fresh=0 shown=0
        locks=0
        for lk in "$SNAP_DIR"/*.lock; do
          [ -d "$lk" ] || continue
          case "$lk" in *.restore.lock) continue ;; esac
          lk_age="$(age_seconds "$lk")"
          [ -n "$lk_age" ] || continue
          if [ "$lk_age" -gt "$LOCK_STALE_SECONDS" ]; then
            locks=$((locks + 1))
            [ "$shown" -ge 3 ] || stale="${stale}${lk##*/} (age ${lk_age}s)"$'\n'
            shown=$((shown + 1))
          else
            fresh=$((fresh + 1))
          fi
        done
        if [ "$locks" -eq 0 ]; then
          say_ok "no leftover lock directories"
        else
          say_warn leftover_locks "leftover lock directories older than ${LOCK_STALE_SECONDS}s: $locks — a save died holding one, and the next save reclaims it"
          while IFS= read -r lk; do
            [ -z "$lk" ] || say_more "$lk"
          done <<<"$stale"
        fi
        [ "$fresh" -eq 0 ] ||
          say_info "" "lock directories younger than ${LOCK_STALE_SECONDS}s, held by a save in progress: $fresh"
      fi
    fi
  fi

  if [ "$as_json" -eq 1 ]; then
    local hook_codex=0 timer_socket="" timer_record
    [ -z "$codex_hook" ] || hook_codex=1
    # Read once: a timer stopping now removes the file, and a second read that
    # failed would end doctor under set -e before it printed anything.
    timer_record="$(cat "$timer_server_file" 2>/dev/null || true)"
    if [ -n "$daemon_pid" ] && [ "$(printf '%s\n' "$timer_record" | sed -n 1p)" = "$daemon_pid" ]; then
      timer_socket="$(printf '%s\n' "$timer_record" | sed -n 3p)"
    fi
    local server_running=0
    ! tmux_cmd list-sessions >/dev/null 2>&1 || server_running=1
    TAP_DOCTOR_VERSION="$VERSION" TAP_DOCTOR_SNAPSHOT="$snapshot_json" \
      TAP_DOCTOR_OPTED_OUT="$([ -e "$HOME/.claude/no-tmux-agent-panes" ] && echo 1 || echo 0)" \
      TAP_DOCTOR_SERVER_RUNNING="$server_running" \
      TAP_DOCTOR_TIMER_PID="$daemon_pid" TAP_DOCTOR_TIMER_SCRIPT="$daemon_script" \
      TAP_DOCTOR_TIMER_SOCKET="$timer_socket" TAP_DOCTOR_TIMER_REACHABLE="$timer_reachable" \
      TAP_DOCTOR_HOOK_PLUGIN="$plugin_on" TAP_DOCTOR_HOOK_SETTINGS="$hook_found" \
      TAP_DOCTOR_HOOK_CODEX="$hook_codex" TAP_DOCTOR_HOOK_GROK="$hook_grok" \
      TAP_DOCTOR_HOOK_ANTIGRAVITY="$hook_agy" TAP_DOCTOR_LOCKS="$locks" TAP_DOCTOR_TIMER_COUNT="$timers" \
      doctor_json ${found[@]+"${found[@]}"} || return 1
    [ "$problems" -eq 0 ] || return 1
    return 0
  fi
  echo
  if [ "$problems" -eq 0 ]; then
    echo "no problems found"
  else
    echo "$problems problem(s) found — see WARN above"
    return 1
  fi
}
