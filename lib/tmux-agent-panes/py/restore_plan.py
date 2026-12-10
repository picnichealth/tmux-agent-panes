# Run by the bash function restore_plan, as "$PY_BIN" -I <this file> <arguments>.
# The comment above that function says what it does.

import json, os, re, shlex, sys
# Only the ids are used. live_agent_panes also reports the window each live
# session sits in, but a window's missing panes are deliberately not rejoined to
# the window holding its survivors, so the window is discarded here — see "A
# partly-live window gets its missing panes in a new window" in README.md.
live = set()
for line in os.environ.get("TAP_LIVE_PANES", "").split("\n"):
    sid, _, _win = line.partition("\t")
    if sid:
        live.add(sid)
only = os.environ.get("TAP_ONLY_SESSION", "")
d = json.load(open(sys.argv[1]))

listed = [l for l in os.environ.get("TAP_CONFIG_DIRS", "").split("\n") if l]
kinds = os.environ.get("TAP_AGENT_KINDS", "").split()
default_dir = os.path.join(os.path.expanduser("~"), ".claude")


def shown(s):
    """s with each character that can't be printed written as a visible escape."""
    return "".join(c if c.isprintable() else repr(c)[1:-1] for c in s)


def clean(field):
    """field as a string, with a space for each character that ends a line or
    a record, as save's clean() writes it. The shell splits this output into
    windows at each newline, into fields at each \x1e and \x1f, so such a
    character in an edited snapshot would add a window or a pane of its own,
    which no check for running sessions saw."""
    return re.sub("[\x00-\x1f\x7f\x85\u2028\u2029]", " ", str(field))


def config_index(p):
    """Where a pane's config directory is in the list, as a string: "" for the
    default directory, and None for a directory the list doesn't name. Compared
    by canonical path too, as save compares a process's directory."""
    cfg = p.get("config_dir")
    if not cfg or (p.get("tool") or "claude") != "claude":
        return ""
    if not isinstance(cfg, str) or not cfg.startswith("/"):
        return None
    cfg = cfg.rstrip("/")
    real = os.path.realpath(cfg)
    if cfg == default_dir or real == os.path.realpath(default_dir):
        return ""
    for i, l in enumerate(listed):
        if cfg == l or real == os.path.realpath(l):
            return str(i)
    return None


def by_hand(p):
    """The line that starts an unlisted pane's session by hand."""
    cfg = p.get("config_dir")
    line = f"env CLAUDE_CONFIG_DIR={shlex.quote(cfg)} claude" if isinstance(cfg, str) else "claude"
    sid = p.get("session_id") or ""
    if isinstance(sid, str) and re.fullmatch(r"[0-9a-fA-F]{8}(-[0-9a-fA-F]{4}){3}-[0-9a-fA-F]{12}", sid):
        line += f" --resume {sid}"
    cwd = p.get("cwd")
    return f"cd {shlex.quote(cwd)} && {line}" if isinstance(cwd, str) and cwd else line


def described(p, background=False):
    """A pane that is running, as restore names it: its agent, its name or else
    its title, and its session id, each with its unprintable characters
    escaped, so the description is one line. A saved background session is
    named as one."""
    label = p.get("name") or p.get("title") or ""
    named = f" '{shown(str(label))}'" if label else ""
    kind = " background" if background else ""
    return f"{shown(str(p.get('tool') or 'claude'))}{kind} session{named} ({shown(str(p.get('session_id')))})"


# First line is four counts: the panes skipped as already-live, the panes
# skipped because their config directory is no longer listed, the panes
# skipped because their tool is no kind this copy knows, and the windows for
# background sessions, which come last. One line follows for each pane
# skipped as already-live, describing it. The rest are the windows to build.
# Emitting all of it on stdout rather than stderr keeps the whole result in
# one command substitution.
lines = []
running = []
skipped = 0
unlisted = 0
unknown = 0
for sess in d.get("sessions", []):
    if only and sess.get("name") != only:
        continue
    for win in sess.get("windows", []):
        keep = []
        for p in win.get("panes", []):
            sid = p.get("session_id") or ""
            # A pane with no id cannot be matched, so it is always rebuilt: it
            # resumes into the picker, which is visible, where dropping it would
            # silently lose a pane.
            if sid and sid in live:
                skipped += 1
                running.append(described(p))
                continue
            # Starting such a pane as another agent would open the wrong
            # conversation, or none. A pane with no recorded tool is a Claude
            # one, as the rows below say.
            tool = p.get("tool") or "claude"
            if tool not in kinds:
                unknown += 1
                label = p.get("name") or p.get("title") or ""
                print(f"  skip: pane '{shown(str(label))}' was saved as a '{shown(str(tool))}' pane, "
                      "an agent this copy of tmux-agent-panes doesn't know — update it to restore the pane",
                      file=sys.stderr)
                continue
            # A saved directory is used only while the list names it, so an
            # edited snapshot can't put a pane on a directory the user didn't
            # choose. The pane is reported, and not started.
            idx = config_index(p)
            if idx is None:
                unlisted += 1
                label = p.get("name") or p.get("title") or ""
                print(f"  skip: pane '{shown(str(label))}' was saved on config directory "
                      f"{shown(str(p.get('config_dir')))}, which {shown(os.environ.get('TAP_CONFIG_DIRS_FILE', 'the list'))} "
                      f"doesn't name — start it yourself: {shown(by_hand(p))}", file=sys.stderr)
                continue
            p["_config_index"] = idx
            keep.append(p)
        if not keep:
            continue
        # \x1f-joined, not tab: bash `read` collapses empty tab-delimited
        # fields, which would shift cwd into the session-id slot.
        # A pane with no recorded tool is a claude one: every snapshot written
        # before codex panes existed is Claude-only.
        rows = ["\x1f".join([clean(p.get(k) or "")
                             for k in ("session_id", "name", "cwd", "repo", "title")]
                            + [clean(p.get("tool") or "claude"), clean(p.get("status") or ""),
                               p["_config_index"]]) for p in keep]
        lines.append("\x1e".join([clean(sess["name"]), clean(win.get("index", "")),
                                  clean(win.get("name", "")), clean(win.get("layout", "")),
                                  str(len(win.get("panes", []))), *rows]))

# Each Claude background session that no pane attached to when it was saved,
# such as a /fork whose pane never opened, gets a window of its own in the
# tmux session named "background". The window is named after the session. Its
# one pane is planned as a Claude pane, so agent_claude_plan_launch attaches
# to the session while it runs in the background, and resumes it otherwise.
# The rules on sessions that are already running apply to it as to a pane.
# --session restores these only when it names "background".
background = d.get("background") if not only or only == "background" else None
bg_windows = 0
for b in background if isinstance(background, list) else []:
    if not isinstance(b, dict):
        continue
    sid = b.get("session_id") or ""
    p = {"session_id": sid, "name": b.get("name"), "cwd": b.get("cwd"),
         "title": b.get("name") or "", "tool": "claude", "config_dir": b.get("config_dir")}
    if sid and sid in live:
        skipped += 1
        running.append(described(p, background=True))
        continue
    idx = config_index(p)
    if idx is None:
        unlisted += 1
        print(f"  skip: background session '{shown(str(p['title']))}' was saved on config directory "
              f"{shown(str(p.get('config_dir')))}, which {shown(os.environ.get('TAP_CONFIG_DIRS_FILE', 'the list'))} "
              f"doesn't name — start it yourself: {shown(by_hand(p))}", file=sys.stderr)
        continue
    wname = b.get("name") or b.get("job_id") or str(sid)[:8]
    row = "\x1f".join([clean(p.get(k) or "") for k in ("session_id", "name", "cwd")]
                      + ["", clean(p["title"]), "claude", "", idx])
    lines.append("\x1e".join(["background", "", clean(wname), "", "1", row]))
    bg_windows += 1

print(skipped, unlisted, unknown, bg_windows)
for ln in running + lines:
    print(ln)

