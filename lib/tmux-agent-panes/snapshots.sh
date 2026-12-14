# shellcheck shell=bash
# tmux-agent-panes: the snapshot lock, generations, and reading a snapshot's
# format. bin/tmux-agent-panes sources this file.

GEN_GLOB='.[0-9][0-9][0-9][0-9][0-9][0-9][0-9][0-9]-[0-9][0-9][0-9][0-9][0-9][0-9].json'

# --- snapshot locking -----------------------------------------------------
# save decides whether to replace the primary by reading it, comparing, then
# writing. Those are three steps, and the atomic rename on the primary only
# stops a torn file — it does not stop a lost update. Concurrent saves are the
# normal case rather than the exotic one: `restore` starts several Claude
# processes at once and each one's SessionStart fires its own save. Without a
# lock, two of them can both read the same primary and the worse one can win.
#
# Creating a directory is the atomic test-and-set here, because the mkdir system
# call is atomic on every filesystem we care about, unlike a flock that macOS
# and Linux disagree about. make_lock_dir, below, says why the call is made
# through python3.
SNAP_LOCK_HELD=""
# Release only what we still hold. Removing by path alone lets one breach
# compound: once the staleness break below has handed the lock to a waiter, the
# original save still finishes and its release would delete the WAITER's lock
# directory, admitting a third save while the waiter is mid read-compare-write.
# The owner stamp turns that into a no-op — a save that has lost the lock
# leaves the new holder alone.
cleanup_snapshot_lock() {
  [ -n "$SNAP_LOCK_HELD" ] || return 0
  local lock="$SNAP_DIR/$SNAP_LOCK_HELD.lock"
  if [ "$(cat "$lock/owner" 2>/dev/null || true)" = "$$" ]; then
    rm -f "$lock/owner" 2>/dev/null || true
    rmdir "$lock" 2>/dev/null || true
  fi
  SNAP_LOCK_HELD=""
}

# The temp file `save` writes its pane rows into, cleared by the same trap. It
# holds every pane's session id, working directory, session name and title, so
# leaving one behind on each failure accumulates copies in the system temp dir.
SAVE_ROWSFILE=""
cleanup_save_rowsfile() {
  [ -n "$SAVE_ROWSFILE" ] || return 0
  rm -f "$SAVE_ROWSFILE" 2>/dev/null || true
  SAVE_ROWSFILE=""
}

cleanup_on_exit() {
  cleanup_snapshot_lock
  cleanup_restore_lock
  cleanup_save_rowsfile
}
# EXIT rather than RETURN: `die` exits, so a RETURN trap would leak the lock on
# every error path.
trap cleanup_on_exit EXIT

LOCK_STALE_SECONDS=60

# Seconds since $1 was last modified, or empty if it does not exist. `find
# -mmin` is not used for an age: it rounds the age to whole minutes, and which
# way depends on the find. macOS's rounds up, and some Linux builds, such as
# bfs, round down, so `-mmin +1` would fire anywhere from one to two minutes.
age_seconds() {
  "$PY_BIN" -I "$PY_DIR/age_seconds.py" "$1"
}

# Create directory $1, and fail if it already exists: the test-and-set every
# lock here is built on. It makes one mkdir system call through python3 rather
# than running the mkdir program, because that program doesn't always fail:
# Ubuntu 26.04's mkdir, from uutils coreutils 0.10.0, lets two copies racing to
# create one directory both report success.
make_lock_dir() {
  "$PY_BIN" -I -c 'import os, sys; os.mkdir(sys.argv[1])' "$1" 2>/dev/null
}

acquire_snapshot_lock() {
  local name="$1" lock="$SNAP_DIR/$1.lock" waited=0 age
  while ! make_lock_dir "$lock"; do
    # A save killed mid-flight would otherwise wedge every later save forever,
    # so an old lock is treated as abandoned rather than busy. A save takes
    # about a second, so a minute is far outside normal.
    age="$(age_seconds "$lock")"
    if [ -n "$age" ] && [ "$age" -gt "$LOCK_STALE_SECONDS" ]; then
      # Claim the stale lock by renaming it, then remove what we claimed.
      # Testing the age and then removing `$lock` directly would be two steps
      # against a path that another waiter can replace in between: both
      # waiters see the same abandoned lock, the first removes it and
      # immediately re-creates it as its own, and the second then removes
      # *that* one and proceeds — putting two savers in the critical section
      # at once, which is the lost update the lock exists to prevent.
      # `rename` resolves that race, because when two waiters rename the same
      # abandoned directory, only one rename succeeds.
      #
      # It does not close every race. Between this waiter measuring the age
      # and renaming, another waiter can claim the abandoned lock and take a
      # fresh one with `mkdir`. The rename here then moves that fresh lock,
      # and both saves run at once. The owner stamp keeps the other save's
      # release from deleting this one's lock, but not the overlap itself.
      # The race needs two things. A save has to have died holding the lock,
      # which only a SIGKILL or a crash does, because the EXIT trap releases
      # the lock on any other exit. Then two waiters have to reach the
      # abandoned lock within a few milliseconds of each other.
      #
      # `rm -r`, not `rmdir`: the lock directory holds an owner stamp, so it is
      # not empty.
      if mv "$lock" "$lock.stale.$$" 2>/dev/null; then
        rm -rf "$lock.stale.$$" 2>/dev/null || true
      fi
      # The reclaim counts against the same bound as a normal wait. A rename
      # that keeps failing — a lock directory this user cannot move, say —
      # would otherwise loop with no sleep and no limit, spawning a python3
      # per pass instead of timing out the way every other blocked path does.
      waited=$((waited + 1))
      [ "$waited" -lt 50 ] || return 1
      continue
    fi
    sleep 0.2
    waited=$((waited + 1))
    [ "$waited" -lt 50 ] || return 1
  done
  # Stamp ownership so the release can tell "still mine" from "broken and
  # re-taken by someone else". Written after make_lock_dir won, so only the holder
  # ever writes it.
  printf '%s' "$$" > "$lock/owner" 2>/dev/null || true
  SNAP_LOCK_HELD="$name"
  return 0
}

release_snapshot_lock() { cleanup_snapshot_lock; }


# Copy $1 to a timestamped generation of snapshot $2, printing the path.
#
# The filename shape is load-bearing and must stay `<name>.YYYYMMDD-HHMMSS.json`:
# GEN_GLOB above parses it, and through GEN_GLOB so do prune_generations, the
# primary-vs-generation split in cmd_list, the per-snapshot generation listing,
# and `restore --at`. Appending a disambiguating suffix would make a generation
# match none of them — it would be listed as a primary snapshot, never pruned,
# and unreachable via --at.
#
# So collisions are resolved by stepping the timestamp forward a second instead,
# with an exclusive create to find the first free one. A plain copy would
# overwrite a same-second generation, which a burst of saves after a restore
# produces.
write_generation() {
  "$PY_BIN" -I "$PY_DIR/write_generation.py" "$1" "$SNAP_DIR" "$2"
}

# Keep the newest $KEEP_GENERATIONS generations, delete the rest. The rationale
# for a count cap rather than an age cutoff is on KEEP_GENERATIONS above.
#
# Sorted NEWEST first (`sort -r`), which the GEN_GLOB timestamp format makes a
# plain lexical sort. Slicing from the cap therefore drops the oldest.
prune_generations() {
  local name="$1" f
  local gens=()
  while IFS= read -r f; do
    [ -n "$f" ] || continue
    gens+=("$f")
  done < <(compgen -G "$SNAP_DIR/$name$GEN_GLOB" 2>/dev/null | sort -r || true)
  [ "${#gens[@]}" -gt "$KEEP_GENERATIONS" ] || return 0
  for f in "${gens[@]:$KEEP_GENERATIONS}"; do
    rm -f "$f"
  done
  return 0
}

# The format version of snapshot $1: its "version", or 1 for a snapshot written
# before the field existed. Prints "invalid" for a version that isn't a whole
# number of 1 or more, and nothing for a file that can't be parsed, which the
# caller's own reader then reports.
snapshot_version_of() {
  "$PY_BIN" -I "$PY_DIR/snapshot_version_of.py" "$1"
}

# Exit with a message when snapshot $1 is in a format newer than this copy
# reads. Reading it anyway could rebuild the wrong panes, because a newer
# format may have renamed a field or changed what one means.
refuse_newer_snapshot() {
  local v; v="$(snapshot_version_of "$1")"
  case "$v" in
    "") return 0 ;;
    invalid) die "$1 has a format version this copy can't read — update tmux-agent-panes" ;;
  esac
  [ "$v" -le "$SNAPSHOT_VERSION" ] ||
    die "$1 was written by a newer tmux-agent-panes (snapshot format $v; this copy reads up to $SNAPSHOT_VERSION) — update tmux-agent-panes"
}

# snapshots_match_except_status <a> <b> — succeed when the two snapshot files
# are the same once every pane's `status` is ignored. A file that cannot be read
# counts as different, so the caller writes a generation rather than skipping
# one. A missing "version" counts as 1, so the first save after an upgrade
# writes no generation just for adding the field.
snapshots_match_except_status() {
  "$PY_BIN" -I "$PY_DIR/snapshots_match_except_status.py" "$1" "$2"
}


# Prints "<session id><tab><checkout>" for every pane in the snapshot file $1
# that records both. cmd_save explains why it reads them.
#
# A function rather than inline in the caller's $(...), because bash 3.2 parses
# a heredoc inside a command substitution as shell text: an apostrophe or a
# parenthesis in the Python can end the substitution early, and the script then
# fails to parse at all. Keep every heredoc out of $(...) for the same reason.
snapshot_repos() {
  TAP_SNAPSHOT_VERSION="$SNAPSHOT_VERSION" "$PY_BIN" -I "$PY_DIR/snapshot_repos.py" "$1"
}
