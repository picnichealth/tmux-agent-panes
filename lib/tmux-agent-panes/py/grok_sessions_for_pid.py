# Run by the bash function grok_sessions_for_pid, as "$PY_BIN" -I <this file> <arguments>.
# The comment above that function says what it does.

import datetime, json, re, sys
path, pid, start, uname, uuid_re = sys.argv[1:6]
try:
    entries = json.load(open(path))
except Exception:
    sys.exit(3)
if not isinstance(entries, list):
    sys.exit(3)


def opened(entry):
    """An entry's opened_at in seconds since 1970, or None when it has no
    timestamp of the form 2026-01-31T12:00:00.123456789Z."""
    m = re.fullmatch(r"(\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d)(\.\d+)?(Z|[+-]\d\d:\d\d)",
                     entry.get("opened_at") if isinstance(entry.get("opened_at"), str) else "")
    if not m:
        return None
    try:
        whole = datetime.datetime.strptime(m.group(1), "%Y-%m-%dT%H:%M:%S")
    except ValueError:
        return None
    zone = m.group(3)
    offset = 0 if zone == "Z" else (1 if zone[0] == "+" else -1) * (int(zone[1:3]) * 3600 + int(zone[4:6]) * 60)
    return whole.replace(tzinfo=datetime.timezone.utc).timestamp() - offset + float(m.group(2) or 0)


mine = [e for e in entries if isinstance(e, dict) and str(e.get("pid")) == pid
        and re.fullmatch(uuid_re, str(e.get("session_id") or ""))]
if uname == "Darwin":
    # `ps -o lstart=` gives the start in local time, to the second.
    try:
        began = datetime.datetime.strptime(" ".join(start.split()), "%a %b %d %H:%M:%S %Y").astimezone().timestamp()
    except ValueError:
        sys.exit(3)
    mine = [e for e in mine if opened(e) is None or opened(e) >= began - 2]
    unchecked = any(opened(e) is None for e in mine)
else:
    mine = [e for e in mine if str(e.get("pid_start")) == " ".join(start.split())]
    unchecked = False
if not mine:
    sys.exit(1)
times = [opened(e) for e in mine]
if unchecked or (len(mine) > 1 and (None in times or len(set(times)) < len(times))):
    for e in mine:
        print(e["session_id"])
    sys.exit(4)
for _, e in sorted(zip(times, mine), key=lambda pair: pair[0] or 0, reverse=True):
    cwd = e.get("cwd") if isinstance(e.get("cwd"), str) else ""
    print(e["session_id"] + "\x1f" + " ".join(cwd.split("\t")).replace("\x1f", " ").replace("\n", " "))
