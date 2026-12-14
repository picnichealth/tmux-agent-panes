# Run by the bash function claude_hook_sources, as "$PY_BIN" -I <this file> <arguments>.
# The comment above that function says what it does.

import json, os, re, sys

# What a SessionStart group runs: the command of each of its command hooks,
# and the args of one in exec form, which Claude Code's hooks page describes.
# A matcher, a status message or a prompt that names this tool runs nothing.
# The page also says `if` is evaluated only on tool events, and that on any
# other event a hook with `if` set doesn't run. So a hook with `if` counts
# only when conditional is true, which asks for those hooks alone.
def commands(group, conditional=False):
    hooks = group.get("hooks")
    for h in hooks if isinstance(hooks, list) else []:
        if not isinstance(h, dict) or h.get("type") != "command":
            continue
        if (h.get("if") is not None) != conditional:
            continue
        if isinstance(h.get("command"), str):
            yield h["command"]
        if isinstance(h.get("args"), list):
            yield from (a for a in h["args"] if isinstance(a, str))

def ours(key):
    return isinstance(key, str) and key.split("@", 1)[0] == "tmux-agent-panes"

# The session starts that happen inside a running session, in the same pane,
# that doctor checks a save hook's matcher for. Claude Code's hooks page names
# the source of each: /clear fires clear, compaction fires compact, /resume
# inside a session fires resume, as --resume does at launch, and /branch fires
# fork, as --fork-session does at launch. Its commands page says /branch
# switches the session into the new branch.
IN_PANE = ("clear", "compact", "resume", "fork")

# The starts of IN_PANE that a SessionStart matcher leaves out. Claude Code's
# hooks page gives the rules. No matcher, "" and "*" match every start. A
# matcher of only letters, digits, _, -, spaces, commas and | is a list of
# exact names. Any other matcher is a regular expression, matched anywhere in
# the name. One that Python can't compile is taken as matching, because
# doctor can't tell.
def left_out(m):
    if m is None or m in ("", "*") or not isinstance(m, str):
        return []
    if re.fullmatch(r"[A-Za-z0-9_\- ,|]*", m):
        names = {n.strip() for n in re.split(r"[|,]", m)}
        return [n for n in IN_PANE if n not in names]
    try:
        r = re.compile(m)
    except re.error:
        return []
    return [n for n in IN_PANE if not r.search(n)]

def listed(names):
    return names[0] if len(names) == 1 else ", ".join(names[:-1]) + " and " + names[-1]

installed, projects, args = sys.argv[1], sys.argv[2], sys.argv[3:]
files = args[:args.index("--managed")] if "--managed" in args else args
managed = args[len(files) + 1:]
here = {os.path.realpath(p) for p in projects.splitlines() if p}
seen = set()
saving = []  # each settings file with a save hook, its save hooks, and whether it is managed
disable_all = None  # disableAllHooks after precedence, and whether a managed file set it
managed_only = False
managed_enabled = []  # each managed file's enabledPlugins entry for this tool, reported below
for f, is_managed in [(f, False) for f in files] + [(f, True) for f in managed]:
    tag = "managed-" if is_managed else ""
    first = os.path.realpath(f) not in seen
    seen.add(os.path.realpath(f))
    if not os.path.isfile(f):
        continue
    try:
        d = json.load(open(f))
    except Exception:
        if first:
            print(f"unreadable\t{f}")
        continue
    if not isinstance(d, dict):
        continue
    hooks = d.get("hooks")
    groups = hooks.get("SessionStart") if isinstance(hooks, dict) else None
    ours_groups = [g for g in groups if isinstance(g, dict)
                   and any("tmux-agent-panes" in s for s in commands(g))] if isinstance(groups, list) else []
    if first and ours_groups:
        print(f"{tag}hook\t{f}")
        saving.append((f, ours_groups, is_managed))
    if first and isinstance(groups, list) and any(
            isinstance(g, dict) and any("tmux-agent-panes" in s for s in commands(g, True))
            for g in groups):
        print(f"conditional\t{f}")
    # Claude Code applies the value left after settings precedence, so a
    # later file's value is reported too, as for the plugin's setting below.
    if isinstance(d.get("disableAllHooks"), bool):
        print(f"{tag}disable\t{f}\t{str(d['disableAllHooks']).lower()}")
        disable_all = (d["disableAllHooks"], is_managed)
    # Claude Code's settings reference gives allowManagedHooksOnly a managed
    # scope. Its managed settings page merges the managed files in order, and
    # a later file's single value replaces an earlier one's, so the last file
    # that sets it decides.
    if is_managed and isinstance(d.get("allowManagedHooksOnly"), bool):
        print(f"managed-only\t{f}\t{str(d['allowManagedHooksOnly']).lower()}")
        managed_only = d["allowManagedHooksOnly"]
    plugins = d.get("enabledPlugins")
    if isinstance(plugins, dict):
        for k, v in plugins.items():
            if ours(k) and isinstance(v, bool):
                if is_managed:
                    managed_enabled.append((f, k, v))
                else:
                    print(f"enabled\t{f}\t{str(v).lower()}")
# Which save hooks run. Claude Code's settings reference says disableAllHooks
# in managed settings turns off every hook, managed ones included, and in any
# other file turns off every hook but the managed ones. allowManagedHooksOnly
# also leaves only the managed ones.
if disable_all and disable_all[0] and disable_all[1]:
    saving = []
elif (disable_all and disable_all[0]) or managed_only:
    saving = [s for s in saving if s[2]]
# A start is left out only when every save hook in every settings file leaves
# it out, so one hook on startup and another on clear, compact, resume and
# fork cover those starts between them, in one file or in two.
every = [g for _, saves, _ in saving for g in saves]
missed = [n for n in IN_PANE
          if every and all(n in left_out(g.get("matcher")) for g in every)]
for f, saves, _ in saving if missed else []:
    matchers = "', '".join(re.sub(r"[\x00-\x1f\x7f]", " ", str(g.get("matcher"))) for g in saves)
    print(f"narrow\t{f}\t{matchers}\t{listed(missed)}")
try:
    records = json.load(open(installed)).get("plugins") or {}
except Exception:
    records = {}
# The plugin can be installed more than once: for the user, and for each
# project, which the entry names by its projectPath. An install that applies
# here wins over one that doesn't.
found = []
for k, entries in records.items():
    if ours(k) and isinstance(entries, list):
        for e in entries:
            if not isinstance(e, dict):
                continue
            path = e.get("projectPath")
            applies = e.get("scope") == "user" or (
                isinstance(path, str) and os.path.realpath(path) in here)
            found.append((applies, k, e))
installed_id = None
if found:
    applies, installed_id, e = sorted(found, key=lambda x: not x[0])[0]
    print(f"installed\t{installed_id}\t{e.get('version') or ''}\t{e.get('scope') or ''}\t{'yes' if applies else 'no'}")
# Claude Code's settings reference says managed settings force a plugin on by
# its full plugin@marketplace id, and a plugin with the same name from another
# marketplace stays blocked. So with the plugin installed, a managed entry
# counts only for the installed id. With none installed, each one is reported,
# so doctor can say the plugin is enabled but not installed. They come after
# every other file's, which they override.
for mf, mk, mv in managed_enabled:
    if installed_id is None or mk == installed_id:
        print(f"managed-enabled\t{mf}\t{str(mv).lower()}")
