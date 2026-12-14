# Run by the bash function agent_antigravity_has_activity, as "$PY_BIN" -I <this file> <arguments>.
# The comment above that function says what it does.

import sqlite3, sys, urllib.parse
try:
    db = sqlite3.connect("file:" + urllib.parse.quote(sys.argv[1]) + "?mode=ro", uri=True)
    steps = db.execute("select count(*) from steps").fetchone()[0]
except Exception:
    sys.exit(0)
sys.exit(0 if steps > 0 else 1)
