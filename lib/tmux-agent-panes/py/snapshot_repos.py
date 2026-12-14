# Run by the bash function snapshot_repos, as "$PY_BIN" -I <this file> <arguments>.
# The comment above that function says what it does.

import json, os, sys
try:
    state = json.load(open(sys.argv[1]))
except Exception:
    sys.exit(0)
# A newer format may mean something else by these fields, so it gives none.
v = state.get("version", 1)
if not isinstance(v, int) or v > int(os.environ["TAP_SNAPSHOT_VERSION"]):
    sys.exit(0)
for session in state.get("sessions", []):
    for window in session.get("windows", []):
        for pane in window.get("panes", []):
            sid, repo = pane.get("session_id"), pane.get("repo")
            if sid and repo:
                print(f"{sid}\t{repo}")
