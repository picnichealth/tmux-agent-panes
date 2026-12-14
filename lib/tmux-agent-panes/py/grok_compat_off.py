# Run by the bash function grok_compat_off, as "$PY_BIN" -I <this file> <arguments>.
# The comment above that function says what it does.

import os, re, sys
which, *paths = sys.argv[1:]
value = os.environ.get(f"GROK_{which.upper()}_HOOKS_ENABLED", "").strip().lower()
if value in ("0", "false", "no", "off", "disabled"):
    sys.exit(0)
if value in ("1", "true", "yes", "on", "enabled"):
    sys.exit(1)
# The files come in the order they win, so the first that sets the switch
# decides.
for path in paths:
    try:
        lines = open(path, errors="replace").read().split("\n")
    except OSError:
        continue
    table = ""
    for line in lines:
        line = line.strip()
        # A [[...]] header starts an array of tables, and its keys are its own.
        header = re.fullmatch(r"\[\[?([^\[\]]*)\]\]?(\s*#.*)?", line)
        if header:
            table = re.sub(r"[\s\"']", "", header.group(1))
            continue
        m = re.fullmatch(r"([A-Za-z0-9_.\"' -]+?)\s*=\s*(true|false)(\s*#.*)?", line)
        if m:
            key = re.sub(r"[\s\"']", "", m.group(1))
            if (table + "." + key if table else key) == f"compat.{which}.hooks":
                sys.exit(0 if m.group(2) == "false" else 1)
sys.exit(1)
