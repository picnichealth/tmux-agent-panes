# Run by the bash function write_generation, as "$PY_BIN" -I <this file> <arguments>.
# The comment above that function says what it does.

import datetime, errno, os, sys
src, snapdir, name = sys.argv[1:4]
ts = datetime.datetime.now(datetime.timezone.utc)
data = open(src).read()
for _ in range(120):
    path = os.path.join(snapdir, f"{name}.{ts.strftime('%Y%m%d-%H%M%S')}.json")
    try:
        fd = os.open(path, os.O_CREAT | os.O_EXCL | os.O_WRONLY, 0o600)
    except OSError as err:
        if err.errno != errno.EEXIST:
            raise
        ts += datetime.timedelta(seconds=1)
        continue
    with os.fdopen(fd, "w") as f:
        f.write(data)
    print(path)
    sys.exit(0)
sys.exit(1)
