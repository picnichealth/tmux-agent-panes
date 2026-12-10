# Run by the bash function bg_pids_for_job, as "$PY_BIN" -I <this file> <arguments>.
# The comment above that function says what it does.

import json, os, sys
d, job = sys.argv[1:3]
found = []
for name in os.listdir(d):
    if not name.endswith(".json"):
        continue
    try:
        e = json.load(open(os.path.join(d, name)))
    except Exception:
        continue
    # Only an entry in the file named after its own pid. An entry that names
    # another pid could name the process that asked, and the caller, which
    # follows each pid printed here, would then follow it again without end.
    if e.get("kind") != "bg" or name != f"{e.get('pid')}.json" or not str(e.get("pid") or "").isdigit():
        continue
    # The prefix fallback needs a full-length job id: a shorter word taken from
    # an ordinary command line would match any session that starts with it.
    if e.get("jobId") == job or (len(job) >= 8 and str(e.get("sessionId") or "").startswith(job)):
        found.append((e.get("startedAt") or 0, str(e["pid"])))
for _, pid in sorted(found, reverse=True):
    print(pid)
