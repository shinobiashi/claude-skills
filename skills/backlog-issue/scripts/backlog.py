#!/usr/bin/env python3
"""backlog.py — read and update the table in docs/review-backlog.md.

Usage:
  backlog.py list [--pending] [--file <backlog>]
  backlog.py show <ID> [--line <N>] [--file <backlog>]
  backlog.py mark <ID> <status> [--severity <S>] [--line <N>] [--file <backlog>]

list  one row per line, tab-separated: line number, date, ID, severity, status
      and the start of the content. --pending keeps the rows whose status
      starts with 未起票; rows that say it later in the cell (解消済み（未起票の
      まま）, 一部解消（JS は未起票）) are only named in a NOTE, since a person has
      to read them.
show  every column of one row.
mark  replaces the 起票状況 cell (and 重大度 with --severity) of one row, and
      prints the old and the new value. Every other byte stays as it is.

Without --file: docs/review-backlog.md at the top of the git work tree (or in
the current directory, outside one). Columns are found by the text of the
header (追記日, ID, 重大度, 場所, 内容, 起票状況), not by position.

show and mark take the row whose ID cell is exactly <ID>. IDs repeat between
branches (R1-X1), so when several rows have it, --line picks one of them: it
narrows the match and never replaces it. No row, or more than one, is exit 2
with the candidates, and the file is not touched.

A "|" separates cells unless a backslash comes right before it. When that gives
more cells than the header has, a "|" inside a code span is text (`a|b`):
the separators are then the ones with white space on both sides. GitHub does
split inside code spans, so it shows such a row with its columns shifted; here
it is read as it was meant. A row that has the header's number of cells neither
way is never written.

Exit codes: 0 done; 2 usage, no such row, more than one, or a row or a value
that cannot be written safely.
"""

import argparse
import os
import re
import shutil
import signal
import subprocess
import sys
import tempfile

DATE, ID, SEVERITY, CONTENT, STATUS = '追記日', 'ID', '重大度', '内容', '起票状況'
PENDING = '未起票'.encode()
PIPE_RE = re.compile(rb'(?<!\\)\|')  # GitHub: escaped by the byte before it, whatever is before that
DELIMITER_RE = re.compile(rb'^\s*\|?\s*:?-+:?\s*(\|\s*:?-+:?\s*)*\|?\s*$')


class Refused(Exception):
    pass


def text(raw):
    return raw.decode('utf-8', 'replace')


# ---- reading a row ---------------------------------------------------------

def bounds_of(line):
    """The positions of every "|" with no backslash right before it, and the
    end of a row that does not end with one."""
    bounds = [match.start() for match in PIPE_RE.finditer(line)]
    if not bounds or line[:bounds[0]].strip():
        return []  # a row starts with a "|"
    if line[bounds[-1] + 1:].strip():
        bounds.append(len(line))
    return bounds


def between(bounds):
    return [(start + 1, end) for start, end in zip(bounds, bounds[1:])]


def in_code(cell):
    """Whether every "|" of the cell is escaped or inside a code span."""
    at = 0
    while at < len(cell):
        char = cell[at:at + 1]
        if char == b'|' and cell[at - 1:at] != b'\\':
            return False
        if char == b'\\' and cell[at + 1:at + 2] in (b'\\', b'`'):
            at += 1  # an escaped backtick opens no code span
        elif char == b'`':
            run = re.compile(rb'`+').match(cell, at).group()
            close = re.compile(rb'(?<!`)' + run + rb'(?!`)').search(cell, at + len(run))
            at = (close.end() if close else at + len(run)) - 1
        at += 1
    return True


def cells_of(line, count):
    """The (start, end) of the cells of a row of a table with count columns, or
    None when the row does not say for sure where they are."""
    bounds = bounds_of(line)
    if len(bounds) > count + 1:
        # Some "|" are text in a code span. Those with white space on both sides
        # are the separators; each other one has to be in a code span of its own
        # cell. Pairing the backticks over the whole row instead would join two
        # cells that have a lone one each, and mark would write into the wrong
        # cell when the count comes out right by chance.
        bounds = [at for at in bounds if at in (bounds[0], bounds[-1])
                  or line[at - 1:at].isspace() and line[at + 1:at + 2].isspace()]
        if not all(in_code(line[start:end]) for start, end in between(bounds)):
            return None
    return between(bounds) if len(bounds) == count + 1 else None


class Row:
    def __init__(self, index, line, columns):
        self.index = index      # in the list of lines; the line number less 1
        self.line = line
        self.columns = columns  # header text -> position
        self.spans = cells_of(line, len(columns))
        self.readable = self.spans is not None
        if not self.readable:
            # Its first cells are most likely right: enough to name the row.
            self.spans = between(bounds_of(line))

    @property
    def number(self):
        return self.index + 1

    def get(self, name):
        at = self.columns.get(name)
        if at is None or at >= len(self.spans):
            return b''
        start, end = self.spans[at]
        return self.line[start:end].strip()

    def values(self):
        return [self.line[start:end].strip() for start, end in self.spans]

    def summary(self):
        if not self.readable:
            return '%d\t%s\t%s\t(cannot be read: %d cells, the header has %d)' % (
                self.number, text(self.get(DATE)), text(self.get(ID)), len(self.spans), len(self.columns))
        cells = [text(self.get(DATE)), text(self.get(ID)), text(self.get(SEVERITY)),
                 short(text(self.get(STATUS))), short(text(self.get(CONTENT)))]
        return '\t'.join([str(self.number)] + [' '.join(cell.split()) for cell in cells])


def short(value, limit=60):
    return value if len(value) <= limit else value[:limit - 1] + '…'


def rows_of(lines):
    """The rows of every table that has an ID column, and the numbers of the
    lines that look like a row but are in no table."""
    rows, stray = [], []
    columns = None
    index = 0
    while index < len(lines):
        line = lines[index]
        if not line.lstrip().startswith(b'|'):
            columns = None
        elif columns is not None:
            if columns:
                rows.append(Row(index, line, columns))
        else:
            header = [text(line[a:b].strip()) for a, b in between(bounds_of(line))]
            below = lines[index + 1] if index + 1 < len(lines) else b''
            if b'|' in below and DELIMITER_RE.match(below) and len(between(bounds_of(below))) == len(header):
                # A table without an ID column is not a backlog: skipped.
                columns = {name: at for at, name in enumerate(header)} if ID in header else {}
                if columns and len(columns) != len(header):
                    raise Refused('line %d: two columns have the same header' % (index + 1))
                index += 1
            else:
                stray.append(index + 1)
        index += 1
    return rows, stray


# ---- the file --------------------------------------------------------------

def default_file():
    try:
        top = subprocess.run(['git', 'rev-parse', '--show-toplevel'],
                             stdout=subprocess.PIPE, stderr=subprocess.DEVNULL)
        root = os.fsdecode(top.stdout.rstrip(b'\n')) if top.returncode == 0 else ''
    except OSError:
        root = ''
    return os.path.join(root, 'docs', 'review-backlog.md')


def read(path):
    try:
        with open(path, 'rb') as handle:
            return handle.read()
    except OSError as error:
        raise Refused('cannot read %s: %s (pass the backlog with --file)' % (path, error.strerror))


def write(path, data):
    """Replace the file in one step: a backlog under .git/ has no other copy."""
    path = os.path.realpath(path)
    if not os.access(path, os.W_OK):
        raise Refused('%s is not writable; nothing changed' % path)
    temporary = None
    try:
        handle, temporary = tempfile.mkstemp(prefix='.review-backlog.', dir=os.path.dirname(path))
        with os.fdopen(handle, 'wb') as out:
            out.write(data)
        shutil.copymode(path, temporary)
        os.replace(temporary, path)
    except OSError as error:
        if temporary and os.path.exists(temporary):
            os.unlink(temporary)
        raise Refused('cannot write %s: %s; nothing changed' % (path, error.strerror))


def load(path):
    lines = read(path).split(b'\n')
    rows, stray = rows_of(lines)
    if not rows and not stray:
        raise Refused('%s has no table row under a header with an "ID" column' % path)
    if stray:
        note('in no table (a blank line above?), not read: line %s' % numbers(stray))
    return lines, rows


def note(message):
    print('NOTE: ' + message, file=sys.stderr)


def numbers(values):
    return ', '.join(str(value) for value in values)


# ---- finding the row -------------------------------------------------------

def find(rows, wanted, line):
    """The one row whose ID cell is exactly wanted."""
    raw = os.fsencode(wanted).strip()
    if not raw:
        raise Refused('the ID is empty')
    matches = [row for row in rows if row.get(ID) == raw]
    if not matches:
        token = re.compile(rb'(?<![0-9A-Za-z])' + re.escape(raw) + rb'(?![0-9A-Za-z])')
        raise Refused(listing('no row has the ID "%s"' % wanted, 'IDs that contain it (pass the whole cell):',
                              [row for row in rows if token.search(row.get(ID))]))
    found = matches if line is None else [row for row in matches if row.number == line]
    if not found:
        raise Refused(listing('line %d is not a row with the ID "%s"' % (line, wanted), 'rows with it:', matches))
    if len(found) > 1:
        raise Refused(listing('%d rows have the ID "%s"' % (len(found), wanted), 'pick one with --line:', found))
    if not found[0].readable:
        raise Refused(listing('the cells of the row cannot be told apart (a "|" to write as "\\|", '
                              'or an unmatched backtick?)', 'fix it by hand:', found))
    return found[0]


def listing(message, title, rows):
    if not rows:
        return message
    return '\n'.join([message, title] + ['  ' + row.summary() for row in rows])


# ---- commands --------------------------------------------------------------

def command_list(options):
    _, rows = load(options.file)
    unreadable = [row.number for row in rows if not row.readable]
    if unreadable:
        note('the number of cells is not the header\'s, look at them by hand: line %s' % numbers(unreadable))
    rows = [row for row in rows if row.readable]
    if options.pending:
        if not any(STATUS in row.columns for row in rows):
            raise Refused('the table has no "%s" column' % STATUS)
        later = [row.number for row in rows
                 if PENDING in row.get(STATUS) and not row.get(STATUS).startswith(PENDING)]
        if later:
            note('%s later in the cell (done, or only partly filed): line %s' % (text(PENDING), numbers(later)))
        empty = [row.number for row in rows if STATUS in row.columns and not row.get(STATUS)]
        if empty:
            note('no %s: line %s' % (STATUS, numbers(empty)))
        rows = [row for row in rows if row.get(STATUS).startswith(PENDING)]
    for row in rows:
        print(row.summary())
    note('%d row(s)' % len(rows))


def command_show(options):
    _, rows = load(options.file)
    row = find(rows, options.id, options.line)
    print('line: %d' % row.number)
    for name, value in zip(row.columns, row.values()):
        print('%s: %s' % (name, text(value)))


def cell_value(name, value):
    raw = os.fsencode(value).strip()
    if not raw:
        raise Refused('the new %s is empty' % name)
    if b'\n' in raw or b'\r' in raw:
        raise Refused('the new %s has a line break: a table cell is one line' % name)
    if PIPE_RE.search(raw):
        raise Refused('the new %s has a "|": write it as "\\|"' % name)
    return raw


def command_mark(options):
    new = {STATUS: cell_value(STATUS, options.status)}
    if options.severity is not None:
        new[SEVERITY] = cell_value(SEVERITY, options.severity)
    lines, rows = load(options.file)
    row = find(rows, options.id, options.line)
    for name in new:
        if name not in row.columns:
            raise Refused('the table has no "%s" column' % name)

    line, expected = row.line, row.values()
    for name in sorted(new, key=lambda name: -row.columns[name]):  # from the right: the spans stay valid
        start, end = row.spans[row.columns[name]]
        cell = line[start:end]
        lead = cell[:len(cell) - len(cell.lstrip())] if cell.strip() else b' '
        trail = cell[len(cell.rstrip()):] if cell.strip() else b' '
        line = line[:start] + lead + new[name] + trail + line[end:]
        expected[row.columns[name]] = new[name]
    # A backtick in the new value can pair with one that was alone in the row.
    if Row(row.index, line, row.columns).values() != expected:
        raise Refused('with the new value the cells of line %d would be read differently '
                      '(an unmatched backtick or a final backslash?); nothing changed' % row.number)

    if line != row.line:
        lines[row.index] = line
        write(options.file, b'\n'.join(lines))
    print('%s:%d %s' % (options.file, row.number, text(row.get(ID))))
    for name in new:
        old = row.get(name)
        print('  %s: %s' % (name, text(old) + (' (unchanged)' if old == new[name] else ' -> ' + text(new[name]))))


def main():
    # As for any filter: "list | head" ends quietly.
    signal.signal(signal.SIGPIPE, signal.SIG_DFL)
    for stream in (sys.stdout, sys.stderr):
        stream.reconfigure(encoding='utf-8', errors='replace')

    common = argparse.ArgumentParser(add_help=False)
    common.add_argument('--file', help='the backlog (default: docs/review-backlog.md at the top of the work tree)')
    one = argparse.ArgumentParser(add_help=False)
    one.add_argument('id', metavar='ID', help='the whole text of the ID cell')
    one.add_argument('--line', type=int, help='the line number, when several rows have the ID')

    parser = argparse.ArgumentParser(prog='backlog.py', description='Read and update docs/review-backlog.md.')
    commands = parser.add_subparsers(dest='command', metavar='list|show|mark')
    commands.required = True
    sub = commands.add_parser('list', parents=[common], help='the rows, one per line')
    sub.add_argument('--pending', action='store_true', help='only the rows whose status starts with 未起票')
    sub.set_defaults(run=command_list)
    sub = commands.add_parser('show', parents=[one, common], help='every column of one row')
    sub.set_defaults(run=command_show)
    sub = commands.add_parser('mark', parents=[one, common], help='write the status of one row')
    sub.add_argument('status', help="the new 起票状況, e.g. '#56（2026-12-15 起票）'")
    sub.add_argument('--severity', help='the new 重大度')
    sub.set_defaults(run=command_mark)

    options = parser.parse_args()
    if options.file is None:
        options.file = default_file()
    try:
        options.run(options)
    except Refused as refused:
        print('backlog.py: %s' % refused, file=sys.stderr)
        return 2
    return 0


if __name__ == '__main__':
    sys.exit(main())
