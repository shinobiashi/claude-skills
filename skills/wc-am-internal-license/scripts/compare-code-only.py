#!/usr/bin/env python3
"""Compare code_only() of generate.py with PHP's own tokenizer (token_get_all). Run it after changing code_only().

Usage:
  compare-code-only.py combos [--pieces N | --random N [--seed N]] [options]
  compare-code-only.py files DIR_OR_FILE... [options]

combos builds PHP from pieces that are easy to misread (nested strings, comments, heredocs, non-ASCII labels, ...) in
a `{$...}` or `${...}` of a string or heredoc: every sequence of up to N pieces (--pieces, 2 by default), or N random
sequences of 3 or 4 pieces (--random; the same --seed gives the same ones). Each sequence is tried in 30 places.
files compares every .php file under the directories, each file once, whatever its names. A directory that you name may
be a link; links to directories under it are not followed.

Options:
  --new FILE   the generate.py to check (default: the one beside this script)
  --old FILE   another generate.py: says what the new one fixed and what it broke, too
  --php FILE   the PHP to compare with (default: php in PATH). 8.0 or later, with the tokenizer extension
  --jobs N     processes at the same time (default: CPUs - 2, 1 to 8)
  --show N     differences to print of each kind (default: 10)

Only valid PHP is compared (token_get_all with TOKEN_PARSE, short_open_tag=1); files lists what is not. code_only() gets
a source as generate.py reads it: CRLF and CR as LF, and U+FFFD for bytes that are not UTF-8. PHP gets the bytes, with
the same newlines.

Not in the pieces, since code_only() is known to misread them (PR #60): `<?` without a space or `php` after it, data
after `__halt_compiler();`, and in the `{$...}` of a heredoc's own text, a line that starts with the heredoc's label.

Exit status: 0 the new version agrees with PHP everywhere, 1 it differs somewhere (also when something else could not be
compared: that is listed), 2 anything else: bad usage, no PHP, nothing to compare, or no difference found but a source
could not be read or PHP failed on it. 129, 130, 131 and 143: stopped by SIGHUP, SIGINT, SIGQUIT and SIGTERM.
"""

import argparse
import codecs
import collections
import concurrent.futures
import importlib.util
import itertools
import multiprocessing
import os
import random
import shutil
import signal
import subprocess
import sys

# The generate.py files are imported from where they are: leave no __pycache__ beside them.
sys.dont_write_bytecode = True

HERE = os.path.dirname(os.path.abspath(__file__))
PHP_MASK = os.path.join(HERE, "php-mask.php")
PHP_OPTIONS = ["short_open_tag=1", "memory_limit=2G", "error_reporting=0", "display_errors=0", "display_startup_errors=0"]
# PHP gets the sources in parts, each of at most this many sources and (but for one large source) bytes.
PART_SOURCES = 400
PART_BYTES = 8 * 1024 * 1024

PIECES = {
    "plain": "",
    "nest_dq": '["it\'s"]',
    "nest_sq": "['x\"y']",
    "brace_prop": "->{'b'}",
    "nest_interp": '["{$b["it\'s"]}"]',
    "cm_apos": " /* it's */ ",
    "cm_brace_open": " /* { */ ",
    "cm_brace_close": " /* } */ ",
    "cm_dq": ' /* " */ ',
    "cm_close_tag": " /* ?> it's */ ",
    "line_cm": " // it's\n",
    "line_cm_brace": ' // } "\n',
    "line_cm_block": " // /* it's\n",
    "hash_cm": ' # x"\n',
    "hash_cm_attr": " # #[ it's }\n",
    "doc_cm": " /** it's } */ ",
    "heredoc": "[<<<E\nit's\nE\n]",
    "heredoc_sp": "[<<< E\nit's }\nE\n]",
    "heredoc_q": '[<<<"E"\nit\'s "\nE\n]',
    "heredoc_indent": "[<<<E\n  it's\n  E\n]",
    "heredoc_same_line": "[<<<E\nit's\nE]",
    "heredoc_prefix": "[<<<E\nEX it's\nE\n]",
    "heredoc_interp": '[<<<E\n{$b["}"]} it\'s\nE\n]',
    "heredoc_nested": "[<<<E\n{$b[<<<F\nit's\nF\n]}\nE\n]",
    "heredoc_b": "[b<<<E\nit's\nE\n]",
    "heredoc_cm_label": "[<<<E\n/* it's\nE\n]",
    "nowdoc": "[<<<'E'\nit's {\nE\n]",
    "nowdoc_fake_interp": "[<<<'E'\n{$b[\"\nE\n]",
    "call_str": '->m("}")',
    "dollar_brace": "[${'b'}]",
    "arrow": '[(fn() => "{")()]',
    "attr": '[(#[A("it\'s")] fn() => 1)()]',
    "attr_cm": "[(#[A('//')] fn() => 1)()]",
    "attr_hash": "[(#[A] fn() => '#')()]",
    "attr_nl": "[(#[A]\n fn() => 1)()]",
    "closure": '[(function() { return "}"; })()]',
    "closure_cm": "[(function() { /* } */ return 1; })()]",
    "closure_hd": "[(function() { return <<<E\n}it's\nE; })()]",
    "str_cm": '["//"]',
    "str_block": "['/*']",
    "str_hash": '["#"]',
    "str_heredoc": '["<<<E\n"]',
    "bt": "[`echo it's`]",
    "match": "[match(1) { 1 => '}', default => \"{\" }]",
    "shift": "[1 << 2]",
    "qclose": "[$x ?: '?>']",
    "nullsafe": "?->b",
    "heredoc_nonascii": "[<<<\u00c9\nit's\n\u00c9\n]",
    "heredoc_nonascii_mixed": "[<<<E\u00e9\nit's }\nE\u00e9\n]",
    "nowdoc_nonascii": "[<<<'\u00c9'\nit's {\n\u00c9\n]",
    "heredoc_nonascii_noquote": "[<<<\u00c9\nx\n\u00c9\n]",
    "heredoc_simplevar": "[<<<E\n$b it's }\nE\n]",
    "heredoc_dollar_brace": "[<<<E\n${b} it's \"\nE\n]",
    "heredoc_escape": "[<<<E\nit's \\\nE\n]",
    "sq_interp_text": "['{$x']",
    "dq_escape": '["\\"}"]',
    "dq_simple_interp": '["$b it\'s"]',
    "bt_interp": "[`{$b[\"it's\"]}`]",
    "empty_heredoc": "[<<<E\nE\n]",
    "nested_cm_in_nested": '["{$b /* it\'s } */}"]',
}
OPENERS = ["{$a", "${a", "${ $a"]
CONTAINERS = {
    "dq": ('"x ', '} y"'),
    "bt": ("`x ", "} y`"),
    "hd": ("<<<X\nx ", "} y\nX"),
    "hdq": ('<<<"X"\nx ', "} y\nX"),
    "nest": ('"x {$c["w ', '} v"]} y"'),
}
TAILS = ["\n// Don't } \" $zz\n$t = 'q';\n", "\n$t = 'q'; /* it's */\n"]

# How one source turned out. `fixed` and `broken` need --old.
KINDS = ["broken", "both wrong", "differs", "fixed"]


class InputError(Exception):
    pass


class Stopped(BaseException):
    """A signal that ends the script. Not an Exception: a version under test must not swallow it."""


class Signals:
    """What stop() did, and how. While the pool runs it only notes the signal: raised inside concurrent.futures, Stopped
    could leave one of its locks taken, and the end of the pool would wait for that lock without end."""

    only_noted = False
    number = 0


# The sources ------------------------------------------------------------------------------------


def combo_items(pieces_max, random_count, seed):
    """Yield (label, pieces, source) for each sequence of pieces in each place."""
    names = list(PIECES)
    if random_count is None:
        sequences = itertools.chain.from_iterable(
            itertools.product(names, repeat=length) for length in range(pieces_max + 1)
        )
    else:
        rng = random.Random(seed)
        sequences = (tuple(rng.choice(names) for _ in range(rng.randint(3, 4))) for _ in range(random_count))
    for sequence in sequences:
        inner = "".join(PIECES[name] for name in sequence)
        for opener in OPENERS:
            for container, (before, after) in CONTAINERS.items():
                for number, tail in enumerate(TAILS, 1):
                    label = f"{'+'.join(sequence) or '(no piece)'} after {opener} in {container}, tail {number}"
                    yield label, sequence, "<?php\n$s = " + before + opener + inner + after + ";" + tail


def file_items(roots):
    """Return (the sorted paths of the .php files under the roots, the directories that could not be listed)."""
    paths, unlisted = set(), []
    for root in roots:
        if os.path.isfile(root):
            paths.add(root)
            continue
        if not os.path.isdir(root):
            raise InputError(f"{root} is not a directory or a file")
        for folder, _, names in os.walk(root, onerror=lambda error: unlisted.append(error.filename)):
            paths.update(os.path.join(folder, name) for name in names if name.endswith(".php"))
    return sorted(paths), sorted(set(unlisted))


def once(paths):
    """Yield (path, size) for each file once: a link, or another spelling where case is ignored, is the same file."""
    seen = set()
    for path in paths:
        try:
            info = os.stat(path)
        except OSError:
            yield path, 0  # read_source() cannot read it either, and it is reported.
            continue
        if (info.st_dev, info.st_ino) not in seen:
            seen.add((info.st_dev, info.st_ino))
            yield path, info.st_size


def read_source(path):
    """Return the bytes of a file with the newlines that generate.py sees (it opens files in text mode), or None."""
    try:
        # Not a FIFO or a device: opening one may wait without end.
        if not os.path.isfile(path):
            return None
        with open(path, "rb") as fh:
            return fh.read().replace(b"\r\n", b"\n").replace(b"\r", b"\n")
    except OSError:
        return None


def characters(source, mask):
    """Return (the source as generate.py reads it, the mask in the same characters). php-mask.php counts characters
    in valid UTF-8; in anything else it counts bytes, and errors="replace" makes one U+FFFD of one or more of them."""
    try:
        return source.decode("utf-8"), mask.decode("utf-8")
    except UnicodeDecodeError:
        pass
    replaced = []

    def replace(error):
        replaced.append((error.start, error.end))
        return "\ufffd", error.end

    codecs.register_error("compare-code-only", replace)
    text = source.decode("utf-8", "compare-code-only")
    ends, kept, at = dict(replaced), [], 0
    for char in text:
        end = ends.get(at) or at + len(char.encode("utf-8"))
        kept.append(char if mask[at:end] == source[at:end] else " ")
        at = end
    return text, "".join(kept)


# PHP --------------------------------------------------------------------------------------------


def run_php(php, sources):
    """Return (PHP version, the masks PHP wrote before it ended, its stderr). A mask is None when the source is not
    valid PHP. There are fewer masks than sources when PHP failed on the one after the last mask."""
    command = [php]
    for option in PHP_OPTIONS:
        command += ["-d", option]
    try:
        done = subprocess.run(
            command + [PHP_MASK],
            input=b"".join(b"%d\n%s" % (len(source), source) for source in sources),
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
        )
    except OSError as error:
        raise InputError(f"cannot run {php}: {error.strerror}")
    note = done.stderr.decode("utf-8", "replace").strip()
    head, newline, rest = done.stdout.partition(b"\n")
    if not newline or not head.startswith(b"php-mask "):
        raise InputError(f"{php} did not run {os.path.basename(PHP_MASK)} (exit {done.returncode}): {note or head[:200]!r}")
    masks, at = [], 0
    while at < len(rest):
        end = rest.find(b"\n", at)
        size = rest[at:end] if end >= 0 else b""
        if size == b"-":
            masks.append(None)
            at = end + 1
        elif size.isdigit() and end + 1 + int(size) <= len(rest):
            at = end + 1 + int(size)
            masks.append(rest[end + 1 : at])
        else:
            break  # PHP ended inside this one.
    if len(masks) > len(sources) or (len(masks) == len(sources) and done.returncode != 0):
        raise InputError(f"{php} gave {len(masks)} masks for {len(sources)} sources (exit {done.returncode}): {note}")
    return head[len(b"php-mask ") :].decode("ascii", "replace"), masks, note


def php_masks(php, sources):
    """Return a mask, None (not valid PHP) or an Exception (PHP failed on it) for each source."""
    masks = []
    while len(masks) < len(sources):
        _, got, note = run_php(php, sources[len(masks) :])
        masks += got
        if len(masks) < len(sources):
            masks.append(RuntimeError(note or "it ended without a message"))
    return masks


# The comparison ---------------------------------------------------------------------------------

LOADED = {}


def load_code_only(path):
    """Return code_only() of a generate.py."""
    if path not in LOADED:
        try:
            spec = importlib.util.spec_from_file_location(f"generate_{len(LOADED)}", path)
            if spec is None:
                raise ImportError("not a .py file")
            module = importlib.util.module_from_spec(spec)
            spec.loader.exec_module(module)
            LOADED[path] = module.code_only
        except (Exception, SystemExit) as error:
            raise InputError(f"cannot read code_only() from {path}: {type(error).__name__}: {error}")
    return LOADED[path]


def difference(code_only, text, mask):
    """Return None when code_only() reads the text as PHP does, else (line, what differs)."""
    try:
        got = code_only(text)
    except (Exception, SystemExit) as error:  # A RecursionError on deep nesting, or a bug in the version under test.
        return 1, f"code_only() stopped with {type(error).__name__}"
    if got == mask:
        return None
    if len(got) != len(mask):
        return 1, f"code_only() returned {len(got)} characters for {len(mask)}"
    at = next(i for i in range(len(mask)) if got[i] != mask[i])
    what = "code_only() skips code" if got[at] == " " else "code_only() reads as code what is not"
    return text.count("\n", 0, at) + 1, f"{what}: {text[max(0, at - 40) : at]!r} >>> {text[at : at + 40]!r}"


def compare_part(part, new, old, php):
    """Compare one part: a list of (label, pieces, source bytes or None to read the file named by the label). Return
    the counts, the differences as (kind, label, line, what, length, pieces), the failures as (label, why), the labels
    that are not valid PHP, and the pieces in valid PHP."""
    counts, found, failed, invalid, parsed = collections.Counter(), [], [], [], set()
    sources = []
    for label, pieces, source in part:
        source = read_source(label) if source is None else source
        if source is None:
            failed.append((label, "cannot be read"))
        else:
            sources.append((label, pieces, source))
    for (label, pieces, source), mask in zip(sources, php_masks(php, [source for _, _, source in sources])):
        if isinstance(mask, Exception):
            failed.append((label, f"PHP failed on it: {mask}"))
            continue
        if mask is None:
            counts["invalid"] += 1
            if not pieces:
                invalid.append(label)
            continue
        counts["compared"] += 1
        parsed.update(pieces)
        text, mask = characters(source, mask)
        now = difference(load_code_only(new), text, mask)
        before = difference(load_code_only(old), text, mask) if old else None
        if now is None and before is None:
            counts["same"] += 1
            continue
        kind = "fixed" if now is None else "differs" if not old else "broken" if before is None else "both wrong"
        counts[kind] += 1
        line, what = now or before
        found.append((kind, label, line, what if now else f"the old {what}", len(source), pieces))
    return counts, found, failed, invalid, parsed


def parts(items):
    """Group (label, pieces, source, size) into the parts that PHP gets."""
    part, size = [], 0
    for label, pieces, source, length in items:
        if part and (len(part) == PART_SOURCES or size + length > PART_BYTES):
            yield part
            part, size = [], 0
        part.append((label, pieces, source))
        size += length
    if part:
        yield part


def some_done(waiting):
    """Wait until one of the futures is done and return (those done, the others). Raise Stopped if a signal came."""
    done = set()
    while not done:
        # Python goes on waiting after a signal that is only noted, so not for long at a time.
        done, waiting = concurrent.futures.wait(waiting, 0.2, return_when=concurrent.futures.FIRST_COMPLETED)
        if Signals.number:
            raise Stopped(Signals.number)
    return done, waiting


def compare(items, opts):
    """Compare all the items and return the results of compare_part() for them together."""
    counts, found, failed, invalid, parsed = collections.Counter(), [], [], [], set()

    def add(result):
        counts.update(result[0])
        found.extend(result[1])
        failed.extend(result[2])
        invalid.extend(result[3])
        parsed.update(result[4])

    if opts.jobs == 1:
        for part in parts(items):
            add(compare_part(part, opts.new, opts.old, opts.php))
        return counts, found, failed, invalid, parsed
    # Each process leads a group of its own, which its PHP is in too: both can be ended together.
    with concurrent.futures.ProcessPoolExecutor(opts.jobs, initializer=os.setpgrp) as pool:
        # Only a few parts wait at a time, so that the sources of all of them are never in memory together.
        waiting = set()
        try:
            Signals.only_noted = True
            for part in parts(items):
                waiting.add(pool.submit(compare_part, part, opts.new, opts.old, opts.php))
                if len(waiting) >= opts.jobs * 2:
                    done, waiting = some_done(waiting)
                    for future in done:
                        add(future.result())
            while waiting:
                done, waiting = some_done(waiting)
                for future in done:
                    add(future.result())
        except BaseException:
            # The rest is not wanted, and a version under test may never end. Not terminate(): a forked process has this
            # one's handler for SIGTERM, or its SIG_IGN.
            for child in multiprocessing.active_children():
                child.kill()  # First, so that it starts no other PHP.
                try:
                    os.killpg(child.pid, signal.SIGKILL)
                except OSError:
                    pass  # It ran no PHP, or had not come to os.setpgrp() yet.
            raise
    Signals.only_noted = False
    if Signals.number:
        raise Stopped(Signals.number)
    return counts, found, failed, invalid, parsed


# The command ------------------------------------------------------------------------------------


def number(low, high):
    def read(text):
        if not text.isascii() or not text.isdigit() or not low <= int(text) <= high:
            raise argparse.ArgumentTypeError(f"{text!r} is not a number from {low} to {high}")
        return int(text)

    return read


def parse_args(argv):
    common = argparse.ArgumentParser(add_help=False)
    common.add_argument("--new", default=os.path.join(HERE, "generate.py"))
    common.add_argument("--old")
    common.add_argument("--php", default="php")
    common.add_argument("--jobs", type=number(1, 64), default=max(1, min(8, (os.cpu_count() or 3) - 2)))
    common.add_argument("--show", type=number(0, 1000000), default=10)
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    modes = parser.add_subparsers(dest="mode", required=True)
    combos = modes.add_parser("combos", parents=[common], help="PHP built from pieces that are easy to misread")
    size = combos.add_mutually_exclusive_group()
    size.add_argument("--pieces", type=number(0, 3), default=2)
    size.add_argument("--random", type=number(1, 10000000))
    combos.add_argument("--seed", type=number(0, 10**18), default=1)
    files = modes.add_parser("files", parents=[common], help="the .php files under directories")
    files.add_argument("roots", nargs="+", metavar="DIR_OR_FILE")
    return parser.parse_args(argv)


def shown(label):
    """Return a label for a line of the report: a path with a newline or another control character is quoted."""
    return label if label.isprintable() else repr(label)


def report(opts, total, result, unlisted):
    """Print the differences and the counts; return the exit status."""
    counts, found, failed, invalid, _ = result
    # The shortest combination shows a misreading best; files go by path.
    found.sort(key=(lambda d: (d[4], d[1])) if opts.mode == "combos" else (lambda d: d[1]))

    def listed(title, rows):
        if rows:
            print(f"{title}: {len(rows)}")
            for row in rows[: opts.show]:
                print(f"  {row}")
            if len(rows) > opts.show:
                print(f"  ... and {len(rows) - opts.show} more (--show)")

    for kind in KINDS:
        of_kind = [d for d in found if d[0] == kind]
        if not of_kind:
            continue
        place = "{}:{}: {}" if opts.mode == "files" else "{}, line {}: {}"
        listed(kind, [place.format(shown(label), line, what) for _, label, line, what, _, _ in of_kind])
        if opts.mode == "combos":
            common = collections.Counter(piece for d in of_kind for piece in sorted(set(d[5]))).most_common(8)
            print("  most in: " + ", ".join(f"{piece} {count}" for piece, count in common))
    if opts.mode == "files":
        listed("not valid PHP", sorted(map(shown, invalid)))
    listed("not compared", sorted(f"{shown(label)}: {why}" for label, why in failed))
    listed("directories not listed", [shown(folder) for folder in unlisted])
    line = f"sources: {total}, not valid PHP: {counts['invalid']}, not compared: {len(failed)}, compared: {counts['compared']}"
    print(line)
    if opts.old:
        kinds = ["same", "fixed", "broken", "both wrong"]
    else:
        kinds = ["same", "differs"]
    print(", ".join(f"{kind}: {counts[kind]}" for kind in kinds))
    if counts["differs"] or counts["broken"] or counts["both wrong"]:
        print("DIFFERENT: code_only() does not read everything as PHP does")
        return 1
    if failed or unlisted:
        raise InputError("no difference found, but not everything was compared")
    if not counts["compared"]:
        raise InputError("nothing was compared")
    return 0


def main(argv):
    opts = parse_args(argv)
    php = shutil.which(opts.php)
    if not php:
        raise InputError(f"{opts.php} is not installed (or not executable): nothing was compared")
    opts.php = os.path.abspath(php)
    opts.new = os.path.abspath(opts.new)
    opts.old = os.path.abspath(opts.old) if opts.old else None
    for path in (opts.new, opts.old):
        if path:
            load_code_only(path)
    version = run_php(opts.php, [])[0]
    if not version.split(".")[0].isdigit() or int(version.split(".")[0]) < 8:
        raise InputError(f"{opts.php} is PHP {version}; 8.0 or later is needed")
    print(f"PHP {version} ({opts.php})")
    print(f"new: {opts.new}" + (f"\nold: {opts.old}" if opts.old else ""), flush=True)

    unlisted, total = [], 0

    def items():
        nonlocal total
        if opts.mode == "files":
            for path, size in once(paths):
                total += 1
                yield path, (), None, size
            return
        for label, pieces, source in combo_items(opts.pieces, opts.random, opts.seed):
            total += 1
            data = source.encode("utf-8")
            yield label, pieces, data, len(data)

    if opts.mode == "files":
        paths, unlisted = file_items(opts.roots)
    result = compare(items(), opts)
    status = report(opts, total, result, unlisted)
    if status == 0 and opts.mode == "combos" and opts.random is None and opts.pieces:
        never = [name for name in PIECES if name not in result[4]]
        if never:
            raise InputError("these pieces were in no valid PHP, so they were not compared: " + ", ".join(never))
    if status == 0:
        print("OK: code_only() reads all that was compared as PHP does")
    return status


# SIGQUIT is Ctrl-\ in a terminal. It does not reach the processes: each leads a group of its own.
STOPS = (signal.SIGTERM, signal.SIGHUP, signal.SIGINT, signal.SIGQUIT)


def stop(number, _):
    for name in STOPS:
        signal.signal(name, signal.SIG_IGN)
    Signals.number = number
    if not Signals.only_noted:
        raise Stopped(number)


def run():
    # Without a handler these end the script at once, and its processes stay. One that is ignored stays ignored (nohup).
    for name in STOPS:
        if signal.getsignal(name) != signal.SIG_IGN:
            signal.signal(name, stop)
    # Never 1 for a failure of this script: 1 says that a difference was found.
    try:
        # A path that is not valid UTF-8 is printed with escapes.
        sys.stdout.reconfigure(errors="backslashreplace")
        sys.stderr.reconfigure(errors="backslashreplace")
        try:
            status = main(sys.argv[1:])
        except SystemExit as error:  # argparse: --help or bad usage.
            status = error.code
        sys.stdout.flush()
        return status
    except Stopped as error:
        return 128 + error.args[0]
    except Exception as error:
        try:
            sys.stdout.flush()
        except Exception:
            # The reader left (`| head`) or the disk is full: what is left of the report has nowhere to go, and
            # Python would try again at its end and exit with 120.
            os.dup2(os.open(os.devnull, os.O_WRONLY), 1)
        what = str(error) if isinstance(error, InputError) else f"{type(error).__name__}: {error}"
        if not isinstance(error, BrokenPipeError):
            print(f"compare-code-only.py: {what}", file=sys.stderr)
        return 2


if __name__ == "__main__":
    sys.exit(run())
