# Run by the bash function cmd_list, as "$PY_BIN" -I <this file> <arguments>.
# The comment above that function says what it does.

import json, os, sys, time

show_all = sys.argv[1] == "1"
primary = sys.argv[2]
gens = sys.argv[3:]
HOME = os.path.expanduser("~")
SUPPORTED = int(os.environ["TAP_SNAPSHOT_VERSION"])


def shown(s):
    """s with each character that can't be printed, such as the escape that
    starts a terminal escape sequence, written as a visible escape instead."""
    return "".join(c if c.isprintable() else repr(c)[1:-1] for c in s)


def tilde(p):
    if p == HOME:
        return "~"
    return shown("~" + p[len(HOME):] if p.startswith(HOME + os.sep) else p)


def plural(n, word):
    return f"{n} {word}" if n == 1 else f"{n} {word}s"


class Snapshot(list):
    """A snapshot's sessions, with its background sessions beside them."""
    background = []


def load(path):
    """The snapshot's sessions, or None for a format newer than this copy reads.
    The shell refuses a newer snapshot before this runs, so only a generation
    can be None: one left by a newer copy before this one saved again."""
    with open(path) as f:
        d = json.load(f)
    v = d.get("version", 1)
    if not isinstance(v, int) or isinstance(v, bool) or v < 1 or v > SUPPORTED:
        return None
    snap = Snapshot(d.get("sessions", []))
    bg = d.get("background")
    snap.background = [b for b in bg if isinstance(b, dict)] if isinstance(bg, list) else []
    return snap


def all_cwds(sessions):
    return [p.get("cwd", "") for s in sessions
            for w in s.get("windows", []) for p in w.get("panes", [])] + [
        b.get("cwd", "") for b in getattr(sessions, "background", [])]


def headline(sessions, label):
    wins = sum(len(s.get("windows", [])) for s in sessions)
    panes = sum(len(w.get("panes", [])) for s in sessions for w in s.get("windows", []))
    bg = getattr(sessions, "background", [])
    more = f", {plural(len(bg), 'background session')}" if bg else ""
    return (f"{label}  ·  {plural(len(sessions), 'session')}, "
            f"{plural(wins, 'window')}, {plural(panes, 'pane')}{more}")


def tree(sessions, common):
    """Print one snapshot as a session > window > pane tree, then its
    background sessions."""
    for s in sessions:
        print(shown(s["name"]))
        windows = s.get("windows", [])
        for wi, w in enumerate(windows):
            wlast = wi == len(windows) - 1
            idx = w.get("index", "")
            # tmux names a window after its session by default here, so printing
            # both would say the same thing twice. Show the name only once
            # someone has renamed the window to something meaningful.
            name = w.get("name") or ""
            label = (f":{shown(str(idx))}" if name in ("", f"{s['name']}_{idx}")
                     else f":{shown(str(idx))}  {shown(name)}")
            print(f"{'└─' if wlast else '├─'} {label}")
            pad = "   " if wlast else "│  "
            ps = w.get("panes", [])
            for pi, p in enumerate(ps):
                plast = pi == len(ps) - 1
                sid = shown(str(p.get("session_id") or "")[:8]) or "—fresh—"
                # A pane whose session was never prompted has no transcript to
                # resume, so restore opens the picker for it rather than the
                # conversation. Worth seeing here, before you rely on it.
                tag = "" if p.get("active", True) else "  (never prompted)"
                # Claude is the default and stays unlabelled; anything else is
                # named, because which tool a pane will come back as is the one
                # thing you cannot read off the name or the id.
                if (p.get("tool") or "claude") != "claude":
                    tag = f"  [{shown(str(p['tool']))}]" + tag
                # Panes saved as busy. restore --continue-busy prompts the busy
                # panes of the current snapshot only, because it refuses --at,
                # and skips one that resumes by name through the picker.
                if p.get("status") == "busy":
                    tag += "  (busy)"
                # Which account a pane comes back on, for a pane on a listed
                # config directory.
                if p.get("config_dir"):
                    tag += f"  (config {tilde(str(p['config_dir']))})"
                print(f"{pad}{'└─' if plast else '├─'} {sid:8}  "
                      f"{shown(p.get('name') or p.get('title') or '')}{tag}")
                cwd = p.get("cwd", "")
                if cwd and cwd != common:
                    # 10 spaces lines the cwd up under the pane name: the two
                    # tree connectors are 3 wide each, then the 8-wide id field
                    # and its 2-space gutter.
                    print(f"{pad}{'   ' if plast else '│  '}{'':10}{tilde(cwd)}")
    # The Claude background sessions that no pane attached to, which restore
    # opens in windows of the tmux session "background".
    bg = getattr(sessions, "background", [])
    if bg:
        print("background sessions with no pane, which restore opens in the tmux session 'background'")
    for bi, b in enumerate(bg):
        blast = bi == len(bg) - 1
        sid = shown(str(b.get("session_id") or "")[:8]) or "—fresh—"
        tag = "  (background)"
        if b.get("config_dir"):
            tag += f"  (config {tilde(str(b['config_dir']))})"
        print(f"{'└─' if blast else '├─'} {sid:8}  {shown(str(b.get('name') or ''))}{tag}")
        cwd = b.get("cwd", "")
        if cwd and cwd != common:
            # 13 spaces line the cwd up under the name, as for a pane.
            print(f"{'   ' if blast else '│  '}{'':10}{tilde(str(cwd))}")


saved = time.strftime("%Y-%m-%d %H:%M", time.localtime(os.path.getmtime(primary)))
blocks = [(load(primary), f"snapshot  saved {saved}")]
if show_all:
    for path in gens:
        ts = os.path.basename(path)[:-len(".json")].split(".")[-1]
        # A generation is written in place, so one whose write was cut short
        # is left truncated. It is listed as unreadable, and the rest still are.
        try:
            block = load(path)
        except (OSError, ValueError, AttributeError) as err:
            block = err
        blocks.append((block, f"generation {ts}"))

# A cwd shared by more than one pane becomes the default: stated once up top,
# omitted per pane. Every pane sharing one checkout is the normal case, and
# repeating it buries the pane that is somewhere else — which is the one that
# matters, because a pane in a worktree may not come back on restore. Counted
# across every block about to print, not just the newest: a moment when one
# pane is open would otherwise flip the whole listing back to repeating it.
cwds = [c for block, _ in blocks if isinstance(block, list) for c in all_cwds(block)]
common = ""
if cwds:
    top = max(set(cwds), key=cwds.count)
    if cwds.count(top) > 1:
        common = top

sessions, label = blocks[0]
print(headline(sessions, label))
if common:
    everywhere = cwds.count(common) == len(cwds)
    print(f"{'all panes in' if everywhere else 'cwd is'} {tilde(common)}"
          f"{'' if everywhere else ' unless shown'}")
print()
tree(sessions, common)

if not gens:
    sys.exit(0)

# Generations are the undo buffer for `save`, not part of the daily view: you
# reach for one only when the newest snapshot recorded something worse than
# what preceded it. So the default collapses them to a count.
if not show_all:
    it = "it" if len(gens) == 1 else "them"
    print(f"\n… and {plural(len(gens), 'generation')} (list --all to see {it})")
    sys.exit(0)

print(f"\n{plural(len(gens), 'generation')}, newest first — restore one with --at <ts>")
for block, label in blocks[1:]:
    print()
    if block is None:
        print(f"{label}  ·  written by a newer tmux-agent-panes — update to list or restore it")
        continue
    if isinstance(block, Exception):
        print(f"{label}  ·  unreadable ({shown(str(block))})")
        continue
    print(headline(block, label))
    tree(block, common)
