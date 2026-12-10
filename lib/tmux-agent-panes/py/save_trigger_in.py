# Run by the bash function save_trigger_in, as "$PY_BIN" -I <this file> <arguments>.
# The comment above that function says what it does.

import json, os, re, sys
how, files = sys.argv[1], sys.argv[2:]

def handlers(entries):
    """The hooks in a list of SessionStart entries. In Claude Code's shape,
    which Codex reads, they are in each entry's hooks list. In
    Antigravity's, the entries are the hooks."""
    for e in entries if isinstance(entries, list) else []:
        if isinstance(e, dict) and isinstance(e.get("hooks"), list):
            yield from (h for h in e["hooks"] if isinstance(h, dict))
        elif isinstance(e, dict):
            yield e

def json_entries(path):
    """The commands of file path's SessionStart hooks."""
    try:
        d = json.load(open(path))
    except Exception:
        return []
    if not isinstance(d, dict):
        return []
    if how == "agy-json":
        lists = [v.get("SessionStart") for v in d.values()
                 if isinstance(v, dict) and v.get("enabled") is not False]
    else:
        hooks = d.get("hooks")
        lists = [hooks.get("SessionStart")] if isinstance(hooks, dict) else []
    return [h["command"] for l in lists for h in handlers(l) if isinstance(h.get("command"), str)]

COMMAND_KEY = re.compile(r"""(?:command|"command"|'command')\s*=\s*""")
STRING = re.compile(r'"((?:[^"\\]|\\.)*)"|\'([^\']*)\'')

def toml_entries(path):
    """The command values in file path's [hooks.SessionStart…] tables. A
    command is a key at the start of a line, or after the { or , of an
    inline table, and its value is a TOML string: "…" or '…', or one of
    those tripled, which can span lines. Each line is read past its strings,
    so a # or a key inside one, and a comment after one, aren't read as
    TOML."""
    found, table, i = [], "", 0
    try:
        lines = open(path, errors="replace").read().split("\n")
    except OSError:
        return []
    while i < len(lines):
        line = lines[i].strip()
        i += 1
        header = re.fullmatch(r"\[\[?([^\]]*)\]\]?(\s*#.*)?", line)
        if header:
            table = re.sub(r"[\s\"']", "", header.group(1))
            continue
        ours = table == "hooks.SessionStart" or table.startswith("hooks.SessionStart.")
        # at_key: a key can start here. wanted: a string here is a command.
        j, at_key, wanted = 0, True, False
        while j < len(line):
            c = line[j]
            key = COMMAND_KEY.match(line, j) if at_key else None
            if key:
                j, at_key, wanted = key.end(), False, ours
                continue
            quote = line[j:j + 3] if line[j:j + 3] in ('"""', "'''") else ""
            if quote:
                end = line.find(quote, j + 3)
                body = line[j + 3:] if end < 0 else line[j + 3:end]
                while end < 0 and i < len(lines):
                    line, i = lines[i], i + 1
                    end = line.find(quote)
                    body += "\n" + (line if end < 0 else line[:end])
                if wanted:
                    found.append(body)
                if end < 0:
                    break
                j, at_key, wanted = end + 3, False, False
                continue
            if c in "\"'":
                string = STRING.match(line, j)
                if not string:
                    break
                if wanted:
                    found.append(string.group(1) if c == '"' else string.group(2))
                j, at_key, wanted = string.end(), False, False
                continue
            if c == "#":
                break
            if c not in " \t":
                at_key, wanted = c in "{,", False
            j += 1
    return found

def entries(path):
    return toml_entries(path) if how == "toml" else json_entries(path)

# For the scripts mode: which scripts a hook's command runs. The command is
# split into simple commands at ; & | ( ) and newlines, as a shell would. In
# each, the program is the first word after variable assignments, a keyword
# such as `if`, and a wrapper such as `env`, `exec` or `nohup`. When the
# program is a shell or another interpreter, the script is its first argument
# that isn't an option, and the command string of `sh -c` is read the same
# way. A word is the script when, expanded by expand() below from doctor's own
# environment, it is an absolute path to the same file. So the script's name
# in an echo, in a comment, or inside another file's name doesn't count.
SHELLS = {"sh", "bash", "dash", "zsh", "ksh", "mksh"}
INTERPRETERS = SHELLS | {"python", "python3", "perl", "ruby", "node"}
WRAPPERS = {"env", "exec", "nohup", "command", "setsid", "time", "nice"}
KEYWORDS = {"!", "{", "}", "if", "then", "elif", "else", "while", "until", "do"}
REDIRECTS = {"<", ">", ">>", ">&", "<&", "&>", "&>>", "<<", "<<<", ">|", "<>"}
ASSIGNMENT = re.compile(r"[A-Za-z_][A-Za-z0-9_]*=.*", re.S)

def simple_commands(command):
    import shlex
    lexer = shlex.shlex(command.replace("\n", ";"), posix=True, punctuation_chars=True)
    lexer.whitespace_split = True
    try:
        tokens = list(lexer)
    except ValueError:
        return
    words, skip = [], False
    for t in tokens:
        if skip:
            skip = False
        elif t in REDIRECTS:
            skip = True
        elif t and all(c in "();|&" for c in t):
            if words:
                yield words
            words = []
        else:
            words.append(t)
    if words:
        yield words

def scripts_run(words, depth=0):
    i = 0
    while i < len(words):
        w = words[i]
        if w in KEYWORDS or ASSIGNMENT.fullmatch(w):
            i += 1
        elif os.path.basename(w) in WRAPPERS:
            i += 1
            while i < len(words) and (words[i].startswith("-") or ASSIGNMENT.fullmatch(words[i])):
                i += 1
        else:
            break
    if i >= len(words):
        return
    program, args = words[i], words[i + 1:]
    if os.path.basename(program) not in INTERPRETERS:
        yield program
        return
    j, string = 0, False
    while j < len(args) and args[j][:1] in ("-", "+") and args[j] not in ("-", "--"):
        if os.path.basename(program) in SHELLS and args[j][:2] != "--" and "c" in args[j][1:]:
            string = True
        j += 1
    j += j < len(args) and args[j] == "--"
    if j >= len(args):
        return
    if not string:
        yield args[j]
    elif depth < 3:
        for inner in simple_commands(args[j]):
            yield from scripts_run(inner, depth + 1)

NAME = re.compile(r"[A-Za-z_][A-Za-z0-9_]*")

def expand(word):
    """word with a leading ~ and the parameter expansions $VAR, ${VAR},
    ${VAR-default} and ${VAR:-default} expanded, as a POSIX shell expands
    them: an unset variable gives an empty string, ${VAR-default} gives the
    default when VAR is unset, and ${VAR:-default} when it is unset or empty.
    The default is expanded the same way. Every other expansion, such as
    ${VAR%/} or $(…), is left as written, so a word that holds one doesn't
    name a file. os.path.expandvars reads none of the forms with a default."""
    word = os.path.expanduser(word) if word.startswith("~") else word
    out, i = [], 0
    while i < len(word):
        if word[i] != "$":
            out.append(word[i])
            i += 1
            continue
        name = NAME.match(word, i + 1)
        if name:
            out.append(os.environ.get(name.group(), ""))
            i = name.end()
            continue
        name = NAME.match(word, i + 2) if word.startswith("{", i + 1) else None
        # The } that closes this ${, past any ${…} nested in its default.
        end, depth, j = None, 1, i + 2
        while name and j < len(word):
            if word.startswith("${", j):
                depth, j = depth + 1, j + 2
                continue
            if word[j] == "}":
                depth -= 1
                if depth == 0:
                    end = j
                    break
            j += 1
        if end is not None:
            value, rest = os.environ.get(name.group()), word[name.end():end]
            if rest == "":
                out.append(value or "")
            elif rest.startswith(":-"):
                out.append(value if value else expand(rest[2:]))
            elif rest.startswith("-"):
                out.append(value if value is not None else expand(rest[1:]))
            else:
                out.append(word[i:end + 1])
            i = end + 1
            continue
        out.append("$")
        i += 1
    return "".join(out)

def runs(command, path):
    target = os.path.realpath(path)
    for words in simple_commands(command):
        for word in scripts_run(words):
            word = expand(word)
            if os.path.isabs(word) and os.path.realpath(word) == target:
                return True
    return False

if how == "scripts":
    commands = [s for f in files[1:] for s in (toml_entries(f) if f.endswith(".toml") else json_entries(f))]
    for root, _, names in os.walk(files[0], followlinks=True):
        for name in sorted(names):
            path = os.path.join(root, name)
            try:
                named = "tmux-agent-panes" in open(path, errors="replace").read()
            except OSError:
                continue
            if named and any(runs(c, path) for c in commands):
                print(path)
                sys.exit(0)
    sys.exit(0)
for f in files:
    if any("tmux-agent-panes" in e for e in entries(f)):
        print(f)
        sys.exit(0)
