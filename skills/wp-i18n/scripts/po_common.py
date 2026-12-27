"""Shared code of po-add-entry.py and po-remove-entry.py: a .po/.pot parser
that keeps each entry's line range, a .mo reader, and the search for gettext
calls in the PHP files.

Not a script. The scripts set sys.dont_write_bytecode before importing it, so
no __pycache__ is left next to the skill.
"""

import os
import re
import struct
import subprocess

GETTEXT_CALLS = (
    "__", "_e", "_x", "_ex", "_n", "_nx", "_n_noop", "_nx_noop",
    "esc_html__", "esc_html_e", "esc_html_x",
    "esc_attr__", "esc_attr_e", "esc_attr_x",
)
# The calls whose entry has a msgctxt.
CONTEXT_CALLS = ("_x", "_ex", "_nx", "_nx_noop", "esc_html_x", "esc_attr_x")
PHP_STRING = r"""(?:'(?:[^'\\]|\\.)*'|"(?:[^"\\]|\\.)*")"""
# Each comment can be read in one way only: with `.*?` or without the line's end, a row of
# #### in a comment takes the search twice as long per character.
PHP_COMMENT = r"(?:/\*(?:[^*]|\*(?!/))*\*/|(?://|#)[^\n]*\n)"
PHP_GAP = r"(?:\s|" + PHP_COMMENT + ")*"
# One string, or several joined with dots.
PHP_STRINGS = PHP_STRING + "(?:" + PHP_GAP + r"\." + PHP_GAP + PHP_STRING + ")*"
# A call and its first argument. What follows the parenthesis is only looked at, not
# consumed: text like "__('" or "__(//" in a string must not hide the call after it.
CALL_RE = re.compile(r"\b(" + "|".join(GETTEXT_CALLS) + r")\s*\((?=" + PHP_GAP + "(" + PHP_STRINGS + "))", re.S)
# What has to be told apart to find the end of a call.
CALL_TOKEN_RE = re.compile(PHP_STRINGS + "|" + PHP_COMMENT + "|[()]", re.S)
PHP_PIECE_RE = re.compile(PHP_STRING + "|" + PHP_COMMENT, re.S)

PHP_ESCAPES = {"n": "\n", "t": "\t", "r": "\r", "v": "\v", "e": "\x1b", "f": "\f", "\\": "\\", "$": "$", '"': '"'}
# Any other backslash stays in the string.
PHP_ESCAPE_RE = re.compile(r'\\([ntrvef\\$"]|[0-7]{1,3}|x[0-9A-Fa-f]{1,2}|u\{[0-9A-Fa-f]+\})')

EXCLUDED_DIRS = ("vendor", "node_modules", "test", "tests")

KEYWORD_RE = re.compile(r'^(msgctxt|msgid_plural|msgid|msgstr(?:\[(\d+)\])?)\s+(".*")\s*$')
STRING_RE = re.compile(r'^\s*(".*")\s*$')


class Refused(Exception):
    """A check failed; nothing is written (exit 1)."""


class SetupError(Exception):
    """Bad arguments or environment (exit 2)."""


# ---- PO strings ------------------------------------------------------------

def unquote(token):
    body = token[1:-1]
    out = []
    i = 0
    while i < len(body):
        c = body[i]
        if c == "\\" and i + 1 < len(body):
            n = body[i + 1]
            out.append({"n": "\n", "t": "\t", "r": "\r", '"': '"', "\\": "\\"}.get(n, "\\" + n))
            i += 2
        else:
            out.append(c)
            i += 1
    return "".join(out)


def quote(text):
    return '"' + (
        text.replace("\\", "\\\\").replace('"', '\\"')
        .replace("\n", "\\n").replace("\t", "\\t").replace("\r", "\\r")
    ) + '"'


# ---- PO files --------------------------------------------------------------

class Entry(object):
    def __init__(self, start, end):
        self.start = start          # index of the entry's first line
        self.end = end              # index just after its last line
        self.ctx = None
        self.msgid = None
        self.plural = None
        self.msgstrs = {}
        self.refs = []              # (path, line or None)
        self.msgid_lines = 0        # "msgid" keywords in the block (more than 1: two entries run together)
        self.obsolete = False
        self.width_wrapped = False  # a string split for width, not at "\n"


class PoFile(object):
    def __init__(self, path):
        self.path = path
        with open(path, encoding="utf-8", newline="") as fh:
            self.text = fh.read()
        self.newline = "\r\n" if "\r\n" in self.text else "\n"
        self.lines = self.text.splitlines(True)
        self.entries = []
        self.header = None
        self._parse()

    def _parse(self):
        start = None
        for i, line in enumerate(self.lines + [""]):
            if line.strip() == "":
                if start is not None:
                    self._parse_block(start, i)
                    start = None
            elif start is None:
                start = i

    def _parse_block(self, start, end):
        e = Entry(start, end)
        block = self.lines[start:end]
        if all(l.startswith("#") for l in block):
            if any(l.startswith("#~") for l in block):
                e.obsolete = True
                self.entries.append(e)
            return  # a comment-only block (e.g. the file's leading comments)
        current = None
        pieces = []

        def flush():
            if current is None:
                return
            value = "".join(unquote(p) for p in pieces)
            # `msgid ""` followed by pieces split only after "\n" is how every
            # tool writes a multi-line string; only a split elsewhere is wrapping.
            inner = [unquote(p) for p in pieces[:-1] if unquote(p) != ""]
            if any(not p.endswith("\n") for p in inner):
                e.width_wrapped = True
            kw, index = current
            if kw == "msgctxt":
                e.ctx = value
            elif kw == "msgid":
                e.msgid = value
            elif kw == "msgid_plural":
                e.plural = value
            else:
                e.msgstrs[index] = value

        for line in block:
            s = line.rstrip("\r\n")
            if s.startswith("#:"):
                for token in s[2:].split():
                    path, sep, num = token.rpartition(":")
                    if sep and num.isdigit():
                        e.refs.append((path, int(num)))
                    else:
                        e.refs.append((token, None))
                continue
            if s.startswith("#"):
                continue
            m = KEYWORD_RE.match(s)
            if m:
                flush()
                kw = m.group(1)
                if kw == "msgid":
                    e.msgid_lines += 1
                current = ("msgstr", int(m.group(2) or 0)) if kw.startswith("msgstr") else (kw, None)
                pieces = [m.group(3)]
                continue
            m = STRING_RE.match(s)
            if m and current is not None:
                pieces.append(m.group(1))
                continue
            raise SetupError("%s:%d: cannot parse this line: %s" % (self.path, start + block.index(line) + 1, s))
        flush()
        if e.msgid == "" and e.ctx is None and self.header is None:
            self.header = e
            return
        self.entries.append(e)

    def live_entries(self):
        return [e for e in self.entries if not e.obsolete]

    def find(self, msgid, ctx):
        for e in self.live_entries():
            if e.msgid == msgid and e.ctx == ctx:
                return e
        return None

    def header_value(self, name):
        if self.header is None:
            return None
        for line in self.header.msgstrs.get(0, "").split("\n"):
            key, sep, value = line.partition(":")
            if sep and key.strip().lower() == name.lower():
                return value.strip()
        return None

    def nplurals(self):
        m = re.search(r"nplurals\s*=\s*(\d+)", self.header_value("Plural-Forms") or "")
        return int(m.group(1)) if m else 2

    def charset(self):
        m = re.search(r"charset\s*=\s*([\w-]+)", self.header_value("Content-Type") or "")
        return m.group(1).upper() if m else None

    def is_width_wrapped(self):
        return any(e.width_wrapped for e in self.live_entries())

    def position_for(self, refs, after_msgid):
        """Return (line index to insert at, the neighbouring entry or None, 'after'/'before'/'end')."""
        live = self.live_entries()
        if after_msgid is not None:
            for e in live:
                if e.msgid == after_msgid:
                    return e.end, e, "after"
            raise SetupError("--after: %s has no entry %s" % (self.path, quote(after_msgid)))
        if refs:
            path, line = refs[0]
            best = None
            best_line = None
            first_later = None
            for e in live:
                for rpath, rline in e.refs:
                    if rpath != path:
                        continue
                    if rline is not None and line is not None and rline > line:
                        if first_later is None:
                            first_later = e
                        continue
                    key = rline if rline is not None else -1
                    if best is None or key >= best_line:
                        best, best_line = e, key
            if best is not None:
                return best.end, best, "after"
            if first_later is not None:
                return first_later.start, first_later, "before"
        obsolete = [e for e in self.entries if e.obsolete]
        if obsolete:
            return obsolete[0].start, obsolete[0], "before"
        return len(self.lines), None, "end"

    def with_block(self, block_lines, index, how):
        nl = self.newline
        block = [l.rstrip("\n") + nl for l in block_lines]
        lines = list(self.lines)
        if lines and not lines[-1].endswith("\n"):
            lines[-1] += nl
        if how == "before":
            new = lines[:index] + block + [nl] + lines[index:]
        elif index > 0 and lines[index - 1].strip() == "":
            new = lines[:index] + block + lines[index:]
        else:
            new = lines[:index] + [nl] + block + lines[index:]
        return "".join(new)


# ---- .mo files ---------------------------------------------------------------

def mo_key_of(msgid, ctx=None, plural=None):
    """The key msgfmt writes for an entry: context EOT msgid [NUL plural]."""
    key = msgid
    if ctx is not None:
        key = ctx + "\x04" + key
    if plural is not None:
        key += "\x00" + plural
    return key.encode("utf-8")


def read_mo(path):
    with open(path, "rb") as fh:
        data = fh.read()
    if len(data) < 20:
        raise SetupError("%s is not a .mo file" % path)
    magic = struct.unpack("<I", data[:4])[0]
    order = "<" if magic == 0x950412DE else ">" if magic == 0xDE120495 else None
    if order is None:
        raise SetupError("%s is not a .mo file" % path)
    _, count, orig, trans = struct.unpack(order + "4I", data[4:20])
    out = {}
    for i in range(count):
        olen, ooff = struct.unpack(order + "2I", data[orig + 8 * i:orig + 8 * i + 8])
        tlen, toff = struct.unpack(order + "2I", data[trans + 8 * i:trans + 8 * i + 8])
        out[data[ooff:ooff + olen]] = data[toff:toff + tlen]
    return out


def short(key):
    text = key.decode("utf-8", "replace").replace("\x04", " | ").replace("\x00", " / ")
    return text if len(text) <= 70 else text[:67] + "..."


def mo_drift(before, after, added=(), removed=()):
    """Differences between two .mo files besides the keys expected to appear
    (`added`, absent before) and to disappear (`removed`, absent after)."""
    out = []
    for key in sorted(set(before) | set(after)):
        if key in added and key not in before:
            continue
        if key in removed and key not in after:
            continue
        if key not in after:
            out.append("  removed: " + short(key))
        elif key not in before:
            out.append("  added:   " + short(key))
        elif before[key] != after[key]:
            out.append("  changed: " + short(key) if key else "  changed: (header)")
    return out


# ---- references ------------------------------------------------------------

def php_value(strings):
    """What PHP makes of one string or several joined with dots, or None when a
    variable is in it."""
    values = [literal_value(p) for p in PHP_PIECE_RE.findall(strings) if p[0] in "'\""]
    return None if None in values else "".join(values)


def literal_value(literal):
    body = literal[1:-1]
    if literal[0] == "'":
        return re.sub(r"\\([\\'])", r"\1", body)
    if re.search(r"(?<!\\)(?:\\\\)*(?:\$[A-Za-z_{\x80-\U0010ffff]|\{\$)", body):
        return None
    value = PHP_ESCAPE_RE.sub(php_escape, body)
    return value.encode("utf-8", "surrogateescape").decode("utf-8", "replace")


def php_escape(match):
    seq = match.group(1)
    if seq[0] in PHP_ESCAPES:
        return PHP_ESCAPES[seq[0]]
    if seq[0] == "u":
        code = int(seq[2:-1], 16)
        return "\ufffd" if 0xD800 <= code < 0xE000 or code > 0x10FFFF else chr(code)
    byte = int(seq[1:], 16) if seq[0] == "x" else int(seq, 8) & 0xFF
    return chr(byte) if byte < 0x80 else chr(0xDC00 + byte)  # one byte of a UTF-8 character


def php_literals(text):
    """The common ways PHP source spells a string, to look for it outside the
    gettext calls. The calls themselves are compared by php_value()."""
    single = "'" + text.replace("\\", "\\\\").replace("'", "\\'") + "'"
    double = '"' + text.replace("\\", "\\\\").replace('"', '\\"').replace("$", "\\$") + '"'
    escaped = double.replace("\n", "\\n").replace("\t", "\\t").replace("\r", "\\r")
    return {single, double, escaped}


def php_sources(root):
    """(path, text) of the PHP files, untracked ones too. Line ends are kept: a
    line break inside a literal is part of the string."""
    proc = subprocess.run(["git", "-C", root, "ls-files", "-z", "--cached", "--others", "--exclude-standard",
                           "--", "*.php"], stdout=subprocess.PIPE, stderr=subprocess.PIPE)
    if proc.returncode != 0:
        raise SetupError("git ls-files failed in %s: %s (pass --ref)" % (root, proc.stderr.decode("utf-8", "replace").strip()))
    for path in sorted({os.fsdecode(p) for p in proc.stdout.split(b"\0") if p}):
        if any(part in EXCLUDED_DIRS for part in path.split("/")[:-1]):
            continue
        try:
            with open(os.path.join(root, path), encoding="utf-8", errors="replace", newline="") as fh:
                yield path, fh.read()
        except OSError:
            continue  # deleted but not staged yet


def find_calls(root, msgid):
    """(calls, loose). A call is (path, line, function, the strings among its
    other arguments); its line is that of the function's name, as WP-CLI
    reports it. loose: where else the string is, as "path:line"."""
    calls = []
    loose = []
    for path, text in php_sources(root):
        found = [m for m in CALL_RE.finditer(text) if php_value(m.group(2)) == msgid]
        for m in found:
            calls.append((path, line_at(text, m.start()), m.group(1), call_strings(text, m.end(2))))
        in_calls = {m.start(2) for m in found}
        for literal in php_literals(msgid):
            at = text.find(literal)
            while at != -1:
                if at not in in_calls:
                    loose.append((path, line_at(text, at)))
                at = text.find(literal, at + 1)
    return calls, ["%s:%d" % where for where in sorted(set(loose))]


def call_strings(text, at):
    """The strings from `at`, inside a call, to the parenthesis that closes it."""
    depth = 1
    out = []
    for m in CALL_TOKEN_RE.finditer(text, at):
        token = m.group()
        if token[0] in "'\"":
            out.append(php_value(token))
        elif token in "()":
            depth += 1 if token == "(" else -1
            if depth == 0:
                break
    return out


def line_at(text, at):
    return text.count("\n", 0, at) + 1


def find_refs(root, msgid):
    calls, loose = find_calls(root, msgid)
    return sorted({(path, line) for path, line, _, _ in calls}), loose


def parse_ref(text):
    path, sep, num = text.rpartition(":")
    if sep and num.isdigit():
        return (path, int(num))
    return (text, None)


def git_toplevel():
    proc = subprocess.run(["git", "rev-parse", "--show-toplevel"], stdout=subprocess.PIPE,
                          stderr=subprocess.PIPE, universal_newlines=True)
    return proc.stdout.strip() if proc.returncode == 0 else None


# ---- helpers -----------------------------------------------------------------

def run(cmd, what):
    proc = subprocess.run(cmd, stdout=subprocess.PIPE, stderr=subprocess.PIPE, universal_newlines=True)
    if proc.returncode != 0:
        raise Refused("%s:\n%s" % (what, proc.stderr.strip()))
    return proc.stdout


def check_syntax(text, tmp, name, change="with the new entry"):
    path = os.path.join(tmp, name)
    with open(path, "w", encoding="utf-8", newline="") as fh:
        fh.write(text)
    run(["msgfmt", "-o", os.devnull, path], "msgfmt rejected %s %s" % (name, change))
