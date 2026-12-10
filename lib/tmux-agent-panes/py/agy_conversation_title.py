# Run by the bash function agy_conversation_title, as "$PY_BIN" -I <this file> <arguments>.
# The comment above that function says what it does.

import sqlite3, sys, urllib.parse
try:
    db = sqlite3.connect("file:" + urllib.parse.quote(sys.argv[1]) + "?mode=ro", uri=True)
    row = db.execute("select title from conversation_summaries "
                     "where conversation_id = ?", (sys.argv[2],)).fetchone()
except Exception:
    row = None
print(" ".join(str(row[0]).replace("\x1f", " ").split()) if row and row[0] else "")
