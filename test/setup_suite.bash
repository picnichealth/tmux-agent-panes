# shellcheck shell=bash
# Runs once, before and after the whole suite, in the environment the suite was
# started from. Each test isolates itself (see isolate in helpers.bash). This
# checks the result: a real tmux server's sessions must be the same at the end
# as at the start.

real_tmux_sessions() {
  tmux list-sessions -F '#{session_name}' 2>/dev/null | sort || true
}

setup_suite() {
  export TAP_REAL_SESSIONS_BEFORE="$BATS_SUITE_TMPDIR/real-sessions-before"
  real_tmux_sessions > "$TAP_REAL_SESSIONS_BEFORE"
}

teardown_suite() {
  local after="$BATS_SUITE_TMPDIR/real-sessions-after"
  real_tmux_sessions > "$after"
  # Counts only: the names are your real sessions', and CI logs are public.
  if ! cmp -s "$TAP_REAL_SESSIONS_BEFORE" "$after"; then
    echo "a session on your real tmux server changed while the suite ran:" \
      "$(wc -l < "$TAP_REAL_SESSIONS_BEFORE" | tr -d ' ') before," \
      "$(wc -l < "$after" | tr -d ' ') after." \
      "A test may have reached that server. If you opened or closed a tmux session" \
      "yourself during the run, run the suite again." >&2
    return 1
  fi
}
