# Run by the bash function agent_antigravity_launch_cwd, as "$PY_BIN" -I <this file> <arguments>.
# The comment above that function says what it does.

import json, sqlite3, sys, urllib.parse
path, conversation = sys.argv[1:3]
try:
    db = sqlite3.connect("file:" + urllib.parse.quote(path) + "?mode=ro", uri=True)
    row = db.execute("select workspace_uris from conversation_summaries "
                     "where conversation_id = ?", (conversation,)).fetchone()
except Exception:
    sys.exit(3)
if not row:
    sys.exit(1)
try:
    uris = json.loads(row[0] or "[]")
except Exception:
    uris = []
for uri in uris if isinstance(uris, list) else []:
    parts = urllib.parse.urlparse(uri) if isinstance(uri, str) else None
    if parts and parts.scheme == "file" and parts.path:
        print(urllib.parse.unquote(parts.path))
        sys.exit(0)
sys.exit(2)
