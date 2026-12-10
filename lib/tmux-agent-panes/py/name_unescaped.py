# Run by the bash function name_unescaped, as "$PY_BIN" -I <this file> <arguments>.
# The comment above that function says what it does.

import os, re, sys
name = os.fsencode(sys.argv[1])
named = {b"\\": b"\\", b"a": b"\a", b"b": b"\b", b"f": b"\f", b"n": b"\n",
         b"r": b"\r", b"s": b" ", b"t": b"\t", b"v": b"\v"}

def one(m):
    s = m.group(1)
    if s[:1] in (b"0", b"1", b"2", b"3", b"4", b"5", b"6", b"7"):
        n = int(s, 8)
        # A NUL can't be passed to tmux, so \0 is left as it is.
        return bytes([n]) if 0 < n < 256 else m.group(0)
    return named.get(s, m.group(0))

sys.stdout.buffer.write(re.sub(rb"\\([0-7]{1,3}|.)", one, name, flags=re.S) + b"x")
