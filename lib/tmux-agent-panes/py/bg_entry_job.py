# Run by the bash function bg_entry_job, as "$PY_BIN" -I <this file> <arguments>.
# The comment above that function says what it does.

import json, re, sys
try:
    e = json.load(open(sys.argv[1]))
except Exception:
    sys.exit(1)
if not isinstance(e, dict) or e.get("kind") != "bg" or str(e.get("pid")) != sys.argv[2]:
    sys.exit(1)
job = str(e.get("jobId") or str(e.get("sessionId") or "")[:8])
if not re.fullmatch(r"[0-9A-Za-z]+", job):
    sys.exit(1)
print(job)
