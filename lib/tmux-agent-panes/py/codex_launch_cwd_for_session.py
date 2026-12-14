# Run by the bash function codex_launch_cwd_for_session, as "$PY_BIN" -I <this file> <arguments>.
# The comment above that function says what it does.

import json, sys
try:
    print(json.loads(sys.stdin.readline()).get("payload", {}).get("cwd") or "")
except Exception:
    print("")
