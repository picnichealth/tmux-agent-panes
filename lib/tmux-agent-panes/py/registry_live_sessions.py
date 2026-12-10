# Run by the bash function registry_live_sessions, as "$PY_BIN" -I <this file> <arguments>.
# The comment above that function says what it does.

import json, sys
try:
    entries = json.load(open(sys.argv[1]))
except Exception:
    entries = []
if not isinstance(entries, list):
    entries = []
pids = {str(e.get("pid")) for e in entries if isinstance(e, dict)}
print("\n".join(p for p in sorted(pids) if p.isdigit()))
