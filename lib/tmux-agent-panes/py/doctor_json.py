# Run by the bash function doctor_json, as "$PY_BIN" -I <this file> <arguments>.
# The comment above that function says what it does.

import json, os, sys

env = os.environ

def text(s):
    # A path that isn't UTF-8 reaches Python with its stray bytes as lone
    # surrogates, which a JSON reader may refuse. They become U+FFFD instead.
    return s.encode("utf-8", "surrogateescape").decode("utf-8", "replace")

def opt_int(name):
    v = env.get(name, "").strip()
    return int(v) if v.isdigit() else None

def flag(name):
    return env.get(name) == "1"

snap = json.loads(env.get("TAP_DOCTOR_SNAPSHOT") or "null") or {}
problems, warnings = [], []
args = sys.argv[1:]
for i in range(0, len(args) - 2, 3):
    kind, code, message = args[i:i + 3]
    if kind == "snapshot":
        for k, c, m in snap.get("findings", []):
            (problems if k == "problem" else warnings).append({"code": c, "message": text(m)})
        continue
    (problems if kind == "problem" else warnings).append({"code": code, "message": text(message)})

running = env.get("TAP_DOCTOR_TIMER_PID", "") != ""
server_running = flag("TAP_DOCTOR_SERVER_RUNNING")
claude_hooks = [s for s, on in (("plugin", flag("TAP_DOCTOR_HOOK_PLUGIN")),
                                ("settings", flag("TAP_DOCTOR_HOOK_SETTINGS"))) if on]
def opt_text(name):
    return text(env[name]) if env.get(name) else None

print(json.dumps({
    "schema": 1,
    "version": env["TAP_DOCTOR_VERSION"],
    "ok": not problems,
    "problems": problems,
    "warnings": warnings,
    "opted_out": flag("TAP_DOCTOR_OPTED_OUT"),
    "tmux": {"server_running": server_running},
    "timer": {
        "running": running,
        "count": opt_int("TAP_DOCTOR_TIMER_COUNT"),
        "reachable": {"yes": True, "no": False}.get(env.get("TAP_DOCTOR_TIMER_REACHABLE", "")),
        "pid": opt_int("TAP_DOCTOR_TIMER_PID"),
        "script": opt_text("TAP_DOCTOR_TIMER_SCRIPT"),
        "socket": opt_text("TAP_DOCTOR_TIMER_SOCKET"),
    },
    "hooks": {"claude": claude_hooks, "codex": flag("TAP_DOCTOR_HOOK_CODEX"),
              "grok": flag("TAP_DOCTOR_HOOK_GROK"), "antigravity": flag("TAP_DOCTOR_HOOK_ANTIGRAVITY")},
    # The snapshot check always runs with --json, so no result means it failed:
    # unknown, which is not the same as absent.
    "snapshot": snap.get("snapshot"),
    "live_sessions": snap.get("live_sessions") if server_running else None,
    # Null when doctor couldn't list the lock directories.
    "locks": {"leftover": opt_int("TAP_DOCTOR_LOCKS")},
}, allow_nan=False))
