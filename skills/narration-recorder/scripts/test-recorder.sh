#!/usr/bin/env bash
# Scenario test for the narration recorder: the server, the trimming of a take, and the join.
# Talks to 127.0.0.1 only. Needs node, ffmpeg, ffprobe and curl.
#
# Usage: bash test-recorder.sh [<directory holding server.cjs and takes.cjs>]
set -u

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SRC="${1:-$HERE}"
WORK="$(mktemp -d)"
PORT=$((20000 + RANDOM % 20000))
BASE="http://127.0.0.1:$PORT"
SERVER_PID=""
PASS=0
FAIL=0

cleanup() {
	if [ -n "$SERVER_PID" ]; then kill "$SERVER_PID" 2>/dev/null; fi
	rm -r -- "$WORK"
}
trap cleanup EXIT

# A server that hangs must fail the test, not stall it.
curl() {
	command curl --max-time 30 "$@"
}
ok() {
	PASS=$((PASS + 1))
	echo "  ok - $1"
}
fail() {
	FAIL=$((FAIL + 1))
	echo "  FAIL - $1"
}
check() {
	# check <name> <command...>: passes when the command succeeds.
	local name="$1"
	shift
	if "$@" >/dev/null 2>&1; then ok "$name"; else fail "$name"; fi
}
between() {
	# between <value> <low> <high>
	node -e 'const [v, a, b] = process.argv.slice(1).map(Number); process.exit(v >= a && v <= b ? 0 : 1)' "$1" "$2" "$3"
}
field() {
	# field <json> <expression on o>
	node -e 'const o = JSON.parse(process.argv[1]); console.log(eval(process.argv[2]))' "$1" "$2"
}
seconds() {
	ffprobe -v error -show_entries format=duration -of csv=p=0 "$1"
}
# voice <file> <seconds of tone> [<volume>]: a key press, a pause, a tone standing in for the voice, a pause.
voice() {
	ffmpeg -hide_banner -loglevel error -y \
		-f lavfi -i "sine=frequency=1000:duration=0.05" \
		-f lavfi -i "anoisesrc=color=white:amplitude=0.0005:duration=0.6" \
		-f lavfi -i "sine=frequency=220:duration=$2" \
		-f lavfi -i "anoisesrc=color=white:amplitude=0.0005:duration=0.8" \
		-filter_complex "[2:a]volume=${3:-0.5}[v];[0:a][1:a][v][3:a]concat=n=4:v=0:a=1" -ar 44100 -ac 1 "$1"
}

# close_voice <file> <seconds of tone>: a key press that is still dying away when the voice starts
# (12 dB down after 0.4 s, like a real key: never quiet enough to count as a pause).
close_voice() {
	ffmpeg -hide_banner -loglevel error -y \
		-f lavfi -i "sine=frequency=300:duration=0.4" \
		-f lavfi -i "sine=frequency=220:duration=$2" \
		-f lavfi -i "anoisesrc=color=white:amplitude=0.0005:duration=0.8" \
		-filter_complex "[0:a]volume='4*exp(-3.5*t)':eval=frame[k];[1:a]volume=4[v];[k][v][2:a]concat=n=3:v=0:a=1" -ar 44100 -ac 1 "$1"
}
# bare_voice <file> <seconds of tone>: the voice starts with the take, and there is no key press.
bare_voice() {
	ffmpeg -hide_banner -loglevel error -y \
		-f lavfi -i "sine=frequency=220:duration=$2" \
		-f lavfi -i "anoisesrc=color=white:amplitude=0.0005:duration=0.8" \
		-filter_complex "[0:a]volume=4[v];[v][1:a]concat=n=2:v=0:a=1" -ar 44100 -ac 1 "$1"
}

cat >"$WORK/script.md" <<'EOF'
# Test script

## 1. Opening

On screen: the title.

> This is the first line of the test script.
> And this is the second line.

## 2. Closing

> One last line to read aloud.

## Production notes

> A quoted note that is not narration.
EOF

voice "$WORK/a.wav" 2.0
voice "$WORK/b.wav" 1.0
voice "$WORK/c.wav" 1.5
: >"$WORK/broken.wav"

echo "takes.cjs lines"
LINES_JSON="$(node "$SRC/takes.cjs" lines "$WORK/script.md")"
check "three narration lines, the quoted note left out" test "$(field "$LINES_JSON" 'o.map((l) => l.id).join(",")')" = "01-01,01-02,02-01"
check "a group can be picked by its number" test "$(node "$SRC/takes.cjs" lines "$WORK/script.md" 2 | node -e 'let s = ""; process.stdin.on("data", (d) => (s += d)).on("end", () => console.log(JSON.parse(s).length))')" = "1"
printf '[{"id":"S00","text":"こんにちは。"},{"id":"S00","text":"もう一度。"}]' >"$WORK/twice.json"
if node "$SRC/takes.cjs" lines "$WORK/twice.json" >/dev/null 2>&1; then fail "a line id used twice is refused"; else ok "a line id used twice is refused"; fi

echo "server"
node "$SRC/server.cjs" "$WORK/script.md" "$WORK/takes" --port "$PORT" --target 60 --limit 90 --start 2 --no-open >"$WORK/server.log" 2>&1 &
SERVER_PID=$!
for _ in $(seq 1 50); do
	if curl -s -o /dev/null "$BASE/api/state"; then break; fi
	sleep 0.1
done

STATE="$(curl -s "$BASE/api/state")"
check "state lists three lines, none recorded" test "$(field "$STATE" 'o.lines.length + "/" + o.lines.filter((l) => l.recorded).length')" = "3/0"
check "state carries the target, the limit and the start group" test "$(field "$STATE" '[o.target, o.limit, o.start].join(",")')" = "60,90,02"
check "the pace is a stand-in until a take exists" test "$(field "$STATE" 'o.measured')" = "false"
check "the page is served" test "$(curl -s -o /dev/null -w '%{http_code}' "$BASE/")" = "200"

TAKE="$(curl -s -X POST -H 'Content-Type: audio/wav' --data-binary "@$WORK/a.wav" "$BASE/api/take/01-01")"
check "a take is saved" test -f "$WORK/takes/01-01.wav"
check "the take as recorded is kept" test -f "$WORK/takes/raw/01-01.wav"
check "the voice was found" test "$(field "$TAKE" 'o.voiceFound')" = "true"
check "the key press and the pauses are cut off (2.0 s of voice + margins)" between "$(field "$TAKE" 'o.length')" 2.3 2.6
check "the untrimmed length is reported" between "$(field "$TAKE" 'o.rawLength')" 3.3 3.6
check "the take is 48 kHz" test "$(ffprobe -v error -show_entries stream=sample_rate -of csv=p=0 "$WORK/takes/01-01.wav")" = "48000"
check "the take is served back" test "$(curl -s -o /dev/null -w '%{http_code}' "$BASE/audio/01-01.wav")" = "200"

STATE="$(curl -s "$BASE/api/state")"
check "state shows the take" test "$(field "$STATE" 'o.lines[0].recorded + "/" + o.measured')" = "true/true"

curl -s -o /dev/null -X POST -H 'Content-Type: audio/wav' --data-binary "@$WORK/b.wav" "$BASE/api/take/01-01"
check "a second take moves the first to old/" test "$(find "$WORK/takes/old" -name '01-01-*.wav' | wc -l | tr -d ' ')" = "1"
check "the second take is the one in place (1.0 s of voice)" between "$(seconds "$WORK/takes/01-01.wav")" 1.3 1.6

CODE="$(curl -s -o /dev/null -w '%{http_code}' -X POST -H 'Content-Type: audio/wav' --data-binary "@$WORK/broken.wav" "$BASE/api/take/01-01")"
check "an unreadable upload is an error" test "$CODE" = "500"
check "an unreadable upload leaves the take in place" between "$(seconds "$WORK/takes/01-01.wav")" 1.3 1.6

check "an unknown line is refused" test "$(curl -s -o /dev/null -w '%{http_code}' -X POST -H 'Content-Type: audio/wav' --data-binary "@$WORK/a.wav" "$BASE/api/take/09-09")" = "404"
check "a request from another site is refused" test "$(curl -s -o /dev/null -w '%{http_code}' -H 'Origin: https://example.com' "$BASE/api/state")" = "403"
check "a request under another host name is refused" test "$(curl -s -o /dev/null -w '%{http_code}' -H 'Host: example.com' "$BASE/api/state")" = "403"
check "a path outside the takes is not served" test "$(curl -s -o /dev/null -w '%{http_code}' --path-as-is "$BASE/audio/../script.wav")" = "404"

echo "key press close to the voice"
close_voice "$WORK/close.wav" 2.0
TAKE="$(curl -s -X POST -H 'Content-Type: audio/wav' --data-binary "@$WORK/close.wav" "$BASE/api/take/02-01")"
check "a key press the voice follows at once is cut off (2.0 s of voice + margins)" between "$(field "$TAKE" 'o.length')" 2.25 2.5
bare_voice "$WORK/bare.wav" 2.0
TAKE="$(curl -s -X POST -H 'Content-Type: audio/wav' --data-binary "@$WORK/bare.wav" "$BASE/api/take/02-01")"
check "a voice that starts with the take is kept whole" between "$(field "$TAKE" 'o.length')" 2.25 2.4
curl -s -o /dev/null -X POST -H 'Content-Type: audio/wav' --data-binary "@$WORK/close.wav" "$BASE/api/take/02-01"

echo "takes.cjs retrim"
BEFORE="$(seconds "$WORK/takes/02-01.wav")"
cp "$WORK/takes/raw/02-01.wav" "$WORK/takes/02-01.wav" # as if it had been saved untrimmed
node "$SRC/takes.cjs" retrim "$WORK/script.md" "$WORK/takes" 2 >"$WORK/retrim.txt" 2>&1
check "retrim cuts the take again from the raw take" between "$(seconds "$WORK/takes/02-01.wav")" "$(node -e "console.log($BEFORE - 0.02)")" "$(node -e "console.log($BEFORE + 0.02)")"
check "retrim reports what it did" grep -q '1 of 1 takes cut again' "$WORK/retrim.txt"
touch -t 202001010000 "$WORK/takes/raw/02-01.wav"
node "$SRC/takes.cjs" retrim "$WORK/script.md" "$WORK/takes" 2 >"$WORK/retrim-old.txt" 2>&1
check "retrim leaves a take whose raw file is another recording" grep -q 'left as it is' "$WORK/retrim-old.txt"
rm "$WORK/takes/02-01.wav" "$WORK/takes/02-01.txt"

echo "takes.cjs join"
if node "$SRC/takes.cjs" join "$WORK/script.md" "$WORK/takes" 1 "$WORK/out/01.wav" >/dev/null 2>&1; then fail "a join with a take missing is refused"; else ok "a join with a take missing is refused"; fi
curl -s -o /dev/null -X POST -H 'Content-Type: audio/wav' --data-binary "@$WORK/c.wav" "$BASE/api/take/01-02"
JOIN="$(node "$SRC/takes.cjs" join "$WORK/script.md" "$WORK/takes" 1 "$WORK/out/01.wav" --gap 0.2)"
check "the joined file is written" test -f "$WORK/out/01.wav"
check "the beats file is written" test -f "$WORK/out/01.beats.json"
BEATS="$(cat "$WORK/out/01.beats.json")"
check "one beat per line" test "$(field "$BEATS" 'o.beats.map((b) => b.id).join(",")')" = "01-01,01-02"
SUM="$(field "$BEATS" 'o.beats.reduce((a, b) => a + b.seconds, 0)')"
LEN="$(field "$JOIN" 'o.seconds')"
check "the beats add up to the joined file" between "$SUM" "$(node -e "console.log($LEN - 0.05)")" "$(node -e "console.log($LEN + 0.05)")"
check "each beat is its take plus the gap" between "$(field "$BEATS" 'o.beats[0].seconds')" 1.5 1.8

echo "takes.cjs check"
node "$SRC/takes.cjs" check "$WORK/script.md" "$WORK/takes" 1 >"$WORK/check.txt" 2>&1
check "check passes two clean takes" test "$?" = "0"
node "$SRC/takes.cjs" check "$WORK/script.md" "$WORK/takes" >"$WORK/check-all.txt" 2>&1
check "check fails when a take is missing" test "$?" = "1"
check "check names the missing take" grep -q '02-01 *MISSING' "$WORK/check-all.txt"

# The script changes after the take: the take is stale until it is recorded again.
sed -i.bak 's/And this is the second line\./And this is the second line, reworded./' "$WORK/script.md"
STATE="$(curl -s "$BASE/api/state")"
check "a take read from an older text is marked stale" test "$(field "$STATE" 'o.lines[1].stale')" = "true"
if node "$SRC/takes.cjs" join "$WORK/script.md" "$WORK/takes" 1 "$WORK/out/01.wav" >/dev/null 2>&1; then fail "a join with a stale take is refused"; else ok "a join with a stale take is refused"; fi

# A take that clips is flagged (the tone source peaks at 1/8 of full scale, so 12 times is over it).
voice "$WORK/loud.wav" 1.5 12
curl -s -o /dev/null -X POST -H 'Content-Type: audio/wav' --data-binary "@$WORK/loud.wav" "$BASE/api/take/01-02"
node "$SRC/takes.cjs" check "$WORK/script.md" "$WORK/takes" 1 >"$WORK/check-loud.txt" 2>&1
check "check fails on a clipped take" test "$?" = "1"
check "check names the clipping" grep -q 'clipping' "$WORK/check-loud.txt"

echo
echo "$PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
