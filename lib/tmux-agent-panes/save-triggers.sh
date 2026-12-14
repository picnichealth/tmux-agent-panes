# shellcheck shell=bash
# tmux-agent-panes: for doctor, the hooks and plugins that save when a Claude
# Code or Grok session starts. bin/tmux-agent-panes sources this file.

# What doctor needs to know about Claude Code's save triggers, one
# tab-separated line each:
#   hook <file>                 a settings file whose SessionStart hooks run
#                               tmux-agent-panes
#   managed-hook <file>         the same, for a managed settings file
#   conditional <file>          a settings file with a SessionStart hook that
#                               runs tmux-agent-panes and has an `if` field,
#                               which stops it running
#   narrow <file> <matchers> <left out>  a file whose save hooks' matchers
#                               leave out clear, compact, resume or fork, which
#                               <left out> names, when every other file's do too
#   disable <file> <true|false> a settings file that sets disableAllHooks
#   managed-disable <file> <true|false>  the same, for a managed settings file
#   managed-only <file> <true|false>  a managed settings file that sets
#                               allowManagedHooksOnly
#   enabled <file> <true|false> a settings file that turns the plugin on or off
#   managed-enabled <file> <true|false>  the same, for a managed settings file
#   installed <id> <version> <scope> <here>  the plugin, from Claude Code's
#                               install record. <here> is yes for an install for
#                               the user, or for the project in one of the
#                               directories in $1, and no otherwise.
#   unreadable <file>           a settings file that isn't valid JSON
# $1 is Claude Code's install record, $2 the project directories, one per
# line, and the rest are the settings files, in the order Claude Code applies
# them. After an argument --managed come the managed settings files, which
# take precedence over all of them. Only the SessionStart entries
# under the `hooks` key are searched for a hook. A hook on another event, such
# as Stop, doesn't save when a session starts, and the plugin's
# `enabledPlugins` and `extraKnownMarketplaces` entries name this tool too.
# A file that several of the names reach reports its hooks and a parse error
# once, at its first position: run from $HOME, the project's
# .claude/settings.json is the user's. Its plugin setting is still applied at
# every position, because a later one takes precedence.
claude_hook_sources() {
  "$PY_BIN" -I "$PY_DIR/claude_hook_sources.py" "$@"
}

# The system directory of Claude Code's managed settings files, which
# claude_managed_files describes.
claude_managed_dir() {
  if [ -n "${TMUX_AGENT_PANES_CLAUDE_MANAGED_DIR:-}" ]; then
    printf '%s\n' "$TMUX_AGENT_PANES_CLAUDE_MANAGED_DIR"
  elif [ "$UNAME" = "Darwin" ]; then
    printf '%s\n' "/Library/Application Support/ClaudeCode"
  else
    printf '%s\n' "/etc/claude-code"
  fi
}

# The managed settings files Claude Code reads on this machine, one on each
# line, in the order it merges them. Claude Code's managed settings page puts
# them in a system directory, /Library/Application Support/ClaudeCode on
# macOS and /etc/claude-code on Linux: managed-settings.json first, then each
# *.json file in managed-settings.d, in alphabetical order, leaving out hidden
# files. TMUX_AGENT_PANES_CLAUDE_MANAGED_DIR takes the directory's place, for
# the tests. Managed settings that MDM or the claude.ai admin console deliver
# aren't files here, and aren't read. When either one delivers a policy, the
# managed settings page says Claude Code by default uses that source and
# ignores these files. doctor can't tell, so it reads them anyway.
claude_managed_files() {
  local dir f
  dir="$(claude_managed_dir)"
  [ ! -f "$dir/managed-settings.json" ] || printf '%s\n' "$dir/managed-settings.json"
  for f in "$dir/managed-settings.d"/*.json; do
    [ ! -f "$f" ] || printf '%s\n' "$f"
  done
}

# True when the plugin's hook runs for a session. $1 is the plugin's install
# record, or nothing when it isn't installed. An install for the user, or for
# this project, which its entry names by its path ($2 is yes), is on unless a
# settings file turns it off ($3 is false). Any other install counts only where
# a settings file enables it ($3 is true).
plugin_counts() {
  [ -n "$1" ] && { [ "$3" = true ] || { [ "$2" = yes ] && [ "$3" != false ]; }; }
}

# The save triggers Claude Code has for the sessions of one config directory,
# one word on each line: "hook", "plugin", and "unreadable" when the
# directory's own settings file, the first one given, isn't valid JSON. The
# arguments are claude_hook_sources's. A later settings file overrides an
# earlier one, and a managed one overrides them all, as in cmd_doctor, which
# gives the rules.
claude_save_triggers() {
  local line hook=0 mhook=0 installed="" here=no enabled="" forced="" off="" offm=0 monly=0 tab=$'\t'
  while IFS= read -r line; do
    case "$line" in
      "hook$tab"*) hook=1 ;;
      "managed-hook$tab"*) mhook=1 ;;
      "disable$tab"*"${tab}true") off=true; offm=0 ;;
      "disable$tab"*"${tab}false") off=false ;;
      "managed-disable$tab"*"${tab}true") off=true; offm=1 ;;
      "managed-disable$tab"*"${tab}false") off=false ;;
      "managed-only$tab"*"${tab}true") monly=1 ;;
      "managed-only$tab"*"${tab}false") monly=0 ;;
      "enabled$tab"*"${tab}true") enabled=true; forced="" ;;
      "enabled$tab"*"${tab}false") enabled=false; forced="" ;;
      "managed-enabled$tab"*"${tab}true") enabled=true; forced=true ;;
      "managed-enabled$tab"*"${tab}false") enabled=false; forced="" ;;
      "installed$tab"*"${tab}yes") installed=1; here=yes ;;
      "installed$tab"*) installed=1; here=no ;;
      "unreadable$tab$3") echo unreadable ;;
    esac
  done < <(claude_hook_sources "$@")
  # disableAllHooks in managed settings turns off every hook. Elsewhere, and
  # allowManagedHooksOnly, it leaves the managed hooks and a plugin that
  # managed settings enable.
  local others_off=0
  if [ "$off" = true ]; then
    [ "$offm" -eq 0 ] || return 0
    others_off=1
  fi
  [ "$monly" -eq 0 ] || others_off=1
  if [ "$mhook" -eq 1 ] || { [ "$hook" -eq 1 ] && [ "$others_off" -eq 0 ]; }; then echo hook; fi
  if plugin_counts "$installed" "$here" "$enabled" && { [ "$others_off" -eq 0 ] || [ "$forced" = true ]; }; then
    echo plugin
  fi
  return 0
}

# The directory of Grok's system-wide managed files, which its configuration
# reference puts in /etc/grok. TMUX_AGENT_PANES_GROK_SYSTEM_DIR takes its
# place, for the tests.
grok_system_dir() { printf '%s\n' "${TMUX_AGENT_PANES_GROK_SYSTEM_DIR:-/etc/grok}"; }

# The file that turns on Grok's allow_managed_hooks_only, or nothing, given
# Grok's home directory as $1. With it on, Grok runs only the hooks in the
# files an organization enforces, and skips every other hook: its hooks
# directory, every TOML file in its home directory, a project's hooks and
# Claude Code's and Cursor's files. The files it enforces are the two in
# /etc/grok, and the requirements.toml in its home directory while that file
# matches the signature that Grok's deployment sent.
#
# Grok's hooks guide says requirements.toml or managed_config.toml, in its
# home directory or /etc/grok, or Claude Code's managed-settings.json, can
# turn it on, as allow_managed_hooks_only or allowManagedHooksOnly. A value
# that isn't a Boolean turns it on too, and no file can turn it off again. In
# TOML it is a key at the top, before the first table.
#
# Grok's deployment writes the requirements.toml in Grok's home directory and
# signs it. Grok's source reads the setting from that file without checking
# the signature: requirements_layers in validation.rs loads the file, and
# apply_policy_source in managed_policy/mod.rs turns the setting on from it as
# from any other file. So it is read here whether or not the signature
# verifies.
#
# Grok reads the files in this order: /etc/grok's requirements.toml, then its
# managed_config.toml, then the requirements.toml in Grok's home directory,
# then the managed_config.toml there, then Claude Code's file. The first that
# turns the setting on is the file Grok names, except that Claude Code's file,
# which an administrator owns, takes the name from a file in Grok's home
# directory. pin_disabled in managed_policy/mod.rs does this. The files are
# read here in the order that names the same file.
#
# macOS device management can turn the setting on too, and isn't a file here.
grok_managed_only_file() {
  local dir
  dir="$(grok_system_dir)"
  "$PY_BIN" -I "$PY_DIR/grok_managed_only_file.py" "$dir/requirements.toml" "$dir/managed_config.toml" \
    "$(claude_managed_dir)/managed-settings.json" "$1/requirements.toml" "$1/managed_config.toml"
}

# True when Grok's compatibility with $1, claude or cursor, is off for hooks,
# so Grok doesn't run the hooks in that CLI's files, given Grok's home
# directory as $2. `hooks = false` under [compat.claude] or [compat.cursor]
# turns it off, and so does GROK_CLAUDE_HOOKS_ENABLED or
# GROK_CURSOR_HOOKS_ENABLED. With none of them set, it is on.
#
# Grok's configuration reference merges its files in this order, a later file
# winning: managed_config.toml in /etc/grok, then the one in its home
# directory, then config.toml, then the requirements.toml in its home
# directory, then the one in /etc/grok. The variable wins over every file.
# Grok's source, compat.rs and config_layers.rs in xai-org/grok-build,
# resolves the switch the same way. It reads the variable as it reads its
# other switches: 1, true, yes, on or enabled turns it on, 0, false, no, off
# or disabled turns it off, and any other value leaves the files to decide.
#
# Grok's deployment writes the requirements.toml in Grok's home directory and
# signs it. Grok's source merges that file into its configuration without
# checking the signature, so its switches are read here whether or not the
# signature verifies.
#
# The variable is read from doctor's own environment, which is the one Grok
# gets only when you start both from the same shell. Other sources that can
# set the switch aren't read. macOS device management is not a file here. A
# file's [[version_overrides]] and [[campaigns]] tables,
# GROK_CAMPAIGNS_OVERRIDE and Grok's deployment can each patch the merged
# configuration. And a value that Grok's deployment sends decides when no
# file and no variable sets the switch.
grok_compat_off() {
  local sys_dir
  sys_dir="$(grok_system_dir)"
  "$PY_BIN" -I "$PY_DIR/grok_compat_off.py" "$1" "$sys_dir/requirements.toml" "$2/requirements.toml" "$2/config.toml" \
    "$2/managed_config.toml" "$sys_dir/managed_config.toml"
}

# The save hooks Grok would run for a session started in this directory, read
# as Grok's own code at xai-org/grok-build 2bdd1d6a63 reads them, one on each
# line: a category, a tab, the file, a tab, and a plugin's name or nothing.
# $1 is Grok's home directory, $2 its system directory, $3 the root of this
# directory's git checkout or nothing, and $4 and $5 are 1 when Grok reads
# Claude Code's and Cursor's hook files, as grok_compat_off says.
#
# The categories:
#   enforced  a file in /etc/grok, whose hooks Grok always runs
#   own       Grok's own files: its config files, its hooks directory, and
#             each file or directory its hooks-paths file names, which Grok's
#             /hooks command adds
#   plugin    an installed plugin's hooks
#   project   a project's .grok/hooks
#   cursor    Cursor's hooks file, the user's or a project's
#   claude    Claude Code's settings.json or settings.local.json, the user's
#             or a project's
#   disabled  a save hook that Grok would run but that ~/.grok/disabled-hooks
#             turns off
#   signed    the requirements.toml in Grok's home directory holds a save
#             hook, whether or not it runs
#
# What it follows, from discovery.rs, config.rs and trust.rs in Grok's hooks
# crate, and loader.rs and global_hook_sources.rs in its config crate:
#   - The files, in Grok's order: the config files, highest authority first,
#     then the hooks directory, the hooks-paths entries, Claude Code's and
#     Cursor's files in the home directory, and the project's files. Grok
#     reads a project's files only at the root of its git checkout, and none
#     outside one. It reads them only once the project is trusted, which
#     doctor doesn't check.
#   - Claude Code's files only while Grok hasn't imported Claude Code's
#     settings, which sets imported under [claude_compat] in config.toml.
#     Grok reads only their hooks, so disableAllHooks and a hook's if field
#     don't change what it runs.
#   - Grok's parser. A group needs a list of handlers under hooks, and a
#     handler a string type. In a JSON file, one malformed event that Grok
#     knows drops the whole file. In a config file it drops only that event.
#     Cursor's own flat entries have no inner list, so Grok loads nothing from
#     such a file, though its hooks guide says Cursor's file loads unchanged.
#   - One copy of a hook found in several files: the first, unless a later
#     copy comes from a tier that ranks higher.
#   - The disabled-hooks file, which names a hook by its source, its file's
#     name, the event, and the positions of its group and of the hook. Grok
#     numbers the groups under every spelling of SessionStart together, in
#     the order of a hash map, so when one file uses two spellings, every
#     order gives a name that turns the hook off. A hook in /etc/grok, or in
#     a requirements.toml that matches its signature, can't be turned off.
#   - The plugins Grok finds for the user, from discovery.rs, registry.rs and
#     hooks_adapter.rs in its agent crate, and plugins.rs in its workspace
#     crate: their directories, Grok's install registry and Claude Code's
#     install record. A plugin's hooks run while a list enables it. Grok
#     adds its plugin hooks after the others, without keeping one copy.
#     The plugins of a project, of a marketplace's catalog, of
#     [plugins].paths and of --plugin-dir aren't read, so a save hook there
#     isn't counted, and a plugin there that has the name of one read here
#     isn't seen to replace it.
grok_save_triggers() {
  "$PY_BIN" -I "$PY_DIR/grok_save_triggers.py" "$@"
}

# The first of files $2… that holds a SessionStart hook naming tmux-agent-panes,
# for a CLI other than Claude Code, or nothing. $1 says how to read them:
#   hooks-json   a hooks file in Claude Code's shape, {"hooks": {"SessionStart":
#                [...]}}, as Codex reads
#   agy-json     Antigravity's hooks file, {"<name>": {"SessionStart": [...]}}.
#                A named hook with "enabled": false doesn't run, as
#                Antigravity's hooks page says, so it isn't a trigger.
#   toml         a config.toml with hooks under [[hooks.SessionStart]], as
#                Codex reads. It is read line by line, because Python reads
#                TOML only from 3.11 on.
#   scripts      the files under directory $2 that a SessionStart command in
#                files $3… runs, Codex's hooks/ directory. A script there
#                names this tool, and the hook's command runs the script, by
#                its path, as runs() below reads it.
# Only the command of a SessionStart hook counts. A mention of the tool
# anywhere else in a file, such as in a status message, a comment, a Stop hook
# or a project path, isn't a trigger.
save_trigger_in() {
  "$PY_BIN" -I "$PY_DIR/save_trigger_in.py" "$@"
}
