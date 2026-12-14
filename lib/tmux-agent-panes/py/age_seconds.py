# Run by the bash function age_seconds, as "$PY_BIN" -I <this file> <arguments>.
# The comment above that function says what it does.

import os, sys, time
try:
    print(int(time.time() - os.stat(sys.argv[1]).st_mtime))
except OSError:
    pass
