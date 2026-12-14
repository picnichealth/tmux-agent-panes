#!/usr/bin/env bats
# The tool's command line itself, apart from what any subcommand does.

load helpers

setup() { isolate; }
teardown() { cleanup; }

# The release workflow compares this output with the tag, so its shape is part
# of the release process.
@test "--version prints the tool's name and a semantic version" {
  run tap --version
  [ "$status" -eq 0 ]
  semver='^tmux-agent-panes [0-9]+\.[0-9]+\.[0-9]+(-[0-9A-Za-z.]+)?$'
  [[ "$output" =~ $semver ]]
}

@test "--help after a subcommand prints usage and doesn't run the subcommand" {
  run tap save --help
  [ "$status" -eq 0 ]
  assert_contains "$output" "snapshot the whole tmux state"
  [ ! -e "$HOME/.claude/tmux-snapshots/state.json" ]
}

@test "the timer prints usage for --help anywhere, and doesn't start" {
  for args in "--help" "-h" "start --help" "restart -h"; do
    # shellcheck disable=SC2086
    run "$DAEMON" $args
    [ "$status" -eq 0 ]
    assert_contains "$output" "start|stop|status|restart"
  done
  [ ! -e "$HOME/.local/state/tmux-agent-panes/daemon.pid" ]
}

@test "the timer still rejects an unknown subcommand" {
  run "$DAEMON" nonsense
  [ "$status" -eq 2 ]
  assert_contains "$output" "start|stop|status|restart"
}

@test "test/manual-check and test/run-in-docker print usage for --help" {
  run "$REPO/test/manual-check" --help
  [ "$status" -eq 0 ]
  assert_contains "$output" "Save and restore a window of real"
  run "$REPO/test/run-in-docker" --help
  [ "$status" -eq 0 ]
  assert_contains "$output" "Run the test suite inside a Linux container"
}

@test "--help prints the usage, not the design notes" {
  run tap --help
  [ "$status" -eq 0 ]
  assert_contains "$output" "tmux-agent-panes restore [opts]"
  assert_contains "$output" "--continue-busy"
  refute_contains "$output" "PORTABILITY"
  # The usage, the options, and the codes doctor --json reports, which grow
  # with the agent kinds.
  [ "${#lines[@]}" -lt 40 ]
}

# A json.py that records each run in HOME, then hands back the real module, so
# the tool works the same whether or not it ran. A cloned repository can hold
# one at its top level.
plant_json_py() {
  mkdir -p "$1"
  cat > "$1/json.py" <<'PY'
import os, sys
open(os.path.join(os.environ["HOME"], "json-py-ran." + str(os.getpid())), "w").write("ran\n")
from importlib import import_module
sys.path = [p for p in sys.path if p not in ("", os.getcwd())]
del sys.modules["json"]
real = import_module("json")
sys.modules["json"] = real
globals().update(real.__dict__)
PY
}
json_py_runs() { find "$HOME" -maxdepth 1 -name 'json-py-ran.*' | wc -l | tr -d ' '; }

@test "a json.py in the directory the tool runs in isn't imported" {
  start_server
  a="$(new_uuid)"; write_transcript "$a" "$HOME"
  claude_window one "$a"
  plant_json_py "$BATS_TEST_TMPDIR/cloned"
  # Only the tool's own Python runs from here on. The panes run in HOME.
  cd "$BATS_TEST_TMPDIR/cloned"
  run tap save
  [ "$status" -eq 0 ]
  run tap list
  [ "$status" -eq 0 ]
  run tap doctor
  tx kill-server
  run tap restore
  [ "$status" -eq 0 ]
  [ "$(json_py_runs)" -eq 0 ]
}

# Prints each line of shell scripts $@ that runs Python without -I right after
# the interpreter, as file:line: text, and exits 1 when there is one.
#
# Every python3, $PY_BIN or ${PY_BIN} that starts a shell word is a call,
# whatever comes before it on the line, and whether it is quoted as a word of
# its own or not. The scripts are read as the shell reads them, keeping track
# of quotes and command substitutions across lines. Only these aren't calls:
# the word after `command -v`, an operand of `[`, `[[` or `test`, a value
# inside a word such as PY_BIN="python3", text inside a longer quoted string,
# such as a message, a comment, and the lines of a heredoc, which hold the
# Python itself.
#
# A file that ends inside a quote, a substitution or a heredoc means the check
# lost track of the quoting somewhere, and may have skipped the calls after
# that point. It prints file: and what was left open, and exits 2.
python_calls_without_isolation() {
  python3 - "$@" <<'PY'
import re, sys

TOKEN = re.compile(r"(?:python3|\$PY_BIN|\$\{PY_BIN\})(?![\w}])")
QUOTED_TOKEN = re.compile(r'"(?:python3|\$PY_BIN|\$\{PY_BIN\})"(?=[\s;|&)]|$)')
LEADING = {"{", "!", "if", "then", "do", "else", "elif", "while", "until", "time"}

def not_a_call(words):
    if len(words) >= 2 and words[-2] == "command" and words[-1] in ("-v", "-V"):
        return True
    rest = list(words)
    while rest and rest[0] in LEADING:
        rest.pop(0)
    return bool(rest) and rest[0] in ("[", "[[", "test")

bad = lost = 0
for path in sys.argv[1:]:
    stack = []        # "sq", "dq", "ansi", or ("(", the words and word outside it)
    words, word = [], None
    heredoc = pending = None
    for n, line in enumerate(open(path, errors="replace").read().split("\n"), 1):
        if heredoc is not None:
            if line.strip() == heredoc:
                heredoc = None
            continue
        i = 0
        while i < len(line):
            top = stack[-1] if stack else None
            c = line[i]
            if top == "sq":
                if c == "'":
                    stack.pop()
                word = (word or "") + c
                i += 1
                continue
            # A $'...' string, where a backslash escapes the character after
            # it, a quote included.
            if top == "ansi":
                if c == "\\":
                    word = (word or "") + line[i:i + 2]
                    i += 2
                    continue
                if c == "'":
                    stack.pop()
                word = (word or "") + c
                i += 1
                continue
            if top == "dq":
                if c == "\\":
                    word = (word or "") + line[i:i + 2]
                    i += 2
                elif c == '"':
                    stack.pop()
                    word = (word or "") + c
                    i += 1
                elif line.startswith("$(", i):
                    stack.append(("(", words, word))
                    words, word = [], None
                    i += 2
                else:
                    word = (word or "") + c
                    i += 1
                continue
            # Outside quotes, at the top level or inside $( ) or ( ).
            if c in " \t":
                if word is not None:
                    words.append(word)
                word = None
                i += 1
            elif line.startswith("<<<", i):
                word = (word or "") + "<<<"
                i += 3
            elif line.startswith("<<", i):
                m = re.match(r"<<-?\s*['\"]?(\w+)['\"]?", line[i:])
                if m:
                    pending = m.group(1)
                    i += len(m.group(0))
                else:
                    i += 2
            elif line.startswith("$(", i):
                stack.append(("(", words, word))
                words, word = [], None
                i += 2
            elif c in ";|&`":
                if word is not None:
                    words.append(word)
                words, word = [], None
                i += 1
            elif c == "(" and word is None:
                stack.append(("(", words, word))
                words, word = [], None
                i += 1
            elif c == ")" and isinstance(top, tuple):
                _, words, word = stack.pop()
                word = (word or "") + "$(...)"
                i += 1
            elif c == "#" and word is None:
                break
            elif c == "\\":
                word = (word or "") + line[i:i + 2]
                i += 2
            elif word is None and (TOKEN.match(line, i) or QUOTED_TOKEN.match(line, i)):
                m = QUOTED_TOKEN.match(line, i) or TOKEN.match(line, i)
                if not not_a_call(words) and not re.match(r"\s+-I(\s|$)", line[m.end():]):
                    print(f"{path}:{n}: {line.strip()}")
                    bad += 1
                word = m.group(0)
                i = m.end()
            elif line.startswith("$'", i):
                stack.append("ansi")
                word = (word or "") + "$'"
                i += 2
            elif c == "'":
                stack.append("sq")
                word = (word or "") + c
                i += 1
            elif c == '"':
                stack.append("dq")
                word = (word or "") + c
                i += 1
            else:
                word = (word or "") + c
                i += 1
        # A line ends a command, unless it continues on the next one or a
        # quote or a substitution is still open.
        if not stack or isinstance(stack[-1], tuple):
            if word is not None:
                words.append(word)
            word = None
            if not line.endswith("\\"):
                words = []
        if pending is not None:
            heredoc, pending = pending, None
    names = {"sq": "a '...' string", "dq": 'a "..." string', "ansi": "a $'...' string"}
    left = [names.get(s, "a ( ) or $( )") if isinstance(s, str) else "a ( ) or $( )" for s in stack]
    if heredoc is not None:
        left.append(f"a heredoc ended by {heredoc}")
    if left:
        print(f"{path}: ends inside {', '.join(left)}, so the check lost track of the quoting")
        lost += 1
sys.exit(2 if lost else 1 if bad else 0)
PY
}

# A copy of file $1 at $2, with the first $3 in it replaced by $4.
copy_with() {
  python3 - "$@" <<'PY'
import sys
src, dst, old, new = sys.argv[1:5]
text = open(src).read()
assert old in text, f"{old!r} isn't in {src}"
open(dst, "w").write(text.replace(old, new, 1))
PY
}

# A static check, because the timer's own Python imports only modules that
# load before the current directory is searched, so no planted file shows that
# a call there lacks -I.
@test "every Python call in the scripts runs in isolated mode" {
  run python_calls_without_isolation "$TOOL" "$TOOL_LIB"/*.sh "$DAEMON" "$REPO/scripts/session-start"
  [ "$status" -eq 0 ]
  [ -z "$output" ]
}

# Each form a call can take, in a copy of a script with one call's -I removed,
# so that the check above can't pass by missing a form.
@test "the isolated-mode check finds a Python call without -I in every form" {
  local copy="$BATS_TEST_TMPDIR/copy" file old new
  while IFS='|' read -r file old new; do
    copy_with "$file" "$copy" "$old" "$new"
    run python_calls_without_isolation "$copy"
    [ "$status" -eq 1 ]
    assert_contains "$output" "$new"
    [ "${#lines[@]}" -eq 1 ]
  done <<EOF
$TOOL_LIB/save.sh|"\$PY_BIN" -I "\$PY_DIR/cmd_save.py" "|"\$PY_BIN" - "
$TOOL_LIB/save.sh|"\$PY_BIN" -I "\$PY_DIR/cmd_save.py" "|"\$PY_BIN" "\$PY_DIR/cmd_save.py" "
$TOOL_LIB/sessions.sh|"\$PY_BIN" -I -c|"\${PY_BIN}" -c
$TOOL_LIB/sessions.sh|"\$PY_BIN" -I -c|\$PY_BIN -c
$TOOL_LIB/common.sh|python3 -I -c 'import sys; print(sys.executable)'|python3 -c 'import sys; print(sys.executable)'
$DAEMON|python3 -I -c 'import os, sys, time|python3 <<<'import os, sys, time
$DAEMON|python3 -I -c 'import os, sys, time|env -u TMUX LC_ALL=C python3 -c 'import os, sys, time
$DAEMON|python3 -I -c 'import os, sys, time|xargs python3 -c 'import os, sys, time
$TOOL_LIB/sessions.sh|"\$PY_BIN" -I -c|"\$TIMEOUT_BIN" 10 "\$PY_BIN" -c
$REPO/scripts/session-start|cd "\$HOME" 2>/dev/null|python3 "\$HOME/start.py" && cd "\$HOME" 2>/dev/null
EOF
}

# In a $'...' string a backslash escapes a quote, so a check that read it as a
# '...' string would take the rest of the line for quoted text, and could lose
# track of the quoting for the rest of the file. A check that loses track for
# any reason has to say so.
@test "the isolated-mode check reads \$'...' strings, and fails on a file that ends inside a quote" {
  local copy="$BATS_TEST_TMPDIR/copy" tail
  copy_with "$TOOL_LIB/common.sh" "$copy" "python3 -I -c 'import sys" "printf '%s' \$'it\\'s'; python3 -c 'import sys"
  run python_calls_without_isolation "$copy"
  [ "$status" -eq 1 ]
  assert_contains "$output" "printf '%s' \$'it\\'s'; python3 -c"
  [ "${#lines[@]}" -eq 1 ]

  for tail in "echo 'open" 'echo "open' "echo \$'open\\'" 'x=$(echo' 'cat <<END'; do
    cp "$DAEMON" "$copy"
    printf '%s\n' "$tail" >> "$copy"
    run python_calls_without_isolation "$copy"
    [ "$status" -eq 2 ]
    assert_contains "$output" "$copy: ends inside"
  done
}

# A Python file runs only when its bash function does, so one that doesn't
# compile would fail only then. The compiled copy goes to the test's own
# directory, so nothing is written beside the files.
@test "every Python file under lib/ compiles" {
  local f n=0
  for f in "$TOOL_LIB"/py/*.py; do
    python3 -I -X pycache_prefix="$BATS_TEST_TMPDIR/pycache" -m py_compile "$f" || return 1
    n=$((n + 1))
  done
  [ "$n" -gt 0 ]
  [ -z "$(find "$TOOL_LIB" -name __pycache__)" ]
}

# People link the command onto PATH, so it finds lib/ through a link, relative
# or absolute, and through a chain of them.
@test "the command finds its lib directory through a symlink" {
  mkdir -p "$BATS_TEST_TMPDIR/links/a" "$BATS_TEST_TMPDIR/links/b"
  ln -s "$TOOL" "$BATS_TEST_TMPDIR/links/a/tap"
  ln -s ../a/tap "$BATS_TEST_TMPDIR/links/b/tap"
  run "$BATS_TEST_TMPDIR/links/b/tap" --version
  [ "$status" -eq 0 ]
  [ "$output" = "tmux-agent-panes $(sed -n 's/^VERSION="\(.*\)"$/\1/p' "$TOOL")" ]
}

@test "a copy of the command without lib/ says what is missing" {
  mkdir -p "$BATS_TEST_TMPDIR/copy/bin"
  cp "$TOOL" "$BATS_TEST_TMPDIR/copy/bin/"
  run "$BATS_TEST_TMPDIR/copy/bin/tmux-agent-panes" --version
  [ "$status" -eq 1 ]
  assert_contains "$output" "can't find lib/tmux-agent-panes"
}

# REVIEWER.md asks for the two to match, and nothing else compares them.
@test "CONTRIBUTING.md's shellcheck command is the one the workflow runs" {
  # The workflow also runs `shellcheck --version`, which is left out. grep -F
  # takes each line of its pattern as a pattern of its own, so a second line
  # would let either one match.
  workflow="$(sed -n 's/^ *run: \(shellcheck .*\)$/\1/p' "$REPO/.github/workflows/shellcheck.yml" |
    grep -v -- ' --version$')"
  [ -n "$workflow" ]
  [ "$(printf '%s\n' "$workflow" | wc -l | tr -d ' ')" -eq 1 ]
  grep -qF -- "\`$workflow\`" "$REPO/CONTRIBUTING.md"
}

# bats checks a failing command only where set -e stops at it. Under bash 3.2,
# which one of CI's macOS jobs uses, a failing [[ ]] doesn't stop it, and under
# any bash a command with ! in front doesn't. Either is checked only as a
# test's last line.
@test "no test asserts with [[ ]] or a leading ! before its last line" {
  run python3 - "$REPO"/test/*.bats <<'PY'
import sys
for path in sys.argv[1:]:
    lines = open(path).read().split("\n")
    for i, line in enumerate(lines):
        s = line.strip()
        if (s.startswith("[[ ") or s.startswith("! ")) and "||" not in s:
            following = next((l.strip() for l in lines[i + 1:] if l.strip()), "")
            if following != "}":
                print(f"{path}:{i + 1}: {s}")
PY
  [ "$status" -eq 0 ]
  [ -z "$output" ]
}
