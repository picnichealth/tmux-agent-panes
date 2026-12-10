# Run by the bash function title_for_resume, as "$PY_BIN" -I <this file> <arguments>.
# The comment above that function says what it does.

import re, sys
t = re.sub(r"^(\[[^\]]*\]\s*)+", "", sys.argv[1])
print(re.sub(r"^[\u2733\u2800-\u28ff]\s*", "", t).strip())
