# Run by the bash function snapshot_version_of, as "$PY_BIN" -I <this file> <arguments>.
# The comment above that function says what it does.

import json, sys
try:
    d = json.load(open(sys.argv[1]))
except Exception:
    sys.exit(0)
v = d.get("version", 1) if isinstance(d, dict) else 1
ok = isinstance(v, int) and not isinstance(v, bool) and v >= 1
print(v if ok else "invalid")
