# Run by the bash function launch_cwd_for_session, as "$PY_BIN" -I <this file> <arguments>.
# The comment above that function says what it does.

import json, sys
found = ""
for line in sys.stdin:
    if found:
        continue
    try:
        cwd = json.loads(line).get("cwd")
    except Exception:
        continue
    if cwd:
        found = cwd
print(found)
