# Run by the bash function agent_grok_launch_cwd, as "$PY_BIN" -I <this file> <arguments>.
# The comment above that function says what it does.

import json, sys
info = json.load(open(sys.argv[1])).get("info")
cwd = info.get("cwd") if isinstance(info, dict) else None
print(cwd if isinstance(cwd, str) else "")
