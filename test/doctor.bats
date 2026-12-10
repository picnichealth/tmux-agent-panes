#!/usr/bin/env bats
# tmux-agent-panes doctor, the health check.

load helpers

setup() { isolate; start_server; }
teardown() { cleanup; }

@test "doctor finds the save hooks for Claude Code and Codex" {
  mkdir -p "$HOME/.codex"
  printf '{"hooks":{"SessionStart":[{"hooks":[{"type":"command","command":"%s save"}]}]}}\n' \
    "$TOOL" | tee "$HOME/.claude/settings.json" > "$HOME/.codex/hooks.json"

  run tap doctor
  assert_contains "$output" "save hook installed in ~/.claude/settings.json"
  assert_contains "$output" "Codex save trigger found in ~/.codex/hooks.json"
}

@test "doctor warns when the Codex save hook is missing" {
  mkdir -p "$HOME/.codex"
  run tap doctor
  assert_contains "$output" "Codex SessionStart save trigger not installed"
}

@test "doctor counts only SessionStart hooks as save triggers, and a missing Codex one isn't a problem" {
  install_plugin_records
  python3 - "$HOME/.claude/settings.json" "$TOOL" <<'PY'
import json, sys
path, tool = sys.argv[1:3]
d = json.load(open(path))
d["hooks"] = {"Stop": [{"hooks": [{"type": "command", "command": tool + " save"}]}]}
json.dump(d, open(path, "w"))
PY
  mkdir -p "$HOME/.codex"
  printf '{"hooks":{"Stop":[{"hooks":[{"type":"command","command":"%s save"}]}]}}\n' \
    "$TOOL" > "$HOME/.codex/hooks.json"

  run tap doctor
  [ "$status" -eq 0 ]
  assert_contains "$output" "Claude Code plugin installed"
  refute_contains "$output" "save hook installed"
  refute_contains "$output" "both the plugin and a save hook"
  assert_contains "$output" "--    Codex SessionStart save trigger not installed"
}

@test "doctor finds a Codex save trigger in config.toml, or in a script that a SessionStart hook names" {
  mkdir -p "$HOME/.codex/hooks"
  printf '#!/bin/sh\n%s save\n' "$TOOL" > "$HOME/.codex/hooks/save-panes.sh"
  run tap doctor
  assert_contains "$output" "Codex SessionStart save trigger not installed"

  printf '{"hooks":{"SessionStart":[{"hooks":[{"type":"command","command":"sh ~/.codex/hooks/save-panes.sh"}]}]}}\n' \
    > "$HOME/.codex/hooks.json"
  run tap doctor
  assert_contains "$output" "Codex save trigger found in ~/.codex/hooks/save-panes.sh — Codex runs it once you trust it"

  rm "$HOME/.codex/hooks.json"
  printf '[[hooks.SessionStart]]\n\n[[hooks.SessionStart.hooks]]\ntype = "command"\ncommand = "%s save"\n' \
    "$TOOL" > "$HOME/.codex/config.toml"
  run tap doctor
  assert_contains "$output" "Codex save trigger found in ~/.codex/config.toml"
}

@test "doctor counts a Codex hook script only when the hook's command runs it" {
  mkdir -p "$HOME/.codex/hooks"
  printf '#!/bin/sh\n%s save\n' "$TOOL" > "$HOME/.codex/hooks/save-panes.sh"
  local cmd
  # Each of these names the script without running it, or runs another one
  # whose name contains it.
  for cmd in 'echo save-panes.sh' 'true save-panes.sh' 'sh ~/bin/my-save-panes.sh' \
      'cat ~/.codex/hooks/save-panes.sh' 'sh ~/.codex/hooks/save-panes.sh.bak' \
      'echo ~/.codex/hooks/save-panes.sh; true' 'true # ~/.codex/hooks/save-panes.sh'; do
    python3 -c 'import json, sys; json.dump({"hooks": {"SessionStart": [{"hooks": [{"type": "command", "command": sys.argv[1]}]}]}}, open(sys.argv[2], "w"))' \
      "$cmd" "$HOME/.codex/hooks.json"
    run tap doctor
    assert_contains "$output" "Codex SessionStart save trigger not installed" || { echo "counted: $cmd"; return 1; }
  done
  # Each of these runs it, as an install would.
  for cmd in '~/.codex/hooks/save-panes.sh' '"$HOME/.codex/hooks/save-panes.sh"' \
      'bash ~/.codex/hooks/save-panes.sh' '/usr/bin/env sh -e "${HOME}/.codex/hooks/save-panes.sh"' \
      '[ -n "$TMUX" ] || exit 0; ( "$HOME/.codex/hooks/save-panes.sh" >/dev/null 2>&1 </dev/null & ); exit 0' \
      "bash -c '~/.codex/hooks/save-panes.sh'" 'FOO=1 nohup sh ~/.codex/hooks/save-panes.sh'; do
    python3 -c 'import json, sys; json.dump({"hooks": {"SessionStart": [{"hooks": [{"type": "command", "command": sys.argv[1]}]}]}}, open(sys.argv[2], "w"))' \
      "$cmd" "$HOME/.codex/hooks.json"
    run tap doctor
    assert_contains "$output" "Codex save trigger found in ~/.codex/hooks/save-panes.sh" || { echo "not counted: $cmd"; return 1; }
  done
}

@test "doctor counts a Codex hook script named through \${VAR:-default}, as a shell expands it" {
  mkdir -p "$HOME/.codex/hooks/example"
  printf '#!/bin/sh\n%s save\n' "$TOOL" > "$HOME/.codex/hooks/example/codex-hook.sh"
  hook_command() {
    python3 -c 'import json, sys; json.dump({"hooks": {"SessionStart": [{"hooks": [{"type": "command", "command": sys.argv[1]}]}]}}, open(sys.argv[2], "w"))' \
      "$1" "${CODEX_HOME:-$HOME/.codex}/hooks.json"
  }
  local cmd
  # With CODEX_HOME unset, each of these names the script in ~/.codex.
  for cmd in '"${CODEX_HOME:-$HOME/.codex}/hooks/example/codex-hook.sh"' \
      '${CODEX_HOME-$HOME/.codex}/hooks/example/codex-hook.sh' \
      'sh "${HOME}/.codex/hooks/example/codex-hook.sh"' \
      '${NO_SUCH_VAR:-~/.codex}/hooks/example/codex-hook.sh' \
      '${NO_SUCH_VAR:-${HOME}/.codex}/hooks/example/codex-hook.sh' \
      '$NO_SUCH_VAR$HOME/.codex/hooks/example/codex-hook.sh'; do
    hook_command "$cmd"
    run tap doctor
    assert_contains "$output" "Codex save trigger found in ~/.codex/hooks/example/codex-hook.sh" || { echo "not counted: $cmd"; return 1; }
  done
  # A parameter expansion of another form is left as written, so it doesn't count.
  for cmd in '"${CODEX_HOME:=$HOME/.codex}/hooks/example/codex-hook.sh"' \
      '"${HOME%/}/.codex/hooks/example/codex-hook.sh"'; do
    hook_command "$cmd"
    run tap doctor
    assert_contains "$output" "Codex SessionStart save trigger not installed" || { echo "counted: $cmd"; return 1; }
  done

  # Set but empty, CODEX_HOME takes the default only with the colon.
  export CODEX_HOME=""
  hook_command '"${CODEX_HOME:-$HOME/.codex}/hooks/example/codex-hook.sh"'
  run tap doctor
  assert_contains "$output" "Codex save trigger found in ~/.codex/hooks/example/codex-hook.sh"
  hook_command '"${CODEX_HOME-$HOME/.codex}/hooks/example/codex-hook.sh"'
  run tap doctor
  assert_contains "$output" "Codex SessionStart save trigger not installed"

  # Set, CODEX_HOME names the script in its own directory.
  export CODEX_HOME="$HOME/codex-elsewhere"
  mv "$HOME/.codex" "$CODEX_HOME"
  hook_command '"${CODEX_HOME:-$HOME/.codex}/hooks/example/codex-hook.sh"'
  run tap doctor
  assert_contains "$output" "Codex save trigger found in ~/codex-elsewhere/hooks/example/codex-hook.sh"
  doctor_json
  [ "$(jget hooks.codex)" = true ]
}

@test "doctor counts only a Claude Code SessionStart hook's command as a save trigger" {
  # The tool's name in a status message, or in a prompt hook, runs nothing.
  python3 - "$HOME/.claude/settings.json" "$TOOL" <<'PY'
import json, sys
path, tool = sys.argv[1:3]
json.dump({"hooks": {"SessionStart": [{"hooks": [
    {"type": "command", "command": "true", "statusMessage": tool + " save"},
    {"type": "prompt", "prompt": "run " + tool + " save"}]}]}}, open(path, "w"))
PY
  doctor_json
  [ "$(jget hooks.claude)" = '[]' ]
  assert_warning no_save_hook

  # A hook in exec form runs its command with its args, and either can name
  # the tool.
  local hook
  for hook in "\"command\": \"$TOOL\", \"args\": [\"save\"]" \
      "\"command\": \"bash\", \"args\": [\"-c\", \"$TOOL save\"]"; do
    printf '{"hooks": {"SessionStart": [{"hooks": [{"type": "command", %s}]}]}}\n' "$hook" \
      > "$HOME/.claude/settings.json"
    doctor_json
    [ "$(jget hooks.claude)" = '["settings"]' ]
  done
}

@test "doctor counts only a Codex SessionStart hook's command as a save trigger" {
  mkdir -p "$HOME/.codex/hooks"
  printf '{"hooks":{"SessionStart":[{"hooks":[{"type":"command","command":"true","statusMessage":"%s save"}]}]}}\n' \
    "$TOOL" > "$HOME/.codex/hooks.json"
  printf '[[hooks.SessionStart]]\n[[hooks.SessionStart.hooks]]\ntype = "command"\ncommand = "true"  # %s save\nstatusMessage = "%s save"\n' \
    "$TOOL" "$TOOL" > "$HOME/.codex/config.toml"
  # A script under hooks/ counts only when a hook's command names it.
  printf '#!/bin/sh\n%s save\n' "$TOOL" > "$HOME/.codex/hooks/save-panes.sh"
  printf '[[hooks.SessionStart.hooks]]\ncommand = "true"\nstatusMessage = "save-panes.sh"\n' \
    >> "$HOME/.codex/config.toml"
  printf '[[hooks.SessionStart]]\nhooks = [{ type = "command", command = "true", statusMessage = "# command = %s save" }]\n' \
    "$TOOL" >> "$HOME/.codex/config.toml"
  run tap doctor
  assert_contains "$output" "Codex SessionStart save trigger not installed"

  # A command in an inline table counts.
  printf '[[hooks.SessionStart]]\nhooks = [{ type = "command", command = "%s save" }]\n' \
    "$TOOL" > "$HOME/.codex/config.toml"
  run tap doctor
  assert_contains "$output" "Codex save trigger found in ~/.codex/config.toml"

  # Codex's own example writes the command as a '...' string, with double
  # quotes inside it. A command can also be a tripled string over lines.
  printf "[[hooks.SessionStart]]\n[[hooks.SessionStart.hooks]]\ncommand = '\"%s\" save'  # saves\n" \
    "$TOOL" > "$HOME/.codex/config.toml"
  run tap doctor
  assert_contains "$output" "Codex save trigger found in ~/.codex/config.toml"
  printf '[[hooks.SessionStart]]\n[[hooks.SessionStart.hooks]]\ncommand = """\n%s save\n"""\n' \
    "$TOOL" > "$HOME/.codex/config.toml"
  run tap doctor
  assert_contains "$output" "Codex save trigger found in ~/.codex/config.toml"
}

@test "doctor reports hooks that disableAllHooks turns off, as the last settings file leaves it" {
  install_plugin_records
  python3 - "$HOME/.claude/settings.json" <<'PY'
import json, sys
d = json.load(open(sys.argv[1]))
d["disableAllHooks"] = True
json.dump(d, open(sys.argv[1], "w"))
PY
  doctor_json
  assert_warning hooks_disabled
  refute_contains " $(jcodes warnings) " " no_save_hook "
  [ "$(jget hooks.claude)" = '[]' ]
  run tap doctor
  assert_contains "$output" "disableAllHooks is true in ~/.claude/settings.json, so the plugin's save hook doesn't run"
  refute_contains "$output" "it saves when a session starts"

  # A project's own settings come after the user's.
  mkdir -p "$BATS_TEST_TMPDIR/project/.claude"
  printf '{"disableAllHooks": false}\n' > "$BATS_TEST_TMPDIR/project/.claude/settings.json"
  cd "$BATS_TEST_TMPDIR/project"
  run tap doctor
  assert_contains "$output" "it saves when a session starts"
  refute_contains "$output" "disableAllHooks"
}

# A settings file holding only a save hook on SessionStart, with matcher $1.
# The file is $2, or the user settings file.
save_hook_with_matcher() {
  python3 - "${2:-$HOME/.claude/settings.json}" "$TOOL" "$1" <<'PY'
import json, sys
path, tool, matcher = sys.argv[1:4]
json.dump({"hooks": {"SessionStart": [{"matcher": matcher, "hooks": [
    {"type": "command", "command": tool + " save"}]}]}}, open(path, "w"))
PY
}

@test "doctor says when the save hook's matcher leaves out clear, compact, resume or fork" {
  for matcher in startup '^(startup|clear)$' 'startup, clear' 'startup|clear|compact' 'startup|clear|compact|resume'; do
    save_hook_with_matcher "$matcher"
    doctor_json
    [ "$JSON_STATUS" -eq 0 ]
    [ "$(jget hooks.claude)" = '["settings"]' ]
    assert_warning save_hook_matcher_narrow
  done
  assert_contains "$(jmessage warnings save_hook_matcher_narrow)" "has the matcher 'startup|clear|compact|resume', which leaves out fork"
  save_hook_with_matcher 'startup|clear|compact'
  doctor_json
  assert_contains "$(jmessage warnings save_hook_matcher_narrow)" "which leaves out resume and fork"
  save_hook_with_matcher startup
  doctor_json
  assert_contains "$(jmessage warnings save_hook_matcher_narrow)" "which leaves out clear, compact, resume and fork"
  for matcher in "" "*" "startup|clear|compact|resume|fork" "resume,clear , compact,fork" ".*"; do
    save_hook_with_matcher "$matcher"
    doctor_json
    [ "$(jget hooks.claude)" = '["settings"]' ]
    refute_contains " $(jcodes warnings) " " save_hook_matcher_narrow "
  done
  # Two hooks that cover every start between them.
  python3 - "$HOME/.claude/settings.json" "$TOOL" <<'PY'
import json, sys
path, tool = sys.argv[1:3]
hook = [{"type": "command", "command": tool + " save"}]
json.dump({"hooks": {"SessionStart": [{"matcher": "startup", "hooks": hook},
                                      {"matcher": "clear|compact|resume|fork", "hooks": hook}]}}, open(path, "w"))
PY
  doctor_json
  refute_contains " $(jcodes warnings) " " save_hook_matcher_narrow "
}

@test "doctor doesn't count a save hook that has an if field, and says why" {
  # Claude Code's hooks page says `if` is evaluated only on tool events, and
  # that on other events a hook with `if` set doesn't run.
  python3 - "$HOME/.claude/settings.json" "$TOOL" <<'PY2'
import json, sys
path, tool = sys.argv[1:3]
json.dump({"hooks": {"SessionStart": [{"hooks": [
    {"type": "command", "command": tool + " save", "if": "Bash(*)"}]}]}}, open(path, "w"))
PY2
  doctor_json
  [ "$(jget hooks.claude)" = '[]' ]
  assert_warning no_save_hook
  assert_warning save_hook_has_if
  assert_contains "$(jmessage warnings save_hook_has_if)" "the save hook in ~/.claude/settings.json has an \`if\` field, so it doesn't run"
  run tap doctor
  refute_contains "$output" "save hook installed"

  # A save hook beside it that has no `if` runs, and the warning stays.
  python3 - "$HOME/.claude/settings.json" "$TOOL" <<'PY2'
import json, sys
path, tool = sys.argv[1:3]
json.dump({"hooks": {"SessionStart": [{"hooks": [
    {"type": "command", "command": tool + " save", "if": "Bash(*)"},
    {"type": "command", "command": tool + " save"}]}]}}, open(path, "w"))
PY2
  doctor_json
  [ "$(jget hooks.claude)" = '["settings"]' ]
  assert_warning save_hook_has_if
  refute_contains " $(jcodes warnings) " " no_save_hook "
}

@test "doctor judges the save hooks of every settings file together, and none with the plugin on" {
  # A user hook on startup and clear, and a project hook on compact, resume
  # and fork, cover clear, compact, resume and fork between them.
  save_hook_with_matcher 'startup|clear'
  mkdir -p "$BATS_TEST_TMPDIR/project/.claude"
  python3 - "$BATS_TEST_TMPDIR/project/.claude/settings.json" "$TOOL" <<'PY'
import json, sys
path, tool = sys.argv[1:3]
json.dump({"hooks": {"SessionStart": [{"matcher": "compact|resume|fork", "hooks": [
    {"type": "command", "command": tool + " save"}]}]}}, open(path, "w"))
PY
  cd "$BATS_TEST_TMPDIR/project"
  doctor_json
  refute_contains " $(jcodes warnings) " " save_hook_matcher_narrow "
  rm "$BATS_TEST_TMPDIR/project/.claude/settings.json"
  doctor_json
  assert_warning save_hook_matcher_narrow

  # The plugin's hook has no matcher, so every start saves.
  install_plugin_records
  python3 - "$HOME/.claude/settings.json" "$TOOL" <<'PY'
import json, sys
path, tool = sys.argv[1:3]
d = json.load(open(path))
d["hooks"] = {"SessionStart": [{"matcher": "startup", "hooks": [
    {"type": "command", "command": tool + " save"}]}]}
json.dump(d, open(path, "w"))
PY
  doctor_json
  assert_problem duplicate_save_hooks
  refute_contains " $(jcodes warnings) " " save_hook_matcher_narrow "
}

# Write managed settings file $1, relative to the test's managed settings
# directory, with a save hook on SessionStart when $2 is "hook", and the JSON
# object of extra keys $3.
managed_settings() {
  mkdir -p "$(dirname "$TMUX_AGENT_PANES_CLAUDE_MANAGED_DIR/$1")"
  python3 - "$TMUX_AGENT_PANES_CLAUDE_MANAGED_DIR/$1" "$TOOL" "$2" "${3:-}" <<'PY'
import json, sys
path, tool, hook, extra = sys.argv[1:5]
d = json.loads(extra or "{}")
if hook == "hook":
    d["hooks"] = {"SessionStart": [{"hooks": [{"type": "command", "command": tool + " save"}]}]}
json.dump(d, open(path, "w"))
PY
}

@test "doctor counts a save hook in Claude Code's managed settings, and in their drop-in files" {
  managed_settings managed-settings.d/10-hooks.json hook
  managed_settings managed-settings.json none '{"env": {}}'
  doctor_json
  [ "$(jget hooks.claude)" = '["settings"]' ]
  refute_contains " $(jcodes warnings) " " no_save_hook "
  run tap doctor
  assert_contains "$output" "save hook installed in $TMUX_AGENT_PANES_CLAUDE_MANAGED_DIR/managed-settings.d/10-hooks.json, a managed settings file"

  # Its matcher counts in the matcher check, as a hook in any settings file's does.
  python3 - "$TMUX_AGENT_PANES_CLAUDE_MANAGED_DIR/managed-settings.d/10-hooks.json" <<'PY'
import json, sys
d = json.load(open(sys.argv[1]))
d["hooks"]["SessionStart"][0]["matcher"] = "startup"
json.dump(d, open(sys.argv[1], "w"))
PY
  doctor_json
  assert_warning save_hook_matcher_narrow
}

@test "disableAllHooks in managed settings turns off every save hook, managed ones included" {
  install_plugin_records
  managed_settings managed-settings.json hook '{"disableAllHooks": true}'
  doctor_json
  [ "$(jget hooks.claude)" = '[]' ]
  assert_contains "$(jmessage warnings hooks_disabled)" "disableAllHooks is true in $TMUX_AGENT_PANES_CLAUDE_MANAGED_DIR/managed-settings.json, so neither the plugin's save hook nor the one in a settings file runs — a save then depends on the timer"

  # A user file can't turn a managed hook off, and a managed false overrides
  # a user true.
  managed_settings managed-settings.json hook
  python3 - "$HOME/.claude/settings.json" <<'PY'
import json, sys
d = json.load(open(sys.argv[1]))
d["disableAllHooks"] = True
json.dump(d, open(sys.argv[1], "w"))
PY
  doctor_json
  [ "$(jget hooks.claude)" = '["settings"]' ]
  assert_contains "$(jmessage warnings hooks_disabled)" "disableAllHooks is true in ~/.claude/settings.json, so the plugin's save hook doesn't run — the save hook in managed settings still runs"
  managed_settings managed-settings.json none '{"disableAllHooks": false}'
  doctor_json
  [ "$(jget hooks.claude)" = '["plugin"]' ]
  refute_contains " $(jcodes warnings) " " hooks_disabled "
}

@test "allowManagedHooksOnly leaves only managed hooks, and the plugin when managed settings enable it" {
  install_plugin_records
  managed_settings managed-settings.json none '{"allowManagedHooksOnly": true}'
  doctor_json
  [ "$(jget hooks.claude)" = '[]' ]
  assert_warning hooks_managed_only
  assert_contains "$(jmessage warnings hooks_managed_only)" "so the plugin's save hook doesn't run — a save then depends on the timer"

  # A user's settings can't set it.
  managed_settings managed-settings.json none
  python3 - "$HOME/.claude/settings.json" <<'PY'
import json, sys
d = json.load(open(sys.argv[1]))
d["allowManagedHooksOnly"] = True
json.dump(d, open(sys.argv[1], "w"))
PY
  doctor_json
  [ "$(jget hooks.claude)" = '["plugin"]' ]

  managed_settings managed-settings.json none '{"allowManagedHooksOnly": true, "enabledPlugins": {"tmux-agent-panes@picnicai": true}}'
  doctor_json
  [ "$(jget hooks.claude)" = '["plugin"]' ]
  refute_contains " $(jcodes warnings) " " hooks_managed_only "
}

@test "the last managed file that sets allowManagedHooksOnly decides it" {
  # Claude Code merges the drop-in files in alphabetical order, and a later
  # file's single value replaces an earlier one's.
  install_plugin_records
  managed_settings managed-settings.d/10-a.json none '{"allowManagedHooksOnly": true}'
  managed_settings managed-settings.d/20-b.json none '{"allowManagedHooksOnly": false}'
  doctor_json
  [ "$(jget hooks.claude)" = '["plugin"]' ]
  refute_contains " $(jcodes warnings) " " hooks_managed_only "

  managed_settings managed-settings.d/10-a.json none '{"allowManagedHooksOnly": false}'
  managed_settings managed-settings.d/20-b.json none '{"allowManagedHooksOnly": true}'
  doctor_json
  [ "$(jget hooks.claude)" = '[]' ]
  assert_warning hooks_managed_only
}

@test "under allowManagedHooksOnly, managed settings enable the plugin only by its full id" {
  # Claude Code matches plugin@marketplace, so the same name from another
  # marketplace leaves the installed plugin blocked.
  install_plugin_records
  managed_settings managed-settings.json none '{"allowManagedHooksOnly": true, "enabledPlugins": {"tmux-agent-panes@another": true}}'
  doctor_json
  [ "$(jget hooks.claude)" = '[]' ]
  assert_warning hooks_managed_only

  # With no install to compare against, a managed entry still says the plugin
  # is enabled but not installed.
  rm "$HOME/.claude/plugins/installed_plugins.json"
  echo '{}' > "$HOME/.claude/settings.json"
  managed_settings managed-settings.json none '{"enabledPlugins": {"tmux-agent-panes@picnicai": true}}'
  doctor_json
  assert_problem plugin_not_installed
  assert_contains "$(jmessage problems plugin_not_installed)" "enabled in $TMUX_AGENT_PANES_CLAUDE_MANAGED_DIR/managed-settings.json but not installed"
}

# A git checkout at $1 with a subdirectory `sub`, both with a .claude folder.
make_checkout() {
  mkdir -p "$1/.claude" "$1/sub/.claude"
  git -C "$1" init -q
}

@test "from a subdirectory, doctor doesn't read the shared settings at the checkout's root" {
  # A session started in a subdirectory reads the shared settings of that
  # directory only. So the root's hook on clear and compact doesn't run, and
  # the user's hook leaves those starts out.
  project="$BATS_TEST_TMPDIR/project"
  make_checkout "$project"
  save_hook_with_matcher 'startup|resume|fork'
  save_hook_with_matcher 'clear|compact' "$project/.claude/settings.json"
  cd "$project/sub"
  doctor_json
  assert_warning save_hook_matcher_narrow
  assert_contains "$(jmessage warnings save_hook_matcher_narrow)" "which leaves out clear and compact"

  # Started at the root, a session reads both.
  cd "$project"
  doctor_json
  refute_contains " $(jcodes warnings) " " save_hook_matcher_narrow "
}

@test "from a subdirectory, the plugin setting in the shared settings at the checkout's root doesn't apply" {
  # The user's settings turn the plugin off and hold a hook on startup only.
  # The root's shared settings turn the plugin on, which a session started in
  # a subdirectory doesn't read.
  project="$BATS_TEST_TMPDIR/project"
  make_checkout "$project"
  install_plugin_records
  python3 - "$HOME/.claude/settings.json" "$TOOL" <<'PY'
import json, sys
path, tool = sys.argv[1:3]
d = json.load(open(path))
d["enabledPlugins"]["tmux-agent-panes@picnicai"] = False
d["hooks"] = {"SessionStart": [{"matcher": "startup", "hooks": [
    {"type": "command", "command": tool + " save"}]}]}
json.dump(d, open(path, "w"))
PY
  plugin_settings true > "$project/.claude/settings.json"
  cd "$project/sub"
  doctor_json
  assert_warning plugin_disabled
  assert_warning save_hook_matcher_narrow

  cd "$project"
  doctor_json
  refute_contains " $(jcodes warnings) " " plugin_disabled "
  refute_contains " $(jcodes warnings) " " save_hook_matcher_narrow "
}

@test "the local settings at the checkout's root take precedence over a local file in the starting directory" {
  project="$BATS_TEST_TMPDIR/project"
  make_checkout "$project"
  install_plugin_records
  plugin_settings false > "$project/.claude/settings.local.json"
  plugin_settings true > "$project/sub/.claude/settings.local.json"
  cd "$project/sub"
  doctor_json
  assert_warning plugin_disabled
}

@test "in a git worktree, doctor reads the main checkout's local settings" {
  main="$BATS_TEST_TMPDIR/main"
  make_checkout "$main"
  git -C "$main" -c user.name=Test -c user.email=test@example.com commit -q --allow-empty -m first
  git -C "$main" worktree add -q "$BATS_TEST_TMPDIR/worktree" 2>/dev/null
  mkdir -p "$BATS_TEST_TMPDIR/worktree/sub"
  save_hook_with_matcher startup
  save_hook_with_matcher 'clear|compact|resume|fork' "$main/.claude/settings.local.json"
  for dir in "$BATS_TEST_TMPDIR/worktree" "$BATS_TEST_TMPDIR/worktree/sub"; do
    cd "$dir"
    doctor_json
    [ "$(jget hooks.claude)" = '["settings"]' ]
    refute_contains " $(jcodes warnings) " " save_hook_matcher_narrow "
  done

  # A project install of the plugin from the main checkout loads in its
  # worktrees too.
  rm "$main/.claude/settings.local.json"
  mkdir -p "$HOME/.claude/plugins"
  printf '{"version": 2, "plugins": {"tmux-agent-panes@picnicai": [{"scope": "project", "projectPath": "%s", "version": "0.1.0"}]}}\n' \
    "$main" > "$HOME/.claude/plugins/installed_plugins.json"
  cd "$BATS_TEST_TMPDIR/worktree"
  doctor_json
  [ "$(jget hooks.claude)" = '["plugin", "settings"]' ]
}

@test "doctor reports a running timer, and the script it runs from" {
  TMUX_AGENT_PANES_SYNC_INTERVAL=5 "$DAEMON" start >/dev/null
  run tap doctor
  assert_contains "$output" "timer running (pid $(cat "$HOME/.local/state/tmux-agent-panes/daemon.pid")) from $DAEMON"
}

# TMUX as a pane of the test's server sees it, so doctor runs as if in one.
test_pane_tmux() { printf '%s,0,0' "$(tx display-message -p '#{socket_path}')"; }
timer_server_recorded() { [ -n "$(sed -n 1p "$HOME/.local/state/tmux-agent-panes/daemon.server" 2>/dev/null)" ]; }
# doctor run in a pane of the test's server with TMUX_AGENT_PANES_SOCKET unset,
# which reaches that server through TMUX, as in everyday use.
doctor_in_pane() { TMUX="$(test_pane_tmux)" TMUX_AGENT_PANES_SOCKET= tap doctor; }

@test "doctor warns when the timer watches a server with no panes and this pane's server has some" {
  # Started without TMUX_AGENT_PANES_SOCKET, the timer watches the default
  # server under this test's TMUX_TMPDIR, where nothing runs.
  env -u TMUX_AGENT_PANES_SOCKET TMUX_AGENT_PANES_SYNC_INTERVAL=300 "$DAEMON" start >/dev/null
  wait_until 10 timer_server_recorded
  run doctor_in_pane
  # The path with symlinks resolved, as tmux resolves it, because macOS's /tmp
  # is a symlink.
  assert_contains "$output" "it watches the tmux server at $(cd "$TMUX_TMPDIR" && pwd -P)/tmux-$(id -u)/default"
  assert_contains "$output" "/default, which has no panes"
  assert_contains "$output" "set TMUX_AGENT_PANES_SOCKET"
  assert_contains "$output" "tmux-agent-panes-daemon restart"
}

@test "doctor's warning names the socket of the pane's server" {
  env -u TMUX_AGENT_PANES_SOCKET TMUX_AGENT_PANES_SYNC_INTERVAL=300 "$DAEMON" start >/dev/null
  wait_until 10 timer_server_recorded
  run doctor_in_pane
  assert_contains "$output" "'$SOCK' if it was started with tmux -L $SOCK"
}

@test "doctor stops its probe of the timer's tmux server when it hangs, with no timeout or gtimeout on PATH" {
  doctor_limited_copy "$BATS_TEST_TMPDIR/limited" 2
  env -u TMUX_AGENT_PANES_SOCKET TMUX_AGENT_PANES_SYNC_INTERVAL=300 "$DAEMON" start >/dev/null
  wait_until 10 timer_server_recorded
  # A tmux that hangs for the probe, which names the timer's socket with -S,
  # and runs the real tmux for every other call.
  mkdir -p "$HOME/hanging-tmux"
  printf '#!/bin/sh\ncase " $* " in *" -S "*) echo "$$" > "%s/probe.pid"; exec "%s" 60 ;; esac\nexec "%s" "$@"\n' \
    "$HOME" "$(type -P sleep)" "$(type -P tmux)" > "$HOME/hanging-tmux/tmux"
  chmod +x "$HOME/hanging-tmux/tmux"
  TMUX="$(test_pane_tmux)" TMUX_AGENT_PANES_SOCKET= PATH="$HOME/hanging-tmux:$(path_without timeout gtimeout)" \
    run run_limited 30 "$BATS_TEST_TMPDIR/limited/bin/tmux-agent-panes" doctor
  [ "$status" -ne 124 ]
  assert_contains "$output" "which has no panes"
  wait_until 5 bash -c "! kill -0 $(cat "$HOME/probe.pid") 2>/dev/null"
}

@test "doctor warns when the timer watches another server than TMUX_AGENT_PANES_SOCKET names" {
  # doctor itself runs with the variable set, so it reaches only that server.
  env -u TMUX_AGENT_PANES_SOCKET TMUX_AGENT_PANES_SYNC_INTERVAL=300 "$DAEMON" start >/dev/null
  wait_until 10 timer_server_recorded
  TMUX="$(test_pane_tmux)" run tap doctor
  assert_contains "$output" "/default, not the one TMUX_AGENT_PANES_SOCKET names here ('$SOCK')"
  assert_contains "$output" "tmux-agent-panes-daemon restart"
}

@test "doctor with TMUX_AGENT_PANES_SOCKET set doesn't ask the timer's server anything" {
  # The timer's server has a pane, so a doctor that asked it would find one
  # and say nothing.
  tmux -L tap-other new-session -d -s other
  TMUX_AGENT_PANES_SOCKET=tap-other TMUX_AGENT_PANES_SYNC_INTERVAL=300 "$DAEMON" start >/dev/null
  wait_until 10 timer_server_recorded
  TMUX="$(test_pane_tmux)" run tap doctor
  assert_contains "$output" "it watches the tmux server named 'tap-other', not the one TMUX_AGENT_PANES_SOCKET names here ('$SOCK')"
}

@test "doctor tells a timer's server by its socket path, not only its name" {
  # Another TMUX_TMPDIR, so the timer's tap-test is another server than
  # doctor's tap-test.
  # Every step that can fail is run with `run`, so the timer is stopped and
  # the directory removed before any assertion stops the test.
  pane_tmux="$(test_pane_tmux)"
  doctor_sock="${pane_tmux%%,*}"
  other="$(mktemp -d /tmp/tapo.XXXXXX)"
  # The path with symlinks resolved, as the timer records it, because macOS's
  # /tmp is a symlink.
  other_real="$(cd "$other" && pwd -P)"
  TMUX_TMPDIR="$other" TMUX_AGENT_PANES_SYNC_INTERVAL=300 run "$DAEMON" start
  started="$status"
  run wait_until 10 timer_server_recorded
  recorded="$status"
  TMUX="$pane_tmux" run tap doctor
  doctor_output="$output"
  "$DAEMON" stop >/dev/null 2>&1 || true
  # Only the directory this test made.
  case "$other" in
    /tmp/tapo.??????)
      TMUX_TMPDIR="$other" tmux -L "$SOCK" kill-server >/dev/null 2>&1 || true
      rm -rf "$other" ;;
  esac
  [ "$started" -eq 0 ]
  [ "$recorded" -eq 0 ]
  assert_contains "$doctor_output" "it watches the tmux server at $other_real/tmux-$(id -u)/$SOCK, not the one TMUX_AGENT_PANES_SOCKET names here ('$SOCK', at $doctor_sock)"
  assert_contains "$doctor_output" "with the variable and TMUX_TMPDIR set as here"
}

@test "teardown leaves a tap-other server alone when isolate didn't make its directory" {
  # Stands in for the developer's socket directory, with a server named as the
  # second server these tests start.
  # Every step that can fail is run with `run`, so the server and directory
  # are removed before any assertion stops the test.
  developer="$(mktemp -d /tmp/tapd.XXXXXX)"
  TMUX_TMPDIR="$developer" run tmux -f /dev/null -L tap-other new-session -d 'sleep 60'
  started="$status"
  # What teardown sees when isolate failed before it made TMUX_TMPDIR.
  TAP_TMUX_TMPDIR="" TMUX_TMPDIR="$developer" teardown
  TMUX_TMPDIR="$developer" run tmux -L tap-other has-session
  TMUX_TMPDIR="$developer" tmux -L tap-other kill-server >/dev/null 2>&1 || true
  rm -rf "$developer"
  [ "$started" -eq 0 ]
  [ "$status" -eq 0 ]
}

@test "doctor doesn't warn about a timer started by hand inside the pane's server" {
  # Started inside a pane with no TMUX_AGENT_PANES_SOCKET, the timer follows
  # TMUX to that pane's server, while the default server has nothing.
  TMUX="$(test_pane_tmux)" env -u TMUX_AGENT_PANES_SOCKET TMUX_AGENT_PANES_SYNC_INTERVAL=300 "$DAEMON" start >/dev/null
  wait_until 10 timer_server_recorded
  run doctor_in_pane
  assert_contains "$output" "timer running (pid"
  refute_contains "$output" "TMUX_AGENT_PANES_SOCKET"
  # The same server, named by TMUX_AGENT_PANES_SOCKET instead.
  TMUX="$(test_pane_tmux)" run tap doctor
  assert_contains "$output" "timer running (pid"
  refute_contains "$output" "TMUX_AGENT_PANES_SOCKET"
}

@test "doctor doesn't warn when the timer watches the server this pane runs in" {
  TMUX_AGENT_PANES_SYNC_INTERVAL=300 "$DAEMON" start >/dev/null
  wait_until 10 timer_server_recorded
  [ "$(sed -n 2p "$HOME/.local/state/tmux-agent-panes/daemon.server")" = "$SOCK" ]
  TMUX="$(test_pane_tmux)" run tap doctor
  assert_contains "$output" "timer running (pid"
  refute_contains "$output" "TMUX_AGENT_PANES_SOCKET"
  run doctor_in_pane
  assert_contains "$output" "timer running (pid"
  refute_contains "$output" "TMUX_AGENT_PANES_SOCKET"
}

@test "doctor reports every live session as saved" {
  a="$(new_uuid)"; write_transcript "$a" "$HOME"
  claude_window one "$a"
  tap save >/dev/null
  run tap doctor
  assert_contains "$output" "all 1 live session(s) appear in a snapshot"
}

@test "doctor warns about a live session that is in no snapshot" {
  a="$(new_uuid)"; b="$(new_uuid)"
  write_transcript "$a" "$HOME"; write_transcript "$b" "$HOME"
  claude_window one "$a"
  tap save >/dev/null
  claude_window two "$b"
  run tap doctor
  assert_contains "$output" "1 of 2 live session(s) are in NO snapshot"
  assert_contains "$output" "${b:0:8}"
}

@test "doctor counts a Claude pane with no registry entry by its command line" {
  a="$(new_uuid)"; write_transcript "$a" "$HOME"
  argv_claude_window one --resume "$a"
  tap save >/dev/null
  run tap doctor
  assert_contains "$output" "all 1 live session(s) appear in a snapshot"
}

@test "doctor counts a Claude pane whose registry entry has no session id by its command line" {
  a="$(new_uuid)"; write_transcript "$a" "$HOME"
  argv_claude_window one --resume "$a"
  pid="$(pgrep -f "$HOME/.stub/sleepers/argv/claude" | head -1)"
  python3 - "$HOME/.claude/sessions/$pid.json" "$pid" "$("$REPO/test/stubs/procstart" "$pid")" <<'PY'
import json, sys
path, pid, start = sys.argv[1:4]
json.dump({"pid": int(pid), "sessionId": "", "name": "", "procStart": start}, open(path, "w"))
PY
  tap save >/dev/null
  assert_contains "$(snapshot_panes)" "claude $a"
  run tap doctor
  assert_contains "$output" "all 1 live session(s) appear in a snapshot"
}

@test "doctor skips a pane that save skips for its private CLAUDE_CONFIG_DIR (Linux)" {
  [ "$(uname)" = Linux ] || skip "the check reads /proc, which macOS doesn't have"
  a="$(new_uuid)"; write_transcript "$a" "$HOME"
  mkdir -p "$HOME/.stub/sleepers/argv"
  cp /bin/bash "$HOME/.stub/sleepers/argv/claude"
  tx new-window -d -t work -n private \
    "CLAUDE_CONFIG_DIR=$BATS_TEST_TMPDIR/private $HOME/.stub/sleepers/argv/claude -c 'while :; do sleep 60; done' claude --resume $a"
  wait_until 10 pane_runs work:private claude
  mkdir -p "$(SNAPSHOT_DIR)"
  run tap doctor
  assert_contains "$output" "no live agent sessions in a tmux pane"
  refute_contains "$output" "${a:0:8}"
}

@test "doctor counts only Codex sessions in panes of its own tmux server" {
  id="$(new_uuid)"; write_rollout "$id" "$HOME" >/dev/null
  # Another tmux server on the machine, which save doesn't read either.
  tmux -L tap-other new-session -d -s other "codex resume $id"
  wait_until 10 codex_running
  mkdir -p "$(SNAPSHOT_DIR)"
  run tap doctor
  assert_contains "$output" "no live agent sessions in a tmux pane"
  refute_contains "$output" "${id:0:8}"
}

@test "doctor ignores a registry file whose process has exited" {
  sleep 0 & dead=$!; wait "$dead"
  printf '{"pid": %s, "sessionId": "ffffffff-6666-4666-8666-ffffffffffff", "name": "exited", "procStart": "1"}\n' \
    "$dead" > "$HOME/.claude/sessions/$dead.json"
  a="$(new_uuid)"; write_transcript "$a" "$HOME"
  tap save >/dev/null 2>&1 || true

  run tap doctor
  assert_contains "$output" "tmux-agent-panes doctor"
  refute_contains "$output" "ffffffff"
}

@test "doctor reports a timer in another container" {
  start_standin_timer
  run tap doctor
  assert_contains "$output" "in ANOTHER container"
}

@test "doctor reports a leftover lock with its real age" {
  mkdir -p "$(SNAPSHOT_DIR)/state.lock"
  python3 -c 'import os, sys, time; t = time.time() - 120; os.utime(sys.argv[1], (t, t))' \
    "$(SNAPSHOT_DIR)/state.lock"

  run tap doctor
  assert_contains "$output" "leftover lock directories older than 60s: 1"
  age="$(printf '%s\n' "$output" | sed -n 's/.*state\.lock (age \([0-9]*\)s).*/\1/p')"
  # Separate lines: in a bats test, only the last command of an && chain can
  # fail the test.
  [ -n "$age" ]
  [ "$age" -ge 100 ]
  [ "$age" -lt 1000 ]
  # doctor got as far as its summary.
  assert_contains "$output" "problem(s) found"
}

@test "doctor doesn't report a running restore's lock as one a save left behind" {
  sleep 300 &
  holder=$!
  mkdir -p "$(SNAPSHOT_DIR)/state.restore.lock"
  printf '%s' "$holder" > "$(SNAPSHOT_DIR)/state.restore.lock/owner"

  run tap doctor
  kill "$holder"
  assert_contains "$output" "no leftover lock directories"
  refute_contains "$output" "state.restore.lock"
}

@test "doctor warns about a Codex pane it can't identify" {
  id="$(new_uuid)"; rollout="$(write_rollout "$id" "$HOME")"
  write_thread "$id" "Fix the tests" "$HOME"
  start_codex_server "$rollout"
  codex_client_pane cx "Fix the tests | project"
  tap save >/dev/null
  tx select-pane -t work:cx -T "no such name | project"

  run tap doctor
  [ "$status" -ne 0 ]
  assert_contains "$output" "1 live Codex pane(s) have no session id"
  refute_contains "$output" "no live agent sessions"
  refute_contains "$output" "are in NO snapshot"
}

@test "doctor reports an identified session and an unidentified Codex pane together" {
  id="$(new_uuid)"; rollout="$(write_rollout "$id" "$HOME")"
  write_thread "$id" "Fix the tests" "$HOME"
  start_codex_server "$rollout"
  codex_client_pane cx "Fix the tests | project"
  codex_client_pane other "no such name | project"
  tap save >/dev/null

  run tap doctor
  assert_contains "$output" "all 1 live session(s) appear in a snapshot"
  assert_contains "$output" "1 live Codex pane(s) have no session id"
}

# A window running `claude attach` to background session $A under job $JOB.
forked_pane() {
  A="$(new_uuid)"; JOB="${A:0:8}"
  write_transcript "$A" "$HOME"
  start_bg_session "$A" "$JOB"
  tx new-window -d -t work -n forked -c "$HOME" "claude attach $JOB"
  wait_until 10 attach_running "$JOB"
}

@test "doctor counts a /fork pane as the background session it is attached to" {
  forked_pane
  tap save >/dev/null

  run tap doctor
  assert_contains "$output" "all 1 live session(s) appear in a snapshot"
  refute_contains "$output" "outside tmux"
}

@test "doctor warns about a /fork pane that is in no snapshot" {
  a="$(new_uuid)"; write_transcript "$a" "$HOME"
  claude_window one "$a"
  tap save >/dev/null
  forked_pane

  run tap doctor
  [ "$status" -ne 0 ]
  assert_contains "$output" "1 of 2 live session(s) are in NO snapshot"
  assert_contains "$output" "${A:0:8}"
}

@test "doctor warns about an attached pane it can't identify" {
  a="$(new_uuid)"; write_transcript "$a" "$HOME"
  claude_window one "$a"
  tap save >/dev/null
  forked_pane
  kill "$BG_PID"
  wait_until 10 bg_gone

  run tap doctor
  [ "$status" -ne 0 ]
  assert_contains "$output" "1 live Claude pane(s) attached to a background session have no session id"
}
bg_gone() { ! kill -0 "$BG_PID" 2>/dev/null; }

# Claude Code's records of the plugin: its install record, and the settings
# that `/plugin marketplace add` and `/plugin install` write. The marketplace
# entry names this tool too, and is not a hook.
install_plugin_records() {
  mkdir -p "$HOME/.claude/plugins"
  cat > "$HOME/.claude/plugins/installed_plugins.json" <<JSON
{"version": 2, "plugins": {"tmux-agent-panes@picnicai": [{"scope": "user",
  "installPath": "$HOME/.claude/plugins/cache/picnicai/tmux-agent-panes/0.1.0",
  "version": "0.1.0"}]}}
JSON
  plugin_settings true > "$HOME/.claude/settings.json"
}
plugin_settings() {
  printf '{"enabledPlugins": {"tmux-agent-panes@picnicai": %s}, "extraKnownMarketplaces": {"picnicai": {"source": {"source": "github", "repo": "picnichealth/tmux-agent-panes"}}}}\n' "$1"
}

@test "doctor recognizes the plugin, and doesn't count its settings as a hook" {
  install_plugin_records
  run tap doctor
  assert_contains "$output" "Claude Code plugin installed (tmux-agent-panes@picnicai 0.1.0, user scope)"
  refute_contains "$output" "save hook installed"
  refute_contains "$output" "no SessionStart hook found"
  refute_contains "$output" "saves twice"
}

@test "doctor warns when both the plugin and a settings hook are installed" {
  install_plugin_records
  python3 - "$HOME/.claude/settings.json" "$TOOL" <<'PY'
import json, sys
path, tool = sys.argv[1:3]
d = json.load(open(path))
d["hooks"] = {"SessionStart": [{"hooks": [{"type": "command", "command": tool + " save"}]}]}
json.dump(d, open(path, "w"))
PY
  run tap doctor
  assert_contains "$output" "save hook installed in ~/.claude/settings.json"
  assert_contains "$output" "Claude Code plugin installed"
  assert_contains "$output" "WARN  both the plugin and a save hook in a settings file are installed"
}

@test "doctor reports no Claude Code save trigger when there is neither" {
  run tap doctor
  assert_contains "$output" "no SessionStart hook found"
  refute_contains "$output" "Claude Code plugin"
}

@test "doctor reports a plugin disabled in project settings" {
  install_plugin_records
  mkdir -p "$BATS_TEST_TMPDIR/project/.claude"
  plugin_settings false > "$BATS_TEST_TMPDIR/project/.claude/settings.json"
  cd "$BATS_TEST_TMPDIR/project"
  run tap doctor
  assert_contains "$output" "but disabled in $BATS_TEST_TMPDIR/project/.claude/settings.json"
  assert_contains "$output" "no SessionStart hook found"
}

@test "doctor doesn't count a plugin installed for another project" {
  install_plugin_records
  sed -i.bak 's/"scope": "user"/"scope": "project"/' "$HOME/.claude/plugins/installed_plugins.json"
  rm "$HOME/.claude/settings.json"
  run tap doctor
  assert_contains "$output" "for another project, not enabled here"
  assert_contains "$output" "no SessionStart hook found"
}

@test "doctor counts a project's install from a subdirectory of its checkout" {
  project="$BATS_TEST_TMPDIR/project"
  mkdir -p "$project/sub"
  git -C "$project" init -q
  mkdir -p "$HOME/.claude/plugins"
  printf '{"version": 2, "plugins": {"tmux-agent-panes@picnicai": [{"scope": "project", "projectPath": "%s", "version": "0.1.0"}]}}\n' \
    "$project" > "$HOME/.claude/plugins/installed_plugins.json"
  cd "$project/sub"
  run tap doctor
  assert_contains "$output" "Claude Code plugin installed (tmux-agent-panes@picnicai 0.1.0, project scope) — it saves"
}

@test "doctor counts a user install listed after another project's" {
  mkdir -p "$HOME/.claude/plugins"
  printf '{"version": 2, "plugins": {"tmux-agent-panes@picnicai": [{"scope": "project", "projectPath": "%s", "version": "0.1.0"}, {"scope": "user", "version": "0.1.0"}]}}\n' \
    "$BATS_TEST_TMPDIR/elsewhere" > "$HOME/.claude/plugins/installed_plugins.json"
  run tap doctor
  assert_contains "$output" "Claude Code plugin installed (tmux-agent-panes@picnicai 0.1.0, user scope) — it saves"
}

@test "doctor warns about a settings file that isn't valid JSON" {
  printf '{"hooks": \n' > "$HOME/.claude/settings.json"
  run tap doctor
  assert_contains "$output" "WARN  ~/.claude/settings.json is not valid JSON"
}

@test "doctor warns when the timer's script has been deleted" {
  old="$BATS_TEST_TMPDIR/old copy"
  mkdir -p "$old"
  cp -R "$REPO/bin" "$REPO/lib" "$old/"
  TMUX_AGENT_PANES_SYNC_INTERVAL=300 "$old/bin/tmux-agent-panes-daemon" start >/dev/null
  rm -rf "$old"
  run tap doctor
  assert_contains "$output" "which no longer exists — every save it starts fails"
}

@test "doctor warns about a plugin enabled but not installed" {
  plugin_settings true > "$HOME/.claude/settings.json"
  run tap doctor
  assert_contains "$output" "WARN  Claude Code plugin enabled in ~/.claude/settings.json but not installed"
}

# A hand-off on PATH: a small script, marked as one, that runs an installed
# release. Its content differs from this copy by design.
handoff_on_path() {
  mkdir -p "$HOME/pathbin"
  printf '#!/usr/bin/env bash\n# tmux-agent-panes-handoff: runs the installed release\n%s\n' "$1" \
    > "$HOME/pathbin/tmux-agent-panes"
  chmod +x "$HOME/pathbin/tmux-agent-panes"
}

@test "doctor accepts a hand-off on PATH that runs this version" {
  handoff_on_path "exec \"$TOOL\" \"\$@\""
  PATH="$HOME/pathbin:$PATH" run tap doctor
  assert_contains "$output" "hand-off at $HOME/pathbin/tmux-agent-panes, which runs this version"
  refute_contains "$output" "DIFFERENT content"
}

@test "doctor warns about a hand-off on PATH that runs another version" {
  handoff_on_path 'echo "tmux-agent-panes 9.9.9"'
  PATH="$HOME/pathbin:$PATH" run tap doctor
  assert_contains "$output" "runs tmux-agent-panes 9.9.9, not"
}

@test "doctor finds the marker in a hand-off whose first lines are long" {
  # Enough text after the marker that head is still writing when grep finds it.
  local pad lines="" i
  pad="$(printf '%20000s' '' | tr ' ' '#')"
  for i in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18; do lines="$lines$pad"$'\n'; done
  handoff_on_path "${lines}exec \"$TOOL\" \"\$@\""
  PATH="$HOME/pathbin:$PATH" run tap doctor
  assert_contains "$output" "which runs this version"
  refute_contains "$output" "DIFFERENT content"
}

# A copy of the scripts in directory $1, whose doctor gives each of its two
# probes, of a hand-off's version and of the timer's tmux server, $2 seconds in
# place of 10, so that a test of a probe that hangs waits seconds.
doctor_limited_copy() {
  mkdir -p "$1"
  cp -R "$REPO/bin" "$REPO/lib" "$1/"
  python3 -I - "$REPO/lib/tmux-agent-panes/doctor.sh" "$1/lib/tmux-agent-panes/doctor.sh" "$2" <<'PY'
import sys
src, dst, limit = sys.argv[1:4]
text = open(src).read()
for probe in (' 10 "$onpath" --version', ' 10 env -u TMUX'):
    assert text.count(probe) == 1, probe
    text = text.replace(probe, probe.replace(' 10 ', ' %s ' % limit))
open(dst, "w").write(text)
PY
}

@test "doctor stops a hand-off on PATH whose version check hangs, with no timeout or gtimeout on PATH" {
  doctor_limited_copy "$BATS_TEST_TMPDIR/limited" 2
  handoff_on_path "echo \"\$\$\" > '$HOME/handoff.pid'; exec '$(type -P sleep)' 60"
  PATH="$HOME/pathbin:$(path_without timeout gtimeout)" run run_limited 30 "$BATS_TEST_TMPDIR/limited/bin/tmux-agent-panes" doctor
  [ "$status" -ne 124 ]
  assert_contains "$output" "a copy that reported no version"
  wait_until 5 bash -c "! kill -0 $(cat "$HOME/handoff.pid") 2>/dev/null"
}

@test "doctor doesn't run an unmarked copy on PATH, and warns that it differs" {
  mkdir -p "$HOME/pathbin"
  printf '#!/usr/bin/env bash\ntouch "%s/ran"\necho "tmux-agent-panes 0.0.0"\n' "$HOME" \
    > "$HOME/pathbin/tmux-agent-panes"
  chmod +x "$HOME/pathbin/tmux-agent-panes"
  PATH="$HOME/pathbin:$PATH" run tap doctor
  assert_contains "$output" "DIFFERENT content"
  [ ! -e "$HOME/ran" ]
}

@test "doctor warns when pgrep is missing" {
  PATH="$(path_without pgrep)" run tap doctor
  assert_contains "$output" "WARN  pgrep missing"
}

@test "doctor says why the plugin's timer can't start with a bad interval" {
  install_plugin_records
  TMUX_AGENT_PANES_SYNC_INTERVAL=0 run tap doctor
  assert_contains "$output" "WARN  timer not running, and the plugin can't start it: TMUX_AGENT_PANES_SYNC_INTERVAL"
}

@test "doctor says the plugin starts a timer that isn't running yet" {
  install_plugin_records
  run tap doctor
  assert_contains "$output" "timer not running — the plugin starts it"
}

# --- doctor --json ---------------------------------------------------------

@test "doctor --json prints every field on a machine with nothing set up" {
  doctor_json
  [ "$JSON_STATUS" -eq 0 ]
  [ "$(jget schema)" = 1 ]
  [ "$(jget version)" = "\"$(tap --version | sed 's/^tmux-agent-panes //')\"" ]
  [ "$(jget ok)" = true ]
  [ "$(jget problems)" = "[]" ]
  [ "$(jget opted_out)" = false ]
  [ "$(jget tmux)" = '{"server_running": true}' ]
  [ "$(jget timer.running)" = false ]
  [ "$(jget timer.reachable)" = null ]
  [ "$(jget timer.pid)" = null ]
  [ "$(jget timer.script)" = null ]
  [ "$(jget timer.socket)" = null ]
  [[ "$(jget timer.count)" =~ ^[0-9]+$ ]] || return 1
  [ "$(jget hooks)" = '{"claude": [], "codex": false, "grok": false, "antigravity": false}' ]
  [ "$(jget snapshot)" = '{"exists": false, "format": null, "age_seconds": null, "generations": 0, "sessions": 0, "windows": 0, "panes": 0}' ]
  [ "$(jget live_sessions)" = '{"total": 0, "missing_from_snapshot": null}' ]
  [ "$(jget locks)" = '{"leftover": 0}' ]
  assert_warning no_snapshot_dir
  assert_warning no_save_hook
  assert_warning timer_not_running
  assert_warning not_on_path
}

@test "doctor --json reports a snapshot and the live sessions" {
  a="$(new_uuid)"; b="$(new_uuid)"
  write_transcript "$a" "$HOME"; write_transcript "$b" "$HOME"
  claude_window one "$a"
  claude_split one "$b"
  tap save >/dev/null
  doctor_json
  [ "$JSON_STATUS" -eq 0 ]
  [ "$(jget snapshot.exists)" = true ]
  [ "$(jget snapshot.format)" = 1 ]
  [[ "$(jget snapshot.age_seconds)" =~ ^[0-9]+$ ]] || return 1
  [ "$(jget snapshot.age_seconds)" -lt 600 ]
  [ "$(jget snapshot.generations)" -ge 1 ]
  [ "$(jget snapshot.sessions)" = 1 ]
  [ "$(jget snapshot.windows)" = 1 ]
  [ "$(jget snapshot.panes)" = 2 ]
  [ "$(jget live_sessions)" = '{"total": 2, "missing_from_snapshot": 0}' ]
}

@test "doctor --json reports live sessions missing from the snapshot as a problem" {
  a="$(new_uuid)"; b="$(new_uuid)"
  write_transcript "$a" "$HOME"; write_transcript "$b" "$HOME"
  claude_window one "$a"
  tap save >/dev/null
  claude_window two "$b"
  doctor_json
  [ "$JSON_STATUS" -ne 0 ]
  assert_problem sessions_not_in_snapshot
  assert_contains "$(jmessage problems sessions_not_in_snapshot)" "${b:0:8}"
  [ "$(jget live_sessions)" = '{"total": 2, "missing_from_snapshot": 1}' ]
}

@test "doctor --json reports no live sessions when no tmux server runs" {
  tx kill-server
  doctor_json
  [ "$(jget tmux.server_running)" = false ]
  [ "$(jget live_sessions)" = null ]
}

@test "doctor --json reports a missing tmux as a problem" {
  PATH="$(path_without tmux)" doctor_json
  [ "$JSON_STATUS" -ne 0 ]
  assert_problem tmux_missing
  [ "$(jget tmux.server_running)" = false ]
  [ "$(jget live_sessions)" = null ]
}

@test "doctor --json reports a missing pgrep as a problem" {
  PATH="$(path_without pgrep)" doctor_json
  assert_problem pgrep_missing
}

@test "doctor --json reports a copy on PATH with other content as a problem, with its detail lines" {
  mkdir -p "$HOME/pathbin"
  printf '#!/usr/bin/env bash\necho "tmux-agent-panes 0.0.0"\n' > "$HOME/pathbin/tmux-agent-panes"
  chmod +x "$HOME/pathbin/tmux-agent-panes"
  PATH="$HOME/pathbin:$PATH" doctor_json
  assert_problem path_shadowed
  assert_contains "$(jmessage problems path_shadowed)" $'\nthat one, not this, is what your shell runs\n'
}

@test "doctor --json compares the lib directory of a copy on PATH, found through a symlink" {
  other="$BATS_TEST_TMPDIR/other copy"
  mkdir -p "$other" "$HOME/pathbin"
  cp -R "$REPO/bin" "$REPO/lib" "$other/"
  ln -s "$other/bin/tmux-agent-panes" "$HOME/pathbin/tmux-agent-panes"
  PATH="$HOME/pathbin:$PATH" doctor_json
  assert_warning path_identical_copy
  printf '# changed\n' >> "$other/lib/tmux-agent-panes/py/age_seconds.py"
  PATH="$HOME/pathbin:$PATH" doctor_json
  assert_problem path_shadowed
  rm -rf "$other/lib"
  PATH="$HOME/pathbin:$PATH" doctor_json
  assert_problem path_shadowed
}

@test "doctor --json reports a hand-off that runs another version as a problem" {
  handoff_on_path 'echo "tmux-agent-panes 9.9.9"'
  PATH="$HOME/pathbin:$PATH" doctor_json
  assert_problem path_handoff_version
}

@test "doctor --json reports a settings file that isn't valid JSON as a problem" {
  printf '{"hooks": \n' > "$HOME/.claude/settings.json"
  doctor_json
  assert_problem settings_unreadable
}

@test "doctor --json keeps quotes, backslashes and control characters in a path intact" {
  # A directory whose name would break JSON built by pasting strings together.
  # Not a tab or a newline, which the settings check reads as separators.
  dir="$BATS_TEST_TMPDIR/"$'q"uo\'te\\back\x1besc\x01ctl end é'
  mkdir -p "$dir/.claude"
  printf '{"hooks": \n' > "$dir/.claude/settings.json"
  cd "$dir"
  doctor_json
  [ "$(jmessage problems settings_unreadable)" = "$dir/.claude/settings.json is not valid JSON — its hooks and plugin settings can't be checked, and Claude Code may not apply them" ]
}

@test "doctor --json keeps a snapshot directory with a newline in its name intact" {
  dir="$BATS_TEST_TMPDIR/"$'new\nline "and" quotes'
  TMUX_AGENT_PANES_DIR="$dir" doctor_json
  [ "$(jmessage warnings no_snapshot_dir)" = "no snapshot directory yet ($dir) — nothing has been saved" ]
}

@test "doctor --json leaves session names out of its messages" {
  a="$(new_uuid)"; write_transcript "$a" "$HOME"
  b="$(new_uuid)"; write_transcript "$b" "$HOME"
  claude_window one "$a"
  tap save >/dev/null
  claude_window two "$b"
  set_registry_field "$b" name $'a "quoted"\x1b]0;name\x07\\'
  doctor_json
  assert_problem sessions_not_in_snapshot
  # The id prefix, and not the name: names are free text, and --json output is
  # collected by scripts.
  assert_contains "$(jmessage problems sessions_not_in_snapshot)" "${b:0:8}"
  refute_contains "$(jmessage problems sessions_not_in_snapshot)" "quoted"
}

@test "doctor --json reports a plugin enabled but not installed as a problem" {
  plugin_settings true > "$HOME/.claude/settings.json"
  doctor_json
  assert_problem plugin_not_installed
}

@test "doctor --json lists the Claude Code save hooks, and both at once as a problem" {
  install_plugin_records
  doctor_json
  [ "$(jget hooks.claude)" = '["plugin"]' ]
  python3 - "$HOME/.claude/settings.json" "$TOOL" <<'PY'
import json, sys
path, tool = sys.argv[1:3]
d = json.load(open(path))
d["hooks"] = {"SessionStart": [{"hooks": [{"type": "command", "command": tool + " save"}]}]}
json.dump(d, open(path, "w"))
PY
  doctor_json
  [ "$(jget hooks.claude)" = '["plugin", "settings"]' ]
  assert_problem duplicate_save_hooks
}

@test "doctor --json lists a settings hook alone, and the Codex hook" {
  mkdir -p "$HOME/.codex"
  printf '{"hooks":{"SessionStart":[{"hooks":[{"type":"command","command":"%s save"}]}]}}\n' \
    "$TOOL" | tee "$HOME/.claude/settings.json" > "$HOME/.codex/hooks.json"
  doctor_json
  [ "$(jget hooks)" = '{"claude": ["settings"], "codex": true, "grok": false, "antigravity": false}' ]
  assert_warning timer_not_running
}

@test "doctor --json reports a missing Codex hook as a warning" {
  mkdir -p "$HOME/.codex"
  doctor_json
  assert_warning codex_hook_missing
  [ "$(jget hooks.codex)" = false ]
}

@test "doctor --json reports the plugin disabled, or installed for another project" {
  install_plugin_records
  mkdir -p "$BATS_TEST_TMPDIR/project/.claude"
  plugin_settings false > "$BATS_TEST_TMPDIR/project/.claude/settings.json"
  ( cd "$BATS_TEST_TMPDIR/project" && doctor_json && assert_warning plugin_disabled )
  sed -i.bak 's/"scope": "user"/"scope": "project"/' "$HOME/.claude/plugins/installed_plugins.json"
  rm "$HOME/.claude/settings.json"
  doctor_json
  assert_warning plugin_other_project
  [ "$(jget hooks.claude)" = '[]' ]
}

@test "doctor --json reports a running timer that reaches this pane's server" {
  TMUX_AGENT_PANES_SYNC_INTERVAL=300 "$DAEMON" start >/dev/null
  wait_until 10 timer_server_recorded
  TMUX="$(test_pane_tmux)" doctor_json
  [ "$JSON_STATUS" -eq 0 ]
  [ "$(jget timer.running)" = true ]
  [ "$(jget timer.reachable)" = true ]
  [ "$(jget timer.pid)" = "$(cat "$HOME/.local/state/tmux-agent-panes/daemon.pid")" ]
  [ "$(jget timer.script)" = "\"$DAEMON\"" ]
  [ "$(jget timer.socket)" = "\"$(sed -n 3p "$HOME/.local/state/tmux-agent-panes/daemon.server")\"" ]
  [ "$(jget timer.count)" -ge 1 ]
}

@test "doctor --json leaves reachable null when it can't compare the timer's server" {
  # Outside a pane, doctor doesn't compare servers, so it can't say.
  TMUX_AGENT_PANES_SYNC_INTERVAL=300 "$DAEMON" start >/dev/null
  wait_until 10 timer_server_recorded
  doctor_json
  [ "$(jget timer.running)" = true ]
  [ "$(jget timer.reachable)" = null ]
}

@test "doctor --json reports a timer that watches another server with panes as unreachable, without a problem" {
  # Plain doctor doesn't warn here, because the timer's server may be the one
  # you mean, but the timer still doesn't snapshot the server doctor checked.
  tmux -L tap-other new-session -d -s other
  TMUX_AGENT_PANES_SOCKET=tap-other TMUX_AGENT_PANES_SYNC_INTERVAL=300 "$DAEMON" start >/dev/null
  wait_until 10 timer_server_recorded
  TMUX="$(test_pane_tmux)" TMUX_AGENT_PANES_SOCKET= doctor_json
  [ "$JSON_STATUS" -eq 0 ]
  [ "$(jget timer.reachable)" = false ]
}

@test "doctor --json counts live sessions before anything has been saved" {
  a="$(new_uuid)"; write_transcript "$a" "$HOME"
  claude_window one "$a"
  [ ! -e "$(SNAPSHOT_DIR)" ]
  doctor_json
  [ "$JSON_STATUS" -eq 0 ]
  [ "$(jget live_sessions)" = '{"total": 1, "missing_from_snapshot": null}' ]
}

@test "doctor --json reports a timer that watches another server as unreachable" {
  env -u TMUX_AGENT_PANES_SOCKET TMUX_AGENT_PANES_SYNC_INTERVAL=300 "$DAEMON" start >/dev/null
  wait_until 10 timer_server_recorded
  TMUX="$(test_pane_tmux)" doctor_json
  assert_problem timer_other_server
  assert_contains "$(jmessage problems timer_other_server)" $'\na running timer keeps the environment it started with'
  [ "$(jget timer.reachable)" = false ]
  [ "$(jget timer.socket)" = "\"$(sed -n 3p "$HOME/.local/state/tmux-agent-panes/daemon.server")\"" ]
}

@test "doctor --json reports a timer in another container as unreachable" {
  start_standin_timer
  doctor_json
  assert_problem timer_other_container
  assert_contains "$(jmessage problems timer_other_container)" $'\nreplace it: '
  [ "$(jget timer.running)" = true ]
  [ "$(jget timer.reachable)" = false ]
  [ "$(jget timer.pid)" = "$STANDIN" ]
  [ "$(jget timer.script)" = "\"$HOME/elsewhere/tmux-agent-panes-daemon\"" ]
}

@test "doctor --json reports a timer whose script was deleted as a problem" {
  old="$BATS_TEST_TMPDIR/old copy"
  mkdir -p "$old"
  cp -R "$REPO/bin" "$REPO/lib" "$old/"
  TMUX_AGENT_PANES_SYNC_INTERVAL=300 "$old/bin/tmux-agent-panes-daemon" start >/dev/null
  rm -rf "$old"
  doctor_json
  assert_problem timer_script_deleted
  [ "$(jget timer.script)" = "\"$old/bin/tmux-agent-panes-daemon\"" ]
}

@test "doctor --json says why the plugin's timer can't start" {
  install_plugin_records
  TMUX_AGENT_PANES_SYNC_INTERVAL=0 doctor_json
  assert_problem timer_bad_interval
}

# A stand-in ps on PATH that prints the file $HOME/ps-fixture for the
# listing timer_count asks for, and runs the real ps otherwise. In the
# fixture, @me stands for this user's id and @other for another user's.
ps_fixture() {
  local real_ps me other
  real_ps="$(command -v ps)"
  me="$(id -u)"
  other=$((me + 1))
  mkdir -p "$HOME/psbin"
  sed -e "s/@me/$me/" -e "s/@other/$other/" > "$HOME/ps-fixture"
  printf '#!/bin/sh\nif [ "$*" = "-A -ww -o uid= -o pid= -o ppid= -o args=" ]; then cat "%s"; exit 0; fi\nexec "%s" "$@"\n' \
    "$HOME/ps-fixture" "$real_ps" > "$HOME/psbin/ps"
  chmod +x "$HOME/psbin/ps"
}

@test "doctor --json counts this user's timers it can see, once each" {
  # Two timers, a forked subshell of one of them, an editor open on the
  # timer's script, a `status` call, and another user's timer.
  ps_fixture <<'ROWS'
  @me    101     1 bash /opt/a/bin/tmux-agent-panes-daemon _run
  @me    102   101 bash /opt/a/bin/tmux-agent-panes-daemon _run
  @me    201     1 bash tmux-agent-panes-daemon _run
  @me    301     1 vim /opt/a/bin/tmux-agent-panes-daemon _run
  @me    401     1 bash /opt/a/bin/tmux-agent-panes-daemon status
  @other 501     1 bash /opt/c/bin/tmux-agent-panes-daemon _run
ROWS
  PATH="$HOME/psbin:$PATH" doctor_json
  [ "$(jget timer.count)" = 2 ]
}

@test "plain doctor says when more than one of this user's timers runs" {
  ps_fixture <<'ROWS'
  @me    101     1 bash /opt/a/bin/tmux-agent-panes-daemon _run
  @me    201     1 bash /opt/b/bin/tmux-agent-panes-daemon _run
ROWS
  PATH="$HOME/psbin:$PATH" run tap doctor
  assert_contains "$output" "2 timers are running, counting every copy of the tool"
  PATH="$HOME/psbin:$PATH" doctor_json
  [ "$(jget timer.count)" = 2 ]

  # Another user's timer beside one of this user's isn't a second timer.
  ps_fixture <<'ROWS'
  @me    101     1 bash /opt/a/bin/tmux-agent-panes-daemon _run
  @other 201     1 bash /opt/b/bin/tmux-agent-panes-daemon _run
ROWS
  PATH="$HOME/psbin:$PATH" run tap doctor
  refute_contains "$output" "timers are running"
  assert_contains "$output" "tmux-agent-panes doctor"
  PATH="$HOME/psbin:$PATH" doctor_json
  [ "$(jget timer.count)" = 1 ]
}

@test "with the opt-out marker, a live session missing from the snapshot is a warning" {
  a="$(new_uuid)"; b="$(new_uuid)"
  write_transcript "$a" "$HOME"; write_transcript "$b" "$HOME"
  claude_window one "$a"
  tap save >/dev/null
  claude_window two "$b"
  touch "$HOME/.claude/no-tmux-agent-panes"
  run tap doctor
  [ "$status" -eq 0 ]
  assert_contains "$output" "1 of 2 live session(s) are in no snapshot, as expected while the opt-out marker"
  doctor_json
  assert_warning sessions_not_in_snapshot_opted_out
  refute_contains " $(jcodes problems) " " sessions_not_in_snapshot "
}

@test "doctor says when a live session missing from the snapshot runs in another tmux server (Linux)" {
  [ "$(uname)" = Linux ] || skip "the check reads /proc, which macOS doesn't have"
  a="$(new_uuid)"; b="$(new_uuid)"
  write_transcript "$a" "$HOME"; write_transcript "$b" "$HOME"
  claude_window one "$a"
  tap save >/dev/null
  tmux -L tap-other new-session -d -s other -c "$HOME" "claude --resume $b"
  wait_until 10 claude_running "$b"
  run tap doctor
  [ "$status" -ne 0 ]
  assert_contains "$output" "1 of 2 live session(s) are in NO snapshot"
  assert_contains "$output" "1 of them run in another tmux server than this one"
  refute_contains "$output" "the hook and the timer are both not firing"
}

@test "doctor says a live session missing from the snapshot may run in another tmux server (macOS)" {
  [ "$(uname)" = Darwin ] || skip "on Linux doctor reads the server from /proc"
  a="$(new_uuid)"; b="$(new_uuid)"
  write_transcript "$a" "$HOME"; write_transcript "$b" "$HOME"
  claude_window one "$a"
  tap save >/dev/null
  tmux -L tap-other new-session -d -s other -c "$HOME" "claude --resume $b"
  wait_until 10 claude_running "$b"
  run tap doctor
  [ "$status" -ne 0 ]
  assert_contains "$output" "1 of 2 live session(s) are in NO snapshot"
  assert_contains "$output" "or they run in another tmux server, which doctor can't tell on macOS"
}

@test "doctor doesn't count a session whose process has exited but not been reaped" {
  a="$(new_uuid)"; b="$(new_uuid)"
  write_transcript "$a" "$HOME"; write_transcript "$b" "$HOME"
  claude_window one "$a"
  tap save >/dev/null
  start_zombie_session "$b"
  run tap doctor
  assert_contains "$output" "all 1 live session(s) appear in a snapshot"
  refute_contains "$output" "${b:0:8}"
}

@test "doctor doesn't count a session whose process exits after its tmux server died, and counts one whose process keeps running (Linux)" {
  [ "$(uname)" = Linux ] || skip "doctor reads a process's environment only on Linux"
  a="$(new_uuid)"; b="$(new_uuid)"; e="$(new_uuid)"
  write_transcript "$a" "$HOME"; write_transcript "$b" "$HOME"; write_transcript "$e" "$HOME"
  claude_window one "$a"
  tap save >/dev/null
  # b's and e's processes run in panes of another server, and ignore the
  # hangup when it dies. b's then exits while doctor waits for it. e's keeps
  # running, as an agent started with nohup does.
  tmux -L tap-other new-session -d -s other -c "$HOME" "trap '' HUP; exec claude --resume $b"
  tmux -L tap-other new-window -d -t other -c "$HOME" "trap '' HUP; exec claude --resume $e"
  wait_until 10 claude_running "$b"
  wait_until 10 claude_running "$e"
  tmux -L tap-other kill-server
  claude_running "$b"
  claude_running "$e"
  kill_later 2 "$(session_pid "$b")"
  run tap doctor
  assert_contains "$output" "1 of 2 live session(s) are in NO snapshot"
  assert_contains "$output" "${e:0:8}"
  refute_contains "$output" "${b:0:8}"
}

@test "doctor counts a background session's process without waiting for it, though it has no terminal and its tmux server died (Linux)" {
  [ "$(uname)" = Linux ] || skip "doctor reads a process's environment only on Linux"
  a="$(new_uuid)"; f="$(new_uuid)"
  write_transcript "$a" "$HOME"; write_transcript "$f" "$HOME"
  claude_window one "$a"
  tap save >/dev/null
  # f is a background session, such as a /fork's. Its process was started
  # with setsid from a pane of another server, so it has no terminal and its
  # TMUX names that server, which then dies.
  tmux -L tap-other new-session -d -s other -c "$HOME" "setsid -f claude --resume $f; exec sleep 300"
  wait_until 10 claude_running "$f"
  set_registry_field "$f" kind bg
  tmux -L tap-other kill-server
  pid="$(session_pid "$f")"
  # doctor waits for any other process that looks like this one.
  bash -c 'source "$1"; process_leaving "$2"' _ "$TOOL" "$pid"
  # The process exits 4 seconds from now, inside the 5 seconds that doctor
  # waits for such a process, so doctor counts it only if it doesn't wait.
  kill_later 4 "$pid"
  run tap doctor
  assert_contains "$output" "1 of 2 live session(s) are in NO snapshot"
  assert_contains "$output" "${f:0:8}"
}

@test "doctor doesn't count a background session's process that exits while doctor waits for another one (Linux)" {
  [ "$(uname)" = Linux ] || skip "doctor reads a process's environment only on Linux"
  a="$(new_uuid)"; e="$(new_uuid)"; f="$(new_uuid)"
  write_transcript "$a" "$HOME"; write_transcript "$e" "$HOME"; write_transcript "$f" "$HOME"
  claude_window one "$a"
  tap save >/dev/null
  # e's process runs in a pane of another server and ignores the hangup when
  # that server dies, so doctor waits the whole 5 seconds for it.
  tmux -L tap-other new-session -d -s other -c "$HOME" "trap '' HUP; exec claude --resume $e"
  wait_until 10 claude_running "$e"
  tmux -L tap-other kill-server
  claude_running "$e"
  # f is a background session, such as a /fork's. Its process is reaped as
  # soon as it exits, 2 seconds from now, inside doctor's wait.
  start_reaped_session "$f"
  set_registry_field "$f" kind bg
  kill_later 2 "$(session_pid "$f")"
  run tap doctor
  assert_contains "$output" "1 of 2 live session(s) are in NO snapshot"
  assert_contains "$output" "${e:0:8}"
  refute_contains "$output" "${f:0:8}"
}

@test "doctor --json prints JSON for a snapshot whose format is NaN, Infinity or true, and no counts for one it can't read" {
  mkdir -p "$(SNAPSHOT_DIR)"
  for v in NaN Infinity 1e400 true; do
    printf '{"version": %s, "sessions": []}\n' "$v" > "$(snapshot)"
    doctor_json
    python3 -c '
import json, sys
def refuse(constant):
    raise ValueError(constant)
json.loads(sys.argv[1], parse_constant=refuse)' "$JSON"
    [ "$(jget snapshot.format)" = null ]
    assert_problem snapshot_newer_format
  done
  printf '{"version": 1, "sessions": [{"windows": [{"panes": [{}, {}]}]}, "oops"]}\n' > "$(snapshot)"
  doctor_json
  assert_problem snapshot_unreadable
  [ "$(jget snapshot.sessions)" = null ]
  [ "$(jget snapshot.windows)" = null ]
  [ "$(jget snapshot.panes)" = null ]
}

@test "doctor --json reports an opt-out" {
  touch "$HOME/.claude/no-tmux-agent-panes"
  doctor_json
  [ "$(jget opted_out)" = true ]
  assert_warning opted_out
}

@test "doctor --json reports an empty snapshot directory as a warning, as plain doctor does" {
  mkdir -p "$(SNAPSHOT_DIR)"
  doctor_json
  [ "$JSON_STATUS" -eq 0 ]
  assert_warning snapshot_missing
  [ "$(jget snapshot.exists)" = false ]
  [ "$(jget live_sessions.missing_from_snapshot)" = 0 ]
}

@test "doctor --json reports leftover per-window snapshots as a warning" {
  mkdir -p "$(SNAPSHOT_DIR)"
  echo '{}' > "$(SNAPSHOT_DIR)/work_1.json"
  doctor_json
  assert_warning legacy_snapshots
}

@test "doctor's hint for leftover per-window snapshots quotes their paths" {
  # One leftover file, in a directory whose name has a space. Brace expansion
  # leaves a single name in braces as it is, and the space would split the path.
  dir="$BATS_TEST_TMPDIR/snap shots"
  mkdir -p "$dir"
  echo '{}' > "$dir/work_1.json"
  TMUX_AGENT_PANES_DIR="$dir" run tap doctor
  line="$(printf '%s\n' "$output" | grep -m 1 -F -- 'remove them with: ')"
  words="$(bash -c 'eval "set -- $1"; printf "%s\n" "$@"' _ "${line#*remove them with: }")"
  [ "$words" = "rm"$'\n'"$dir/work_1.json" ]
}

@test "doctor --json reports an unreadable snapshot as a problem" {
  mkdir -p "$(SNAPSHOT_DIR)"
  echo 'not json' > "$(snapshot)"
  doctor_json
  [ "$JSON_STATUS" -ne 0 ]
  assert_problem snapshot_unreadable
  [ "$(jget snapshot.exists)" = true ]
  [ "$(jget snapshot.format)" = null ]
}

@test "doctor --json reports a snapshot in a newer format as a problem" {
  mkdir -p "$(SNAPSHOT_DIR)"
  echo '{"version": 99, "sessions": []}' > "$(snapshot)"
  doctor_json
  assert_problem snapshot_newer_format
  [ "$(jget snapshot.format)" = 99 ]
}

@test "doctor --json reports a snapshot check that fails as a problem, and stays JSON" {
  # A state.json that is a broken link stops the check where it reads its age.
  mkdir -p "$(SNAPSHOT_DIR)"
  ln -s "$BATS_TEST_TMPDIR/nothing-here" "$(snapshot)"
  doctor_json
  [ "$JSON_STATUS" -ne 0 ]
  assert_problem snapshot_check_failed
  # Unknown, not absent: the file is there.
  [ "$(jget snapshot)" = null ]
}

# The timer prunes generations while doctor runs, so one can vanish between
# the listing and the size total. A broken link stands in for that.
@test "doctor doesn't fail on a generation that vanishes while it adds up sizes" {
  mkdir -p "$(SNAPSHOT_DIR)"
  ln -s "$BATS_TEST_TMPDIR/nothing-here" "$(SNAPSHOT_DIR)/state.20260101-000000.json"
  doctor_json
  [ "$JSON_STATUS" -eq 0 ]
  refute_contains "$(jcodes problems)" snapshot_check_failed
  [ "$(jget snapshot.generations)" = 1 ]
}

@test "doctor --json reports an unidentified Codex pane as a problem" {
  id="$(new_uuid)"; rollout="$(write_rollout "$id" "$HOME")"
  write_thread "$id" "Fix the tests" "$HOME"
  start_codex_server "$rollout"
  codex_client_pane cx "Fix the tests | project"
  tap save >/dev/null
  tx select-pane -t work:cx -T "no such name | project"
  doctor_json
  assert_problem codex_pane_unidentified
}

@test "doctor --json reports an unidentified attached pane as a problem" {
  a="$(new_uuid)"; write_transcript "$a" "$HOME"
  claude_window one "$a"
  tap save >/dev/null
  forked_pane
  kill "$BG_PID"
  wait_until 10 bg_gone
  doctor_json
  assert_problem attach_pane_unidentified
}

# Set the modification time of $1 to $2 seconds ago, which is how doctor and
# a save measure a lock's age.
age_by() {
  python3 -c 'import os, sys, time; t = time.time() - int(sys.argv[2]); os.utime(sys.argv[1], (t, t))' "$1" "$2"
}

@test "doctor doesn't count a lock that a running save holds" {
  # A save holds state.lock while it writes, and the next save reclaims a lock
  # only once it is older than LOCK_STALE_SECONDS (60s), so a younger one
  # belongs to a save that is still working.
  mkdir -p "$(SNAPSHOT_DIR)/state.lock"
  doctor_json
  [ "$JSON_STATUS" -eq 0 ]
  refute_contains " $(jcodes problems) " " leftover_locks "
  [ "$(jget locks.leftover)" = 0 ]
  run tap doctor
  [ "$status" -eq 0 ]
  refute_contains "$output" "leftover lock directories older"
  assert_contains "$output" "held by a save in progress"
}

@test "doctor counts a lock older than the age a save reclaims at, in both modes" {
  mkdir -p "$(SNAPSHOT_DIR)/state.lock" "$(SNAPSHOT_DIR)/other.lock"
  age_by "$(SNAPSHOT_DIR)/state.lock" 90
  doctor_json
  [ "$JSON_STATUS" -ne 0 ]
  assert_problem leftover_locks
  [ "$(jget locks.leftover)" = 1 ]
  run tap doctor
  [ "$status" -ne 0 ]
  assert_contains "$output" "leftover lock directories older than 60s: 1"
  # The age it shows, which a slow run can carry past 99 seconds.
  re='state\.lock \(age ([0-9]+)s\)'
  [[ "$output" =~ $re ]] || return 1
  [ "${BASH_REMATCH[1]}" -gt 60 ]
  refute_contains "$output" "other.lock (age"
}

@test "doctor counts a stale lock in a snapshot directory with a newline in its name" {
  # The newline must not split the lock's path, or doctor can't read its age
  # and counts nothing.
  dir="$BATS_TEST_TMPDIR/"$'new\nline'
  mkdir -p "$dir/state.lock"
  age_by "$dir/state.lock" 120
  TMUX_AGENT_PANES_DIR="$dir" doctor_json
  [ "$JSON_STATUS" -ne 0 ]
  assert_problem leftover_locks
  [ "$(jget locks.leftover)" = 1 ]
  TMUX_AGENT_PANES_DIR="$dir" run tap doctor
  [ "$status" -ne 0 ]
  assert_contains "$output" "leftover lock directories older than 60s: 1"
}

@test "doctor --json counts leftover locks, as a problem" {
  mkdir -p "$(SNAPSHOT_DIR)/state.lock"
  age_by "$(SNAPSHOT_DIR)/state.lock" 120
  doctor_json
  assert_problem leftover_locks
  [ "$(jget locks.leftover)" = 1 ]
  assert_contains "$(jmessage problems leftover_locks)" $'\nstate.lock (age '
}

@test "doctor reports a failed lock scan as unknown, and --json still prints its JSON" {
  # find fails when the snapshot directory vanishes or turns unreadable while
  # doctor runs, and under set -e and pipefail a failed scan would end doctor
  # before it printed anything. A stand-in find that fails stands in for that.
  # The count is then unknown, not zero, and that is a warning, not a problem.
  mkdir -p "$(SNAPSHOT_DIR)" "$HOME/findbin"
  printf '#!/bin/sh\nexit 1\n' > "$HOME/findbin/find"
  chmod +x "$HOME/findbin/find"
  PATH="$HOME/findbin:$PATH" doctor_json
  [ "$JSON_STATUS" -eq 0 ]
  [ "$(jget locks.leftover)" = null ]
  assert_warning lock_scan_failed
  PATH="$HOME/findbin:$PATH" run tap doctor
  [ "$status" -eq 0 ]
  assert_contains "$output" "WARN  couldn't list the lock directories"
  refute_contains "$output" "no leftover lock directories"
}

@test "doctor rejects an option it doesn't know" {
  run tap doctor --jsno
  [ "$status" -ne 0 ]
  assert_contains "$output" "unknown option '--jsno'"
}

@test "every code doctor can report is listed in --help and the README" {
  code="$BATS_TEST_TMPDIR/code"
  cat "$TOOL" "$TOOL_LIB"/*.sh "$TOOL_LIB"/py/*.py > "$code"
  codes="$(sed -n -E -e 's/.*say_(warn|info|warn_uncounted|info_under) ([a-z0-9_]+) ".*/\2/p' \
      -e "s/.*'(problem|warning)', '([a-z0-9_]+)'.*/\2/p" "$code" | sort -u)"
  # A pane with no session id, of a kind that has no check of its own, is
  # reported as <kind>_pane_unidentified, so every such kind adds a code.
  for entry in $(sed -n 's/^AGENT_KINDS="\(.*\)"$/\1/p' "$code"); do
    case "${entry%%:*}" in claude | codex) ;; *) codes="$codes"$'\n'"${entry%%:*}_pane_unidentified" ;; esac
  done
  [ "$(printf '%s\n' "$codes" | wc -l)" -ge 30 ]
  # Every call names its code first, so none is missing from the list above.
  python3 - "$code" <<'PY'
import re, sys
calls = [l for l in open(sys.argv[1]) if re.search(r"\bsay_(warn|info|warn_uncounted|info_under) ", l) and not l.lstrip().startswith("#")]
# An info line that only gives a count passes an empty code, and has no code to list.
bad = [l for l in calls if not re.search(r'\bsay_(warn|info|warn_uncounted|info_under) [a-z0-9_]+ "|\bsay_info "" "', l)]
assert len(calls) >= 25 and not bad, bad
PY
  help="$(tap --help)"
  for code in $codes; do
    assert_contains "$help" "$code"
    grep -q "\`$code\`" "$REPO/README.md" || { echo "README doesn't list $code"; return 1; }
  done
}

@test "doctor still applies a local settings file that links to the user settings" {
  # The user settings enable the plugin, the project's disable it, and its
  # local settings, a link to the user settings, enable it again.
  install_plugin_records
  project="$BATS_TEST_TMPDIR/project"
  mkdir -p "$project/.claude"
  plugin_settings false > "$project/.claude/settings.json"
  ln -s "$HOME/.claude/settings.json" "$project/.claude/settings.local.json"
  cd "$project"
  run tap doctor
  assert_contains "$output" "Claude Code plugin installed (tmux-agent-panes@picnicai 0.1.0, user scope) — it saves"
  refute_contains "$output" "but disabled"
}

# Run from $HOME, the user settings are also the project settings of the
# directory doctor runs in, and were listed twice.
@test "doctor lists a save hook in the user settings once, run from HOME" {
  printf '{"hooks":{"SessionStart":[{"hooks":[{"type":"command","command":"%s save"}]}]}}\n' \
    "$TOOL" > "$HOME/.claude/settings.json"
  cd "$HOME"
  run tap doctor
  [ "$(printf '%s\n' "$output" | grep -c 'save hook installed')" -eq 1 ]
}

@test "doctor lists a save hook in the user settings once, run from a checkout rooted at HOME" {
  printf '{"hooks":{"SessionStart":[{"hooks":[{"type":"command","command":"%s save"}]}]}}\n' \
    "$TOOL" > "$HOME/.claude/settings.json"
  git -C "$HOME" init -q
  mkdir -p "$HOME/sub"
  cd "$HOME/sub"
  run tap doctor
  [ "$(printf '%s\n' "$output" | grep -c 'save hook installed')" -eq 1 ]
  printf '{"hooks": \n' > "$HOME/.claude/settings.json"
  run tap doctor
  [ "$(printf '%s\n' "$output" | grep -c 'is not valid JSON')" -eq 1 ]
}

# Claude Code keeps the local settings in the starting directory, not at the
# root, when the root is HOME.
@test "from a checkout rooted at HOME, doctor doesn't read the local settings at the root" {
  install_plugin_records
  plugin_settings false > "$HOME/.claude/settings.local.json"
  git -C "$HOME" init -q
  mkdir -p "$HOME/sub"
  cd "$HOME/sub"
  doctor_json
  refute_contains " $(jcodes warnings) " " plugin_disabled "
  [ "$(jget hooks.claude)" = '["plugin"]' ]
}

# --- the commands doctor tells you to run -----------------------------------

# A copy of the scripts in a directory whose name a shell would split, with
# a space and a quote in it, as SPACED.
spaced_copy() {
  SPACED="$BATS_TEST_TMPDIR/a dir with spaces/it's here"
  mkdir -p "$SPACED"
  cp -R "$REPO/bin" "$REPO/lib" "$SPACED/"
}
spaced_doctor() { run_limited 60 "$SPACED/bin/tmux-agent-panes" doctor; }

# The command after $1 on its line of $output, read back as a shell reads it,
# must be the copy's daemon with the argument $2.
assert_hint_runs_daemon() {
  local line words
  line="$(printf '%s\n' "$output" | grep -m 1 -F -- "$1")"
  words="$(bash -c 'eval "set -- $1"; printf "%s\n" "$@"' _ "${line#*"$1"}")"
  [ "$words" = "$SPACED/bin/tmux-agent-panes-daemon"$'\n'"$2" ]
}

@test "doctor's hint for a timer in another container quotes the daemon's path" {
  spaced_copy
  start_standin_timer
  run spaced_doctor
  assert_contains "$output" "in ANOTHER container"
  assert_hint_runs_daemon "replace it: " start
}

@test "doctor's hint for a timer whose script was deleted quotes the daemon's path" {
  spaced_copy
  old="$BATS_TEST_TMPDIR/old"
  mkdir -p "$old"
  cp -R "$REPO/bin" "$REPO/lib" "$old/"
  TMUX_AGENT_PANES_SYNC_INTERVAL=300 "$old/bin/tmux-agent-panes-daemon" start >/dev/null
  rm -rf "$old"
  run spaced_doctor
  assert_contains "$output" "which no longer exists"
  assert_hint_runs_daemon "replace it: " restart
}

@test "doctor's hints for a timer that watches another server quote the daemon's path" {
  spaced_copy
  env -u TMUX_AGENT_PANES_SOCKET TMUX_AGENT_PANES_SYNC_INTERVAL=300 "$DAEMON" start >/dev/null
  wait_until 10 timer_server_recorded
  # With TMUX_AGENT_PANES_SOCKET unset, and then set.
  TMUX="$(test_pane_tmux)" TMUX_AGENT_PANES_SOCKET= run spaced_doctor
  assert_contains "$output" "which has no panes"
  assert_hint_runs_daemon "then run: " restart
  TMUX="$(test_pane_tmux)" run spaced_doctor
  assert_contains "$output" "not the one TMUX_AGENT_PANES_SOCKET names here"
  assert_hint_runs_daemon "with the variable set, run: " restart
}
