# Run by the bash function agent_grok_has_activity, as "$PY_BIN" -I <this file> <arguments>.
# The comment above that function says what it does.

import json, sys
try:
    turn = json.load(open(sys.argv[1])).get("next_trace_turn")
except Exception:
    turn = None
sys.exit(0 if isinstance(turn, int) and not isinstance(turn, bool) and turn > 0 else 1)
