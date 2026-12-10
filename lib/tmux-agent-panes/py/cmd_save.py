# Run by the bash function cmd_save, as "$PY_BIN" -I <this file> <arguments>.
# The comment above that function says what it does.

import json, os, re, sys, tempfile
out, rowsfile = sys.argv[1:3]

# Each field with a space in place of each character that ends a line or a
# record: the control characters, which the shell replaced already, and the
# Unicode line and paragraph separators. Split on "\n" only, because
# splitlines() also splits on those characters, and a session name holding one
# became a pane of its own.
def clean(field):
    return re.sub("[\x00-\x1f\x7f\x85\u2028\u2029]", " ", field)

layouts, names = {}, {}
for line in os.environ.get("TAP_LAYOUTS", "").split("\n"):
    parts = line.split("\t", 3)
    if len(parts) == 4:
        # Keyed on cleaned values, as the rows below are.
        key = (clean(parts[0]), clean(parts[1]))
        layouts[key] = parts[2]
        names[key] = clean(parts[3])

sessions = {}
for line in open(rowsfile).read().split("\n"):
    if not line.strip():
        continue
    parts = [clean(f) for f in (line.split("\t") + [""] * 11)[:11]]
    sess, widx, uuid, name, cwd, repo, title, active, tool, status, config_dir = parts
    wname = names.get((sess, widx), "")
    # Strip the status prefix Claude puts on a pane title (spinner braille, "✳ ").
    title = re.sub(r"^[\s✀-➿⠀-⣿*·]+", "", title) or title
    win = sessions.setdefault(sess, {}).setdefault(widx, {
        "index": widx, "name": wname,
        "layout": layouts.get((sess, widx), ""), "panes": [],
    })
    pane = {"session_id": uuid or None, "name": name or None,
            "cwd": cwd, "repo": repo, "title": title,
            "active": active == "1", "tool": tool or "claude",
            "status": status or None}
    # An optional field, written only for a pane on a listed config directory,
    # so a snapshot of panes on the default one is the same as before.
    if config_dir:
        pane["config_dir"] = config_dir
    win["panes"].append(pane)

# Sorted by session id, so a save that finds the same sessions writes the
# same file, whatever order the registry lists them in.
background = []
for line in sorted(os.environ.get("TAP_BACKGROUND", "").split("\n")):
    if not line.strip():
        continue
    sid, job, name, cwd, config_dir = [clean(f) for f in (line.split("\t") + [""] * 5)[:5]]
    record = {"session_id": sid, "job_id": job, "name": name or None, "cwd": cwd}
    if config_dir:
        record["config_dir"] = config_dir
    background.append(record)

newest = int(os.environ["TAP_SNAPSHOT_VERSION"])
saved_panes = [p for ws in sessions.values() for w in ws.values() for p in w["panes"]]
if background:
    version = 4
elif any(p["tool"] not in ("claude", "codex") for p in saved_panes):
    version = 3
elif any("config_dir" in p for p in saved_panes):
    version = 2
else:
    version = 1
state = {"version": min(newest, version), "sessions": [
    {"name": s, "windows": [w for _, w in sorted(ws.items(), key=lambda kv: int(kv[0]) if kv[0].isdigit() else 0)]}
    for s, ws in sorted(sessions.items())
]}
# Written only when there is one, so a snapshot without one is the same as
# before.
if background:
    state["background"] = background

# Atomic: concurrent SessionStart hooks must not read a half-written file.
d = os.path.dirname(out)
fd, tmp = tempfile.mkstemp(dir=d, prefix=".state.", suffix=".json")
with os.fdopen(fd, "w") as f:
    json.dump(state, f, indent=2)
os.replace(tmp, out)
