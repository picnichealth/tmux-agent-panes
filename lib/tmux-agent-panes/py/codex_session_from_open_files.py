# Run by the bash function codex_session_from_open_files, as "$PY_BIN" -I <this file> <arguments>.
# The comment above that function says what it does.

import json, sys
try:
    print(json.loads(sys.stdin.readline()).get("payload", {}).get("session_id") or "")
except Exception:
    print("")
