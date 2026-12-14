# Run by the bash function snapshots_match_except_status, as "$PY_BIN" -I <this file> <arguments>.
# The comment above that function says what it does.

import json, sys

def load(path):
    try:
        with open(path) as f:
            state = json.load(f)
    except Exception:
        return None
    state.setdefault("version", 1)
    for session in state.get("sessions", []):
        for window in session.get("windows", []):
            for pane in window.get("panes", []):
                pane.pop("status", None)
    return state

a, b = load(sys.argv[1]), load(sys.argv[2])
sys.exit(0 if a is not None and a == b else 1)
