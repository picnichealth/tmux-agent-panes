# Run by the bash function registry_entry_info, as "$PY_BIN" -I <this file> <arguments>.
# The comment above that function says what it does.

import json, re, sys
f, pid, start, uname = sys.argv[1:5]
try:
    d = json.load(open(f))
except Exception:
    sys.exit(1)
if str(d.get("pid")) != pid:
    sys.exit(1)
ps = str(d.get("procStart") or "")
if ps and start:
    if uname == "Darwin":
        # Registry procStart is UTC ctime; `ps -o lstart=` is the same instant
        # in local time. Compare as epoch seconds, not as strings.
        import datetime
        try:
            reg = datetime.datetime.strptime(
                " ".join(ps.split()), "%a %b %d %H:%M:%S %Y"
            ).replace(tzinfo=datetime.timezone.utc).timestamp()
            loc = datetime.datetime.strptime(
                " ".join(start.split()), "%a %b %d %H:%M:%S %Y"
            ).astimezone().timestamp()
        except ValueError:
            sys.exit(1)
        if abs(reg - loc) > 2:
            sys.exit(1)
    elif ps != start:
        sys.exit(1)
# \x1f-joined, not tab: with a whitespace IFS (tab), bash `read` collapses
# empty fields, shifting name/cwd left whenever sessionId is empty. \x1f is
# non-whitespace, so empty fields survive. Tabs are still replaced because
# cmd_save's rows file is tab-delimited.
print('\x1f'.join(str(d.get(k) or '').replace('\t', ' ').replace('\x1f', ' ')
                  for k in ("sessionId", "name", "cwd", "status")))
# The second line is the background job this entry parked its conversation
# in, or empty. Only a non-background entry is followed, so the recursion
# below ends at the background entry.
job = str(d.get("parkedJobId") or "")
print(job if d.get("kind") != "bg" and re.fullmatch(r"[0-9A-Za-z]+", job) else "")
