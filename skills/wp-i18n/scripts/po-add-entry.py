#!/usr/bin/env python3
"""Add one translatable string to a .pot and a .po by hand, rebuild the .mo,
and check that the .mo changed by exactly that string.

Inside a feature PR, `msgmerge --update` against a .pot that has not been
regenerated for a while drops long-obsolete entries and rewraps the whole .po,
so one new string becomes a diff of 1000+ lines. This script adds only the new
entry instead:

  * finds where the string is used (in the PHP files, skipping vendor/,
    node_modules/, test/ and tests/ like `wp i18n make-pot`), unless --ref is
    given;
  * inserts the entry next to the entry with the nearest earlier reference in
    the same source file, in each file's own style: one `#:` line per
    reference and no wrapping for a WP-CLI .pot, gettext wrapping at 79
    columns (`msgcat`) for a .po that Poedit or msgmerge wrapped;
  * adds `#, php-format` when the string has a sprintf placeholder, as
    `wp i18n make-pot` does, and checks the translation's placeholders with
    `msgfmt --check-format`;
  * rebuilds the .mo with `msgfmt` and compares it with the old .mo entry by
    entry; any difference besides the new string means the old .mo was not
    built from this .po, and nothing is written.

Nothing is written unless every check passes. Exit codes: 0 done (or would be
done, with --dry-run); 1 refused or a check failed, nothing written; 2 usage or
setup error.

Requires python3 and GNU gettext (msgfmt, msgcat).
"""

import argparse
import os
import re
import shutil
import sys
import tempfile

sys.dont_write_bytecode = True  # no __pycache__ next to the skill
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from po_common import (  # noqa: E402
    PoFile, Refused, SetupError, check_syntax, find_refs, git_toplevel, mo_drift, mo_key_of,
    parse_ref, quote, read_mo, run, short,
)

# Port of WP-CLI i18n-command's SPRINTF_PLACEHOLDER_REGEX, which decides
# whether `wp i18n make-pot` writes `#, php-format`.
PLACEHOLDER_RE = re.compile(
    r"(?<!%)(%(?:[0-9]+\$)?[+-]?"
    r"(?:(?:0|'.)?-?[0-9]*(?:\.[0-9]+)?|(?:[ ])?-?[0-9]+(?:\.[0-9]+)?)"
    r"[bcdeEfFgGosuxX])"
)


# ---- the entry -------------------------------------------------------------

def po_string(keyword, text, wp_cli):
    """`keyword "text"`, on a line of its own per line break as gettext and
    WP-CLI write it. WP-CLI alone counts the empty piece after a last break."""
    *lines, last = text.split("\n")
    pieces = [line + "\n" for line in lines] + ([last] if last or wp_cli else [])
    if len(pieces) < 2:
        return [keyword + " " + quote(text)]
    return [keyword + ' ""'] + [quote(piece) for piece in pieces]


def entry_lines(args, refs, msgstrs, flag, wp_cli=False):
    out = []
    if args.comment:
        out += ["#. " + c for c in args.comment.split("\n")]
    for path, line in refs:
        out.append("#: %s" % path if line is None else "#: %s:%d" % (path, line))
    if flag:
        out.append("#, php-format")
    if args.context is not None:
        out += ["msgctxt " + quote(args.context)] if wp_cli else po_string("msgctxt", args.context, wp_cli)
    out += po_string("msgid", args.msgid, wp_cli)
    if args.msgid_plural is not None:
        out += po_string("msgid_plural", args.msgid_plural, wp_cli)
        for i, s in enumerate(msgstrs):
            out += po_string("msgstr[%d]" % i, s, wp_cli)
    else:
        out += po_string("msgstr", msgstrs[0], wp_cli)
    return out


def mini_po(block_lines, extra_header=""):
    return (
        'msgid ""\nmsgstr ""\n"Content-Type: text/plain; charset=UTF-8\\n"\n'
        + extra_header + "\n" + "\n".join(block_lines) + "\n"
    )


def gettext_wrap(block_lines, tmp):
    """Rewrap the entry the way msgmerge/Poedit do (79 columns)."""
    src = os.path.join(tmp, "wrap-in.po")
    dst = os.path.join(tmp, "wrap-out.po")
    with open(src, "w", encoding="utf-8") as fh:
        fh.write(mini_po(block_lines))
    run(["msgcat", "--width=79", "-o", dst, src], "msgcat could not wrap the new entry")
    with open(dst, encoding="utf-8") as fh:
        blocks = fh.read().strip("\n").split("\n\n")
    return blocks[-1].split("\n")


def mo_key(args):
    return mo_key_of(args.msgid, args.context, args.msgid_plural)


# ---- helpers -----------------------------------------------------------------

def describe(e, how, path):
    if e is None:
        return "at the end of %s" % path
    if e.obsolete:
        return "before the obsolete (#~) entries (line %d)" % (e.start + 1)
    return "%s %s (line %d)" % (how, quote(short(e.msgid.encode("utf-8"))), e.start + 1)


def main(argv):
    p = argparse.ArgumentParser(
        description="Add one string to a .pot and a .po by hand, rebuild the .mo, and check the .mo diff.",
    )
    p.add_argument("--msgid", required=True, help="the source string, as PHP passes it (unescaped)")
    p.add_argument("--msgid-plural", help="plural source string (_n / _nx)")
    p.add_argument("--context", help="msgctxt (_x / _nx)")
    p.add_argument("--comment", help='translator comment, e.g. "translators: %%s: order number"')
    p.add_argument("--ref", action="append", default=[], metavar="PATH:LINE",
                   help="source reference; repeatable (default: search the PHP files)")
    p.add_argument("--source-root", help="directory references are relative to (default: the git top level)")
    p.add_argument("--pot", help="template to add the entry to (left alone if it already has the entry)")
    p.add_argument("--po", help="translation to add the entry to (must not have it yet)")
    p.add_argument("--msgstr", action="append", default=[],
                   help="the translation; with --msgid-plural, once per plural form")
    p.add_argument("--mo", help="compiled file to rebuild (default: the .po with .mo)")
    p.add_argument("--no-mo", action="store_true", help="do not rebuild the .mo")
    p.add_argument("--after", metavar="MSGID", help="insert after this existing msgid instead of by reference")
    p.add_argument("--accept-mo-drift", action="store_true",
                   help="write the rebuilt .mo even when it differs from the old one by more than the new entry")
    p.add_argument("--dry-run", action="store_true", help="print what would change; write nothing")
    args = p.parse_args(argv)

    if not args.pot and not args.po:
        raise SetupError("give --pot, --po or both")
    if args.po and not args.msgstr:
        raise SetupError("--po needs --msgstr")
    if not args.po and args.msgstr:
        raise SetupError("--msgstr needs --po")
    if any(s == "" for s in args.msgstr):
        raise SetupError("--msgstr must not be empty (msgfmt leaves untranslated entries out of the .mo)")
    if args.msgid == "":
        raise SetupError("--msgid must not be empty")
    for tool in ["msgfmt"] + (["msgcat"] if args.po else []):
        if shutil.which(tool) is None:
            raise SetupError("%s not found (install GNU gettext, e.g. brew install gettext)" % tool)

    # References.
    if args.ref:
        refs = [parse_ref(r) for r in args.ref]
    else:
        root = args.source_root
        if root is None:
            root = git_toplevel()
            if root is None:
                raise SetupError("not in a git repository; pass --ref or --source-root")
        refs, loose = find_refs(root, args.msgid)
        for where in loose:
            print("note: %s has the string, but not as the first argument of a gettext call "
                  "(a call in a comment or a string is not one); not used" % where)
        if not refs:
            raise SetupError("could not find %s in a gettext call in the PHP files under %s; pass --ref PATH:LINE"
                             % (quote(args.msgid), root))
    flag = bool(PLACEHOLDER_RE.search(args.msgid) or
                (args.msgid_plural is not None and PLACEHOLDER_RE.search(args.msgid_plural)))

    tmp = tempfile.mkdtemp(prefix="po-add-entry-")
    try:
        writes = []   # (path, text or None, source file for binary copy or None)
        report = []

        # .pot
        if args.pot:
            pot = PoFile(args.pot)
            if pot.charset() not in (None, "UTF-8"):
                raise SetupError("%s is not UTF-8" % args.pot)
            if pot.find(args.msgid, args.context) is not None:
                report.append("pot: %s already has this entry; left alone" % args.pot)
            else:
                n = 2 if args.msgid_plural is not None else 1
                lines = entry_lines(args, refs, [""] * n, flag, wp_cli=True)
                if pot.is_width_wrapped():
                    lines = gettext_wrap(lines, tmp)
                index, near, how = pot.position_for(refs, args.after)
                text = pot.with_block(lines, index, how)
                check_syntax(text, tmp, os.path.basename(args.pot))
                writes.append((args.pot, text, None))
                report.append("pot: added to %s %s" % (args.pot, describe(near, how, args.pot)))
                report.append("\n".join("     | " + l for l in lines))

        # .po and .mo
        if args.po:
            po = PoFile(args.po)
            if po.charset() not in (None, "UTF-8"):
                raise SetupError("%s is not UTF-8" % args.po)
            existing = po.find(args.msgid, args.context)
            if existing is not None:
                raise Refused("%s already has this entry (msgstr %s); edit it by hand"
                              % (args.po, quote(existing.msgstrs.get(0, ""))))
            if args.msgid_plural is not None and len(args.msgstr) != po.nplurals():
                raise SetupError("%s has nplurals=%d; give --msgstr %d times"
                                 % (args.po, po.nplurals(), po.nplurals()))
            if args.msgid_plural is None and len(args.msgstr) != 1:
                raise SetupError("give --msgstr once (or use --msgid-plural)")
            lines = entry_lines(args, refs, args.msgstr, flag)
            if po.is_width_wrapped():
                lines = gettext_wrap(lines, tmp)
            # Check the translation's placeholders against the source on the
            # entry alone, so an old problem elsewhere in the file can't block it.
            check_format(lines, po, tmp)
            index, near, how = po.position_for(refs, args.after)
            text = po.with_block(lines, index, how)
            new_po = os.path.join(tmp, "new.po")
            with open(new_po, "w", encoding="utf-8", newline="") as fh:
                fh.write(text)
            writes.append((args.po, text, None))
            report.append("po:  added to %s %s" % (args.po, describe(near, how, args.po)))
            report.append("\n".join("     | " + l for l in lines))

            if not args.no_mo:
                mo = args.mo or re.sub(r"\.po$", "", args.po) + ".mo"
                new_mo = os.path.join(tmp, "new.mo")
                run(["msgfmt", "-o", new_mo, new_po], "msgfmt could not compile %s with the new entry" % args.po)
                after = read_mo(new_mo)
                expected_key = mo_key(args)
                expected_value = "\x00".join(args.msgstr).encode("utf-8")
                if after.get(expected_key) != expected_value:
                    raise Refused("the rebuilt .mo does not have the new entry as expected")
                if os.path.exists(mo):
                    before = read_mo(mo)
                    drift = mo_drift(before, after, added={expected_key})
                    if drift and not args.accept_mo_drift:
                        raise Refused(
                            "the rebuilt %s differs from the old one by more than the new entry, so the old "
                            ".mo was not built from this .po:\n%s\nNothing was written. Rebuild the .mo from "
                            "the .po in its own commit first, or pass --accept-mo-drift to include those "
                            "changes." % (mo, "\n".join(drift))
                        )
                    if drift:
                        report.append("mo:  rebuilt %s; it also changes %d other entries (--accept-mo-drift):\n%s"
                                      % (mo, len(drift), "\n".join(drift)))
                    else:
                        report.append("mo:  rebuilt %s; it differs from the old one by exactly the new entry" % mo)
                else:
                    report.append("mo:  created %s (there was no .mo to compare with)" % mo)
                writes.append((mo, None, new_mo))
                l10n = re.sub(r"\.po$", "", args.po) + ".l10n.php"
                if os.path.exists(l10n):
                    report.append("note: WordPress 6.5+ loads %s instead of the .mo; regenerate it with "
                                  "`wp i18n make-php %s`" % (l10n, os.path.dirname(args.po) or "."))

        print("references: " + " ".join("%s:%s" % (p_, l) if l is not None else p_ for p_, l in refs))
        if flag:
            print("flag: php-format (the string has a sprintf placeholder)")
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


def check_format(lines, po, tmp):
    plural = po.header_value("Plural-Forms")
    extra = '"Plural-Forms: %s\\n"\n' % plural if plural else ""
    path = os.path.join(tmp, "entry.po")
    with open(path, "w", encoding="utf-8") as fh:
        fh.write(mini_po(lines, extra))
    run(["msgfmt", "--check-format", "-o", os.devnull, path],
        "msgfmt --check-format rejected the translation (its placeholders must match the source)")


if __name__ == "__main__":
    try:
        sys.exit(main(sys.argv[1:]))
    except Refused as exc:
        print("refused: %s" % exc, file=sys.stderr)
        sys.exit(1)
    except SetupError as exc:
        print("error: %s" % exc, file=sys.stderr)
        sys.exit(2)
