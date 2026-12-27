#!/usr/bin/env python3
"""Did a change add a placeholder outside single quotes to a command in a Markdown file? (placeholder-diff.py)

Usage:
  python3 placeholder-diff.py                     # every *.md that differs from the old version
  python3 placeholder-diff.py <path>...           # these files only (changed or not)
  python3 placeholder-diff.py --base <ref> ...    # old version: the merge-base of <ref> and HEAD
  python3 placeholder-diff.py --list <path>...    # no comparison: list what is there now (exit 0)

Why: a command in a SKILL.md is run with each <...> replaced by a value. Outside single quotes the
shell reads the $, the backquotes and the ; of that value (PR #113: with a default branch named
x`pwn`y, the command in the name ran). The rule is in
.claude/skills/skill-cycle/references/writing-scripts.md: every <...> of a command goes inside single
quotes.

What is read: the fenced code blocks of a Markdown file whose language is bash, sh, shell or zsh.
Blocks of another language or of none, and inline code spans, are not read.

What counts as a placeholder: "<", then text without "<", ">" or a line break, then ">". The text
does not begin with a space, a tab or one of ( & " ' $ ` = and does not end with a space or a tab:
that keeps "< in > out", "<(...)", "<&3", "<<<" and '<"$f" 2>' out. What the text means is not
judged: an HTML tag or a mail address in double quotes counts, and so does "<in>out" written without
spaces. A placeholder is taken whole, so a quote inside it (<this skill's directory>) opens nothing.

Where a placeholder is: each block is read from its first line as shell text. A placeholder inside
'...' is fine, and so is one in a here-document whose delimiter is quoted (<<'EOF') or in a comment.
The others are reported with where they are: outside quotes, in double quotes (also inside ${...}
there), in $'...', or in a here-document that expands. $(...) and backquotes start a command of
their own: '...' inside "$(...)" is single-quoted. When a quote, a $( or a here-document that opens
in a block does not close there, every placeholder of that block that looked fine is reported as
"unclear". Not understood: case patterns inside $(...), and << as a shift outside $((...)).

What is compared: the old version of a file is the one in the merge-base of origin/main (or of
--base) and HEAD; the new one is the file in the working tree (uncommitted changes included). A
finding is its line without the indentation, plus the placeholder; line numbers are not compared.
Findings are counted as a multiset, so a line that is there twice where it was there once has one
added. A line that was changed in any way counts as added, and so does every finding of a file that
is new under its path (a renamed file too, and a path that was a symbolic link or a directory in
the old version). Without paths, the files are the *.md that git reports as different from the old
version, and the untracked ones that git does not ignore. A file that is a symbolic link now is left
out.

Run it anywhere in the working tree to check: paths are relative to the current directory. Run
`git fetch` first if origin/main may be behind.

Exit status:
  0  no finding was added (--list: always, when the files could be read)
  1  findings were added: each is listed with its line number now
  2  usage error, git failed, a file could not be read, or anything else failed (never 1 for a
     failure)
"""

import argparse
import bisect
import os
import re
import subprocess
import sys
from collections import Counter

SELF = "placeholder-diff.py"
SHELLS = ("bash", "sh", "shell", "zsh")
# The container of a fence (indentation and block quote markers), the fence, the first word of the
# info string, and the rest of it.
FENCE = re.compile(r"^([ \t]*(?:>[ \t]?)*[ \t]*)(`{3,}|~{3,})[ \t]*([^\s`]*)(.*)$")
PLACEHOLDER = re.compile(r"""<(?![\s(&"'$`=<>])[^<>\n]*[^\s<>]>""")
# Contexts in which the text is a command: quotes, comments and here-documents start there.
CODE = ("top", "cmd", "bt")
OPENER = {"sq": "'", "dq": '"', "ansi": "$'", "cmd": "$(", "bt": "`", "param": "${"}
UNCLEAR = "unclear"


class Failure(Exception):
    """Ends the run with exit 2 and this message."""


def blocks_of(text):
    """The shell blocks of a Markdown text: a list of lists of (line number, line), the lines
    without the indentation of their fence."""
    blocks = []
    inside = None  # (fence character, length, is a shell block, container, lines)
    for number, line in enumerate(text.split("\n"), 1):
        if line.endswith("\r"):
            line = line[:-1]
        m = FENCE.match(line)
        if inside is None:
            if not m:
                continue
            fence, word, rest = m.group(2), m.group(3), m.group(4)
            if fence[0] == "`" and "`" in rest:
                continue  # an inline code span, not a fence
            lines = []
            if word.lower() in SHELLS:
                blocks.append(lines)
            inside = (fence[0], len(fence), m.group(1), lines)
            continue
        char, length, container, lines = inside
        if m and m.group(2)[0] == char and len(m.group(2)) >= length and not (m.group(3) + m.group(4)).strip():
            inside = None
            continue
        lines.append((number, strip_container(line, container)))
    return blocks


def strip_container(line, container):
    """LINE without what the opening fence had before it: as many block quote markers, or as much
    indentation."""
    markers = container.count(">")
    if markers:
        m = re.match(r"[ \t]*(?:>[ \t]?){0,%d}" % markers, line)
        return line[m.end():]
    i = 0
    while i < len(container) and i < len(line) and line[i] in " \t":
        i += 1
    return line[i:]


def in_double_quotes(stack):
    """Whether the innermost command of STACK is left through a double quote: ${...} takes its
    quoting from there."""
    for frame in reversed(stack):
        if frame[0] == "dq":
            return True
        if frame[0] in CODE:
            return False
    return False


def where_of(stack):
    """Where a placeholder at the top of STACK is; None inside single quotes."""
    kind = stack[-1][0]
    if kind == "sq":
        return None
    if kind == "ansi":
        return "in $'...'"
    if kind == "dq" or (kind == "param" and in_double_quotes(stack)):
        return "in double quotes"
    return "outside quotes"


def read_heredoc_operator(text, i, pending):
    """TEXT[i:] begins with "<<" (not "<<<"). Adds the here-document to PENDING and returns the
    position after its delimiter."""
    start = i
    j = i + 2
    strip_tabs = text.startswith("-", j)
    if strip_tabs:
        j += 1
    while j < len(text) and text[j] in " \t":
        j += 1
    word = []
    literal = False
    while j < len(text) and text[j] not in " \t\n;&|()<>":
        c = text[j]
        if c == "\\":
            literal = True
            word.append(text[j + 1:j + 2])
            j += 2
        elif c in "'\"":
            literal = True
            end = text.find(c, j + 1)
            if end < 0 or "\n" in text[j + 1:end]:
                word.append(text[j + 1:])
                j = len(text)
            else:
                word.append(text[j + 1:end])
                j = end + 1
        else:
            word.append(c)
            j += 1
    delimiter = "".join(word)
    if delimiter:
        pending.append((delimiter, strip_tabs, literal, start))
    return j


def read_heredoc_bodies(text, i, pending, atoms, unclosed):
    """TEXT[i] is the line break that ends a line with here-documents. Reads their bodies and
    returns the position of the line break that ends the last delimiter line (or the end)."""
    for delimiter, strip_tabs, literal, start in pending:
        closed = False
        while i < len(text):
            begin = i + 1
            end = text.find("\n", begin)
            if end < 0:
                end = len(text)
            line = text[begin:end]
            i = end
            body = line.lstrip("\t") if strip_tabs else line
            if body.rstrip(" \t") == delimiter:
                closed = True
                break
            for m in PLACEHOLDER.finditer(line):
                atoms.append((begin + m.start(), m.group(0), None if literal else "in a here-document"))
        if not closed:
            unclosed.append((start, "<<"))
    del pending[:]
    return i


def scan(text):
    """Reads TEXT, the lines of one block, as shell text. Returns (atoms, unclosed): atoms is a list
    of (position, placeholder, where), where is None for a placeholder that is fine; unclosed is a
    list of (position, opener) for what opens in the block and does not close."""
    stack = [["top", 0, 0, False]]  # kind, position of the opener, depth of ( in $(, arithmetic
    atoms = []
    pending = []
    unclosed = []
    n = len(text)
    i = 0
    while i < n:
        c = text[i]
        kind = stack[-1][0]
        if c == "<":
            m = PLACEHOLDER.match(text, i)
            if m:
                atoms.append((i, m.group(0), where_of(stack)))
                i = m.end()
                continue
            if kind in CODE and text.startswith("<<<", i):
                i += 3
                continue
            if kind in CODE and text.startswith("<<", i) and not stack[-1][3]:
                i = read_heredoc_operator(text, i, pending)
                continue
            i += 1
            continue
        if kind == "sq":
            if c == "'":
                stack.pop()
            i += 1
            continue
        if kind == "ansi":
            if c == "\\":
                i += 1 if text.startswith("<", i + 1) else 2
                continue
            if c == "'":
                stack.pop()
            i += 1
            continue
        if c == "\\":
            # The character after a backslash opens nothing; a placeholder there is still read.
            i += 1 if text.startswith("<", i + 1) else 2
            continue
        if kind == "dq":
            if c == '"':
                stack.pop()
                i += 1
                continue
        elif kind == "param":
            if c == "}":
                stack.pop()
                i += 1
                continue
            if c == '"':
                stack.append(["dq", i, 0, False])
                i += 1
                continue
            if c == "'" and not in_double_quotes(stack):
                stack.append(["sq", i, 0, False])
                i += 1
                continue
        else:  # a command
            if c == "'":
                stack.append(["sq", i, 0, False])
                i += 1
                continue
            if c == '"':
                stack.append(["dq", i, 0, False])
                i += 1
                continue
            if c == "#" and (i == 0 or text[i - 1] in " \t\n;&|()"):
                end = text.find("\n", i)
                i = n if end < 0 else end
                continue
            if c == "\n" and pending:
                i = read_heredoc_bodies(text, i, pending, atoms, unclosed)
                if i < n:
                    i += 1
                continue
            if kind == "cmd" and c == "(":
                stack[-1][2] += 1
                i += 1
                continue
            if kind == "cmd" and c == ")":
                stack[-1][2] -= 1
                if stack[-1][2] == 0:
                    stack.pop()
                i += 1
                continue
        if c == "$":
            if text.startswith("$(", i):
                stack.append(["cmd", i, 1, text.startswith("$((", i)])
                i += 2
                continue
            if text.startswith("${", i):
                stack.append(["param", i, 0, False])
                i += 2
                continue
            if text.startswith("$'", i) and kind in CODE:
                stack.append(["ansi", i, 0, False])
                i += 2
                continue
        if c == "`":
            if kind == "bt":
                stack.pop()
            else:
                stack.append(["bt", i, 0, False])
        i += 1
    for frame in stack[1:]:
        unclosed.append((frame[1], OPENER[frame[0]]))
    if pending:  # a here-document on the last line of the block: it has no body
        for _, _, _, start in pending:
            unclosed.append((start, "<<"))
    return atoms, unclosed


def findings_of(text):
    """The findings of a Markdown text: a list of (line number, line, placeholder, where), and the
    notes about blocks that could not be read to their end: a list of (line number, opener)."""
    findings = []
    notes = []
    for lines in blocks_of(text):
        block = "\n".join(line for _, line in lines)
        starts = [0]
        for _, line in lines[:-1]:
            starts.append(starts[-1] + len(line) + 1)
        atoms, unclosed = scan(block)
        for position, opener in sorted(unclosed):
            notes.append((lines[bisect.bisect_right(starts, position) - 1][0], opener))
        for position, placeholder, where in atoms:
            if where is None and unclosed:
                # Which quote is the stray one cannot be told, so nothing in the block is taken as fine.
                where = UNCLEAR
            if where is None:
                continue
            number, line = lines[bisect.bisect_right(starts, position) - 1]
            findings.append((number, line.strip(), placeholder, where))
    return findings, notes


def decode(data):
    """DATA as text. A byte that is not UTF-8 stays, as a lone surrogate; the CR of a CRLF line is
    taken away line by line, in blocks_of."""
    return data.decode("utf-8", errors="surrogateescape")


def read_file(path):
    try:
        with open(path, "rb") as handle:
            return decode(handle.read())
    except OSError as error:
        raise Failure("cannot read %s: %s" % (path, error.strerror or error))


def git(top, *args, **options):
    """The stdout of git run in TOP, as bytes, and its exit status. A failure of git ends the run,
    unless ok names its exit statuses that are answers. The repository is the one of TOP, whatever
    GIT_DIR says."""
    ok = options.get("ok", (0,))
    env = dict(os.environ)
    for name in ("GIT_DIR", "GIT_WORK_TREE", "GIT_INDEX_FILE"):
        env.pop(name, None)
    try:
        done = subprocess.run(["git", "-C", top] + list(args), stdout=subprocess.PIPE, stderr=subprocess.PIPE, env=env)
    except OSError as error:
        raise Failure("cannot run git: %s" % (error.strerror or error))
    if done.returncode not in ok:
        message = done.stderr.decode("utf-8", errors="replace").strip().split("\n")[0]
        raise Failure("git %s failed (exit %d): %s" % (args[0], done.returncode, message))
    return done.stdout, done.returncode


def names(data):
    return [os.fsdecode(name) for name in data.split(b"\0") if name]


def old_text(top, old, path):
    """The text of PATH in the commit OLD: "" when no regular file is there (nothing, a symbolic
    link, a directory, a submodule)."""
    out, _ = git(top, "--literal-pathspecs", "ls-tree", "-z", old, "--", path)
    for entry in out.split(b"\0"):
        if not entry:
            continue
        meta, _, name = entry.partition(b"\t")
        if os.fsdecode(name) != path:
            continue
        mode, kind, sha = meta.decode("ascii").split()[:3]
        if kind != "blob" or mode == "120000":
            return ""
        blob, _ = git(top, "cat-file", "blob", sha)
        return decode(blob)
    return ""


def as_spelled(top, relative, given):
    """RELATIVE as its parts are spelled in their directories. A file system that ignores case
    finds SKILL.MD for SKILL.md; git does not, and would take the file for a new one."""
    parts = []
    here = top
    for part in relative.split(os.sep):
        try:
            entries = os.listdir(here)
        except OSError as error:
            raise Failure("cannot read %s: %s" % (here, error.strerror or error))
        if part not in entries:
            raise Failure("no file is spelled like this: %s (the names in %s differ in case or form)" % (given, here))
        parts.append(part)
        here = os.path.join(here, part)
    return "/".join(parts)


def say(line=""):
    """A line of the report, as UTF-8 whatever encoding the locale gives stdout."""
    sys.stdout.buffer.write((line + "\n").encode("utf-8", errors="backslashreplace"))


def complain(line):
    sys.stderr.buffer.write(("%s: %s\n" % (SELF, line)).encode("utf-8", errors="backslashreplace"))


def list_mode(paths):
    total = 0
    files = 0
    for path in paths:
        if os.path.islink(path):
            say("%s: a symbolic link, left out" % path)
            continue
        findings, notes = findings_of(read_file(path))
        files += 1
        for number, opener in notes:
            say("%s:%d: note: %s opens here and does not close in its block" % (path, number, opener))
        for number, line, placeholder, where in findings:
            total += 1
            say("%s:%d: %s %s" % (path, number, placeholder, where))
            say("    %s" % line)
    say("%s: %d placeholder(s) outside single quotes in %d file(s) (listed only)" % (SELF, total, files))
    return 0


def compare_mode(base, paths):
    out, status = git(os.curdir, "rev-parse", "--show-toplevel", ok=(0, 128))
    top = os.fsdecode(out).rstrip("\n") if status == 0 else ""
    if not top:
        raise Failure("not in a git working tree (run it inside the repository to check)")
    out, status = git(top, "rev-parse", "--verify", "--quiet", base + "^{commit}", ok=(0, 1))
    if status != 0 or not out.strip():
        raise Failure("not a commit: %s" % base)
    base_sha = out.decode("ascii").strip()
    out, status = git(top, "merge-base", base_sha, "HEAD", ok=(0, 1, 128))
    if status != 0 or not out.strip():
        raise Failure("%s and HEAD have no common ancestor (or HEAD has no commit yet)" % base)
    old = out.decode("ascii").strip()
    short, _ = git(top, "rev-parse", "--short", old)

    if paths:
        real_top = os.path.realpath(top)
        chosen = []
        for path in paths:
            real = os.path.join(os.path.realpath(os.path.dirname(path) or "."), os.path.basename(path))
            relative = os.path.relpath(real, real_top)
            if relative == os.pardir or relative.startswith(os.pardir + os.sep):
                raise Failure("%s is outside the working tree %s" % (path, top))
            if not os.path.lexists(os.path.join(top, relative)):
                raise Failure("no such file: %s" % path)
            if os.path.isdir(os.path.join(top, relative)) and not os.path.islink(os.path.join(top, relative)):
                raise Failure("%s is a directory: name its files, or give no path to take every changed *.md" % path)
            relative = as_spelled(real_top, relative, path)
            if relative not in chosen:
                chosen.append(relative)
    else:
        changed, _ = git(top, "diff", "--name-only", "-z", old, "--", "*.md")
        untracked, _ = git(top, "ls-files", "-z", "--others", "--exclude-standard", "--", "*.md")
        chosen = sorted(set(names(changed)) | set(names(untracked)))

    say("%s: old version: %s (the merge-base of %s and HEAD)" % (SELF, short.decode("ascii").strip(), base))
    added_total = 0
    kept_total = 0
    files = 0
    files_with_added = 0
    for path in chosen:
        full = os.path.join(top, path)
        if os.path.islink(full):
            say("%s: a symbolic link, left out" % path)
            continue
        if not os.path.exists(full):
            continue  # deleted: nothing is there now
        before = old_text(top, old, path)
        files += 1
        new_findings, notes = findings_of(read_file(full))
        old_findings, _ = findings_of(before)
        new_count = Counter((line, placeholder) for _, line, placeholder, _ in new_findings)
        old_count = Counter((line, placeholder) for _, line, placeholder, _ in old_findings)
        added = new_count - old_count
        kept_total += sum((new_count & old_count).values())
        if not added:
            continue
        files_with_added += 1
        count = sum(added.values())
        added_total += count
        say()
        say("%s: %d added" % (path, count))
        unclear = False
        seen = set()
        for number, line, placeholder, where in new_findings:
            key = (line, placeholder)
            if key not in added:
                continue
            unclear = unclear or where == UNCLEAR
            extra = ""
            if old_count[key] and key not in seen:
                extra = " (%d now, %d in the old version)" % (new_count[key], old_count[key])
            seen.add(key)
            say("  %d: %s %s%s" % (number, placeholder, where, extra))
            say("      %s" % line)
        if unclear:
            for number, opener in notes:
                say("  note: line %d: %s opens here and does not close in its block" % (number, opener))
    say()
    if added_total:
        say("%s: %d placeholder(s) outside single quotes added in %d file(s) (%d file(s) compared)"
            % (SELF, added_total, files_with_added, files))
        say("Write each inside single quotes ('<...>'; a ' in the value is written '\\''), or read the lines: what is")
        say("not a placeholder (an HTML tag, an address) may stay.")
        return 1
    say("%s: no placeholder was added outside single quotes (%d file(s) compared; %d were there before and still are)"
        % (SELF, files, kept_total))
    return 0


def main(argv):
    parser = argparse.ArgumentParser(prog=SELF, add_help=False, allow_abbrev=False)
    parser.add_argument("-h", "--help", action="store_true")
    parser.add_argument("--base", default="origin/main")
    parser.add_argument("--list", action="store_true", dest="listing")
    parser.add_argument("paths", nargs="*")
    args = parser.parse_args(argv)
    if args.help:
        sys.stdout.buffer.write(__doc__.encode("utf-8"))
        return 0
    if args.listing:
        if not args.paths:
            raise Failure("--list needs at least one file (see --help)")
        return list_mode(args.paths)
    if not args.base or args.base.startswith("-"):
        raise Failure("--base needs a ref, not '%s'" % args.base)
    return compare_mode(args.base, args.paths)


def run():
    try:
        status = main(sys.argv[1:])
        sys.stdout.flush()
    except Failure as failure:
        complain(str(failure))
        status = 2
    except BrokenPipeError:
        # The reader went away: the verdict was not delivered. Keep the interpreter from
        # reporting the same failure again when it closes stdout.
        os.dup2(os.open(os.devnull, os.O_WRONLY), sys.stdout.fileno())
        status = 2
    except KeyboardInterrupt:
        status = 130
    except Exception as error:  # never 1 for a failure
        complain("%s: %s" % (type(error).__name__, error))
        status = 2
    return status


if __name__ == "__main__":
    sys.exit(run())
