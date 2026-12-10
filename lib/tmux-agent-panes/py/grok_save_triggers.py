# Run by the bash function grok_save_triggers, as "$PY_BIN" -I <this file> <arguments>.
# The comment above that function says what it does.

import hashlib, itertools, json, os, re, sys

grok_home, system_dir, top, claude_on, cursor_on = sys.argv[1:6]
home = os.environ.get("HOME", "")
cwd = os.getcwd()
TOOL = "tmux-agent-panes"


class Bad(Exception):
    pass


class Other:
    """A TOML value that is neither a string, an integer, a Boolean, an
    array nor a table, such as a float or a date."""


# A reader for the TOML that Grok's files hold. Python reads TOML only from
# 3.11 on. It reads tables, arrays of tables, dotted and quoted keys, the four
# kinds of string, arrays and inline tables over several lines, and Booleans
# and integers. Any other value is read as an Other. It raises Bad where the
# file isn't TOML, and Grok then skips the file, as Grok does.
class Toml:
    BARE = re.compile(r"[A-Za-z0-9_-]+")
    SCALAR = re.compile(r"[0-9A-Za-z_:.+-]+(?: [0-9][0-9:.+Z-]*)?")
    ESCAPES = {"b": "\b", "t": "\t", "n": "\n", "f": "\f", "r": "\r", '"': '"', "\\": "\\", "e": "\x1b"}

    def __init__(self, text):
        self.s, self.i = text, 0

    def peek(self):
        return self.s[self.i:self.i + 1]

    def ws(self):
        while self.peek() in (" ", "\t"):
            self.i += 1

    def ws_comment(self):
        self.ws()
        if self.peek() == "#":
            j = self.s.find("\n", self.i)
            self.i = len(self.s) if j < 0 else j

    def ws_lines(self):
        while True:
            self.ws_comment()
            if self.peek() not in ("\n", "\r"):
                return
            self.i += 1

    def key(self):
        parts = []
        while True:
            self.ws()
            c = self.peek()
            if c == '"':
                parts.append(self.basic())
            elif c == "'":
                parts.append(self.literal())
            else:
                m = self.BARE.match(self.s, self.i)
                if not m:
                    raise Bad
                parts.append(m.group())
                self.i = m.end()
            self.ws()
            if self.peek() != ".":
                return parts
            self.i += 1

    def escape(self):
        e = self.s[self.i + 1:self.i + 2]
        if e in self.ESCAPES:
            self.i += 2
            return self.ESCAPES[e]
        n = {"u": 4, "U": 8, "x": 2}.get(e)
        digits = self.s[self.i + 2:self.i + 2 + (n or 0)]
        if not n or not re.fullmatch(r"[0-9A-Fa-f]{%d}" % n, digits):
            raise Bad
        self.i += 2 + n
        try:
            return chr(int(digits, 16))
        except (ValueError, OverflowError):
            raise Bad

    def closing(self, quote):
        """Past a closing triple quote, with up to two more quotes that
        belong to the string."""
        j, extra = self.i + 3, 0
        while extra < 2 and self.s.startswith(quote, j):
            j, extra = j + 1, extra + 1
        self.i = j
        return quote * extra

    def basic(self):
        out = []
        if self.s.startswith('"""', self.i):
            self.i += 3
            self.i += 2 if self.s.startswith("\r\n", self.i) else self.s.startswith("\n", self.i)
            while True:
                if self.i >= len(self.s):
                    raise Bad
                if self.s.startswith('"""', self.i):
                    out.append(self.closing('"'))
                    return "".join(out)
                c = self.s[self.i]
                if c == "\\" and self.s[self.i + 1:self.i + 2] in (" ", "\t", "\r", "\n"):
                    self.i += 1
                    while self.peek() in (" ", "\t", "\r", "\n"):
                        self.i += 1
                elif c == "\\":
                    out.append(self.escape())
                else:
                    out.append(c)
                    self.i += 1
        self.i += 1
        while True:
            c = self.peek()
            if c in ("", "\n"):
                raise Bad
            if c == '"':
                self.i += 1
                return "".join(out)
            if c == "\\":
                out.append(self.escape())
            else:
                out.append(c)
                self.i += 1

    def literal(self):
        if self.s.startswith("'''", self.i):
            self.i += 3
            self.i += 2 if self.s.startswith("\r\n", self.i) else self.s.startswith("\n", self.i)
            j = self.s.find("'''", self.i)
            if j < 0:
                raise Bad
            body, self.i = self.s[self.i:j], j
            return body + self.closing("'")
        self.i += 1
        j = self.s.find("'", self.i)
        if j < 0 or "\n" in self.s[self.i:j]:
            raise Bad
        body, self.i = self.s[self.i:j], j + 1
        return body

    def value(self):
        c = self.peek()
        if c == '"':
            return self.basic()
        if c == "'":
            return self.literal()
        if c == "[":
            self.i += 1
            out = []
            while True:
                self.ws_lines()
                if self.peek() == "]":
                    self.i += 1
                    return out
                out.append(self.value())
                self.ws_lines()
                if self.peek() == ",":
                    self.i += 1
                elif self.peek() == "]":
                    self.i += 1
                    return out
                else:
                    raise Bad
        if c == "{":
            self.i += 1
            out = {}
            while True:
                self.ws_lines()
                if self.peek() == "}":
                    self.i += 1
                    return out
                k = self.key()
                if self.peek() != "=":
                    raise Bad
                self.i += 1
                self.ws()
                self.assign(out, k, self.value())
                self.ws_lines()
                if self.peek() == ",":
                    self.i += 1
                elif self.peek() == "}":
                    self.i += 1
                    return out
                else:
                    raise Bad
        m = self.SCALAR.match(self.s, self.i)
        if not m:
            raise Bad
        self.i = m.end()
        word = m.group().rstrip()
        if word in ("true", "false"):
            return word == "true"
        if re.fullmatch(r"[+-]?(0|[1-9](_?[0-9])*)", word):
            return int(word.replace("_", ""))
        return Other()

    def walk(self, table, keys):
        for k in keys:
            v = table.setdefault(k, {})
            if isinstance(v, list):
                if not v or not isinstance(v[-1], dict):
                    raise Bad
                v = v[-1]
            if not isinstance(v, dict):
                raise Bad
            table = v
        return table

    def assign(self, table, keys, value):
        table = self.walk(table, keys[:-1])
        if keys[-1] in table:
            raise Bad
        table[keys[-1]] = value

    def parse(self):
        root = current = {}
        while True:
            self.ws_lines()
            if self.i >= len(self.s):
                return root
            if self.s.startswith("[[", self.i):
                self.i += 2
                k = self.key()
                if not self.s.startswith("]]", self.i):
                    raise Bad
                self.i += 2
                parent = self.walk(root, k[:-1])
                tables = parent.setdefault(k[-1], [])
                if not isinstance(tables, list):
                    raise Bad
                current = {}
                tables.append(current)
            elif self.peek() == "[":
                self.i += 1
                k = self.key()
                if self.peek() != "]":
                    raise Bad
                self.i += 1
                current = self.walk(root, k)
            else:
                k = self.key()
                if self.peek() != "=":
                    raise Bad
                self.i += 1
                self.ws()
                self.assign(current, k, self.value())
            self.ws_comment()
            if self.peek() not in ("", "\n", "\r"):
                raise Bad


def read_toml(path):
    """The table in TOML file path, or None when it is missing or isn't
    TOML."""
    try:
        return Toml(open(path, errors="replace").read()).parse()
    except (OSError, Bad, RecursionError):
        return None


def read_json(path):
    try:
        return json.load(open(path))
    except Exception:
        return None


# The names Grok accepts for each event, from event.rs. A key that isn't one
# of them is skipped.
SESSION_START = ("SessionStart", "session_start", "sessionStart")
EVENTS = set(SESSION_START) | {
    "UserPromptSubmit", "user_prompt_submit", "beforeSubmitPrompt",
    "PreToolUse", "pre_tool_use", "preToolUse", "beforeShellExecution", "beforeMCPExecution", "beforeReadFile",
    "PostToolUse", "post_tool_use", "postToolUse", "afterShellExecution", "afterMCPExecution",
    "afterFileEdit", "afterAgentResponse", "afterAgentThought",
    "PostToolUseFailure", "post_tool_use_failure", "postToolUseFailure",
    "PermissionDenied", "permission_denied", "permissionDenied", "Stop", "stop",
    "StopFailure", "stop_failure", "stopFailure", "StopCancelled", "stop_cancelled", "stopCancelled",
    "Notification", "notification", "SubagentStart", "subagent_start", "subagentStart",
    "SubagentStop", "subagent_stop", "subagentStop", "SubagentEnd", "subagent_end", "subagentEnd",
    "PreCompact", "pre_compact", "preCompact", "PostCompact", "post_compact", "postCompact",
    "SessionEnd", "session_end", "sessionEnd",
}


def groups_of(value):
    """The matcher groups of one event, checked as Grok's MatcherGroup and
    RawHandler types are: a group is a table with a list of handlers under
    hooks, and a handler has a string type. Raises Bad otherwise."""
    if not isinstance(value, list):
        raise Bad
    out = []
    for group in value:
        if not isinstance(group, dict):
            raise Bad
        matcher = group.get("matcher")
        handlers = group.get("hooks")
        if matcher is not None and not isinstance(matcher, str) or not isinstance(handlers, list):
            raise Bad
        for h in handlers:
            if not isinstance(h, dict) or not isinstance(h.get("type"), str):
                raise Bad
            if any(h.get(f) is not None and not isinstance(h.get(f), str) for f in ("command", "url")):
                raise Bad
            timeout = h.get("timeout")
            if timeout is not None and not (type(timeout) is int and timeout >= 0):
                raise Bad
            env = h.get("env")
            if env is not None and not (isinstance(env, dict) and all(isinstance(v, str) for v in env.values())):
                raise Bad
        out.append((matcher or "", handlers))
    return out


def session_start_groups(hooks, strict):
    """The SessionStart groups of a hooks table, by the name each is under, or
    None when Grok loads nothing from it. A JSON file is strict: one
    malformed event drops the whole file. A TOML file drops only that event."""
    if not isinstance(hooks, dict):
        return None
    found = []
    for key, value in hooks.items():
        if key not in EVENTS:
            continue
        try:
            groups = groups_of(value)
        except Bad:
            if strict:
                return None
            continue
        if key in SESSION_START:
            found.append((key, groups))
    return found


def specs_of(found, prefix):
    """Each SessionStart handler of found as (name candidates, matcher,
    handler). Grok numbers the groups of all the event's names together, in
    the order of a hash map, so with two names in one file each order is a
    candidate."""
    out = {}
    for order in itertools.permutations(range(len(found))):
        g = 0
        for index in order:
            key, groups = found[index]
            for local, (matcher, handlers) in enumerate(groups):
                for h_index, handler in enumerate(handlers):
                    spot = (index, local, h_index)
                    names = out.setdefault(spot, (set(), matcher, handler))[0]
                    names.add(f"{prefix}:session_start[{g}].hooks[{h_index}]")
                g += 1
    return [out[spot] for spot in sorted(out)]


def builds(handler):
    """Whether Grok makes a hook of a handler: a command with its command, or
    an http hook with its URL. build_one_spec drops any other, and the hook
    after it keeps its position."""
    kind = handler.get("type")
    return (kind == "command" and isinstance(handler.get("command"), str)
            or kind == "http" and isinstance(handler.get("url"), str))


def is_save(handler, source_dir, plugin=None, root=None):
    """Whether a handler runs this tool's save: a command that names the
    tool, or the session-start script of this tool's own plugin. Grok runs
    the command alone, so a Claude Code hook whose args hold the rest of its
    command line doesn't save under Grok.

    Grok puts a plugin's root in place of ${CLAUDE_PLUGIN_ROOT} and
    ${GROK_PLUGIN_ROOT} when it loads the hook. run_command_hook in
    runner/command.rs then runs a command through sh -c only when it holds a
    space, one of | & ; > < $, or starts with ~. Any other command is run as a
    path, from the hook file's directory when it is relative, and fails when
    that path doesn't exist. The plugin's command,
    bash "${CLAUDE_PLUGIN_ROOT}/scripts/session-start", holds a space, so Grok
    runs it through sh -c. The plugin in 0.4.0 and earlier ran
    "${CLAUDE_PLUGIN_ROOT}"/scripts/session-start, which Grok runs as a path
    that keeps its quotes, so it ran only from a root that holds such a
    character."""
    command = handler.get("command")
    if handler.get("type") != "command" or not isinstance(command, str) or handler.get("args"):
        return False
    if not (TOOL in command or (plugin == TOOL and "scripts/session-start" in command)):
        return False
    if root is not None:
        command = command.replace("${CLAUDE_PLUGIN_ROOT}", root).replace("${GROK_PLUGIN_ROOT}", root)
    if any(c in command for c in " |&;><$") or command.startswith("~"):
        return True
    return os.path.exists(command if os.path.isabs(command) else os.path.join(source_dir, command))


def stem(path):
    name = os.path.basename(path)
    return name[:-len(".json")] if name.endswith(".json") else os.path.splitext(name)[0]


def hook_file_names(directory):
    """The hook files Grok reads from a directory: its *.json files, not
    hidden, not an editor's backup, sorted."""
    try:
        names = os.listdir(directory)
    except OSError:
        return []
    keep = [n for n in names if n.endswith(".json") and len(n) > 5 and not n.startswith(".")
            and not n.endswith(("~", ".swp", ".swo")) and os.path.isfile(os.path.join(directory, n))]
    return [os.path.join(directory, n) for n in sorted(keep)]


# A source is a file, the category doctor reports it under, its name prefix,
# its rank when Grok keeps one copy of a hook it finds twice, and whether
# Grok runs its hooks whatever the disabled-hooks file says.
def file_sources(path, category, scope):
    if os.path.isdir(path):
        files = hook_file_names(path)
    else:
        files = [path]
    return [(f, category, f"{scope}/{stem(f)}") for f in files]


def configured_paths():
    """The absolute paths in Grok's hooks-paths file, as
    resolve_global_hook_sources reads them."""
    try:
        lines = open(os.path.join(grok_home, "hooks-paths"), errors="replace").read().splitlines()
    except OSError:
        return []
    out = []
    for line in lines:
        line = line.strip()
        if line and os.path.isabs(line) and line not in out:
            out.append(line)
    return out


def claude_imported():
    config = read_toml(os.path.join(grok_home, "config.toml")) or {}
    compat = config.get("claude_compat")
    return isinstance(compat, dict) and compat.get("imported") is True


def disabled_names():
    try:
        lines = open(os.path.join(grok_home, "disabled-hooks"), errors="replace").read().splitlines()
    except OSError:
        return set()
    return {l.strip() for l in lines if l.strip() and not l.strip().startswith("#")}


def merged_config():
    """Grok's [plugins] settings, from its config files in the order Grok's
    configuration reference merges them, a later file's value replacing an
    earlier one's: /etc/grok's managed_config.toml, the one in Grok's home
    directory, config.toml, the requirements.toml in Grok's home directory,
    then /etc/grok's. When a file can't be read as TOML here, no plugin
    counts, because that file's lists could disable one."""
    merged = {}
    for path in (os.path.join(system_dir, "managed_config.toml"), os.path.join(grok_home, "managed_config.toml"),
                 os.path.join(grok_home, "config.toml"), os.path.join(grok_home, "requirements.toml"),
                 os.path.join(system_dir, "requirements.toml")):
        if not os.path.isfile(path):
            continue
        table = read_toml(path)
        if table is None:
            return None
        plugins = table.get("plugins")
        if isinstance(plugins, dict):
            merged.update(plugins)
    return merged


def string_list(table, key):
    value = table.get(key) if isinstance(table, dict) else None
    return [v for v in value if isinstance(v, str)] if isinstance(value, list) else []


def plugin_lists(config):
    """The names and ids that enable or disable a plugin, as
    resolve_effective_plugins_config gathers them: Grok's lists, the disabled
    lists of a project's .grok/config.toml files, and, until Grok imports
    Claude Code's settings, the enabledPlugins in ~/.claude/settings.json
    that Grok's lists don't name."""
    enabled = string_list(config, "enabled")
    disabled = string_list(config, "disabled")
    directory = os.path.realpath(cwd)
    while True:
        path = os.path.join(directory, ".grok", "config.toml")
        if os.path.isfile(path) and os.path.realpath(path) != os.path.realpath(os.path.join(grok_home, "config.toml")):
            disabled += string_list((read_toml(path) or {}).get("plugins"), "disabled")
        if not top or directory == os.path.realpath(top) or os.path.dirname(directory) == directory:
            break
        directory = os.path.dirname(directory)
    if not claude_imported():
        settings = read_json(os.path.join(home, ".claude", "settings.json"))
        plugins = settings.get("enabledPlugins") if isinstance(settings, dict) else None
        state = {}
        for key, value in (plugins.items() if isinstance(plugins, dict) else []):
            name = key.split("@")[0]
            if name and isinstance(value, bool):
                state[name] = state.get(name, True) and value
        for name, on in state.items():
            if name not in enabled and name not in disabled:
                (enabled if on else disabled).append(name)
    return set(enabled), set(disabled)


PLUGIN_NAME = re.compile(r"[a-z0-9-]{1,64}")


def valid_plugin_name(name):
    return isinstance(name, str) and bool(PLUGIN_NAME.fullmatch(name)) and not name.startswith("-") and not name.endswith("-")


def manifest_of(root):
    """The plugin's manifest, as load_manifest reads it, a table with only a
    name for a plugin found by its directories, or None when Grok skips the
    directory."""
    for rel in ("plugin.json", ".grok-plugin/plugin.json", ".claude-plugin/plugin.json"):
        path = os.path.join(root, rel)
        if not os.path.isfile(path):
            continue
        m = read_json(path)
        if not isinstance(m, dict) or not valid_plugin_name(m.get("name")):
            return None
        text = ("version", "description", "homepage", "repository", "license")
        if any(m.get(k) is not None and not isinstance(m.get(k), str) for k in text):
            return None
        author = m.get("author")
        if author is not None and not (isinstance(author, dict) and all(
                author.get(k) is None or isinstance(author.get(k), str) for k in ("name", "email", "url"))):
            return None
        if "keywords" in m and not (isinstance(m["keywords"], list) and all(isinstance(k, str) for k in m["keywords"])):
            return None
        for k in ("skills", "commands", "agents"):
            v = m.get(k)
            if v is not None and not isinstance(v, str) and not (isinstance(v, list) and all(isinstance(p, str) for p in v)):
                return None
        return m
    name = re.sub(r"[^a-z0-9-]", "-", os.path.basename(root.rstrip("/")).lower()).strip("-")
    parts = (os.path.isdir(os.path.join(root, "skills")) or os.path.isdir(os.path.join(root, "commands"))
             or os.path.isdir(os.path.join(root, "agents")) or os.path.isfile(os.path.join(root, ".mcp.json"))
             or os.path.isfile(os.path.join(root, ".lsp.json")) or os.path.isfile(os.path.join(root, "hooks", "hooks.json")))
    if not name or len(name) > 64 or not parts:
        return None
    return {"name": name}


def plugin_roots(config):
    """The directories of the plugins Grok finds for the user, in the order
    discover_plugins finds them: the subdirectories of its own plugins
    directory and of ~/.claude/plugins, then the plugins in its install
    registry, then those in Claude Code's install record that are visible
    from this directory. Each is (root, name from the install record or
    None)."""
    roots = []
    for parent in (os.path.join(grok_home, "plugins"), os.path.join(home, ".claude", "plugins")):
        try:
            names = sorted(os.listdir(parent))
        except OSError:
            names = []
        roots += [(os.path.join(parent, n), None) for n in names if os.path.isdir(os.path.join(parent, n))]
    install_dir = config.get("install_dir") if isinstance(config, dict) else None
    if isinstance(install_dir, str):
        install_dir = os.path.join(home, install_dir[2:]) if install_dir.startswith("~/") else install_dir
    else:
        install_dir = os.path.join(grok_home, "installed-plugins")
    registry = read_json(os.path.join(install_dir, "registry.json"))
    repos = registry.get("repos") if isinstance(registry, dict) else None
    for repo in (repos.values() if isinstance(repos, dict) else []):
        if not isinstance(repo, dict) or not isinstance(repo.get("path"), str) or not isinstance(repo.get("plugins"), dict):
            continue
        for plugin in repo["plugins"].values():
            subdir = plugin.get("subdir") if isinstance(plugin, dict) else None
            if isinstance(subdir, str):
                if os.path.isabs(subdir) or ".." in subdir.split("/"):
                    continue
                roots.append((os.path.join(repo["path"], subdir), None))
            else:
                roots.append((repo["path"], None))
    record = read_json(os.path.join(home, ".claude", "plugins", "installed_plugins.json"))
    plugins = record.get("plugins") if isinstance(record, dict) else None
    entries = plugins.items() if isinstance(plugins, dict) else []
    for key, installs in entries:
        if not isinstance(installs, list):
            continue
        for install in installs:
            if not isinstance(install, dict) or not isinstance(install.get("installPath"), str):
                continue
            scope, project = install.get("scope"), install.get("projectPath")
            if scope in ("local", "project") or project:
                if not isinstance(project, str) or not project:
                    continue
                here, there = os.path.realpath(cwd), os.path.realpath(project)
                if here != there and not here.startswith(there.rstrip("/") + "/"):
                    continue
            roots.append((install["installPath"], key.split("@")[0]))
    return roots


def plugin_specs():
    """The SessionStart hooks of the plugins Grok runs for the user: each
    plugin it finds whose name or id a list enables and none disables. The
    first plugin of each name wins, as resolve_name_conflicts keeps it
    among plugins of one scope."""
    config = merged_config()
    if config is None:
        return []
    enabled, disabled = plugin_lists(config)
    seen, names, specs = set(), set(), []
    for root, record_name in plugin_roots(config):
        if not os.path.isdir(root):
            continue
        canonical = os.path.realpath(root)
        if canonical in seen:
            continue
        seen.add(canonical)
        manifest = manifest_of(root)
        if manifest is None:
            continue
        name = record_name or manifest["name"]
        if name in names:
            continue
        names.add(name)
        plugin_id = f"user/{hashlib.sha256(canonical.encode()).hexdigest()[:8]}/{name}"
        if not (enabled & {name, plugin_id}) or disabled & {name, plugin_id}:
            continue
        hooks = manifest.get("hooks")
        if isinstance(hooks, str):
            path = os.path.join(root, hooks)
            inside = os.path.realpath(path).startswith(canonical.rstrip("/") + "/")
            data, where = (read_json(path) if inside and os.path.isfile(path) else None), path
        elif hooks is not None:
            data, where = hooks, os.path.join(root, "plugin.json")
        else:
            where = os.path.join(root, "hooks", "hooks.json")
            data = read_json(where)
        if not isinstance(data, dict) or "hooks" not in data:
            continue
        found = session_start_groups(data["hooks"], strict=True)
        for spot_names, matcher, handler in specs_of(found or [], f"plugin/{name}/{stem(where)}"):
            specs.append([spot_names, matcher, handler, "plugin", where, 1, False, name, root])
    return specs


def model(signed):
    """The SessionStart save hooks Grok would run, in its order, as rows of
    category, path and plugin, given whether the requirements.toml in Grok's
    home directory matches its signature. Also the save hooks the
    disabled-hooks file turns off, as rows of category disabled."""
    specs = []  # each: [names, matcher, handler, category, path, rank, policy, plugin, plugin root]
    layers = [
        (os.path.join(system_dir, "requirements.toml"), "enforced", "requirements/system", 6, True),
        (os.path.join(grok_home, "requirements.toml"), "own",
         "requirements/signed" if signed else "requirements/user", 5 if signed else 3, signed),
        (os.path.join(grok_home, "config.toml"), "own", "user", 2, False),
        (os.path.join(grok_home, "managed_config.toml"), "own", "managed", 4, False),
        (os.path.join(system_dir, "managed_config.toml"), "enforced", "system_managed", 7, True),
    ]
    for path, category, label, rank, policy in layers:
        if not os.path.isfile(path):
            continue
        table = read_toml(path)
        if table is None or "hooks" not in table:
            continue
        found = session_start_groups(table["hooks"], strict=False)
        for names, matcher, handler in specs_of(found or [], label):
            specs.append([names, matcher, handler, category, path, rank, policy, None, None])
    sources = file_sources(os.path.join(grok_home, "hooks"), "own", "global")
    for path in configured_paths():
        if path != os.path.join(grok_home, "hooks"):
            sources += file_sources(path, "own", "global")
    imported = claude_imported()
    if claude_on == "1" and not imported:
        sources += [(os.path.join(home, ".claude", n), "claude", f"global/{stem(n)}")
                    for n in ("settings.json", "settings.local.json")]
    if cursor_on == "1":
        sources.append((os.path.join(home, ".cursor", "hooks.json"), "cursor", "global/hooks"))
    if top:
        if claude_on == "1" and not imported:
            sources += [(os.path.join(top, ".claude", n), "claude", f"project/{stem(n)}")
                        for n in ("settings.json", "settings.local.json")]
        sources += file_sources(os.path.join(top, ".grok", "hooks"), "project", "project")
        if cursor_on == "1":
            sources.append((os.path.join(top, ".cursor", "hooks.json"), "cursor", "project/hooks"))
    for path, category, prefix in sources:
        data = read_json(path)
        if not isinstance(data, dict) or "hooks" not in data:
            continue
        found = session_start_groups(data["hooks"], strict=True)
        for names, matcher, handler in specs_of(found or [], prefix):
            specs.append([names, matcher, handler, category, path, 1, False, None, None])
    # Grok keeps one copy of a hook that has the same command, URL and
    # matcher as one before it: the first, unless a later copy comes from a
    # tier that ranks higher. registry_from_specs_deduped does this.
    kept, where = [], {}
    for spec in (s for s in specs if builds(s[2])):
        handler = spec[2]
        key = (handler.get("command") or "", handler.get("url") or "", spec[1])
        if key not in where:
            where[key] = len(kept)
            kept.append(spec)
        elif spec[5] > kept[where[key]][5]:
            kept[where[key]] = spec
    kept += plugin_specs()
    disabled = disabled_names()
    rows = []
    for names, matcher, handler, category, path, rank, policy, plugin, root in kept:
        if not builds(handler) or not is_save(handler, os.path.dirname(path), plugin, root):
            continue
        if not policy and names & disabled:
            rows.append(("disabled", path, ""))
        else:
            rows.append((category, path, plugin or ""))
    return rows


# Grok's deployment signs the requirements.toml in Grok's home directory,
# which doctor can't check. Its hooks can be turned off and rank low when the
# file doesn't match the signature, and neither when it does, so a save hook
# counts as running only when both readings say so.
unsigned, signed = model(False), model(True)
for row in unsigned:
    if row[0] != "disabled" and row in signed:
        print("\t".join(row))
for row in unsigned + signed:
    if row[0] == "disabled":
        print("\t".join(row))
requirements = os.path.join(grok_home, "requirements.toml")
table = read_toml(requirements) if os.path.isfile(requirements) else None
if table is not None and "hooks" in table:
    found = session_start_groups(table["hooks"], strict=False)
    if any(is_save(h, grok_home) for _, _, h in specs_of(found or [], "requirements/user")):
        print(f"signed\t{requirements}\t")
