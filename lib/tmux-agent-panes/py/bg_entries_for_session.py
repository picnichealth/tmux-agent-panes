# Run by the bash function bg_entries_for_session, as "$PY_BIN" -I <this file> <arguments>.
# The comment above that function says what it does.

import json, os, re, sys
d, sid = sys.argv[1:3]
for name in os.listdir(d):
    if not name.endswith(".json"):
        continue
    try:
        e = json.load(open(os.path.join(d, name)))
    except Exception:
        continue
    job = str(e.get("jobId") or sid[:8])
    # Only an entry in the file named after its own pid, as in bg_pids_for_job.
    if (e.get("kind") == "bg" and e.get("sessionId") == sid and name == f"{e.get('pid')}.json"
            and str(e.get("pid") or "").isdigit() and re.fullmatch(r"[0-9A-Za-z]+", job)):
        print(f"{e['pid']}\t{job}")
