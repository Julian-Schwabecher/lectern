#!/bin/zsh -f
# Self-tests of the Lectern menu bar app (MeetingRecorder.app) that need no microphone or clicks: the record reminder's schedule parsing (fixtures in
# app/testdata) and its decisions (a made-up class, a stand-in notification). Build first: app/build.sh --build-only.
#   app/selftest.sh            → "selftest: OK" or what failed (exit 1)
set -u
HERE="${0:A:h}"
BIN="$HERE/build/MeetingRecorder.app/Contents/MacOS/MeetingRecorder"
OUT="$(mktemp -d)"
fail=0
check() { if [[ "$2" == "$3" ]]; then print "ok   $1"; else print "FAIL $1: expected «$3», got «$2»"; fail=1; fi }

# Vocab classes as in iCloud Drive/Meetings/Vocab, so course codes map to recording names
mkdir -p "$OUT/meetings/Vocab"
print "@match: Calc, MATH101\n@remind: lectures, tutorials" > "$OUT/meetings/Vocab/Calculus.txt"
print "@match: Physics, PHYS110" > "$OUT/meetings/Vocab/Physics.txt"
print "@match: DSGN100, Praxis" > "$OUT/meetings/Vocab/Praxis.txt"
export MEETINGS_DIR="$OUT/meetings"

# Calendar events (the reminder's source; Google's API shape, which EventKit events are converted to): a made-up week
"$BIN" --selftest-calendar "$HERE/testdata/calendar-week.json" "$OUT/cal0.json"
check "calendar: only nicknames with a vocab class count (here Calc, Physics, Praxis)" \
  "$(/usr/bin/jq -r '[.slots[].key] | join(" | ")' "$OUT/cal0.json")" \
  "MATH101 lecture 2026-10-22 14:00 | PHYS110 lecture 2026-10-22 16:00 | MATH101 lecture 2026-11-02 12:00 | DSGN100 lecture 2026-11-02 13:00 | PHYS110 lecture 2026-11-02 15:00 | MATH101 tutorial 2026-11-03 10:00"
print "@match: Civ, ENGR120, Suspension Bridge, Introduction to Dynamics" > "$OUT/meetings/Vocab/Structures.txt"
print "@match: CS, CS110" > "$OUT/meetings/Vocab/Programming.txt"
print "@match: Eng Math, MATH120" > "$OUT/meetings/Vocab/Eng Math.txt"
"$BIN" --selftest-calendar "$HERE/testdata/calendar-week.json" "$OUT/cal.json"
check "calendar: lectures and Calc TUT; no labs, practicals, studios, office hours, other tutorials, all-day or cancelled events" \
  "$(/usr/bin/jq -r '[.slots[].key] | join(" | ")' "$OUT/cal.json")" \
  "MATH101 lecture 2026-10-22 14:00 | ENGR120 lecture 2026-10-22 15:00 | PHYS110 lecture 2026-10-22 16:00 | MATH120 lecture 2026-11-02 11:00 | MATH101 lecture 2026-11-02 12:00 | DSGN100 lecture 2026-11-02 13:00 | PHYS110 lecture 2026-11-02 15:00 | ENGR120 lecture 2026-11-02 16:00 | CS110 lecture 2026-11-02 17:00 | MATH101 tutorial 2026-11-03 10:00"
check "calendar: recordings named after the vocab class" \
  "$(/usr/bin/jq -r '[.slots[].className] | join(",")' "$OUT/cal.json")" \
  "Calculus,Structures,Physics,Eng Math,Calculus,Praxis,Physics,Structures,Programming,Calculus"
check "calendar: the label has the room from the event" \
  "$(/usr/bin/jq -r '.slots[2].label' "$OUT/cal.json")" "PHYS110 lecture, Sci 102 (Thu Oct 22 16:00)"
rm "$OUT/meetings/Vocab/Structures.txt" "$OUT/meetings/Vocab/Programming.txt" "$OUT/meetings/Vocab/Eng Math.txt"

# The reminder's settings as they ship, whatever they are set to on this Mac (the app shares its preferences with this build)
SET=(-reminderOn YES -reminderMinutes 10)
"$BIN" --selftest-schedule "$HERE/testdata/schedule-oct.txt" 2026-10-22 "$OUT/oct.json" $SET
check "lectures of every course and MATH101 tutorials; no practicals, studios or other tutorials" \
  "$(/usr/bin/jq -r '[.slots[].key] | join(" | ")' "$OUT/oct.json")" \
  "PHYS110 lecture 2026-10-22 10:00 | MATH101 lecture 2026-10-22 14:00 | ENGR120 lecture 2026-10-22 16:00 | DSGN100 lecture 2026-10-23 11:00 | CS110 lecture 2026-10-23 12:00 | DSGN100 lecture 2026-11-03 09:00 | MATH101 tutorial 2026-11-03 10:00 | MATH120 lecture 2026-11-03 16:00"
check "recordings are named after the vocab class (the code when there is none)" \
  "$(/usr/bin/jq -r '[.slots[].className] | join(",")' "$OUT/oct.json")" \
  "Physics,Calculus,ENGR120,Praxis,CS110,Praxis,Calculus,MATH120"
check "the label carries the room and the date" \
  "$(/usr/bin/jq -r '.slots[1].label' "$OUT/oct.json")" "MATH101 lecture, Hall 1130 (Thu Oct 22 14:00)"
check "the iPad table: 10 to 17 min after each start, minute by minute, nothing on the hour" \
  "$(/usr/bin/jq -r '[.ipad["2026-10-22 14:00"], .ipad["2026-10-22 14:09"], .ipad["2026-10-22 14:10"], .ipad["2026-10-22 14:17"], .ipad["2026-10-22 14:18"]] | map(. // "-") | join(" | ")' "$OUT/oct.json")" \
  "- | - | MATH101 lecture, Hall 1130 (Thu Oct 22 14:00) | MATH101 lecture, Hall 1130 (Thu Oct 22 14:00) | -"
check "8 minutes for each of the 8 classes" "$(/usr/bin/jq '.ipad | length' "$OUT/oct.json")" "64"

"$BIN" --selftest-schedule "$HERE/testdata/schedule-newyear.txt" 2026-12-30 "$OUT/ny.json" $SET
check "January after a December start is next year" \
  "$(/usr/bin/jq -r '[.slots[].key] | join(" | ")' "$OUT/ny.json")" "PHYS110 lecture 2026-12-30 10:00 | MATH101 lecture 2027-01-04 12:00"

"$BIN" --selftest-reminder "$OUT/reminder" $SET
check "reminder decisions (once per class, only in its window, only while someone is at the Mac)" \
  "$(cat "$OUT/reminder/reminder-status.txt" 2>/dev/null)" "OK"

# The settings do what they say
"$BIN" --selftest-schedule "$HERE/testdata/schedule-oct.txt" 2026-10-22 "$OUT/five.json" -reminderOn YES -reminderMinutes 5
check "setting: asking 5 min after the start moves the iPad table too" \
  "$(/usr/bin/jq -r '[.ipad["2026-10-22 14:04"], .ipad["2026-10-22 14:05"], .ipad["2026-10-22 14:12"], .ipad["2026-10-22 14:13"]] | map(if . then "y" else "-" end) | join("")' "$OUT/five.json")" "-yy-"
"$BIN" --selftest-reminder "$OUT/off" -reminderOn NO -reminderMinutes 10
check "setting: reminders off means no asking (the decisions test then reports what's missing)" \
  "$([[ "$(cat "$OUT/off/reminder-status.txt" 2>/dev/null)" == *"expected one reminder"* ]] && print yes || print no)" "yes"

# The status window, on a made-up pipeline: one agent failing, the GPU host down, two recent lectures
C="$OUT/caches"; A="$OUT/agents"; T="$OUT/meetings/Transcripts"
mkdir -p "$C/meeting-transcriber-remote" "$A" "$T/Calc" "$T/Praxis"
print -l "# fixture" "inbox 1790000000 a.m4a" "draft 1790000000 1800 Calc/x.json" "draft 1790000000 1800 Praxis/y.json" > "$C/meeting-transcriber.status"
print '{"job": "out"}' > "$C/meeting-transcriber-remote/1.json"
print '{"job": "bad", "failed": 1}' > "$C/meeting-transcriber-remote/2.json"
touch "$C/meeting-transcriber-remote/unreachable"
/usr/bin/plutil -create xml1 "$A/com.$USER.meeting-transcriber.nightly.plist"
/usr/bin/plutil -insert EnvironmentVariables -dictionary "$A/com.$USER.meeting-transcriber.nightly.plist"
/usr/bin/plutil -insert EnvironmentVariables.ACCURATE_HOST -string me@gpu "$A/com.$USER.meeting-transcriber.nightly.plist"
print -l '#!/bin/zsh -f' 'print "voicememo-import cannot start (exit 78)."' > "$OUT/watchdog.sh"
print '{"engine": "qwen3-asr", "quality": {"rating": "good"}}' > "$T/Calc/2026-11-04 14.10 Calc – Limits and continuity.json"
print notes > "$T/Calc/2026-11-04 14.10 Calc – Limits and continuity.notes.md"
print '{"engine": "parakeet"}' > "$T/Praxis/2026-11-03 09.18 University of Somewhere - Main Campus 34.json"
print '{"engine": "parakeet"}' > "$T/Praxis/2026-11-03 09.18 University of Somewhere - Main Campus 34.fast.json"
CACHES_DIR="$C" LAUNCH_AGENTS_DIR="$A" WATCHDOG="$OUT/watchdog.sh" "$BIN" --selftest-status "$OUT/status" $SET
S="$(cat "$OUT/status/status.txt" 2>/dev/null)"
got() { [[ "$S" == *"$1"* ]] && print yes || print no }
check "status: the watchdog's problem shows, not All good" "$(got 'voicememo-import cannot start (exit 78).') $(got 'All good')" "yes no"
check "status: what waits" "$(got '1 waiting') $(got '2 waiting for the accurate pass')" "yes yes"
check "status: GPU host down, one job out (the failed one doesn't count)" "$(got 'GPU host unreachable, drafts wait (me@gpu), 1 out')" "yes"
check "status: lectures, newest first, without place names or .fast" \
  "$(print -r -- "$S" | /usr/bin/grep -E '^(Calc|Praxis)( |$)|^Wed|^Tue|^Audio|^Fast|^Notes' | tr '\n' '|')" \
  "Wed Nov 4, 14:10|Calc – Limits and continuity|Audio good|Notes|Tue Nov 3, 09:18|Praxis|Fast draft|"
check "status: the settings show what's set" "$(got 'Ask to record on this Mac when a class starts') $(got '[popup] 10 min after it starts')" "yes yes"
check "status: a picture of the window" "$([[ -s "$OUT/status/status.png" ]] && print yes || print no)" "yes"

rm -rf "$OUT"
(( fail )) && { print "selftest: FAILED"; exit 1 }
print "selftest: OK"
