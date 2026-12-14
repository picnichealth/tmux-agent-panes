# Run by the bash function codex_session_by_name, as "$PY_BIN" -I <this file> <arguments>.
# The comment above that function says what it does.

import glob, os, re, sqlite3, sys, urllib.parse

home, title, cwd, resumed = sys.argv[1:5]
ids = re.findall(r"rollout-.*-([0-9a-fA-F-]{36})\.jsonl$", sys.stdin.read(), re.M)
# The number in the file name is the schema version, so take the highest.
dbs = sorted(glob.glob(os.path.join(home, "state_*.sqlite")),
             key=lambda p: [int(n) for n in re.findall(r"\d+", os.path.basename(p))])
if not dbs:
    sys.exit(2)
# The title is "<name> | <project>". A spinner comes first while a turn runs, and
# "[ ! ] Action Required | " while Codex waits for an answer. Codex cuts a name
# over 48 characters to 45 and "...".
shown = re.sub(r"^\W*(Action Required \| )?\W*", "", title).rsplit(" | ", 1)[0]
def as_shown(name):
    return re.sub(r"^\W+", "", name if len(name) <= 48 else name[:45] + "...")
db = sqlite3.connect("file:" + urllib.parse.quote(dbs[-1]) + "?mode=ro", uri=True)
# A server that holds no rollouts leaves nothing to match by name, but the
# checks on the command-line id below still apply.
rows = []
if ids:
    marks = ",".join("?" * len(ids))
    rows = [(i, name) for i, name, thread_cwd in db.execute(
        "select id, name, cwd from threads where id in (%s) and archived = 0 "
        "and id not in (select child_thread_id from thread_spawn_edges)" % marks, ids)
        if os.path.realpath(thread_cwd) == os.path.realpath(cwd)]
found = [i for i, name in rows if name and as_shown(name) == shown]
if len(found) == 1:
    print(found[0])
    sys.exit(0)
if found:
    sys.exit(2)
named = db.execute("select name from threads where id = ?", (resumed,)).fetchone()
if named and named[0] and as_shown(named[0]) != shown:
    sys.exit(2)
if resumed and not (named and named[0]) and any(not name and i != resumed for i, name in rows):
    sys.exit(2)
