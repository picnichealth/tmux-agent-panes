# Run by the bash function timer_count, as "$PY_BIN" -I <this file> <arguments>.
# The comment above that function says what it does.

import os, sys
me = str(os.getuid())
timers = {}
for line in sys.stdin.buffer.read().decode("utf-8", "replace").split("\n"):
    parts = line.split(None, 3)
    if len(parts) != 4:
        continue
    uid, pid, ppid, cmd = parts
    if uid != me:
        continue
    if not (cmd.startswith("bash ") and cmd.endswith(" _run")):
        continue
    script = cmd[len("bash "):-len(" _run")]
    if script == "tmux-agent-panes-daemon" or script.endswith("/tmux-agent-panes-daemon"):
        timers[pid] = ppid
print(sum(1 for ppid in timers.values() if ppid not in timers))
