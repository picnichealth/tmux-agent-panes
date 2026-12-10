# Run by the bash function agy_top_level_conversations, as "$PY_BIN" -I <this file> <arguments>.
# The comment above that function says what it does.

import sqlite3, sys, urllib.parse
path, ids = sys.argv[1], sys.argv[2:]
children = set()
try:
    db = sqlite3.connect("file:" + urllib.parse.quote(path) + "?mode=ro", uri=True)
    marks = ",".join("?" * len(ids))
    children = {i for i, parent in db.execute(
        "select conversation_id, parent_conversation_id from conversation_summaries "
        "where conversation_id in (%s)" % marks, ids) if parent}
except Exception:
    pass
for i in ids:
    if i not in children:
        print(i)
