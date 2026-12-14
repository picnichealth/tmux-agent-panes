# shellcheck shell=bash
# tmux-agent-panes: the list command. bin/tmux-agent-panes sources this file.

cmd_list() {
  local show_all=0
  case "${1:-}" in
    --all) show_all=1 ;;
    "") ;;
    *) die "unknown flag '$(printable "$1")' (list takes --all)" ;;
  esac
  [ $# -le 1 ] || die "list takes only --all, got '$(printable "$2")' too"
  [ -d "$SNAP_DIR" ] || { echo "no snapshots ($SNAP_DIR)"; return; }
  local primary="$SNAP_DIR/$STATE_NAME.json"
  [ -f "$primary" ] || { echo "no snapshot yet ($primary)"; return; }
  refuse_newer_snapshot "$primary"

  # Restore nullglob on the way out — this script is sourced by tests, so
  # leaving the option flipped would change globbing for the caller. `|| true`
  # because `shopt -p` exits 1 when the option is off, which is the default.
  local nullglob_was; nullglob_was="$(shopt -p nullglob || true)"
  shopt -s nullglob
  # shellcheck disable=SC2064
  trap "$nullglob_was" RETURN
  local gens=() g
  while IFS= read -r g; do [ -n "$g" ] || continue; gens+=("$g"); done \
    < <(compgen -G "$SNAP_DIR/$STATE_NAME$GEN_GLOB" 2>/dev/null | sort -r || true)

  # One python3 spawn renders the whole listing, rather than one per
  # generation, because each spawn's start-up costs more than its work.
  # The empty-array guard is for bash 3.2, where "${gens[@]}" on an empty array
  # is an unbound-variable error under `set -u`.
  TAP_SNAPSHOT_VERSION="$SNAPSHOT_VERSION" \
    "$PY_BIN" -I "$PY_DIR/cmd_list.py" "$show_all" "$primary" ${gens[@]+"${gens[@]}"}
}
