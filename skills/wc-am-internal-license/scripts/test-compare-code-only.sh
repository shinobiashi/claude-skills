#!/usr/bin/env bash
# Scenario tests for compare-code-only.py (no network, no WordPress, no real plugin).
# Usage: bash test-compare-code-only.sh [path/to/compare-code-only.py]
# php-mask.php and generate.py are the ones beside that script. A broken generate.py is made here from the current one.
# Without PHP 8 only the checks that use a stand-in for PHP, or none, run; the others are skipped.
# The $ in single quotes is PHP, not the shell.
# shellcheck disable=SC2016
set -uo pipefail

SCRIPT="${1:-$(cd "$(dirname "$0")" && pwd)/compare-code-only.py}"
SKILL="$(cd "$(dirname "$SCRIPT")/.." && pwd -P)"
GEN="$SKILL/scripts/generate.py"
PY="$(command -v "${PYTHON:-python3}")"
W="$(cd "$(mktemp -d)" && pwd -P)"
trap 'rm -rf "$W"' EXIT
PASS=0
FAIL=0

ok()  { PASS=$((PASS + 1)); echo "  ok   - $1"; }
bad() { FAIL=$((FAIL + 1)); echo "  FAIL - $1"; }
show() { printf '%s\n' "$OUT" | sed 's/^/         | /'; }
# run ARGS...: the output in $OUT, the exit status in $RC.
run() { OUT="$("$PY" -I "$SCRIPT" "$@" 2>&1)"; RC=$?; }
has() { if grep -qF -- "$2" <<<"$OUT"; then ok "$1"; else bad "$1 (no line: $2)"; show; fi }
line() { if grep -qxF -- "$2" <<<"$OUT"; then ok "$1"; else bad "$1 (no such whole line: $2)"; show; fi }
status() { if [ "$RC" -eq "$2" ]; then ok "$1"; else bad "$1 (exit $RC, expected $2)"; show; fi }
listing() { (cd "$SKILL" && find . | LC_ALL=C sort); }

BEFORE="$(listing)"
echo "compare-code-only.py"

# The version with the misreading of PR #60's R3: a heredoc label holds ASCII letters only.
"$PY" -I - "$GEN" "$W/ascii.py" <<'PY' || { bad "the broken generate.py can be made"; }
import sys
source = open(sys.argv[1], encoding="utf-8").read()
good = 'NAME_START = r"A-Za-z_\\x80-\\U0010ffff"'
assert source.count(good) == 1, "NAME_START is not written as expected"
open(sys.argv[2], "w", encoding="utf-8").write(source.replace(good, 'NAME_START = r"A-Za-z_"'))
PY

# Stand-ins for PHP: they speak php-mask.php's protocol --------------------------------------------

# fake NAME VERSION: a PHP that calls every source "not valid PHP", and dies on one that holds DIE.
fake() {
	{
		printf '#!%s -I\nVERSION = "%s"\n' "$PY" "$2"
		cat <<'PY'
import sys
out, data = sys.stdout.buffer, sys.stdin.buffer
out.write(b"php-mask %s\n" % VERSION.encode())
while True:
    head = data.readline()
    if not head:
        break
    if b"DIE" in data.read(int(head)):
        out.write(b"99\ncut")
        out.flush()
        sys.stderr.write("Allowed memory size exhausted\n")
        sys.exit(255)
    out.write(b"-\n")
PY
	} >"$W/$1"
	chmod +x "$W/$1"
}
fake php85 8.5.0
fake php74 7.4.33
# hangs.py: a version that never ends. It says that it was called in the file hangs.py.called.
printf 'import time\ndef code_only(source):\n    open(__file__ + ".called", "w").close()\n    time.sleep(600)\n' >"$W/hangs.py"
printf 'raise SystemExit(0)\n' >"$W/exits.py"
printf '#!/bin/sh\necho "Could not open input file"\nexit 1\n' >"$W/notphp"
chmod +x "$W/notphp"

mkdir -p "$W/bin" "$W/three" "$W/one"
printf '<?php\n$a = 1;\n' | tee "$W/three/a.php" "$W/three/c.php" >"$W/one/a.php"
printf '<?php\n// DIE\n' >"$W/three/b.php"

ln -s "$PY" "$W/bin/python3"
OUT="$(PATH="$W/bin" "$PY" -I "$SCRIPT" combos 2>&1)"
RC=$?
status "without PHP it fails" 2
line "and says that nothing was compared" "compare-code-only.py: php is not installed (or not executable): nothing was compared"

run combos --php "$W/php74"
status "a PHP older than 8.0 is refused" 2
has "and its version is named" "is PHP 7.4.33; 8.0 or later is needed"

run combos --php "$W/notphp"
status "a PHP that does not run php-mask.php is refused" 2
has "with what it printed" "Could not open input file"

sed 's/^    out.write(b"-\\n")$/&\nsys.exit(9)/' "$W/php85" >"$W/php-late"
chmod +x "$W/php-late"
run files "$W/one" --php "$W/php-late"
status "a PHP that ends with an error after its last answer is refused" 2
has "with its exit status" "(exit 9)"

run files "$W/one" --php "$W/php85"
status "when nothing is valid PHP it does not pass" 2
has "and says that nothing was compared (files)" "compare-code-only.py: nothing was compared"
line "the source is counted as not valid PHP" "sources: 1, not valid PHP: 1, not compared: 0, compared: 0"

for jobs in 1 2; do
	run files "$W/three" --php "$W/php85" --jobs "$jobs"
	status "a source that PHP fails on is not a pass (--jobs $jobs)" 2
	line "it is named, with PHP's message (--jobs $jobs)" "  $W/three/b.php: PHP failed on it: Allowed memory size exhausted"
	line "the sources after it are still read (--jobs $jobs)" "sources: 3, not valid PHP: 2, not compared: 1, compared: 0"
done

mkdir "$W/empty"
run files "$W/empty" --php "$W/php85"
status "a directory without PHP files is not a pass" 2
run files "$W/missing" --php "$W/php85"
status "a directory that does not exist is refused" 2
has "by its name" "$W/missing is not a directory or a file"
run combos --new "$W/one/a.php" --php "$W/php85"
status "a --new without code_only() is refused" 2
has "by its name too" "cannot read code_only() from $W/one/a.php"
run combos --new "$W/exits.py" --php "$W/php85"
status "a --new that exits by itself is refused, not taken for a pass" 2
run combos --jobs 0
status "--jobs 0 is refused" 2
run
status "no mode is refused" 2

# With PHP ---------------------------------------------------------------------------------------

PHP="$(command -v php || true)"
if [ -z "$PHP" ] || ! "$PHP" -r 'exit( PHP_VERSION_ID >= 80000 && function_exists( "token_get_all" ) ? 0 : 1 );' >/dev/null 2>&1; then
	PHP=
	echo "  skip - the comparisons with PHP (no PHP 8.0 or later with the tokenizer)"
else
	run combos
	status "the current generate.py reads the pieces as PHP does" 0
	has "and it says so" "OK: code_only() reads all that was compared as PHP does"
	has "every sequence of up to 2 of the 60 pieces is tried in 30 places" "sources: 109830, "
	run combos --pieces 0
	has "the 30 places" "sources: 30, not valid PHP: 0, not compared: 0, compared: 30"
	run combos --pieces 1
	has "up to 1 piece" "sources: 1830, "
	line "nothing differs" "$(sed -n 's/^sources: .*, compared: \([1-9][0-9]*\)$/same: \1, differs: 0/p' <<<"$OUT")"

	# A piece with a typo is in no valid PHP: without this check it would look compared.
	mkdir "$W/typo"
	cp "$SKILL/scripts/php-mask.php" "$GEN" "$W/typo/"
	sed 's/"shift": "\[1 << 2\]"/"shift": "[1 <<]"/' "$SCRIPT" >"$W/typo/compare-code-only.py"
	OUT="$("$PY" -I "$W/typo/compare-code-only.py" combos --pieces 1 2>&1)"
	RC=$?
	status "a piece that is never valid PHP is not a pass" 2
	has "and it is named" "were in no valid PHP, so they were not compared: shift"

	run combos --random 40 --seed 3
	status "and random sequences of them" 0
	has "each in 30 places" "sources: 1200, "

	run combos --random 60 --seed 3 --jobs 2 --show 100000 --new "$W/ascii.py"
	FIRST="$OUT"
	has "the random run finds the misreading" "differs: "
	if grep -q '^  [a-z_]*\(+[a-z_]*\)\{0,1\} after ' <<<"$OUT"; then bad "a random sequence has 3 or 4 pieces"; else ok "a random sequence has 3 or 4 pieces"; fi
	# Several times: an order that Python's hashes decide is the same in 2 runs out of 7 or so.
	SAME=0
	for _ in 1 2 3 4 5 6; do
		run combos --random 60 --seed 3 --jobs 1 --show 100000 --new "$W/ascii.py"
		[ "$OUT" = "$FIRST" ] && SAME=$((SAME + 1))
	done
	if [ "$SAME" = 6 ]; then ok "the same seed gives the same report with 1 and 2 processes"; else bad "the same seed gives the same report with 1 and 2 processes"; fi
	run combos --random 60 --seed 4 --jobs 1 --show 100000 --new "$W/ascii.py"
	if [ "$OUT" != "$FIRST" ]; then ok "another seed gives other sequences"; else bad "another seed gives other sequences"; fi

	run combos --pieces 1 --new "$W/ascii.py"
	status "a version that misreads non-ASCII labels is caught" 1
	has "the misread piece is named" "  heredoc_nonascii after "
	has "and what went wrong" "code_only() skips code"
	has "the last line says that it differs" "DIFFERENT: code_only() does not read everything as PHP does"

	run combos --pieces 1 --old "$W/ascii.py"
	status "as --old it is no failure" 0
	has "but the difference is counted as fixed" "fixed: "
	has "nothing is broken" ", broken: 0, both wrong: 0"
	has "the old version is said to misread" "the old code_only() skips code"

	run combos --pieces 1 --new "$W/ascii.py" --old "$GEN"
	status "the other way round it fails" 1
	has "and the difference is counted as broken" ", fixed: 0, broken: "
	if grep -q ', broken: [1-9][0-9]*, both wrong: 0$' <<<"$OUT"; then ok "with a count"; else bad "with a count"; show; fi

	run combos --pieces 1 --new "$W/ascii.py" --old "$W/ascii.py"
	status "when both misread it fails" 1
	if grep -q ', broken: 0, both wrong: [1-9][0-9]*$' <<<"$OUT"; then ok "and the difference is counted as both wrong"; else bad "and the difference is counted as both wrong"; show; fi

	run combos --pieces 1 --new "$W/ascii.py" --show 1
	if [ "$(grep -c '^  heredoc_nonascii\|^  nowdoc_nonascii' <<<"$OUT")" -eq 1 ]; then ok "--show limits what is printed"; else bad "--show limits what is printed"; show; fi
	has "and the rest is counted" " more (--show)"

	# Files. The line of the misreading is known: the heredoc is on line 4, and code that follows it is lost.
	F="$W/files"
	mkdir -p "$F/sub" "$W/elsewhere"
	printf "<?php\n// it's\n\$a = \"{\$b[<<<\303\211\nit's\n\303\211\n]}\"; \$c = 'x';\n" >"$F/label.php"
	printf '<?php\n$a = 1; // it is\n' >"$F/sub/plain.php"
	printf 'not PHP: <?php' >"$F/note.txt"
	run files "$F"
	status "files that both read alike pass" 0
	line "only the .php files are read, in subdirectories too" "sources: 2, not valid PHP: 0, not compared: 0, compared: 2"
	run files "$F" --new "$W/ascii.py"
	status "a misread file fails" 1
	has "its path and line are given" "  $F/label.php:6: code_only() skips code: "
	has "with the text around it" ">>> \"; \$c = 'x';"

	ln -s "$F/label.php" "$F/again.php"
	run files "$F" "$F/sub" "$F/label.php"
	line "each file is read once, by link or by two roots" "sources: 2, not valid PHP: 0, not compared: 0, compared: 2"
	rm "$F/again.php"
	ln -s "$F" "$W/named"
	ln -s "$W/three" "$F/under"
	run files "$W/named"
	line "a link that is named is read, a link to a directory under it is not" "sources: 2, not valid PHP: 0, not compared: 0, compared: 2"
	rm "$F/under"
	if [ -e "$W/FILES" ]; then
		run files "$F" "$W/FILES"
		line "and in another spelling where case is ignored" "sources: 2, not valid PHP: 0, not compared: 0, compared: 2"
	else
		echo "  skip - another spelling of a path (this file system tells case apart)"
	fi

	mkdir "$W/odd"
	cp "$F/label.php" "$W/odd/a
OK: b.php"
	run files "$W/odd" --new "$W/ascii.py"
	has "a path with a newline is quoted, on one line" "a\\nOK: b.php':6: code_only() skips code: "

	printf '<?php\n$a = ;\n' >"$F/invalid.php"
	run files "$F"
	status "a file that is not valid PHP does not fail" 0
	line "and is not counted as compared" "sources: 3, not valid PHP: 1, not compared: 0, compared: 2"
	line "it is named" "  $F/invalid.php"
	rm "$F/invalid.php"

	# How a source is read: newlines, bytes and characters.
	R="$W/read"
	mkdir "$R"
	printf "<?php\r\n// it's\r\n\$a = <<<E\r\nit's\r\nE;\r\n\$b = 'x';\r\n" >"$R/crlf.php"
	printf "<?php\r// it's\r\$b = 'x';\r" >"$R/cr.php"
	printf "<?php\n// caf\303\251 it's\n\$b = '\346\227\245\346\234\254'; # \360\237\230\200\n" >"$R/utf8.php"
	printf "<?php\n// caf\351 it's\n\$b = '\223\372\226\173'; \$\351 = 1;\n" >"$R/bytes.php"
	run files "$R"
	status "CRLF, CR, UTF-8 and other bytes are read alike on both sides" 0
	line "all four are compared" "sources: 4, not valid PHP: 0, not compared: 0, compared: 4"
	mkdir "$W/crlf"
	awk '{ printf "%s\r\n", $0 }' "$F/label.php" >"$W/crlf/label.php"
	run files "$W/crlf" --new "$W/ascii.py"
	has "a line number counts CRLF once" "/label.php:6: code_only() skips code: "

	# generate.py reads every byte that is not UTF-8 as U+FFFD, so it takes the label \350 for \351.
	mkdir "$W/merged"
	printf "<?php\n\$a = <<<\351\n\350 it's\n\351;\n\$b = 'x';\n" >"$W/merged/label.php"
	run files "$W/merged"
	status "bytes that generate.py cannot tell apart are read as it reads them" 1

	# What PHP's tokens look like outside a {$...}: comments, and the b of a binary string.
	mkdir "$W/tokens"
	printf "<?php\n/** it's */\n\$a = 1; /* it's */ # it's\n\$b = 'x';\n" >"$W/tokens/comments.php"
	printf '<?php\n$a = b"x {$b[b"y {$c} z"]} w"; $d = 1;\n$a = B"x $b"; $d = b"x" . b%sy%s . B<<<E\nit is {$b["it%ss"]}\nE . "z";\n$d = 1;\n' "'" "'" "'" >"$W/tokens/binary.php"
	printf 'b"x" <?php $a = 1;\n' >"$W/tokens/html.php"
	run files "$W/tokens"
	status "comments, binary strings and HTML outside a {\$...} are read alike" 0
	line "all three are compared" "sources: 3, not valid PHP: 0, not compared: 0, compared: 3"

	# A label outside Latin-1: read as characters, as generate.py does, not as bytes.
	mkdir "$W/wide"
	printf "<?php\n\$a = <<<\346\227\245\nit's\n\346\227\245;\n\$b = 'x';\n" >"$W/wide/label.php"
	sed 's/\\U0010ffff"$/\\xff"/' "$GEN" >"$W/latin1.py"
	run files "$W/wide" --new "$W/latin1.py"
	status "a version that takes labels up to U+00FF only is caught" 1

	# Files that cannot be read, each beside one that can.
	U="$W/unread"
	mkdir -p "$U/link" "$U/fifo" "$U/secret" "$U/folder/locked"
	for folder in "$U"/*; do printf '<?php\n$a = 1;\n' >"$folder/ok.php"; done
	ln -s "$U/gone" "$U/link/broken.php"
	run files "$U/link"
	status "a broken link is not a pass" 2
	line "it is named, not what it leads to" "  $U/link/broken.php: cannot be read"
	cp "$F/label.php" "$U/link/label.php"
	run files "$U/link" --new "$W/ascii.py"
	status "a difference is 1 also when something else cannot be read" 1
	line "which is still named" "  $U/link/broken.php: cannot be read"
	mkfifo "$U/fifo/pipe.php"
	# A writer, so that a version that opens the FIFO does not wait for one without end.
	: >"$U/fifo/pipe.php" &
	WRITER=$!
	run files "$U/fifo"
	kill "$WRITER" 2>/dev/null
	wait "$WRITER" 2>/dev/null
	status "a FIFO is not a pass" 2
	line "it is not opened" "  $U/fifo/pipe.php: cannot be read"
	printf '<?php\n' >"$U/secret/secret.php"
	chmod 000 "$U/secret/secret.php" "$U/folder/locked"
	if [ -r "$U/secret/secret.php" ]; then
		echo "  skip - files without permission (running as root)"
	else
		run files "$U/secret"
		status "a file without permission is not a pass" 2
		line "it is named" "  $U/secret/secret.php: cannot be read"
		line "and counted" "sources: 2, not valid PHP: 0, not compared: 1, compared: 1"
		run files "$U/folder"
		status "a directory that cannot be listed is not a pass" 2
		line "it is named too" "  $U/folder/locked"
	fi
	chmod 700 "$U/folder/locked"

	# The settings PHP gets, on top of its own: a wrapper sets the opposite first.
	printf '#!/bin/sh\nexec "%s" -d short_open_tag=0 -d memory_limit=3M "$@"\n' "$PHP" >"$W/php-other"
	chmod +x "$W/php-other"
	mkdir "$W/ini"
	printf "<p>it's</p>\n<? \$a = 1; // it's\n\$b = 'x';\n" >"$W/ini/short.php"
	run files "$W/ini" --php "$W/php-other"
	status "a short open tag is read as code, whatever the ini says" 0
	{ echo '<?php'; for _ in 1 2 3 4 5 6 7 8; do printf '$a = array( 1, 2, 3 ); // it is\n%.0s' $(seq 1 2500); done; } >"$W/ini/big.php"
	run files "$W/ini" --php "$W/php-other"
	status "a large file is read, whatever the ini's memory limit" 0

	# A version that does not end well on a source.
	printf 'def code_only(source):\n    raise RecursionError("deep")\n' >"$W/stops.py"
	run files "$W/one" --new "$W/stops.py"
	status "a version that stops on a source fails" 1
	has "and the error is named" "code_only() stopped with RecursionError"
	printf 'def code_only(source):\n    raise SystemExit(0)\n' >"$W/leaves.py"
	run files "$W/one" --new "$W/leaves.py" --jobs 1
	status "a version that exits on a source is not a pass" 1

	"$PY" -I "$SCRIPT" combos --pieces 0 >&- 2>/dev/null
	RC=$?
	OUT=
	status "a closed stdout is a failure, not a difference" 2

	# A closed pipe must not read as "no difference" (0) or as "a difference" (1).
	{ "$PY" -I "$SCRIPT" combos --pieces 1 --new "$W/ascii.py" --show 100000 2>/dev/null; echo "$?" >"$W/rc"; } | head -1 >/dev/null
	RC="$(cat "$W/rc")"
	OUT=
	case "$RC" in 1 | 2) ok "a reader that leaves early does not make it pass" ;; *) bad "a reader that leaves early does not make it pass (exit $RC)" ;; esac
fi

# A signal to the script alone: the processes it started must end too, even when code_only() or PHP never ends.
# SIGQUIT goes to the script's whole group, as Ctrl-\ in a terminal does.
# Many files, so that more parts wait than there are processes.
mkdir "$W/many"
for ((i = 0; i < 1700; i++)); do printf '<?php\n$a = %s;\n' "$i" >"$W/many/$i.php"; done
{
	printf '#!%s -I\n' "$PY"
	cat <<'PY'
import sys, time
if not sys.stdin.buffer.read(1):
    print("php-mask 8.5.0")
    sys.exit()
open(__file__ + ".called", "w").close()
time.sleep(600)
PY
} >"$W/php-hangs"
chmod +x "$W/php-hangs"
# stopped NAME HOW JOBS WHAT ARGS...: WHAT is the program that never ends; it writes WHAT.called when it is called.
# HOW is how the processes are started: spawn, fork, or locked: spawn, and the signal comes while concurrent.futures has
# taken the first of the locks that it takes to wait.
stopped() {
	local name="$1" how="$2" jobs="$3" what="$4"
	shift 4
	OUT="$("$PY" -I - "$name" "$how" "$what" "$PY" "$SCRIPT" files "$W/many" --jobs "$jobs" "$@" 2>&1 <<'PY'
import os, signal, subprocess, sys, time
name, method, what, python, script, *rest = sys.argv[1:]
number = getattr(signal, "SIG" + name)
def usual():
    for each in (signal.SIGTERM, signal.SIGHUP, signal.SIGINT, signal.SIGQUIT):
        signal.signal(each, signal.SIG_DFL)
start = """import concurrent.futures._base, multiprocessing, os, runpy, signal, sys, time
def take(locks, sent=[]):
    for future in locks.futures:
        future._condition.acquire()
        if not sent:
            sent.append(1)
            while not os.path.exists(called):
                time.sleep(0.05)
            signal.raise_signal(number)
if __name__ == "__main__":
    method, called, number = sys.argv.pop(1), sys.argv.pop(1), int(sys.argv.pop(1))
    if method == "locked":
        method = "spawn"
        concurrent.futures._base._AcquireFutures.__enter__ = take
    multiprocessing.set_start_method(method)
    sys.argv.pop(0)
    runpy.run_path(sys.argv[0], run_name="__main__")
"""
called = what + ".called"
command = [python, "-I", script]
if method != "spawn":
    command = [python, "-I", "-c", start, method, called, str(int(number)), script]
# A session of its own: what is left in it afterwards was left by the script.
p = subprocess.Popen(command + rest, start_new_session=True, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
                     preexec_fn=usual)
def session(pid):
    try:
        return os.getsid(pid)
    except OSError:
        return None
def members():
    rows = subprocess.run(["ps", "-A", "-o", "pid=", "-o", "stat="], stdout=subprocess.PIPE).stdout.split(b"\n")
    rows = [row.split() for row in rows if row.strip()]
    return [int(r[0]) for r in rows if not r[1].startswith(b"Z") and session(int(r[0])) == p.pid]
end = time.time() + 20
while not os.path.exists(called) and time.time() < end:
    time.sleep(0.05)
started = os.path.exists(called)
if name == "QUIT":
    os.killpg(p.pid, number)
elif method != "locked":
    p.send_signal(number)
try:
    code = p.wait(10)
except subprocess.TimeoutExpired:
    code = "none"
end = time.time() + 2
while members() and time.time() < end:
    time.sleep(0.05)
left = members()
print("started" if started else "not started", "exit", code, "as it should" if code == 128 + number else "", "left", len(left))
for pid in left:
    os.kill(pid, signal.SIGKILL)
if started:
    os.remove(called)
PY
)"
	line "SIG$name ends all of it: ${what##*/} never ends, --jobs $jobs, $how" "started exit $((128 + $(kill -l "$name"))) as it should left 0"
}
# fork is how Linux starts them before Python 3.14, and spawn is how macOS does.
stopped TERM spawn 2 "$W/php-hangs" --php "$W/php-hangs"
stopped HUP spawn 2 "$W/php-hangs" --php "$W/php-hangs"
stopped INT fork 2 "$W/php-hangs" --php "$W/php-hangs"
stopped QUIT spawn 2 "$W/php-hangs" --php "$W/php-hangs"
stopped QUIT fork 2 "$W/php-hangs" --php "$W/php-hangs"
stopped TERM locked 2 "$W/php-hangs" --php "$W/php-hangs"
stopped TERM spawn 1 "$W/php-hangs" --php "$W/php-hangs"
if [ -n "$PHP" ]; then
	stopped TERM spawn 2 "$W/hangs.py" --new "$W/hangs.py"
	stopped INT spawn 2 "$W/hangs.py" --new "$W/hangs.py"
	stopped TERM fork 2 "$W/hangs.py" --new "$W/hangs.py"
	stopped HUP fork 2 "$W/hangs.py" --new "$W/hangs.py"
fi

if [ "$(listing)" = "$BEFORE" ]; then ok "nothing is left in the skill's directory"; else bad "nothing is left in the skill's directory"; fi

echo
echo "passed: $PASS, failed: $FAIL"
[ "$FAIL" -eq 0 ]
