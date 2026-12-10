# Run by the bash function grok_managed_only_file, as "$PY_BIN" -I <this file> <arguments>.
# The comment above that function says what it does.

import json, re, sys
KEYS = ("allow_managed_hooks_only", "allowManagedHooksOnly")

def toml_sets(path):
    try:
        lines = open(path, errors="replace").read().split("\n")
    except OSError:
        return False
    for line in lines:
        line = line.strip()
        if line.startswith("["):
            return False
        m = re.fullmatch(r"""["']?([A-Za-z_]+)["']?\s*=\s*(.*)""", line)
        if not m or m.group(1) not in KEYS:
            continue
        value = re.fullmatch(r"(true|false)\s*(#.*)?", m.group(2))
        if not value or value.group(1) == "true":
            return True
    return False

def json_sets(path):
    try:
        d = json.load(open(path))
    except Exception:
        return False
    return isinstance(d, dict) and any(k in d and d[k] is not False for k in KEYS)

for path in sys.argv[1:]:
    if (json_sets if path.endswith(".json") else toml_sets)(path):
        print(path)
        break
