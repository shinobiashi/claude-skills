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
SERVER2_PID=""
PASS=0
FAIL=0

cleanup() {
	if [ -n "$SERVER_PID" ]; then kill "$SERVER_PID" 2>/dev/null; fi
	if [ -n "$SERVER2_PID" ]; then kill "$SERVER2_PID" 2>/dev/null; fi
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
code() {
	# code <curl arguments...>: the HTTP status of the request.
	curl -s -o /dev/null -w '%{http_code}' "$@"
}
enc() {
	node -e 'console.log(encodeURIComponent(process.argv[1]))' "$1"
}
near() {
	# near <value> <expected> <tolerance>
	node -e 'const [v, e, t] = process.argv.slice(1).map(Number); process.exit(Math.abs(v - e) <= t ? 0 : 1)' "$1" "$2" "$3"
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

# scene <file> <seconds> <wave: 0 or 1> <from>-<to>[:<level>[:<hertz>]]...: a take of that length, of room noise and
# sounds at the given times (level 0.1 and 220 Hz unless given). With the wave, it opens the way real recordings
# do (110 takes measured): a step to -0.027 after 6 ms that dies away with a time constant of 0.19 s.
scene() {
	local out="$1" length="$2" expr='0.0005*(2*random(0)-1)' part span level hertz
	if [ "$3" = "1" ]; then expr="$expr-0.027*gte(t,0.006)*exp(-(t-0.006)/0.19)"; fi
	shift 3
	for part in "$@"; do
		IFS=: read -r span level hertz <<<"$part"
		expr="$expr+${level:-0.1}*sin(2*PI*${hertz:-220}*t)*between(t,${span%-*},${span#*-})"
	done
	ffmpeg -hide_banner -loglevel error -y -f lavfi -i "aevalsrc='$expr':s=48000:d=$length" -ac 1 -c:a pcm_s16le "$out"
}
# bare_voice <file> <seconds of tone>: the voice starts with the take, and there is no key press.
bare_voice() {
	ffmpeg -hide_banner -loglevel error -y \
		-f lavfi -i "sine=frequency=220:duration=$2" \
		-f lavfi -i "anoisesrc=color=white:amplitude=0.0005:duration=0.8" \
		-filter_complex "[0:a]volume=4[v];[v][1:a]concat=n=2:v=0:a=1" -ar 44100 -ac 1 "$1"
}

# take_of <file> <seconds>: a take of exactly that length as it is saved: 0.15 s of room noise, a tone, 0.3 s
# of room noise (the margins kept around the voice).
take_of() {
	ffmpeg -hide_banner -loglevel error -y \
		-f lavfi -i "anoisesrc=color=white:amplitude=0.0005:duration=0.15:sample_rate=48000" \
		-f lavfi -i "sine=frequency=220:duration=$(node -e "console.log($2 - 0.45)"):sample_rate=48000" \
		-f lavfi -i "anoisesrc=color=white:amplitude=0.0005:duration=0.3:sample_rate=48000" \
		-filter_complex "[1:a]volume=0.5[v];[0:a][v][2:a]concat=n=3:v=0:a=1" -ac 1 -c:a pcm_s16le "$1"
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
# A1 and a1 are one file on a disk that ignores case (as most Mac disks do).
printf '[{"id":"A1","text":"One."},{"id":"a1","text":"Two."}]' >"$WORK/case.json"
node "$SRC/takes.cjs" lines "$WORK/case.json" >"$WORK/case.txt" 2>&1
check "line ids that differ only in case are refused" test "$?" != "0"
check "the refusal names both ids" grep -q '"A1" and "a1"' "$WORK/case.txt"
# A script with nothing to read: the server does not start a page that cannot show a line.
printf '[]' >"$WORK/empty.json"
node "$SRC/server.cjs" "$WORK/empty.json" "$WORK/empty-takes" --port "$((PORT + 4))" --no-open >"$WORK/empty.log" 2>&1 &
EMPTY_PID=$!
for _ in $(seq 1 30); do
	if ! kill -0 "$EMPTY_PID" 2>/dev/null; then break; fi
	sleep 0.1
done
if kill -0 "$EMPTY_PID" 2>/dev/null; then
	kill "$EMPTY_PID" 2>/dev/null
	fail "the server refuses a script with no narration lines"
else
	wait "$EMPTY_PID"
	check "the server refuses a script with no narration lines" test "$?" = "2"
fi
check "the refusal says there is nothing to read" grep -q 'No narration lines' "$WORK/empty.log"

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

echo "requests from this recorder's own page only"
OTHER=$((PORT + 1))
check "the page's own origin is allowed (localhost)" test "$(code -H "Origin: http://localhost:$PORT" "$BASE/api/state")" = "200"
check "the page's own origin is allowed (127.0.0.1)" test "$(code -H "Origin: http://127.0.0.1:$PORT" "$BASE/api/state")" = "200"
check "the host name localhost with this port is allowed" test "$(code -H "Host: localhost:$PORT" "$BASE/api/state")" = "200"
check "a take sent from the page's own origin is saved" test "$(code -X POST -H "Origin: http://localhost:$PORT" -H 'Content-Type: audio/wav' --data-binary "@$WORK/b.wav" "$BASE/api/take/01-01")" = "200"
check "a request from another port on localhost is refused" test "$(code -H "Origin: http://localhost:$OTHER" "$BASE/api/state")" = "403"
check "a take sent from another port on 127.0.0.1 is refused" test "$(code -X POST -H "Origin: http://127.0.0.1:$OTHER" -H 'Content-Type: text/plain' --data-binary "@$WORK/a.wav" "$BASE/api/take/01-01")" = "403"
check "a take refused for its origin leaves the take in place" between "$(seconds "$WORK/takes/01-01.wav")" 1.3 1.6
check "a request to this address under another port is refused" test "$(code -H "Host: 127.0.0.1:$OTHER" "$BASE/api/state")" = "403"

echo "the script changes while a line is recorded"
FIRST="$(field "$(curl -s "$BASE/api/state")" 'o.lines[0].text')"
check "a take sent with the text it was read from is saved" test "$(code -X POST -H "X-Line-Text: $(enc "$FIRST")" -H 'Content-Type: audio/wav' --data-binary "@$WORK/b.wav" "$BASE/api/take/01-01")" = "200"
SUM_BEFORE="$(cksum <"$WORK/takes/01-01.wav")"
OLD_BEFORE="$(find "$WORK/takes/old" -name '01-01-*.wav' | wc -l | tr -d ' ')"
CODE="$(code -X POST -H "X-Line-Text: $(enc 'An earlier wording of the first line.')" -H 'Content-Type: audio/wav' --data-binary "@$WORK/a.wav" "$BASE/api/take/01-01")"
check "a take read from a text the script no longer has is refused" test "$CODE" = "409"
check "the refused take leaves the take in place" test "$(cksum <"$WORK/takes/01-01.wav")" = "$SUM_BEFORE"
check "the refused take leaves the text of the take in place" test "$(cat "$WORK/takes/01-01.txt")" = "$FIRST"
check "the refused take moves nothing to old/" test "$(find "$WORK/takes/old" -name '01-01-*.wav' | wc -l | tr -d ' ')" = "$OLD_BEFORE"
check "a text that is not URL-encoded is refused" test "$(code -X POST -H 'X-Line-Text: %E3' -H 'Content-Type: audio/wav' --data-binary "@$WORK/b.wav" "$BASE/api/take/01-01")" = "400"
check "a refused take of a text not URL-encoded leaves the take in place" test "$(cksum <"$WORK/takes/01-01.wav")" = "$SUM_BEFORE"

echo "voice close to the start of the recording"
scene "$WORK/close.wav" 3.2 1 0.4-2.4
TAKE="$(curl -s -X POST -H 'Content-Type: audio/wav' --data-binary "@$WORK/close.wav" "$BASE/api/take/02-01")"
check "a voice over the end of the opening wave is cut out (2.0 s of voice + margins)" between "$(field "$TAKE" 'o.length')" 2.4 2.5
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
check "the page gets an estimate for a stale take" test "$(field "$STATE" 'o.lines[1].projected !== o.lines[1].length')" = "true"
check "the projection adds up the estimate of a stale take" near "$(field "$STATE" 'o.total')" "$(field "$STATE" 'o.lines.reduce((a, l) => a + l.projected + 0.15, 0)')" 0.02
if node "$SRC/takes.cjs" join "$WORK/script.md" "$WORK/takes" 1 "$WORK/out/01.wav" >/dev/null 2>&1; then fail "a join with a stale take is refused"; else ok "a join with a stale take is refused"; fi

# A take that clips is flagged (the tone source peaks at 1/8 of full scale, so 12 times is over it).
voice "$WORK/loud.wav" 1.5 12
curl -s -o /dev/null -X POST -H 'Content-Type: audio/wav' --data-binary "@$WORK/loud.wav" "$BASE/api/take/01-02"
node "$SRC/takes.cjs" check "$WORK/script.md" "$WORK/takes" 1 >"$WORK/check-loud.txt" 2>&1
check "check fails on a clipped take" test "$?" = "1"
check "check names the clipping" grep -q 'clipping' "$WORK/check-loud.txt"

echo "a JSON script with numbered groups and lines in two languages"
# Mostly Japanese (8 lines) with 5 English ones. Group 2 has two takes of each unit, group 3 three English
# takes among four Japanese ones.
node -e '
const ja = (n) => "場面の日本語の文その" + n + "です。二十字を超える長さにしてあります。";
const en = (id, text, group) => ({ id, text, group });
console.log(JSON.stringify([
  { id: "J1", text: ja("一"), group: "1" }, { id: "J2", text: ja("二"), group: "1" },
  { id: "J3", text: ja("三"), group: "2" }, { id: "J4", text: ja("四"), group: "2" },
  en("E1", "This English line in the second scene has ten words.", "2"),
  en("E2", "Here the second English line has eight words.", "2"),
  { id: "J5", text: ja("五"), group: "3" }, { id: "J6", text: ja("六"), group: "3" },
  { id: "J7", text: ja("七"), group: "3" }, { id: "J8", text: ja("八"), group: "3" },
  en("E3", "The third scene starts with this line of ten words.", "3"),
  en("E4", "The third scene goes on with this line, ten words.", "3"),
  en("E5", "The third scene ends with this line of ten words.", "3"),
]));
' >"$WORK/script.json"
check "a JSON group named 2 is picked by 2" test "$(node "$SRC/takes.cjs" lines "$WORK/script.json" 2 | node -e 'let s = ""; process.stdin.on("data", (d) => (s += d)).on("end", () => { try { console.log(JSON.parse(s).map((l) => l.id).join(",")); } catch (e) { console.log("none"); } })')" = "J3,J4,E1,E2"
PORT2=$((PORT + 2))
BASE2="http://127.0.0.1:$PORT2"
node "$SRC/server.cjs" "$WORK/script.json" "$WORK/jtakes" --port "$PORT2" --start 2 --no-open >"$WORK/server2.log" 2>&1 &
SERVER2_PID=$!
for _ in $(seq 1 50); do
	if curl -s -o /dev/null "$BASE2/api/state"; then break; fi
	sleep 0.1
done
check "the page opens on the JSON group named 2" test "$(field "$(curl -s "$BASE2/api/state")" 'o.start')" = "2"
J3_TEXT="$(field "$(curl -s "$BASE2/api/state")" 'o.lines[2].text')"
check "a take of a Japanese line sent with its text is saved" test "$(code -X POST -H "X-Line-Text: $(enc "$J3_TEXT")" -H 'Content-Type: audio/wav' --data-binary "@$WORK/a.wav" "$BASE2/api/take/J3")" = "200"
for id in J1 J2 J4 J5 J6 J7 J8; do
	curl -s -o /dev/null -X POST -H 'Content-Type: audio/wav' --data-binary "@$WORK/a.wav" "$BASE2/api/take/$id"
done
# Only Japanese takes so far: the English line is estimated at the assumed pace of words
# (10 words at 140 a minute, plus the margins), not at the characters a second of the Japanese takes.
check "an English line is estimated in words among Japanese takes" between "$(field "$(curl -s "$BASE2/api/state")" 'o.lines.find((l) => l.id === "E1").length')" 4.5 5.0
# E1 is read at 5 words a second, E2 (a shorter take) at 8, E3 to E5 at 5.
curl -s -o /dev/null -X POST -H 'Content-Type: audio/wav' --data-binary "@$WORK/a.wav" "$BASE2/api/take/E1"
curl -s -o /dev/null -X POST -H 'Content-Type: audio/wav' --data-binary "@$WORK/b.wav" "$BASE2/api/take/E2"
for id in E3 E4 E5; do
	curl -s -o /dev/null -X POST -H 'Content-Type: audio/wav' --data-binary "@$WORK/a.wav" "$BASE2/api/take/$id"
done
# The pace shown is characters a minute (the script is mostly Japanese), of the Japanese lines only.
STATE2="$(curl -s "$BASE2/api/state")"
check "characters a minute leave the English lines out" test "$(field "$STATE2" 'o.perMinute')" = "$(field "$STATE2" 'const ja = o.lines.filter((l) => l.id.startsWith("J")); Math.round(ja.reduce((a, l) => a + l.count, 0) / ja.reduce((a, l) => a + l.length + 0.15, 0) * 60)')"
node "$SRC/takes.cjs" check "$WORK/script.json" "$WORK/jtakes" 2 >"$WORK/check-json2.txt" 2>&1
check "check takes a JSON group named 2" test "$?" = "0"
check "check does not judge a pace from two takes of a unit" test "$(grep -c '/s (median ' "$WORK/check-json2.txt")" = "0"
node "$SRC/takes.cjs" check "$WORK/script.json" "$WORK/jtakes" 3 >"$WORK/check-json3.txt" 2>&1
check "check passes English takes among more Japanese ones" test "$?" = "0"
check "check compares words a second only with words a second" test "$(grep -c '/s (median ' "$WORK/check-json3.txt")" = "0"
node "$SRC/takes.cjs" join "$WORK/script.json" "$WORK/jtakes" 2 "$WORK/out/j2.wav" >/dev/null 2>&1
check "join takes a JSON group named 2" test "$(node -e 'try { console.log(require(process.argv[1]).beats.map((b) => b.id).join(",")); } catch (e) { console.log("none"); }' "$WORK/out/j2.beats.json")" = "J3,J4,E1,E2"

echo "beats over many lines"
# 40 takes of exactly 0.5045 s (24216 samples): each beat is 0.6545 s with the gap, which two decimals cannot
# hold. Rounded beats would drift 0.18 s from the voice by the end.
node -e 'console.log(JSON.stringify(Array.from({ length: 40 }, (_, i) => ({ id: "M" + String(i + 1).padStart(2, "0"), text: "Line number " + (i + 1) + ".", group: "M" }))))' >"$WORK/many.json"
mkdir -p "$WORK/many"
ffmpeg -hide_banner -loglevel error -y -f lavfi -i "aevalsrc=0.1*sin(2*PI*220*t):s=48000:d=0.5045" -ac 1 -c:a pcm_s16le "$WORK/many/M01.wav"
for i in $(seq 2 40); do cp "$WORK/many/M01.wav" "$WORK/many/M$(printf '%02d' "$i").wav"; done
node "$SRC/takes.cjs" join "$WORK/many.json" "$WORK/many" M "$WORK/out/many.wav" >/dev/null 2>&1
BEATS="$(cat "$WORK/out/many.beats.json")"
check "the beats of 40 lines add up to the joined file to the millisecond" near "$(field "$BEATS" 'o.beats.reduce((a, b) => a + b.seconds, 0)')" "$(seconds "$WORK/out/many.wav")" 0.0015
check "the first 20 beats end where line 21 starts" near "$(field "$BEATS" 'o.beats.slice(0, 20).reduce((a, b) => a + b.seconds, 0)')" 13.09 0.0015

echo "the first word is kept"
# cut <scene arguments...>: the seconds kept of such a take.
cut() {
	scene "$WORK/scene.wav" "$@"
	node -e 'console.log(require(require("path").resolve(process.argv[1])).cleanTake(process.argv[2], process.argv[3]).length)' "$SRC/takes.cjs" "$WORK/scene.wav" "$WORK/scene-cut.wav"
}
# flags <scene arguments...>: what check says of such a take, or "clean".
flags() {
	local takes
	takes="$(mktemp -d "$WORK/scene-takes.XXXXXX")"
	scene "$WORK/scene.wav" "$@"
	node -e 'const t = require(require("path").resolve(process.argv[1])); const line = { id: "A1", text: "A line." }; t.saveTake(process.argv[2], line, process.argv[3]); console.log(t.check([line], process.argv[2]).rows[0].flags.join("; ") || "clean")' "$SRC/takes.cjs" "$takes" "$WORK/scene.wav"
}
AT_ONCE='voice starts at the very start of the take (cut off?)'
DROPPED='short sound before the voice was cut off (a word?)'
RUNS_OUT='voice runs to the end of the take (cut off?)'
KEPT='short sound at the end of the take was kept (the key press?)'
check "check flags a very short sound that is cut off before the voice" test "$(flags 3.4 0 0.1-0.14 0.6-2.6)" = "$DROPPED"
check "check flags a very short sound that is cut off in the opening wave" test "$(flags 3.4 1 0.1-0.14:0.03:1000 0.6-2.6:0.03)" = "$DROPPED"
check "check flags a low thump that is cut off before the voice" test "$(flags 3.8 0 0.5-0.62:0.1:30 1.0-3.0)" = "$DROPPED"
check "check flags a very short thump that is cut off before the voice" test "$(flags 3.8 0 0.5-0.5333:0.1:30 1.0-3.0)" = "$DROPPED"
check "check flags a low voice that is on from the very start" test "$(flags 2.95 0 0-3:0.01:4000 0.04-2.4:0.02:85 2.74-2.82:0.1:2000)" = "$AT_ONCE; $KEPT"
check "check flags a short low voice that is on from the very start" test "$(flags 1.45 0 0-3:0.01:4000 0.04-0.9:0.02:85 1.24-1.32:0.1:2000)" = "$AT_ONCE; $KEPT"
check "check flags a take cut down to what may be the key press that stops it" test "$(flags 1.05 1 0.84-0.92:0.1:2000)" = "$DROPPED"
check "check flags a take cut down to a click" test "$(flags 1.7 1 1.0-1.1)" = "$DROPPED"
check "check passes a single word after the opening wave" test "$(flags 1.7 1 1.0-1.2)" = "clean"
check "check passes a single word after the opening wave, stopped right after it" test "$(flags 1.32 1 1.0-1.2)" = "clean"
check "check passes a very short word with nothing before it" test "$(flags 1.7 0 1.0-1.1)" = "clean"
check "check does not call a very short word at the very start cut off before the voice" test "$(flags 1.0 0 0.04-0.16)" = "$AT_ONCE"
check "check passes a quiet word that only the filtered levels show" test "$(flags 2.6 1 0-3:0.02:40 1.0-1.6:0.012:1000)" = "clean"
check "check passes a very short sound that the margin before the voice keeps" test "$(flags 3.4 0 0.46-0.48 0.60-2.6)" = "clean"
check "check passes the opening wave before a very quiet voice" test "$(flags 3.8 1 1.0-3.0:0.015)" = "clean"
check "a short first word with nothing before it is kept" between "$(cut 3.4 0 0.1-0.3 0.6-2.6)" 2.8 2.95
check "a short first word after the opening wave is kept" between "$(cut 3.6 1 0.3-0.5 0.8-2.8)" 2.9 3.0
check "a short first word within the opening wave is kept" between "$(cut 3.45 1 0.15-0.35 0.65-2.65)" 2.85 2.97
check "the opening wave is cut off a take read after a wait" between "$(cut 3.8 1 1.0-3.0)" 2.4 2.5
check "the opening wave is cut off a quiet voice too" between "$(cut 3.8 1 1.0-3.0:0.03)" 2.4 2.5
check "the opening wave is cut off a very quiet voice" between "$(cut 3.8 1 1.0-3.0:0.015)" 2.4 2.5
check "a low thump before the voice is cut off" between "$(cut 3.8 0 0.5-0.62:0.1:30 1.0-3.0)" 2.4 2.5
# 6 dB over a steady high sound as it is, less than that with the low frequencies filtered out.
check "a low voice that only the unfiltered levels show is kept" between "$(cut 2.95 0 0-3:0.01:4000 0.6-2.4:0.02:85 2.74-2.82:0.1:2000)" 2.45 2.55
check "a short first word that only the unfiltered levels show is kept" between "$(cut 4.4 0 0-5:0.01:4000 1.32-1.52:0.02:85 1.82-3.9:0.02:85 4.2-4.28:0.1:2000)" 3.2 3.25
check "a low voice that is on from the very start is kept" between "$(cut 2.95 0 0-3:0.01:4000 0.04-2.4:0.02:85 2.74-2.82:0.1:2000)" 2.9 2.95
check "a short low voice that is on from the very start is kept" between "$(cut 1.45 0 0-3:0.01:4000 0.04-0.9:0.02:85 1.24-1.32:0.1:2000)" 1.4 1.45
check "a low voice from the very start is kept when a word follows" between "$(cut 2.6 0 0-3:0.01:4000 0.04-0.9:0.02:85 1.3-1.7)" 1.95 2.0
# As short as the opening wave, and 14 dB or more under the word after it: only the band of a low voice shows it.
check "a short quiet low voice from the very start is kept when a word follows" between "$(cut 2.6 1 0.04-0.4:0.015:85 1.3-2.1)" 2.35 2.4
check "check flags a short quiet low voice from the very start" test "$(flags 2.6 1 0.04-0.4:0.015:85 1.3-2.1)" = "$AT_ONCE"
check "a short low voice from the very start is kept when only a click follows" between "$(cut 2.0 0 0-3:0.01:4000 0.04-0.5:0.02:85 0.84-0.92:0.1:2000)" 1.15 1.25
check "check flags that low voice" test "$(flags 2.0 0 0-3:0.01:4000 0.04-0.5:0.02:85 0.84-0.92:0.1:2000)" = "$AT_ONCE"
# What makes it a low voice, beside a hum: how far it is over the hum, and how long it is.
check "a low sound at the very start a little over the hum of the room is cut off" test "$(flags 2.6 0 0-3:0.002:120 0.04-0.4:0.012:85 1.3-2.1)" = "clean"
check "a low sound at the very start well over the hum of the room is kept" test "$(flags 2.6 0 0-3:0.002:120 0.04-0.4:0.014:85 1.3-2.1)" = "$AT_ONCE"
check "a low sound at the very start shorter than a word is cut off" test "$(flags 2.6 0 0-3:0.002:120 0.04-0.18:0.015:85 1.3-2.1)" = "clean"
check "a low sound at the very start as long as a word is kept" test "$(flags 2.6 0 0-3:0.002:120 0.04-0.2:0.015:85 1.3-2.1)" = "$AT_ONCE"
check "a low sound at the very start too faint to hear is cut off" test "$(flags 2.6 0 0.04-0.4:0.001:85 1.3-2.1)" = "clean"
# The gap between the two is not a part of the sound: 0.1 s of it, not 0.2 s.
check "check passes a voice soon after a very short low sound at the very start" test "$(flags 3.0 1 0.04-0.1:0.01:150 0.2-2.2)" = "clean"
check "a single word stopped right after it is cut out of the opening wave" between "$(cut 1.32 1 1.0-1.2)" 0.45 0.5
check "a low sound that goes on from the very start into the voice is kept" between "$(cut 3.0 0 0.04-1.4:0.05:40 1.4-2.4)" 2.65 2.7
check "a tick at the very start is cut off" between "$(cut 3.4 0 0-0.09:0.1:1000 0.6-2.6)" 2.4 2.5
check "a longer sound at the very start is kept" between "$(cut 3.4 0 0-0.2 0.6-2.6)" 2.8 2.95
# A dip of 20 ms does not end a sound: 0.14 s and 0.3 s of a word, not 0.08 s of noise and a rest.
check "a short word at the very start is kept across a dip in it" between "$(cut 3.4 0 0-0.08 0.1-0.14 0.6-2.6)" 2.85 2.95
check "a longer word at the very start is kept whole across a dip in it" between "$(cut 3.4 0 0-0.08 0.1-0.3 0.6-2.6)" 2.85 2.95
check "check flags a word at the very start with a dip in it" test "$(flags 3.4 0 0-0.08 0.1-0.14 0.6-2.6)" = "$AT_ONCE"
check "check flags a longer sound at the very start" test "$(flags 3.4 0 0-0.2 0.6-2.6)" = "$AT_ONCE"
# 0.06 s from the start of the recording, but only 0.04 s from the end of the tick.
check "check flags a voice right after the tick of the opening wave" test "$(flags 2.9 1 0.065-2.05:0.03)" = "$AT_ONCE"
check "check passes a voice 0.1 s after the tick" test "$(flags 2.9 1 0.12-2.1:0.03)" = "clean"
check "check passes a short first word after the opening wave" test "$(flags 3.6 1 0.3-0.5 0.8-2.8)" = "clean"
# A sound at the very start that is cut off may be the end of a syllable when the voice goes on right after it.
check "check flags a voice that goes on right after the sound cut off at the very start" test "$(flags 3.2 0 0-0.08 0.32-2.4)" = "$AT_ONCE"
check "check passes a voice that comes a while after the sound cut off at the very start" test "$(flags 3.4 0 0-0.09:0.1:1000 0.6-2.6)" = "clean"
# The step that opens the recording is a click: the largest jump between two samples of the first 0.02 s.
cut 2.9 1 0.1-2.1 >/dev/null
check "the step that opens the recording is not in the take" between "$(node -e '
const pcm = require("child_process").execFileSync("ffmpeg", ["-v", "error", "-i", process.argv[1], "-t", "0.02", "-f", "s16le", "-"]);
let jump = 0;
for (let i = 2; i + 1 < pcm.length; i += 2) jump = Math.max(jump, Math.abs(pcm.readInt16LE(i) - pcm.readInt16LE(i - 2)) / 32768);
console.log(jump);
' "$WORK/scene-cut.wav")" 0.00001 0.005

echo "the end of the voice"
# A last word can be as short as a key press, and sound like one: what is there is kept, and check tells.
check "a short last word is kept when the recording is stopped right after it" between "$(cut 2.85 0 0.5-2.1 2.45-2.7)" 2.45 2.55
check "a very short last word is kept when the recording is stopped right after it" between "$(cut 2.65 0 0.5-2.1 2.45-2.55:0.1:2000)" 2.25 2.35
check "check flags a short sound right at the end" test "$(flags 2.85 0 0.5-2.1 2.45-2.7)" = "$KEPT"
check "a key press as long as the only word is flagged too" test "$(flags 1.6 0 0.5-0.6 1.4-1.5)" = "$KEPT"
check "a click after a low voice that only the unfiltered levels show is flagged" test "$(flags 2.95 0 0-3:0.01:4000 0.5-2.4:0.02:85 2.74-2.82:0.1:2000)" = "$KEPT"
check "a click after a short word that the opening wave outlasts is flagged" test "$(flags 0.9 1 0.16-0.24:0.01 0.6-0.8:0.01:2000)" = "$KEPT"
check "a short word after a quiet low voice from the very start is flagged" test "$(flags 1.4 0 0.04-0.6:0.01:85 1.1-1.3)" = "$AT_ONCE; $KEPT"
check "a short end in two parts, each in one of the two readings, is flagged" test "$(flags 2.4 0 0.5-1.6 2.0-2.08:0.02:85 2.14-2.24:0.02:2000)" = "$KEPT"
check "a thump that is cut off is not a word before the only word" test "$(flags 1.4 0 0.4-0.48:0.05:30 1.05-1.25)" = "$DROPPED"
check "check passes a last word after a low voice that the opening wave runs into" test "$(flags 1.8 1 0-3:0.01:4000 0.2-0.5 0.5-1.3:0.02:85 1.4-1.6)" = "clean"
check "check passes a last word that such a low voice runs into" test "$(flags 2.3 0 0-3:0.01:4000 0.5-1.0 1.0-2.0:0.02:85 2.0-2.2)" = "clean"
check "check passes a short last word with a wait after it" test "$(flags 2.95 0 0.5-2.1 2.45-2.7)" = "clean"
check "check passes a longer last word" test "$(flags 2.95 0 0.5-2.1 2.45-2.8)" = "clean"
check "check passes a short last word that follows the one before it closely" test "$(flags 2.6 0 0.5-2.1 2.25-2.45)" = "clean"
check "the key press that stops the recording is kept" between "$(cut 3.05 0 0.5-2.5 2.9-2.98)" 2.65 2.75
check "check flags the key press that stops the recording" test "$(flags 3.05 0 0.5-2.5 2.9-2.98)" = "$RUNS_OUT; $KEPT"
check "a single short word is kept when a noise comes before it" between "$(cut 1.4 1 0.1-0.16:0.1:1000 1.0-1.25)" 1.3 1.4
check "a single short word is kept when a longer noise comes before it" between "$(cut 1.32 1 0.1-0.4:0.1:1000 1.0-1.2)" 1.2 1.32
check "a single short word is kept when a short noise comes later" between "$(cut 1.5 0 0.5-0.56:0.1:1000 1.1-1.35)" 1.1 1.2
check "an ending that only the low frequencies carry is kept" between "$(cut 3.8 0 0.5-2.5 2.5-3.0:0.04:50)" 2.9 3.0
check "a low ending is kept when the opening wave runs into it" between "$(cut 1.2 1 0-3:0.01:4000 0.1-0.3 0.3-0.6:0.02:85)" 0.82 0.94
check "a quiet voice is kept to its end beside a low rumble" between "$(cut 3.3 0 0.5-2.5:0.01 0.5-1.2:0.1:30)" 2.4 2.5

echo "the pause inside the voice"
check "a quiet voice beside a low rumble is not a pause" test "$(flags 4.0 0 0.5-3.5:0.01 0.5-1.7:0.1:30)" = "clean"
check "a low voice that only the unfiltered levels show is not a pause" test "$(flags 4.0 0 0-4:0.01:4000 0.5-0.9:0.02:220 0.9-3.1:0.02:85 3.1-3.5:0.02:220)" = "clean"
check "a quiet low voice from the very start is not a pause" test "$(flags 4.4 0 0.04-1.6:0.01:85 1.8-3.8)" = "$AT_ONCE"
check "check flags a pause of 2 s after a quiet low voice from the very start" test "$(flags 5.6 0 0.04-0.6:0.01:85 2.6-5.0)" = "$AT_ONCE; pause of 1.98 s inside"
check "check flags a pause of 2 s" test "$(flags 5.0 0 0.5-1.5 3.5-4.5)" = "pause of 1.98 s inside"

echo "takes replaced within the same second"
node -e '
const t = require(require("path").resolve(process.argv[1]));
const Real = Date;
global.Date = class extends Real { constructor(...a) { super(...(a.length ? a : [Real.UTC(2026, 0, 1, 9, 0, 0)])); } };
for (let i = 0; i < 3; i++) t.saveTake(process.argv[2], { id: "A1", text: "The same second." }, process.argv[3]);
' "$SRC/takes.cjs" "$WORK/same" "$WORK/b.wav"
check "takes replaced within the same second are all kept in old/" test "$(find "$WORK/same/old" -name 'A1-*.wav' | wc -l | tr -d ' ')" = "2"

echo "stale takes stay out of the projection and the medians"
# P1, P2 and P5 are read from the current text, at 5, 4 and 5 words a second. P3, P4 and P6 are short takes of
# an older text: counted with the words of the new one, they would be read at 25 words a second.
node -e 'console.log(JSON.stringify(["P1", "P2", "P3", "P4", "P5", "P6"].map((id) => ({ id, text: "Line " + id + " has ten words in it, read aloud.", group: "P" }))))' >"$WORK/pace.json"
mkdir -p "$WORK/pace"
for take in P1:2.45 P2:2.95 P3:0.85 P4:0.85 P5:2.45 P6:0.85; do
	id="${take%%:*}"
	take_of "$WORK/pace/$id.wav" "${take#*:}"
	if [ "${take#*:}" = "0.85" ]; then printf 'An older text.' >"$WORK/pace/$id.txt"; else printf 'Line %s has ten words in it, read aloud.' "$id" >"$WORK/pace/$id.txt"; fi
done
PACE_CHECK="$(node -e 'const t = require(require("path").resolve(process.argv[1])); console.log(JSON.stringify(t.check(t.readLines(process.argv[2]), process.argv[3])))' "$SRC/takes.cjs" "$WORK/pace.json" "$WORK/pace")"
check "the median pace comes from the takes of the current text" between "$(field "$PACE_CHECK" 'o.medianPace.words')" 4.5 5.5
check "stale takes do not get the current ones flagged" test "$(field "$PACE_CHECK" 'o.rows.filter((r) => !r.stale && r.flags.some((f) => f.startsWith("pace"))).length')" = "0"
check "a stale take gets no pace flag" test "$(field "$PACE_CHECK" 'o.rows.filter((r) => r.stale && r.flags.some((f) => f.startsWith("pace"))).length')" = "0"
check "a stale take is still named" test "$(field "$PACE_CHECK" 'o.rows.filter((r) => r.flags.includes("the text has changed since this take")).length')" = "3"
PACE_STATUS="$(node -e 'const t = require(require("path").resolve(process.argv[1])); console.log(JSON.stringify(t.status(t.readLines(process.argv[2]), process.argv[3])))' "$SRC/takes.cjs" "$WORK/pace.json" "$WORK/pace")"
check "a stale take counts as its estimate in the projection" between "$(field "$PACE_STATUS" 'o.rows.find((r) => r.id === "P3").projected')" 2 6
check "a stale take keeps the length of the take" near "$(field "$PACE_STATUS" 'o.rows.find((r) => r.id === "P3").length')" 0.85 0.01
check "the total adds up what the projection counts" near "$(field "$PACE_STATUS" 'o.total')" "$(field "$PACE_STATUS" 'o.rows.reduce((a, r) => a + r.projected + 0.15, 0)')" 0.02

echo "a failure while cutting the voice out"
# An ffmpeg that fails on the cut (atrim) only: the conversion before it works.
mkdir -p "$WORK/failbin"
printf '#!/bin/sh\ncase "$*" in *atrim=*) echo "simulated failure" >&2; exit 1 ;; esac\nexec "%s" "$@"\n' "$(command -v ffmpeg)" >"$WORK/failbin/ffmpeg"
chmod +x "$WORK/failbin/ffmpeg"
# save_take <file> [<PATH>]: saves a take of line F1; prints saved, saved as recorded (no voice found) or refused.
save_take() {
	PATH="${2:-$PATH}" node -e 'const t = require(require("path").resolve(process.argv[1])); try { console.log(t.saveTake(process.argv[2], { id: "F1", text: "A line." }, process.argv[3]).voiceFound ? "saved" : "saved as recorded"); } catch (e) { console.log("refused"); }' "$SRC/takes.cjs" "$WORK/fail" "$1" 2>/dev/null
}
check "a take is saved" test "$(save_take "$WORK/a.wav")" = "saved"
F1_BEFORE="$(cksum <"$WORK/fail/F1.wav")"
F1_RAW_BEFORE="$(cksum <"$WORK/fail/raw/F1.wav")"
check "a failure of ffmpeg while cutting is passed on" test "$(save_take "$WORK/b.wav" "$WORK/failbin:$PATH")" = "refused"
check "the take is left as it was" test "$(cksum <"$WORK/fail/F1.wav")" = "$F1_BEFORE"
check "the raw take is left as it was" test "$(cksum <"$WORK/fail/raw/F1.wav")" = "$F1_RAW_BEFORE"
check "nothing goes to old/" test "$(find "$WORK/fail/old" -type f | wc -l | tr -d ' ')" = "0"
check "no scratch file is left" test "$(find "$WORK/fail/raw" \( -name '*.new.wav' -o -name '*.trimmed.wav' \) | wc -l | tr -d ' ')" = "0"
ffmpeg -hide_banner -loglevel error -y -f lavfi -i "anoisesrc=color=white:amplitude=0.0005:duration=1.5" -ar 44100 -ac 1 "$WORK/silence.wav"
check "a take with no voice in it is still saved as recorded" test "$(save_take "$WORK/silence.wav")" = "saved as recorded"
check "the take with no voice is the whole recording" near "$(seconds "$WORK/fail/F1.wav")" 1.5 0.05

echo "a takes folder that cannot be written"
# The new take is written next to its place before anything is replaced: a folder that refuses the write
# (as a full disk would) leaves the take, raw/ and old/ as they were.
WORK_FAIL="$WORK/fail"
F1_BEFORE="$(cksum <"$WORK_FAIL/F1.wav")"
F1_RAW_BEFORE="$(cksum <"$WORK_FAIL/raw/F1.wav")"
F1_TEXT_BEFORE="$(cksum <"$WORK_FAIL/F1.txt")"
OLD_BEFORE="$(find "$WORK_FAIL/old" -type f | wc -l | tr -d ' ')"
chmod 555 "$WORK_FAIL"
check "a take that cannot be written is refused" test "$(save_take "$WORK/a.wav")" = "refused"
chmod 755 "$WORK_FAIL"
check "the take is left as it was" test "$(cksum <"$WORK_FAIL/F1.wav")" = "$F1_BEFORE"
check "the raw take is left as it was" test "$(cksum <"$WORK_FAIL/raw/F1.wav")" = "$F1_RAW_BEFORE"
check "the text is left as it was" test "$(cksum <"$WORK_FAIL/F1.txt")" = "$F1_TEXT_BEFORE"
check "nothing more goes to old/" test "$(find "$WORK_FAIL/old" -type f | wc -l | tr -d ' ')" = "$OLD_BEFORE"
check "no staged or scratch file is left" test "$(find "$WORK_FAIL" \( -name '*.new' -o -name '*.new.wav' -o -name '*.trimmed.wav' \) | wc -l | tr -d ' ')" = "0"
check "the folder takes a take again once it can be written" test "$(save_take "$WORK/a.wav")" = "saved"

echo
echo "$PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
