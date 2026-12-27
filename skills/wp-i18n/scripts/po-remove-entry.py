#!/usr/bin/env python3
"""Remove translatable strings whose code was deleted from a .pot and .po
files by hand, rebuild each .mo, and check that each .mo lost exactly those
strings.

A feature PR that deletes code should drop its strings without regenerating
the translation files (`msgmerge` against an old .pot rewraps the whole .po).
This script removes only the entries named:

  * refuses while the string is still used: a gettext call in the PHP files
    (`git grep`, skipping vendor/, node_modules/, test/ and tests/ like
    `wp i18n make-pot`), or a referenced file that still has the text when
    the reference is not a PHP line (a built script, block.json, the plugin
    header);
  * deletes each entry's lines and one blank line next to it, nothing else;
  * rebuilds the .mo with `msgfmt` and compares it with the old .mo entry by
    entry; any difference besides the removed strings means the old .mo was
    not built from this .po, and nothing is written.

Nothing is written unless every check passes. Exit codes: 0 done (or would be
done, with --dry-run); 1 refused or a check failed, nothing written; 2 usage or
setup error.

Requires python3 and GNU gettext (msgfmt).
"""

import argparse
import json
import os
import re
import shutil
import subprocess
import sys
import tempfile

sys.dont_write_bytecode = True  # no __pycache__ next to the skill
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from po_common import (  # noqa: E402
    CONTEXT_CALLS, GETTEXT_CALLS, PoFile, Refused, SetupError, check_syntax, find_refs,
    first_line, git_toplevel, mo_drift, mo_key_of, php_literals, quote, read_mo, run, short,
)

# How many lines from a call's line its context argument is looked for in.
CONTEXT_WINDOW = 4
NAME_RE = re.compile(r"\b(" + "|".join(GETTEXT_CALLS) + r")\s*\(")
SCRIPT_EXTENSIONS = (".js", ".jsx", ".mjs", ".ts", ".tsx")


def label(msgid, ctx):
    text = quote(short(msgid.encode("utf-8")))
    return text if ctx is None else "%s (context %s)" % (text, quote(ctx))


def entry_key(e):
    return mo_key_of(e.msgid, e.ctx, e.plural)


# ---- removing ----------------------------------------------------------------

def without_entries(po, entries):
    """The file's text with each entry's lines and the blank line after it
    removed. An entry at the end of the file has none after it: the blank
    line before it then ends the file, and is stripped."""
    lines = po.lines
    drop = set()
    for e in entries:
        drop.update(range(e.start, e.end))
        if e.end < len(lines) and lines[e.end].strip() == "":
            drop.add(e.end)
    kept = [line for i, line in enumerate(lines) if i not in drop]
    if lines and lines[-1].strip() != "":
        while kept and kept[-1].strip() == "":
            kept.pop()
    if lines and not lines[-1].endswith("\n") and kept:
        kept[-1] = kept[-1].rstrip("\r\n")
    return "".join(kept)


# ---- still used? ---------------------------------------------------------------

def call_name(lines, line, msgid):
    """The gettext function of the call reported at `line` (1-based), or None."""
    text = lines[line - 1] if 0 < line <= len(lines) else ""
    heads = [first_line(l) for l in php_literals(msgid)]
    at = min([text.find(h) for h in heads if h in text] or [len(text)])
    names = [m.group(1) for m in NAME_RE.finditer(text) if m.start() < at]
    return names[-1] if names else None


def text_forms(msgid):
    """How the string can appear in a file that is not PHP source."""
    return {
        msgid,
        json.dumps(msgid)[1:-1],
        json.dumps(msgid, ensure_ascii=False)[1:-1],
        msgid.replace("'", "\\'"),
    }


def in_git_work_tree(path):
    proc = subprocess.run(["git", "-C", path, "rev-parse", "--is-inside-work-tree"],
                          stdout=subprocess.PIPE, stderr=subprocess.PIPE, universal_newlines=True)
    return proc.returncode == 0 and proc.stdout.strip() == "true"


def read_lines(path):
    try:
        with open(path, encoding="utf-8", errors="replace") as fh:
            return fh.read().split("\n")
    except OSError:
        return None


def uses_of(root, msgid, ctx, refs):
    """(uses, notes) for one entry: where its string is still used, and what
    looks like it but is another entry or not a gettext call."""
    uses = []
    notes = []
    hits, loose = find_refs(root, msgid)
    for path, line in hits:
        lines = read_lines(os.path.join(root, path)) or []
        name = call_name(lines, line, msgid)
        where = "%s:%d" % (path, line)
        if name is None:
            uses.append("%s: a gettext call" % where)
        elif ctx is None and name in CONTEXT_CALLS:
            notes.append("%s calls %s() with a context: another entry, not this one" % (where, name))
        elif ctx is not None and name not in CONTEXT_CALLS:
            notes.append("%s calls %s() without a context: another entry, not this one" % (where, name))
        elif ctx is not None:
            nearby = "\n".join(lines[line - 1:line - 1 + CONTEXT_WINDOW])
            if any(l in nearby for l in php_literals(ctx)):
                uses.append("%s: %s()" % (where, name))
            else:
                notes.append("%s calls %s() without the context %s in the next %d lines: "
                             "taken as another context" % (where, name, quote(ctx), CONTEXT_WINDOW))
        else:
            uses.append("%s: %s()" % (where, name))
    for where in loose:
        notes.append("%s has the string, but not as the first argument of a gettext call" % where)
    # A reference that is not a PHP line (a built script, block.json, the
    # plugin header) is not found by the PHP search: look in that file.
    for path in sorted({p for p, line in refs if line is None or not p.endswith(".php")}):
        lines = read_lines(os.path.join(root, path))
        if lines is None:
            notes.append("%s (referenced) is not under %s: fine if it was deleted; if the references are "
                         "relative to another directory, pass --source-root" % (path, root))
            continue
        text = "\n".join(lines)
        if any(form in text for form in text_forms(msgid)):
            uses.append("%s: the referenced file still has the text" % path)
    return uses, notes


# ---- main ----------------------------------------------------------------------

def main(argv):
    p = argparse.ArgumentParser(
        description="Remove strings whose code was deleted from a .pot and .po files, rebuild each .mo, "
                    "and check the .mo diff.",
    )
    p.add_argument("--msgid", action="append", required=True,
                   help="a source string to remove, as PHP passes it (unescaped); repeatable")
    p.add_argument("--context", help="msgctxt of the entries (_x / _nx); applies to every --msgid")
    p.add_argument("--pot", help="template to remove the entries from")
    p.add_argument("--po", action="append", default=[], help="translation to remove them from; repeatable")
    p.add_argument("--mo", help="compiled file to rebuild, with one --po (default: the .po with .mo)")
    p.add_argument("--no-mo", action="store_true", help="do not rebuild the .mo")
    p.add_argument("--source-root", help="directory references are relative to (default: the git top level)")
    p.add_argument("--allow-used", action="store_true",
                   help="remove the entries even where the string still seems to be used")
    p.add_argument("--accept-mo-drift", action="store_true",
                   help="write the rebuilt .mo even when it differs from the old one by more than the removed entries")
    p.add_argument("--dry-run", action="store_true", help="print what would change; write nothing")
    args = p.parse_args(argv)

    msgids = list(dict.fromkeys(args.msgid))
    if not args.pot and not args.po:
        raise SetupError("give --pot, --po or both")
    if any(m == "" for m in msgids):
        raise SetupError("--msgid must not be empty (that is the header)")
    if args.mo and len(args.po) != 1:
        raise SetupError("--mo needs exactly one --po")
    if args.mo and args.no_mo:
        raise SetupError("--mo and --no-mo exclude each other")
    if args.mo and not os.path.exists(args.mo):
        raise SetupError("--mo: %s does not exist" % args.mo)
    if shutil.which("msgfmt") is None:
        raise SetupError("msgfmt not found (install GNU gettext, e.g. brew install gettext)")

    files = []
    for kind, path in ([("pot", args.pot)] if args.pot else []) + [("po", x) for x in args.po]:
        f = PoFile(path)
        if f.charset() not in (None, "UTF-8"):
            raise SetupError("%s is not UTF-8" % path)
        files.append((kind, f))

    # The entries.
    report = []
    found = {m: [] for m in msgids}     # msgid -> [(kind, PoFile, Entry)]
    for kind, f in files:
        for m in msgids:
            e = f.find(m, args.context)
            if e is not None:
                if e.msgid_lines > 1:
                    raise Refused("%s:%d-%d holds more than one entry with no blank line between them; "
                                  "separate them by hand first" % (f.path, e.start + 1, e.end))
                found[m].append((kind, f, e))
                continue
            others = [x.ctx for x in f.live_entries() if x.msgid == m]
            why = ""
            if others:
                why = " (it has it %s; pass --context)" % ", ".join(
                    "without a context" if c is None else "with the context %s" % quote(c) for c in others)
            elif any(line.rstrip("\r\n") == "#~ msgid " + quote(m) for line in f.lines):
                why = " (only as an obsolete #~ entry)"
            report.append("%s: %s has no entry %s; left alone%s" % (kind.ljust(3), f.path, label(m, args.context), why))
    missing = [m for m in msgids if not found[m]]
    if missing:
        raise Refused("no file given has an entry %s; check the string (and --context)\n%s"
                      % (", ".join(label(m, args.context) for m in missing), "\n".join(report)))

    # Still used?
    root = args.source_root or git_toplevel()
    if root is not None and not in_git_work_tree(root):
        if not args.allow_used:
            raise SetupError("--source-root %s is not in a git repository: the check for uses runs git grep. "
                             "Run it inside the plugin's repository, or pass --allow-used to skip the check" % root)
        root = None
    if root is None and not args.allow_used:
        raise SetupError("not in a git repository: the check for uses runs git grep. Run it inside the plugin's "
                         "repository, or pass --allow-used to skip the check")
    uses = []
    if root is not None:
        for m in msgids:
            refs = sorted({r for _, _, e in found[m] for r in e.refs}, key=lambda r: (r[0], r[1] or 0))
            u, notes = uses_of(root, m, args.context, refs)
            uses += ["%s: %s" % (label(m, args.context), x) for x in u]
            report += ["note: %s: %s" % (label(m, args.context), x) for x in notes]
    if uses and not args.allow_used:
        raise Refused("still used:\n  %s\nRemove the code first, or pass --allow-used if these are not uses "
                      "of the entries." % "\n  ".join(uses))
    report += ["note: still used, removed anyway (--allow-used): %s" % x for x in uses]

    tmp = tempfile.mkdtemp(prefix="po-remove-entry-")
    try:
        writes = []   # (path, text or None, source file for binary copy or None)
        script_refs = False
        for n, (kind, f) in enumerate(files):
            entries = [e for m in msgids for k, g, e in found[m] if g is f]
            if not entries:
                continue
            text = without_entries(f, entries)
            for e in entries:
                report.append("%s: removed %s from %s (line %d)" % (kind.ljust(3), label(e.msgid, e.ctx), f.path, e.start + 1))
                report.append("".join("     | " + l for l in f.lines[e.start:e.end]).rstrip("\r\n"))
                script_refs = script_refs or any(path.endswith(SCRIPT_EXTENSIONS) for path, _ in e.refs)
            writes.append((f.path, text, None))
            if kind == "pot" or args.no_mo:
                check_syntax(text, tmp, "%d-%s" % (n, os.path.basename(f.path)), "with the entries removed")
                continue
            mo = args.mo or re.sub(r"\.po$", "", f.path) + ".mo"
            if not os.path.exists(mo):
                check_syntax(text, tmp, "%d-%s" % (n, os.path.basename(f.path)), "with the entries removed")
                report.append("mo:  %s does not exist; nothing rebuilt" % mo)
                continue
            new_po = os.path.join(tmp, "%d-new.po" % n)
            new_mo = os.path.join(tmp, "%d-new.mo" % n)
            with open(new_po, "w", encoding="utf-8", newline="") as fh:
                fh.write(text)
            run(["msgfmt", "-o", new_mo, new_po], "msgfmt could not compile %s with the entries removed" % f.path)
            before = read_mo(mo)
            after = read_mo(new_mo)
            removed = {entry_key(e) for e in entries}
            if any(k in after for k in removed):
                raise Refused("the rebuilt .mo still has a removed entry")
            drift = mo_drift(before, after, removed=removed)
            if drift and not args.accept_mo_drift:
                raise Refused(
                    "the rebuilt %s differs from the old one by more than the removed entries, so the old "
                    ".mo was not built from this .po:\n%s\nNothing was written. Rebuild the .mo from the .po "
                    "in its own commit first, or pass --accept-mo-drift to include those changes."
                    % (mo, "\n".join(drift))
                )
            absent = len([k for k in removed if k not in before])
            what = "the removed entries" if not absent else (
                "the removed entries (%d of them %s not in the old .mo: untranslated or fuzzy)"
                % (absent, "was" if absent == 1 else "were"))
            if drift:
                report.append("mo:  rebuilt %s; besides %s it also changes %d other entries (--accept-mo-drift):\n%s"
                              % (mo, what, len(drift), "\n".join(drift)))
            else:
                report.append("mo:  rebuilt %s; it differs from the old one by exactly %s" % (mo, what))
            writes.append((mo, None, new_mo))
            l10n = re.sub(r"\.po$", "", f.path) + ".l10n.php"
            if os.path.exists(l10n):
                report.append("note: WordPress 6.5+ loads %s instead of the .mo; regenerate it with "
                              "`wp i18n make-php %s`" % (l10n, os.path.dirname(f.path) or "."))
        if script_refs:
            report.append("note: a removed entry was used by a script: its {domain}-{locale}-{md5}.json still has it; "
                          "run `wp i18n make-json` or remove the key by hand")

        for line in report:
            print(line)
        if args.dry_run:
            print("dry run: nothing written")
            return 0
        for path, text, source in writes:
            if text is not None:
                with open(path, "w", encoding="utf-8", newline="") as fh:
                    fh.write(text)
            else:
                shutil.copyfile(source, path)
        print("written: " + " ".join(w[0] for w in writes))
        return 0
    finally:
        shutil.rmtree(tmp, ignore_errors=True)


if __name__ == "__main__":
    try:
        sys.exit(main(sys.argv[1:]))
    except Refused as exc:
        print("refused: %s" % exc, file=sys.stderr)
        sys.exit(1)
    except SetupError as exc:
        print("error: %s" % exc, file=sys.stderr)
        sys.exit(2)
