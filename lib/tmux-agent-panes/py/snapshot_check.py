# Run by the bash function snapshot_check, which cmd_doctor defines, as "$PY_BIN" -I <this file> <arguments>.
# The comment above that function says what it does.

import glob, json, os, re, shlex, sys, time
snap_dir = sys.argv[1]
as_json = os.environ.get('TAP_DOCTOR_JSON') == '1'
have_dir = os.environ.get('TAP_SNAP_DIR_EXISTS') == '1'
opted_out = os.environ.get('TAP_OPTED_OUT') == '1'

# One finding: its line as plain doctor prints it, and the lines under it.
# With --json, a finding with a kind is collected instead, its message being
# those lines without the tag and the indent, and one with no kind, which only
# gives a count, is left to the fields below.
findings = []
def say(line, kind=None, code=None, more=()):
    if not as_json:
        print(line)
        for m in more:
            print(m)
    elif kind:
        findings.append([kind, code, "\n".join([line[8:]] + [m.strip() for m in more])])
gen_re = re.compile(r'\.\d{8}-\d{6}\.json$')

primaries, gens = [], 0
for f in sorted(glob.glob(os.path.join(snap_dir, '*.json')) if have_dir else []):
    if gen_re.search(f):
        gens += 1
    else:
        primaries.append(f)

# The snapshot nests sessions -> windows -> panes, so a flat `panes` read finds
# nothing. Only the state file is a snapshot. Any other file here is one that
# `restore` doesn't read, so it is reported rather than counted, and a stale
# file can't look like a working snapshot.
state_file = os.path.join(snap_dir, 'state.json')
legacy = [f for f in primaries if os.path.basename(f) != 'state.json']
primaries = [f for f in primaries if os.path.basename(f) == 'state.json']

saved_ids, unreadable, win_count, sess_count, pane_count = set(), [], 0, 0, 0
supported = int(os.environ['TAP_SNAPSHOT_VERSION'])
# The config directories restore accepts: the default one and each listed one,
# by the path as written and by its canonical path, as restore compares them.
config_dirs = [os.path.join(os.path.expanduser('~'), '.claude')]
config_dirs += [l for l in os.environ.get('TAP_CONFIG_DIRS', '').split('\n') if l]
config_dirs = set(config_dirs) | {os.path.realpath(c) for c in config_dirs}
unlisted = []
formats, newer = [], []
for f in primaries:
    try:
        d = json.load(open(f))
        v = d.get('version', 1)
        formats.append(v)
        # restore and list refuse this file, so a reboot now would leave nothing
        # to restore from until the tool is updated. The ids are still counted,
        # as well as they can be, so the missing-session check below stays useful.
        if not isinstance(v, int) or isinstance(v, bool) or v < 1 or v > supported:
            newer.append((f, v))
        for sess in d.get('sessions', []):
            sess_count += 1
            for win in sess.get('windows', []):
                win_count += 1
                for p in win.get('panes', []):
                    pane_count += 1
                    if p.get('session_id'):
                        saved_ids.add(p['session_id'])
                    cfg = p.get('config_dir')
                    if cfg and (p.get('tool') or 'claude') == 'claude':
                        cfg = str(cfg).rstrip('/')
                        # Only an absolute path can name a listed directory, as in restore.
                        if not cfg.startswith('/') or (
                                cfg not in config_dirs and os.path.realpath(cfg) not in config_dirs):
                            unlisted.append(cfg)
        # The background sessions save recorded, which no pane attached to.
        for b in d.get('background') or []:
            if isinstance(b, dict) and b.get('session_id'):
                saved_ids.add(b['session_id'])
    except Exception as err:
        unreadable.append((f, err))

# The timer prunes generations while this runs, so a file listed a moment ago
# can be gone by the time its size is read.
def size_of(f):
    try:
        return os.path.getsize(f)
    except OSError:
        return 0

if have_dir and not as_json:
    say(f"  --    {len(primaries)} snapshot(s), {gens} generation(s), "
        f"{sum(size_of(f) for f in glob.glob(os.path.join(snap_dir,'*.json')))//1024} KB total")
for f, err in unreadable:
    say(f"  WARN  unreadable snapshot {os.path.basename(f)}: {err}", 'problem', 'snapshot_unreadable')
if legacy:
    names = ", ".join(os.path.basename(f)[:-5] for f in sorted(legacy))
    say(f"  --    {len(legacy)} leftover per-window snapshot(s) from the old format: {names}",
        'warning', 'legacy_snapshots',
        # Each path quoted as a shell reads it back, so the command still
        # pastes as one word per file when the directory has a space in it.
        [f"          restore ignores these; remove them with: rm {' '.join(shlex.quote(f) for f in sorted(legacy))}"])
# Printed as a WARN, but not a problem: plain doctor has never counted it
# toward its exit status, and --json keeps that status.
if have_dir and not primaries:
    say("  WARN  no snapshot yet — run `save`, or the hook/timer is not firing", 'warning', 'snapshot_missing')

for f in primaries:
    age_h = (time.time() - os.path.getmtime(f)) / 3600
    fmt = f", format {formats[0]}" if formats else ""
    say(f"  --    snapshot: {sess_count} session(s), {win_count} window(s), "
        f"last saved {age_h:.1f}h ago{fmt}")
for f, v in newer:
    say(f"  WARN  the snapshot is in format {v}, written by a newer tmux-agent-panes; "
        f"this copy reads up to format {supported}", 'problem', 'snapshot_newer_format',
        ["        restore and list refuse it until you update tmux-agent-panes"])

# Live sessions, resolved and classified by the shell above.
def sessions(var):
    out = {}
    for line in os.environ.get(var, '').split('\n'):
        if not line:
            continue
        sid, _, name = line.partition('\t')
        out[sid] = name or '(unnamed)'
    return out

live, outside = sessions('TAP_LIVE_IN_TMUX'), sessions('TAP_LIVE_OUTSIDE')
# The live background sessions that no pane attaches to. save records them,
# so they are live sessions a snapshot is expected to hold.
paneless = []
for line in os.environ.get('TAP_PANELESS', '').split('\n'):
    if line:
        sid, name, command = (line.split('\t') + ['', ''])[:3]
        paneless.append((sid, name, command))
        live[sid] = name or '(unnamed)'
# A background session with a pane attached to it is in tmux through that pane.
outside = {k: v for k, v in outside.items() if k not in live}
missing = {k: v for k, v in live.items() if k not in saved_ids}
unidentified = int(os.environ.get('TAP_UNIDENTIFIED_CODEX', '0'))
unidentified_attach = int(os.environ.get('TAP_UNIDENTIFIED_ATTACH', '0'))
unknown_config = int(os.environ.get('TAP_UNKNOWN_CONFIG', '0'))
# One line for each pane of another kind that has no session id: the kind.
unidentified_other = [k for k in os.environ.get('TAP_UNIDENTIFIED_OTHER', '').split('\n') if k]
# With no snapshot directory, only --json gets here, and it reports the live
# sessions and nothing about their absence from a snapshot.
if not have_dir:
    missing, unidentified, unidentified_attach, unknown_config, unidentified_other = {}, 0, 0, 0, []

if paneless:
    # --json gives the command only. A name is free text, as below.
    say(f"  --    {len(paneless)} live Claude background session(s) have no pane — restore opens each "
        f"in a window of the tmux session 'background', or open one yourself:",
        'warning', 'background_session_no_pane',
        [f"          {command}" + ("" if as_json else
                                   f"  # {''.join(c if c.isprintable() else repr(c)[1:-1] for c in name)}")
         for _, name, command in paneless[:6]])
if outside:
    say(f"  --    {len(outside)} live Claude session(s) outside tmux — the hook skips "
        f"those on purpose, so a snapshot is not expected to hold them", 'warning', 'sessions_outside_tmux')
if not live and not unidentified and not unidentified_attach and not unknown_config and not unidentified_other:
    say("  --    no live agent sessions in a tmux pane")
elif live and not missing:
    say(f"  ok    all {len(live)} live session(s) appear in a snapshot")
elif missing:
    # --json gives only the id prefixes. A name is free text, and the JSON is
    # made to be collected by scripts.
    listed_missing = [f"          {sid[:8]}" + ("" if as_json else
                                              f"  {''.join(c if c.isprintable() else repr(c)[1:-1] for c in name)}")
                      for sid, name in list(missing.items())[:6]]
    on_other_server = set(os.environ.get('TAP_LIVE_ELSEWHERE', '').split('\n'))
    elsewhere = [sid for sid in missing if sid in on_other_server]
    if elsewhere:
        hint = (f"        {len(elsewhere)} of them run in another tmux server than this one — tmux-agent-panes "
                "saves one server, and a save of either server replaces the snapshot of the other")
    elif os.uname().sysname == "Darwin":
        # macOS doesn't let doctor read another process's environment, where
        # the TMUX variable names the server a session runs in.
        hint = ("        run `save` — or the hook and the timer are both not firing, or they run in "
                "another tmux server, which doctor can't tell on macOS")
    else:
        hint = "        run `save` — or the hook and the timer are both not firing"
    # The marker turns the hook and the timer off on purpose, so a session
    # missing from the snapshot is expected, and not a problem.
    if opted_out:
        say(f"  --    {len(missing)} of {len(live)} live session(s) are in no snapshot, as expected while the "
            f"opt-out marker (~/.claude/no-tmux-agent-panes) is present:",
            'warning', 'sessions_not_in_snapshot_opted_out', listed_missing)
    else:
        say(f"  WARN  {len(missing)} of {len(live)} live session(s) are in NO snapshot:",
            'problem', 'sessions_not_in_snapshot', listed_missing + [hint])
if unidentified:
    say(f"  WARN  {unidentified} live Codex pane(s) have no session id, so a restore would open a fresh codex there",
        'problem', 'codex_pane_unidentified',
        ["        a later save finds a session Codex hasn't named yet, and `save` warns about each pane"])
if unidentified_attach:
    say(f"  WARN  {unidentified_attach} live Claude pane(s) attached to a background session have no session id, "
        f"so a restore would search for them by pane title", 'problem', 'attach_pane_unidentified',
        ["        the background session each one attached to is no longer running, and `save` warns about each pane"])
if unknown_config:
    say(f"  WARN  {unknown_config} live Claude pane(s) are on a config directory that can't be told, "
        f"so a save records them with no session id", 'problem', 'claude_pane_unknown_config',
        ["        no registry that save searches holds their entry: a claude that started a moment ago, "
         "a pane on a config directory that isn't listed, or a registry that moved"])

# The code names the kind, as <kind>_pane_unidentified, for each kind in
# AGENT_KINDS that reaches here: every kind but claude and codex.
for kind in sorted(set(unidentified_other)):
    say(f"  WARN  {unidentified_other.count(kind)} live {kind} pane(s) have no session id, "
        f"so a restore would open a fresh one there", 'problem', f"{kind}_pane_unidentified")
if unlisted:
    say(f"  WARN  {len(unlisted)} saved pane(s) are on a config directory that is no longer listed, so restore skips them:",
        'problem', 'snapshot_unlisted_config_dir',
        [f"          {''.join(c if c.isprintable() else repr(c)[1:-1] for c in cfg)}" for cfg in sorted(set(unlisted))])

if as_json:
    state = primaries[0] if primaries else None
    readable = state is not None and not unreadable
    # A format is a whole number. JSON has no NaN or Infinity, which a
    # snapshot's "version" can hold for Python's reader, and true isn't one.
    fmt = formats[0] if readable and formats else None
    if not isinstance(fmt, int) or isinstance(fmt, bool):
        fmt = None
    # A snapshot that couldn't be read gives no counts, rather than the counts
    # of the part read before the error.
    print(json.dumps({
        "findings": findings,
        "snapshot": {
            "exists": state is not None,
            "format": fmt,
            "age_seconds": int(time.time() - os.path.getmtime(state)) if state else None,
            "generations": gens,
            "sessions": sess_count if not unreadable else None,
            "windows": win_count if not unreadable else None,
            "panes": pane_count if not unreadable else None,
        },
        "live_sessions": {
            "total": len(live),
            "missing_from_snapshot": len(missing) if have_dir else None,
        },
    }, allow_nan=False))

# An unreadable snapshot counts too. It is printed as a WARN above, and without
# this the run could report "no problems found" directly below that line.
sys.exit(3 if ((missing and not opted_out) or unreadable or newer or unidentified
               or unidentified_attach or unknown_config or unidentified_other or unlisted) else 0)
