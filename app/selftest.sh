#!/bin/zsh -f
# Self-tests of Lectern.app that need no microphone or clicks: the record reminder's schedule parsing (fixtures in
# app/testdata) and its decisions (a made-up class, a stand-in notification). Build first: app/build.sh --build-only.
#   app/selftest.sh            → "selftest: OK" or what failed (exit 1)
#   app/selftest.sh setup      → only that part: schedule, upload, photo, window, setup, controls, feedback, files,
#                                transfer, cloud, canvas, marks, launches, intel
set -u
HERE="${0:A:h}"
OUT="${TMPDIR:-/tmp}"
OUT="$(mktemp -d "${OUT%/}/lectern-selftest.XXXXXX")"   # mktemp -d alone does not look at TMPDIR
OUT="${OUT#/private}"   # as the app writes a path in /var or /tmp
BIN="${LECTERN_BIN:-}"
ID=""
tidy() {
  rm -rf "$OUT"
  [[ -z "$ID" ]] || forget
}
forget() {   # what macOS keeps for the copy
  /usr/bin/defaults delete "$ID" 2>/dev/null
  rm -rf ~/Library/{Preferences/"$ID".plist,Caches/"$ID",HTTPStorages/"$ID",WebKit/"$ID",Saved\ Application\ State/"$ID".savedState} \
    "$(getconf DARWIN_USER_CACHE_DIR)$ID"
}
trap tidy EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
if [[ -z "$BIN" ]]; then
  # A copy of the build that is an app of its own. The build shares its settings with the installed Lectern, and the
  # factory reset check empties them for a moment: stopped right then, it would leave that Lectern without any.
  # The first name that no other copy has now. macOS never forgets an app that used the network, and looks up every one
  # it knows again and again: a new name for each run left thousands behind. The lock goes when this shell ends.
  zmodload zsh/system
  n=1
  while LOCK="$(getconf DARWIN_USER_TEMP_DIR)com.lectern.selftest.$n.lock"; : >> "$LOCK"; ! zsystem flock -t 0 "$LOCK" 2>/dev/null; do ((n++)); done
  ID="com.lectern.selftest.$n"
  forget   # what a run that was killed left under this name
  cp -c -R "$HERE/build/Lectern.app" "$OUT/Lectern.app" || { print "Build first: app/build.sh --build-only"; exit 1 }
  /usr/bin/plutil -replace CFBundleIdentifier -string "$ID" "$OUT/Lectern.app/Contents/Info.plist"
  /usr/bin/plutil -replace LSUIElement -bool YES "$OUT/Lectern.app/Contents/Info.plist"
  /usr/bin/codesign --force --sign - --identifier "$ID" "$OUT/Lectern.app" 2>/dev/null
  BIN="$OUT/Lectern.app/Contents/MacOS/Lectern"
fi
export TZ=America/Toronto   # the fixtures have times in UTC, and the checks say what they are in Toronto
export LECTERN_TEST_LID="${LECTERN_TEST_LID:-open}"
fail=0
check() { if [[ "$2" == "$3" ]]; then print "ok   $1"; else print "FAIL $1: expected «$3», got «$2»"; fail=1; fi }

# Vocab classes as in iCloud Drive/Meetings/Vocab, so course codes map to recording names
mkdir -p "$OUT/meetings/Vocab"
print "@match: Calc, MATH101\n@remind: lectures, tutorials" > "$OUT/meetings/Vocab/Calculus.txt"
print "@match: Physics, PHYS110" > "$OUT/meetings/Vocab/Physics.txt"
print "@match: DSGN100, Praxis" > "$OUT/meetings/Vocab/Praxis.txt"
export MEETINGS_DIR="$OUT/meetings"
export NAMING_CONFIG="$OUT/naming.json"
print '{"preset":"current"}' > "$NAMING_CONFIG"

# The settings as they ship, whatever a check before this one left in them
SET=(-reminderOn YES -reminderMinutes 10 -micInputUID '' -scheduleCleared NO -menuBarOn YES -menuBarIcon mic -menuBarDotOn YES -menuBarTimeOn YES -menuBarItemRecord YES -menuBarItemSystemAudio YES -menuBarItemClass YES -menuBarItemOneOff YES -menuBarItemMarks YES -menuBarItemProblem YES -menuBarItemOpen YES -menuBarItemQuit YES -menuBarItemMarkFollow YES -menuBarItemMarkMatters YES -menuBarItemMarkDeadline YES -menuBarItemOrder stop,record,systemAudio,class,oneOff,markFollow,markMatters,markDeadline,problem,open,quit -audioQuality standard -recordHotKeyCode -1 -recordHotKeyModifiers 0)

# Dump text for one page, or one pane of Settings: from its [Title] marker to the next page marker.
page_text() {
  /usr/bin/python3 -c '
import sys
pages = ["[Today]", "[Schedule]", "[Activity]", "[Lectures]", "[General]", "[Recording]", "[Menu bar]", "[Models]", "[Dictionary]", "[Integrations]", "[Account]"]
lines = open(sys.argv[1], encoding="utf-8").read().splitlines()
want = "[" + sys.argv[2] + "]"
start = next((i for i, line in enumerate(lines) if line == want), None)
if start is None:
    sys.exit(0)
end = len(lines)
for i in range(start + 1, len(lines)):
    if lines[i] in pages:
        end = i
        break
print("\n".join(lines[start:end]))
' "$1" "$2"
}
yn() { grep -F -q "$1" "$2" && print y || print n }
want() { /usr/bin/jq -r ".$1" "$E"; }
gotp() { local v; v="$(/usr/bin/plutil -extract "$1" raw "$2")" && print -r -- "$v"; }   # on macOS 15 what is wrong comes out as a value

report() {
  [[ -s "$1" ]] || { print "nothing written"; return }
  grep -v '^ok' "$1" || print OK
}

# The checks run in parts that do not depend on each other. All of them run unless part names are given;
# app/testbed.sh runs the parts side by side. A new check goes inside a part, never between two.
PARTS=("$@")
for p in $PARTS; do
  grep -q "^if part $p; then" "${0:A}" || { print "There is no part $p. The top of this script lists them."; exit 2 }
done
part() { (( ! ${#PARTS} )) || [[ " ${PARTS[*]} " == *" $1 "* ]] }

if part schedule; then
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
"$BIN" --selftest-google-lectures "$HERE/testdata/google-repeating.json" "$HERE/testdata/google-lecture-picks.json" "$OUT/google.json"
check "google calendar: a chosen repeating event becomes that class's lectures, and the others stay out" \
  "$(/usr/bin/jq -r '[.slots[].key] | join(" | ")' "$OUT/google.json")" \
  "MATH101 lecture 2026-10-22 14:00 | MATH101 lecture 2026-10-29 14:00"
mkdir -p "$OUT/google-ui"
"$BIN" --selftest-google-ui "$HERE/testdata/google-repeating.json" "$OUT/google-ui"
check "google calendar: the window lists the repeating event and can add it as a lecture" \
  "$(grep -F -q 'Weekly seminar' "$OUT/google-ui/google.txt" && grep -F -q 'Add as lecture' "$OUT/google-ui/google.txt" && grep -E -q 'Connect Google Calendar|Refresh events' "$OUT/google-ui/google.txt" && print yes || print no)" "yes"
check "calendar: a career fair is left out until it has been recorded as an event" \
  "$(/usr/bin/jq -r '[.slots[].className] | join(",")' "$OUT/cal.json" | grep -F 'Career Fair' >/dev/null && print yes || print no)" "no"
print "@noclass\n@match: Career Fair" > "$OUT/meetings/Vocab/Career Fair.txt"
"$BIN" --selftest-calendar "$HERE/testdata/calendar-week.json" "$OUT/cal-event.json"
check "calendar: a known one-off event is kept, and labs still aren't" \
  "$(/usr/bin/jq -r '[.slots[] | select(.kind == "event") | .key] | join(" | ")' "$OUT/cal-event.json")" \
  "Career Fair event 2026-10-23 10:00"
check "calendar: the event label is the name, the room and the time" \
  "$(/usr/bin/jq -r '.slots[] | select(.kind == "event") | .label' "$OUT/cal-event.json")" \
  "Career Fair, Gym (Fri Oct 23 10:00)"
rm "$OUT/meetings/Vocab/Career Fair.txt"
fi  # part schedule

if part upload; then
print "@match: Civ, ENGR120, Suspension Bridge, Introduction to Dynamics" > "$OUT/meetings/Vocab/Structures.txt"
print "@match: CS, CS110" > "$OUT/meetings/Vocab/Programming.txt"
print "@match: Eng Math, MATH120" > "$OUT/meetings/Vocab/Eng Math.txt"
# An uploaded schedule: the same classes, from a photo's text, a weekly list, a spreadsheet, an .ics, HTML or JSON.
LOOSE="MATH101 lecture 2026-10-22 14:00 | CS110 lecture 2026-10-23 12:00 | DSGN100 lecture 2026-10-26 11:00 | CS110 lecture 2026-10-26 12:00 | MATH101 tutorial 2026-10-27 10:00 | CS110 lecture 2026-10-28 12:00 | MATH101 lecture 2026-10-29 14:00 | CS110 lecture 2026-10-30 12:00 | DSGN100 lecture 2026-11-02 11:00 | CS110 lecture 2026-11-02 12:00 | MATH101 tutorial 2026-11-03 10:00 | CS110 lecture 2026-11-04 12:00"
"$BIN" --selftest-import "$HERE/testdata/schedule-loose.txt" 2026-10-22 "$OUT/loose.json" $SET
check "upload: a weekly list keeps lectures and Calc tutorials, for the next 14 days" \
  "$(/usr/bin/jq -r '[.slots[].key] | join(" | ")' "$OUT/loose.json")" "$LOOSE"
check "upload: a nickname on the list is the vocab class, and the room is kept" \
  "$(/usr/bin/jq -r '[.slots[].className] | join(",")' "$OUT/loose.json") | $(/usr/bin/jq -r '.slots[0].label' "$OUT/loose.json")" \
  "Calculus,Programming,Praxis,Programming,Calculus,Programming,Calculus,Programming,Praxis,Programming,Calculus,Programming | MATH101 lecture, Hall 1130 (Thu Oct 22 14:00)"
"$BIN" --selftest-import "$HERE/testdata/schedule-week.csv" 2026-10-22 "$OUT/csv.json" $SET
check "upload: a calendar spreadsheet, 12-hour times included; labs, practicals and all-day events left out" \
  "$(/usr/bin/jq -r '[.slots[].key] | join(" | ")' "$OUT/csv.json")" \
  "MATH101 lecture 2026-10-22 14:00 | PHYS110 lecture 2026-10-22 16:00 | MATH101 tutorial 2026-11-03 10:00"
"$BIN" --selftest-import "$HERE/testdata/schedule-week.ics" 2026-10-22 "$OUT/ics.json" $SET
check "upload: an .ics file, weekly rule included; cancelled, all-day and other tutorials left out" \
  "$(/usr/bin/jq -r '[.slots[].key] | join(" | ")' "$OUT/ics.json")" \
  "MATH101 lecture 2026-10-22 14:00 | PHYS110 lecture 2026-10-22 16:00 | PHYS110 lecture 2026-10-29 16:00 | MATH101 tutorial 2026-11-03 10:00"
check "upload: a folded .ics location is the room" \
  "$(/usr/bin/jq -r '.slots[0].label' "$OUT/ics.json")" "MATH101 lecture, Hall 1130 (Thu Oct 22 14:00)"
"$BIN" --selftest-import "$HERE/testdata/schedule-acorn.ics" 2026-10-22 "$OUT/acorn.json" $SET
check "upload: an ACORN calendar keeps lectures and asked-for tutorials, not practicals" \
  "$(/usr/bin/jq -r '[.slots[].key] | join(" | ")' "$OUT/acorn.json")" \
  "MATH101 lecture 2026-10-22 14:00 | PHYS110 lecture 2026-10-22 16:00 | MATH101 tutorial 2026-10-27 10:00 | MATH101 lecture 2026-10-29 14:00 | PHYS110 lecture 2026-10-29 16:00"
"$BIN" --selftest-import "$HERE/testdata/schedule.html" 2026-10-22 "$OUT/html.json" $SET
check "upload: an HTML timetable" \
  "$(/usr/bin/jq -r '[.slots[].key] | join(" | ")' "$OUT/html.json")" "MATH101 lecture 2026-10-22 14:00"
"$BIN" --selftest-import "$HERE/testdata/schedule-simple.json" 2026-10-22 "$OUT/simple.json" $SET
check "upload: a JSON list of classes" \
  "$(/usr/bin/jq -r '[.slots[].key] | join(" | ")' "$OUT/simple.json")" \
  "MATH101 lecture 2026-10-22 14:00 | MATH101 tutorial 2026-11-03 10:00"
"$BIN" --selftest-calendar "$HERE/testdata/calendar-week.json" "$OUT/cal.json"
"$BIN" --selftest-import "$HERE/testdata/calendar-week.json" 2026-10-22 "$OUT/upcal.json" $SET
check "upload: a Google Calendar JSON export is the same classes as the calendar" \
  "$(/usr/bin/jq -r '[.slots[].key] | join(" | ")' "$OUT/upcal.json")" \
  "$(/usr/bin/jq -r '[.slots[].key] | join(" | ")' "$OUT/cal.json")"
"$BIN" --selftest-import "$HERE/testdata/schedule-monday.txt" 2026-12-30 "$OUT/monday.json" $SET
check "upload: a weekday with no date rolls into January" \
  "$(/usr/bin/jq -r '[.slots[].key] | join(" | ")' "$OUT/monday.json")" \
  "MATH101 lecture 2027-01-04 12:00 | MATH101 lecture 2027-01-11 12:00"
"$BIN" --selftest-import "$HERE/testdata/schedule-loose.txt" 2026-10-22 "$OUT/loose-end.json" --end-date 2026-10-29 $SET
check "upload: a last day of classes keeps that day and drops later ones" \
  "$(/usr/bin/jq -r '[.slots[].key] | join(" | ")' "$OUT/loose-end.json")" \
  "MATH101 lecture 2026-10-22 14:00 | CS110 lecture 2026-10-23 12:00 | DSGN100 lecture 2026-10-26 11:00 | CS110 lecture 2026-10-26 12:00 | MATH101 tutorial 2026-10-27 10:00 | CS110 lecture 2026-10-28 12:00 | MATH101 lecture 2026-10-29 14:00"
"$BIN" --selftest-import "$HERE/testdata/schedule-week.ics" 2026-10-22 "$OUT/ics-end.json" --end-date 2026-10-29 $SET
check "upload: a last day of classes also stops a dated .ics" \
  "$(/usr/bin/jq -r '[.slots[].key] | join(" | ")' "$OUT/ics-end.json")" \
  "MATH101 lecture 2026-10-22 14:00 | PHYS110 lecture 2026-10-22 16:00 | PHYS110 lecture 2026-10-29 16:00"
"$BIN" --selftest-import "$HERE/testdata/schedule-loose.txt" 2026-11-05 "$OUT/loose-after.json" --end-date 2026-10-29 $SET
check "upload: after the last day of classes the weekly list is empty" \
  "$(/usr/bin/jq -r '[.slots[].key] | join(" | ")' "$OUT/loose-after.json")" ""
"$BIN" --selftest-import "$HERE/testdata/schedule-loose.txt" 2026-10-22 "$OUT/loose-start.json" --start-date 2026-10-26 --end-date 2026-10-29 $SET
check "upload: a start of classes drops the days before it" \
  "$(/usr/bin/jq -r '[.slots[].key] | join(" | ")' "$OUT/loose-start.json")" \
  "DSGN100 lecture 2026-10-26 11:00 | CS110 lecture 2026-10-26 12:00 | MATH101 tutorial 2026-10-27 10:00 | CS110 lecture 2026-10-28 12:00 | MATH101 lecture 2026-10-29 14:00"
"$BIN" --selftest-import "$HERE/testdata/schedule-loose.txt" 2026-10-22 "$OUT/loose-later.json" --start-date 2026-11-05 $SET
check "upload: a start of classes still ahead opens on that day" \
  "$(/usr/bin/jq -r '[.slots[].key] | join(" | ")' "$OUT/loose-later.json")" \
  "MATH101 lecture 2026-11-05 14:00 | CS110 lecture 2026-11-06 12:00 | DSGN100 lecture 2026-11-09 11:00 | CS110 lecture 2026-11-09 12:00 | MATH101 tutorial 2026-11-10 10:00 | CS110 lecture 2026-11-11 12:00 | MATH101 lecture 2026-11-12 14:00 | CS110 lecture 2026-11-13 12:00 | DSGN100 lecture 2026-11-16 11:00 | CS110 lecture 2026-11-16 12:00 | MATH101 tutorial 2026-11-17 10:00 | CS110 lecture 2026-11-18 12:00"
# A kept timetable as a launch reads it: a calendar with a class that starts later, one of every second week, a break and an end.
/usr/bin/python3 - "$OUT" <<'PY'
import json, sys
def event(title, day, start, end, rule, place, without=""):
    return "\n".join(["BEGIN:VEVENT", f"SUMMARY:{title}", f"DTSTART:{day}T{start}00", f"DTEND:{day}T{end}00", f"RRULE:FREQ=WEEKLY;UNTIL=20261209T235959;{rule}",
                      *([f"EXDATE:{without}"] if without else []), f"LOCATION:{place}", "END:VEVENT", ""])
calendar = "BEGIN:VCALENDAR\n" + event("MATH 1300", "20260908", "1000", "1050", "BYDAY=TU,TH", "SCI 205", "20261110T100000,20261112T100000") \
    + event("BIOL 1107", "20260909", "1500", "1650", "BYDAY=WE;INTERVAL=2", "SCI 100") + event("CHEM 1212", "20261019", "0900", "0950", "BYDAY=MO", "SCI 101") + "END:VCALENDAR\n"
year = "BEGIN:VCALENDAR\n" + event("PHYS 150 Waves", "20260908", "1500", "1550", "BYDAY=TU,TH", "SCI 205") \
    + event("PHYS 151 Waves", "20270112", "1500", "1550", "BYDAY=TU,TH", "SCI 205").replace("20261209", "20270409") + event("Thermo Lecture", "20260909", "1300", "1350", "BYDAY=WE", "") + "END:VCALENDAR\n"
corrections = [{"wrong": "3 10:00 MATH1300 lecture", "right": "Tuesday 11:00 MATH1300 lecture"}, {"wrong": "5 10:00 MATH1300 lecture"},
               {"wrong": "4 15:00 BIOL1107 lecture", "right": "Wednesday 16:00 BIOL1108 lecture"}, {"right": "Friday 09:00 CS1331 lecture 2026-09-08 to 2026-12-12"}]
weekly = "Monday 10:00-10:50 MATH101 lecture\nThursday 14:00-14:50 MATH101 lecture"
for name, upload in {"calendar": {"text": calendar}, "corrected": {"text": calendar, "corrections": corrections}, "started": {"text": calendar, "startDate": "2026-08-05"},
                     "year": {"text": year, "corrections": [{"wrong": "5 15:00 PHYS150 lecture", "right": "Thursday 17:00 PHYS150 lecture", "names": ["PHYS150", "Waves", "PHYS151"]},
                                                            {"right": "Friday 09:00 THERMO lecture", "newNames": ["Heat", "Thermo"], "first": "2026-09-14", "last": "2026-12-11"}]},
                     "weekly": {"text": weekly, "corrections": [{"wrong": "2 10:00 MATH101 lecture"}, {"right": "Friday 09:00 CS1331 lecture"}]}}.items():
    json.dump({"fileName": "week.ics", **upload}, open(f"{sys.argv[1]}/kept-{name}.json", "w"))
PY
# The classes to come on that day, or with "past" those before it, or with "term" the days of a lecture that is added by hand.
kept() {
  "$BIN" --selftest-upload "$OUT/kept-$1.json" "$2" "$OUT/kept.txt" $SET
  case "${3:-}" in
    past) sed -n '/^past$/,$p' "$OUT/kept.txt" | sed '1d;$d' ;;
    term) tail -1 "$OUT/kept.txt" ;;
    *) sed '/^past$/,$d' "$OUT/kept.txt" ;;
  esac | sed -E 's/ (lecture|tutorial) 20[0-9]{2}-/ /' | paste -sd'|' - | sed 's/|/ | /g'
}
check "kept timetable: weeks before a term its first two weeks are read, with the classes of every day" "$(kept calendar 2026-08-05)" \
  "MATH1300 09-08 10:00-10:50, SCI 205 | BIOL1107 09-09 15:00-16:50, SCI 100 | MATH1300 09-10 10:00-10:50, SCI 205 | MATH1300 09-15 10:00-10:50, SCI 205 | MATH1300 09-17 10:00-10:50, SCI 205"
check "kept timetable: ... also when only its first days are near, and when the start of classes is set long before" \
  "$([[ "$(kept calendar 2026-08-27)" == "$(kept calendar 2026-08-05)" && "$(kept started 2026-08-05)" == "$(kept calendar 2026-08-05)" ]] && print yes || print no)" "yes"
check "kept timetable: a correction changes a class on each of its own days, with its length and room, and a lecture that was added comes every week" "$(kept corrected 2026-09-21)" \
  "MATH1300 09-22 11:00-11:50, SCI 205 | BIOL1108 09-23 16:00-17:50, SCI 100 | CS1331 09-25 09:00 | MATH1300 09-29 11:00-11:50, SCI 205 | CS1331 10-02 09:00"
check "kept timetable: ... and a class that starts later is still there, and so is the break" "$(kept corrected 2026-11-09)" \
  "CHEM1212 11-09 09:00-09:50, SCI 101 | CS1331 11-13 09:00 | CHEM1212 11-16 09:00-09:50, SCI 101 | MATH1300 11-17 11:00-11:50, SCI 205 | BIOL1108 11-18 16:00-17:50, SCI 100 | CS1331 11-20 09:00"
check "kept timetable: ... and all of them end with the term, and count when they are over" \
  "$(kept corrected 2026-12-14); $(kept corrected 2026-12-14 past | tr '|' '\n' | grep -c .); $(kept corrected 2026-12-14 past | grep -c 'MATH1300 [0-9-]* 10:00')" "; 20; 0"
check "kept timetable: a lecture that is added gets the days of the term, those of a new one after it, and no end in a weekly timetable" \
  "$(kept calendar 2026-09-21 term); $(kept calendar 2026-12-14 term); $(kept weekly 2026-09-21 term)" "2026-09-08 to 2026-12-12; 2026-12-14 to 2027-12-14; no end"
check "kept timetable: a weekly timetable is corrected in the same way" "$(kept weekly 2026-09-21)" \
  "MATH101 09-24 14:00-14:50 | CS1331 09-25 09:00 | MATH101 10-01 14:00-14:50 | CS1331 10-02 09:00"
print "@match: Waves, PHYS150, PHYS151" > "$OUT/meetings/Vocab/Waves.txt"
print "@match: Thermo" > "$OUT/meetings/Vocab/Heat.txt"
check "kept timetable: a correction of the autumn course is not one of the winter course that has the same word list" \
  "$(kept year 2026-11-23 | tr '|' '\n' | grep -c 'PHYS150 .* 17:00-17:50'); $(kept year 2027-01-11 | tr '|' '\n' | grep -o 'PHYS.* 15:00' | paste -sd, -)" \
  "2; PHYS151 01-12 15:00,PHYS151 01-14 15:00,PHYS151 01-19 15:00,PHYS151 01-21 15:00"
check "kept timetable: a lecture that is added to a class without a code comes every week, from the first day that is noted to the last" \
  "$(kept year 2026-09-07 | tr '|' '\n' | grep -o 'Heat.* 09:00' | paste -sd, -); $(kept year 2026-11-30 | tr '|' '\n' | grep -o 'Heat.* 09:00' | paste -sd, -); $(kept year 2026-12-07 | tr '|' '\n' | grep -o 'Heat.* 09:00' | paste -sd, -)" \
  "Heat 09-18 09:00; Heat 12-04 09:00,Heat 12-11 09:00; Heat 12-11 09:00"
rm "$OUT/meetings/Vocab/Waves.txt" "$OUT/meetings/Vocab/Heat.txt"
mkdir -p "$OUT/import-ui-work"
print "@match: Concert Choir" > "$OUT/meetings/Vocab/Choir.txt"
WORK_DIR="$OUT/import-ui-work" "$BIN" --selftest-import-ui "$HERE/testdata/schedule-loose.txt" 2026-10-22 "$OUT/import-ui" $SET
rm "$OUT/meetings/Vocab/Choir.txt"
IU="$(cat "$OUT/import-ui/import.txt" 2>/dev/null)"
igot() { [[ "$IU" == *"$1"* ]] && print yes || print no }
check "import ui: the classes it found, without the file name or the count line" \
  "$(igot 'Calculus') $(igot 'Programming') $(igot 'Praxis') $(igot 'Schedule imported') $(igot 'schedule-loose.txt') $(igot '12 classes')" \
  "yes yes yes no no no"
check "import ui: one week, Monday through Friday, with Thursday's MATH101 lecture and no room" \
  "$(igot 'Lecture schedule') $(igot 'Mon') $(igot 'Tue') $(igot 'Wed') $(igot 'Thu') $(igot 'Fri') $(igot '14:00') $(igot 'MATH101') $(igot 'Hall 1130')" \
  "yes yes yes yes yes yes yes yes no"
check "import ui: a picture of the window" "$([[ -s "$OUT/import-ui/import.png" ]] && print yes || print no)" "yes"
E="$(cat "$OUT/import-ui/edit.txt" 2>/dev/null)"
check "import ui: a correction replaces Thursday's lecture and stays on the week" \
  "$([[ "$E" == *PHYS110* ]] && print yes || print no) $([[ "$E" == *Lecture\ schedule* ]] && print yes || print no)" "yes yes"
EL=("${(@f)$(cat "$OUT/import-ui/edit-lines.txt" 2>/dev/null)}")
check "import ui: a correction is kept as what was wrong and what is right" \
  "$EL[1]" '5 14:00 MATH101 lecture > Thursday 15:00 PHYS110 lecture'
check "import ui: of two classes at the same time only the one the dialog names is taken out" "$EL[2]" '5 14:00 MATH101 lecture > -'
check "import ui: ... or corrected, also to a time early in the morning" \
  "$EL[3]; $EL[7]" '5 14:00 MATH101 lecture > Thursday 14:00 PHYS110 lecture; 5 14:00 MATH101 lecture > Thursday 06:00 am MATH101 lecture'
check "import ui: Save with nothing corrected saves nothing, also when the course is written with its section" "$EL[4]; $EL[8]" "nothing; nothing"
check "import ui: nor does a time that cannot be read, or none, and a tutorial of a class that keeps none" \
  "$EL[5]; $EL[6]; $EL[10]" "refused, saved nothing; refused, saved nothing; refused, saved nothing"
check "import ui: a code of another shape is one class" "$EL[9]" '5 14:00 MATH101 lecture > Thursday 14:00 MATH1ZA3 lecture'
check "import ui: a lecture whose title has a code and the name of a word list stays in that class at another time, and only a lecture of another class leaves it" \
  "$EL[11]; $EL[12]" "5 14:00 MUS110 lecture > Thursday 15:00 MUS110 lecture, in Choir; 5 14:00 MUS110 lecture > Thursday 14:00 PHYS110 lecture, now PHYS110"
AL=("${(@f)$(cat "$OUT/import-ui/add-lines.txt" 2>/dev/null)}")
check "import ui: a class the picture missed can be added on any day, with a code that is new or looks like a building" \
  "$(igot 'Add a lecture…'); $AL[1]; $AL[2]" "yes; - > Saturday 09:00 MATH1300 lecture; - > Thursday 14:00 BA101 lecture"
check "import ui: ... or chosen from the list, once" "$AL[3]; $AL[4]" "nothing; - > Monday 10:00 MATH101 lecture"
check "import ui: ... or called by its name, also a class whose word list has no code" \
  "$AL[8]; $AL[9]" "- > Monday 10:00 MATH101 lecture; - > Monday 10:00 CONCERT CHOIR lecture"
check "import ui: ... and a course or time that cannot be read, or none, saves nothing" \
  "$AL[5]; $AL[6]; $AL[7]" "refused, saved nothing; refused, saved nothing; refused, saved nothing"
check "import ui: start of classes and end of classes can be set" \
  "$(igot 'Start of classes') $(igot 'End of classes')" "yes yes"
IS="$(cat "$OUT/import-ui/schedule.txt" 2>/dev/null)"
check "import ui: Schedule can reopen the lecture schedule after the review window" \
  "$([[ "$IS" == *'Lecture schedule'* ]] && print yes || print no) $([[ "$IS" == *$'\nShow\n'* ]] && print yes || print no)" "yes yes"
"$BIN" --selftest-grid 2026-10-22 "$OUT/grid.json" $SET
check "upload: a photo of a weekly grid, read from where each course sits" \
  "$(/usr/bin/jq -r '[.slots[].key] | join(" | ")' "$OUT/grid.json")" \
  "MATH101 lecture 2026-10-22 14:00 | MATH101 tutorial 2026-10-27 10:00 | MATH101 lecture 2026-10-29 14:00 | MATH101 tutorial 2026-11-03 10:00"
rm "$OUT/meetings/Vocab/Structures.txt" "$OUT/meetings/Vocab/Programming.txt" "$OUT/meetings/Vocab/Eng Math.txt"

"$BIN" --selftest-schedule "$HERE/testdata/schedule-oct.txt" 2026-10-22 "$OUT/oct.json" $SET
OCT="PHYS110 lecture 2026-10-22 10:00 | MATH101 lecture 2026-10-22 14:00 | ENGR120 lecture 2026-10-22 16:00 | DSGN100 lecture 2026-10-23 11:00 | CS110 lecture 2026-10-23 12:00 | DSGN100 lecture 2026-11-03 09:00 | MATH101 tutorial 2026-11-03 10:00 | MATH120 lecture 2026-11-03 16:00"
check "lectures of every course and MATH101 tutorials; no practicals, studios or other tutorials" \
  "$(/usr/bin/jq -r '[.slots[].key] | join(" | ")' "$OUT/oct.json")" "$OCT"
"$BIN" --selftest-import "$HERE/testdata/schedule-oct.txt" 2026-10-22 "$OUT/upoct.json" $SET
check "upload: the course-hub timetable text is the same classes" \
  "$(/usr/bin/jq -r '[.slots[].key] | join(" | ")' "$OUT/upoct.json")" "$OCT"
check "recordings are named after the vocab class (the code when there is none)" \
  "$(/usr/bin/jq -r '[.slots[].className] | join(",")' "$OUT/oct.json")" \
  "Physics,Calculus,ENGR120,Praxis,CS110,Praxis,Calculus,MATH120"
check "the label carries the room and the date" \
  "$(/usr/bin/jq -r '.slots[1].label' "$OUT/oct.json")" "MATH101 lecture, Hall 1130 (Thu Oct 22 14:00)"
check "reminder windows: 10 to 17 min after each start, minute by minute, nothing on the hour" \
  "$(/usr/bin/jq -r '[.windows["2026-10-22 14:00"], .windows["2026-10-22 14:09"], .windows["2026-10-22 14:10"], .windows["2026-10-22 14:17"], .windows["2026-10-22 14:18"]] | map(. // "-") | join(" | ")' "$OUT/oct.json")" \
  "- | - | MATH101 lecture, Hall 1130 (Thu Oct 22 14:00) | MATH101 lecture, Hall 1130 (Thu Oct 22 14:00) | -"
check "8 minutes for each of the 8 classes" "$(/usr/bin/jq '.windows | length' "$OUT/oct.json")" "64"

"$BIN" --selftest-schedule "$HERE/testdata/schedule-newyear.txt" 2026-12-30 "$OUT/ny.json" $SET
check "January after a December start is next year" \
  "$(/usr/bin/jq -r '[.slots[].key] | join(" | ")' "$OUT/ny.json")" "PHYS110 lecture 2026-12-30 10:00 | MATH101 lecture 2027-01-04 12:00"

"$BIN" --selftest-reminder "$OUT/reminder" $SET
check "reminder decisions (once per class, only in its window, only while someone is at the Mac)" \
  "$(cat "$OUT/reminder/reminder-status.txt" 2>/dev/null)" "OK"

# The settings do what they say
"$BIN" --selftest-schedule "$HERE/testdata/schedule-oct.txt" 2026-10-22 "$OUT/five.json" -reminderOn YES -reminderMinutes 5
check "setting: asking 5 min after the start moves the reminder window" \
  "$(/usr/bin/jq -r '[.windows["2026-10-22 14:04"], .windows["2026-10-22 14:05"], .windows["2026-10-22 14:12"], .windows["2026-10-22 14:13"]] | map(if . then "y" else "-" end) | join("")' "$OUT/five.json")" "-yy-"
"$BIN" --selftest-reminder "$OUT/off" -reminderOn NO -reminderMinutes 10
check "setting: reminders off means no asking (the decisions test then reports what's missing)" \
  "$([[ "$(cat "$OUT/off/reminder-status.txt" 2>/dev/null)" == *"expected one reminder"* ]] && print yes || print no)" "yes"
fi  # part upload

if part photo; then
# A picture of a timetable, read with the text recognition in macOS.
"$BIN" --selftest-ocr 2026-10-22 "$OUT/ocr.json" $SET
ocr_slots="$(/usr/bin/jq -r '[.slots[].key] | join(" | ")' "$OUT/ocr.json")"
ocr_text="$(/usr/bin/jq -r '.text' "$OUT/ocr.json")"
check "upload: a picture of a timetable is read" "$ocr_slots" \
  "MATH101 lecture 2026-10-22 14:00 | PHYS110 lecture 2026-10-22 16:00"
[[ "$ocr_slots" == "MATH101 lecture 2026-10-22 14:00 | PHYS110 lecture 2026-10-22 16:00" ]] || print "ocr text: $ocr_text"
# A picture is remembered once it has been read. An empty reading, which a busy Mac can produce, is not an answer.
OCRC="$OUT/ocr-cache"; mkdir -p "$OCRC"
GRID="$HERE/testdata/parser-db/sources/mock-grid-24h.png"
CACHES_DIR="$OCRC" "$BIN" --selftest-import "$GRID" 2026-09-14 "$OUT/ocr-1.json" $SET
check "upload: a read picture is remembered" "$(ls "$OCRC/lectern-schedule-ocr" | grep -vc -- '-table.json')" "1"
/usr/bin/python3 - "$OCRC/lectern-schedule-ocr" <<'PY'
import json, sys
from pathlib import Path
for f in Path(sys.argv[1]).glob("*.json"):
    d = json.loads(f.read_text())
    if "boxes" in d:
        d["boxes"], d["text"] = [], ""
        f.write_text(json.dumps(d))
PY
CACHES_DIR="$OCRC" "$BIN" --selftest-import "$GRID" 2026-09-14 "$OUT/ocr-2.json" $SET
check "upload: an empty remembered reading is read again" \
  "$(/usr/bin/jq '.slots | length' "$OUT/ocr-1.json") $(/usr/bin/jq '.slots | length' "$OUT/ocr-2.json")" "8 8"
fi  # part photo

if part window; then
# The status window, on a made-up pipeline: one agent failing, the GPU host down, two recent lectures
C="$OUT/caches"; A="$OUT/agents"; T="$OUT/meetings/Transcripts"
mkdir -p "$C/meeting-transcriber-remote" "$A" "$T/Calc" "$T/Praxis" "$OUT/meetings/Failed"
print -l "# fixture" "inbox 1790000000 a.m4a" "draft 1790000000 1800 Calc/x.json" "draft 1790000000 1800 Praxis/y.json" > "$C/meeting-transcriber.status"
# b.m4a arrived after that file was written, which is how it looks during a run.
mkdir -p "$OUT/meetings/Inbox"
print -n 'x' > "$OUT/meetings/Inbox/a.m4a"
print -n 'x' > "$OUT/meetings/Inbox/b.m4a"
print -n 'x' > "$OUT/meetings/Failed/broken.m4a"
print '{"job": "out"}' > "$C/meeting-transcriber-remote/1.json"
print '{"job": "bad", "failed": 1}' > "$C/meeting-transcriber-remote/2.json"
touch "$C/meeting-transcriber-remote/unreachable"
/usr/bin/plutil -create xml1 "$A/com.$USER.meeting-transcriber.nightly.plist"
/usr/bin/plutil -insert EnvironmentVariables -dictionary "$A/com.$USER.meeting-transcriber.nightly.plist"
/usr/bin/plutil -insert EnvironmentVariables.ACCURATE_HOST -string me@gpu "$A/com.$USER.meeting-transcriber.nightly.plist"
print -l '#!/bin/zsh -f' 'print "meeting-transcriber.nightly cannot start (exit 78)."' > "$OUT/watchdog.sh"
mkdir -p "$OUT/meetings/Processed/Calc"
AUDIO_REL="Processed/Calc/calc.m4a"
AUDIO="$OUT/meetings/$AUDIO_REL"
ffmpeg -nostdin -y -f lavfi -i anullsrc=r=16000:cl=mono -t 2 -c:a aac "$AUDIO" >/dev/null 2>&1 || true
print -r -- "{\"engine\": \"qwen3-asr\", \"quality\": {\"rating\": \"good\"}, \"duration\": 120, \"class\": \"Calc\", \"audio\": \"$AUDIO_REL\", \"speakers\": [\"Instructor\"], \"turns\": [{\"speaker\": \"Instructor\", \"start\": 0, \"end\": 12, \"text\": \"The limit of a function is the value it approaches.\", \"words\": [{\"text\": \"The\", \"start\": 0.0, \"end\": 0.3}, {\"text\": \"limit\", \"start\": 0.4, \"end\": 0.8}, {\"text\": \"of\", \"start\": 0.9, \"end\": 1.1}, {\"text\": \"a\", \"start\": 1.2, \"end\": 1.3}, {\"text\": \"function\", \"start\": 1.4, \"end\": 2.0}, {\"text\": \"is\", \"start\": 2.1, \"end\": 2.3}, {\"text\": \"the\", \"start\": 2.4, \"end\": 2.6}, {\"text\": \"value\", \"start\": 2.7, \"end\": 3.2}, {\"text\": \"it\", \"start\": 3.3, \"end\": 3.5}, {\"text\": \"approaches.\", \"start\": 3.6, \"end\": 4.2}]}], \"marks\": [{\"t\": 8, \"label\": \"this matters\"}]}" > "$T/Calc/2026-11-04 14.10 Calc – Limits and continuity.json"
print notes > "$T/Calc/2026-11-04 14.10 Calc – Limits and continuity.notes.md"
print '# Calc' > "$T/Calc/2026-11-04 14.10 Calc – Limits and continuity.md"
print '1' > "$T/Calc/2026-11-04 14.10 Calc – Limits and continuity.srt"
mkdir -p "$OUT/course/Calc"
print "@folder: $OUT/course/Calc" > "$OUT/meetings/Vocab/Calc.txt"
print copy > "$OUT/course/Calc/2026-11-04 14.10 Calc – Limits and continuity.md"
print '{"engine": "parakeet", "turns": [{"speaker": "Speaker 1", "start": 1, "end": 4, "text": "Welcome to Praxis."}]}' > "$T/Praxis/2026-11-03 09.18 University of Somewhere - Main Campus 34.json"
print '{"engine": "parakeet"}' > "$T/Praxis/2026-11-03 09.18 University of Somewhere - Main Campus 34.fast.json"
mkdir -p "$OUT/work"
print '["Calculus","Physics","Praxis"]' > "$OUT/work/class-list.json"
mkdir -p "$OUT/fluid-models" "$OUT/hf-hub" "$OUT/fluid-models/parakeet-tdt-0.6b-v2" \
  "$OUT/fluid-models/speaker-diarization" "$OUT/hf-hub/models--CohereLabs--cohere-transcribe-2.0"
print -n 'vvvv' > "$OUT/fluid-models/parakeet-tdt-0.6b-v2/Encoder.mlmodelc"
print -n 'dddd' > "$OUT/fluid-models/speaker-diarization/config.json"
print -n 'cccc' > "$OUT/hf-hub/models--CohereLabs--cohere-transcribe-2.0/model.safetensors"
CACHES_DIR="$C" LAUNCH_AGENTS_DIR="$A" WATCHDOG="$OUT/watchdog.sh" WORK_DIR="$OUT/work" \
  MODEL_CONFIG="$OUT/models-choice.json" FLUIDAUDIO_MODELS="$OUT/fluid-models" \
  HUGGINGFACE_HUB_CACHE="$OUT/hf-hub" "$BIN" --selftest-status "$OUT/status" $SET -appIconColour teal -appIconLook dark
S="$(cat "$OUT/status/status.txt" 2>/dev/null)"
got() { [[ "$S" == *"$1"* ]] && print yes || print no }
check "status: the watchdog's problem shows, not All good" "$(got 'meeting-transcriber.nightly cannot start (exit 78).') $(got 'All good')" "yes no"
TODAY="$(page_text "$OUT/status/status.txt" Today)"
ACT="$(page_text "$OUT/status/status.txt" Activity)"
tgot() { [[ "$TODAY" == *"$1"* ]] && print yes || print no }
agot() { [[ "$ACT" == *"$1"* ]] && print yes || print no }
check "status: the sidebar has the pages, then every class with how many lectures it has" \
  "$(print -r -- "$S" | grep -m1 '^sidebar: ')" \
  "sidebar: Today, Schedule, Activity, Lectures, All Lectures 2, Calculus, Physics, Praxis 1, Calc 1"
check "status: Today can record, says what failed, takes a file, and leaves what waits to Activity" \
  "$(tgot '[popup] New recording') $(tgot $'\nRecord\n') $(tgot '1 recording failed') $(tgot 'Drop a recording or a timetable') $(tgot 'Choose a file…') $(tgot 'a.m4a')" \
  "yes yes yes yes yes no"
check "status: Activity lists what waits, the GPU job, and failed recordings" \
  "$(agot 'Now') $(agot 'out') $(agot 'On the GPU host') $(agot 'Waiting') $(agot 'a.m4a') $(agot 'b.m4a') $(agot 'Failed') $(agot 'broken.m4a') $(agot 'Nothing is processing')" \
  "yes yes yes yes yes yes yes yes no"
check "status: what waits, two for a draft and two for the accurate pass" \
  "$(print -r -- "$ACT" | grep -cx 'For its draft') $(print -r -- "$ACT" | grep -cx 'For the accurate pass')" "2 2"
check "status: Today lists the day's classes and the latest lectures" \
  "$(tgot 'Classes') $(tgot 'No classes today') $(tgot 'Latest lectures') $(tgot 'Limits and continuity') $(tgot 'All lectures')" "yes yes yes yes yes"
check "status: GPU host down, one job out (the failed one doesn't count)" "$(got 'GPU host unreachable, drafts wait (me@gpu), 1 out')" "yes"
check "status: lectures, newest first, without place names or .fast" \
  "$(got 'Wed Nov 4, 14:10') $(got 'Calc – Limits and continuity') $(got 'Audio good') $(got 'Tue Nov 3, 09:18') $(got 'Praxis') $(got 'University of Somewhere')" \
  "yes yes yes yes yes no"
check "status: a lecture the accurate pass has not read is marked Draft" \
  "$(page_text "$OUT/status/status.txt" Lectures | grep -A1 'Praxis' | grep -m1 -x -E 'Draft|Final')" "Draft"
LACT="$(cat "$OUT/status/lecture-actions.txt" 2>/dev/null)"
check "lectures: the open one stays open, one asked for opens, and one not listed yet waits" \
  "$(print -r -- "$LACT" | grep '^kept: ')" "kept: b a a c b none"
check "lectures: filling the list again does not jump to the first lecture" \
  "$(print -r -- "$LACT" | grep '^open after the list was filled again: ')" "open after the list was filled again: Praxis"
# Lecture index: the catalog lists current lectures, and the window reads it.
MEETINGS_DIR="$OUT/meetings" /usr/bin/python3 "$HERE/../engine/transcribe_meetings.py" --write-index >/dev/null
IDX="$T/index.json"
check "index: the catalog lists both lectures, not the kept draft" \
  "$(/usr/bin/python3 -c 'import json,sys; d=json.load(open(sys.argv[1])); names=[e["stem"] for e in d["lectures"]]; classes=[e["class"] for e in d["lectures"]]; print(len(names), names[0].startswith("2026-11-04"), "Praxis" in classes, any(".fast.json" in (e.get("json") or "") for e in d["lectures"]), d["lectures"][0]["class"])' "$IDX")" \
  "2 True True False Calc"
CACHES_DIR="$C" LAUNCH_AGENTS_DIR="$A" WATCHDOG="$OUT/watchdog.sh" WORK_DIR="$OUT/work" \
  MODEL_CONFIG="$OUT/models-choice.json" FLUIDAUDIO_MODELS="$OUT/fluid-models" \
  HUGGINGFACE_HUB_CACHE="$OUT/hf-hub" "$BIN" --selftest-status "$OUT/status-index" $SET -appIconColour teal -appIconLook dark
I="$(cat "$OUT/status-index/status.txt" 2>/dev/null)"
check "index: the window lists lectures from the catalog" \
  "$([[ "$I" == *'Calc – Limits and continuity'* ]] && print yes || print no) $([[ "$I" == *'Tue Nov 3, 09:18'* ]] && print yes || print no)" \
  "yes yes"
/usr/bin/python3 -c 'import json,sys; p=sys.argv[1]; d=json.load(open(p)); d["lectures"]=[e for e in d["lectures"] if e.get("class")=="Calc"]; json.dump(d, open(p,"w"))' "$IDX"
CACHES_DIR="$C" LAUNCH_AGENTS_DIR="$A" WATCHDOG="$OUT/watchdog.sh" WORK_DIR="$OUT/work" \
  MODEL_CONFIG="$OUT/models-choice.json" FLUIDAUDIO_MODELS="$OUT/fluid-models" \
  HUGGINGFACE_HUB_CACHE="$OUT/hf-hub" "$BIN" --selftest-status "$OUT/status-index-one" $SET -appIconColour teal -appIconLook dark
O="$(cat "$OUT/status-index-one/status.txt" 2>/dev/null)"
check "index: a catalog that omits a lecture hides it from the window" \
  "$([[ "$O" == *'Calc – Limits and continuity'* ]] && print yes || print no) $([[ "$O" == *'Tue Nov 3, 09:18'* ]] && print yes || print no)" \
  "yes no"
rm -f "$IDX"
check "status: a lecture can be read in the window" \
  "$(got 'The limit of a function is the value it approaches.') $(got 'Instructor') $(got 'This matters') $(got 'Contents') $(got 'Show file') $(got 'Add slides')" \
  "yes yes yes yes yes yes"
check "status: Show file lists the lecture's files and where they are" \
  "$(got 'Show transcript') $(got 'Show recording') $(got 'Limits and continuity.notes.md') $(got 'Show subtitles') $(got 'Show JSON') $(got 'Show course copy') $(got "$AUDIO") $(got "$OUT/course/Calc")" \
  "yes yes yes yes yes yes yes yes"
check "status: Play shows when the recording file is still there" \
  "$([[ -s "$AUDIO" ]] && got Play || print yes)" "yes"
check "status: a Meetings-relative audio path still finds the recording" \
  "$(got 'Show recording') $(got "$AUDIO")" "yes yes"
"$BIN" --selftest-lecture-search "approaches" "$OUT/search-spoken.txt"
check "lectures search: a phrase from the transcript finds the lecture, even when the title does not" \
  "$(cat "$OUT/search-spoken.txt" 2>/dev/null)" "Calc – Limits and continuity"
"$BIN" --selftest-lecture-search "Welcome to Praxis" "$OUT/search-praxis.txt"
check "lectures search: spoken text in another class is found too" \
  "$(cat "$OUT/search-praxis.txt" 2>/dev/null)" "Praxis"
"$BIN" --selftest-lecture-search "Limits" "$OUT/search-title.txt"
check "lectures search: a title word still matches" \
  "$(cat "$OUT/search-title.txt" 2>/dev/null)" "Calc – Limits and continuity"
"$BIN" --selftest-lecture-search "no-such-phrase" "$OUT/search-none.txt"
check "lectures search: a miss keeps the list empty" \
  "$(cat "$OUT/search-none.txt" 2>/dev/null)" ""
"$BIN" --selftest-transcript "$T/Calc/2026-11-04 14.10 Calc – Limits and continuity.json" "$OUT/calc-words.txt"
check "transcript: a word keeps the start time from the JSON" \
  "$(grep -F $'0.40\tlimit' "$OUT/calc-words.txt" >/dev/null && print yes || print no)" "yes"
check "transcript: playable words carry a seek time" \
  "$(grep -F 'timed-runs 10' "$OUT/calc-words.txt" >/dev/null && print yes || print no)" "yes"
check "transcript: copying a phrase keeps the speaker and the time" \
  "$(grep -F $'copy-partial\t**Instructor** [00:00]: limit of a function' "$OUT/calc-words.txt" >/dev/null && print yes || print no)" "yes"
check "transcript: copying a later word uses that word's time" \
  "$(grep -F $'copy-later\t**Instructor** [00:02]: value' "$OUT/calc-words.txt" >/dev/null && print yes || print no)" "yes"
check "transcript: copying a mark keeps Mark and the time" \
  "$(grep -F $'copy-mark\t**Mark** [00:08]: this matters' "$OUT/calc-words.txt" >/dev/null && print yes || print no)" "yes"
check "transcript: copying a whole turn does not repeat the speaker" \
  "$(grep -F $'copy-turn\t**Instructor** [00:00]: The limit of a function is the value it approaches.' "$OUT/calc-words.txt" >/dev/null && print yes || print no)" "yes"
"$BIN" --selftest-transcript "$T/Praxis/2026-11-03 09.18 University of Somewhere - Main Campus 34.json" "$OUT/praxis-words.txt"
check "transcript: a turn without word times still gives each word a start" \
  "$(grep -F $'1.00\tWelcome' "$OUT/praxis-words.txt" >/dev/null && grep -F $'2.00\tto' "$OUT/praxis-words.txt" >/dev/null && grep -F $'3.00\tPraxis.' "$OUT/praxis-words.txt" >/dev/null && print yes || print no)" "yes"
check "transcript: no audio means words are not seek targets" \
  "$(grep -F 'timed-runs 0' "$OUT/praxis-words.txt" >/dev/null && print yes || print no)" "yes"
check "transcript: a turn without word times still copies speaker and turn time" \
  "$(grep -F $'copy-first\t**Speaker 1** [00:01]: Welcome to Praxis.' "$OUT/praxis-words.txt" >/dev/null && print yes || print no)" "yes"
print -r -- '{"engine": "qwen3-asr", "turns": [{"speaker": "Instructor", "start": 0, "end": 10, "text": "The derivative of x squared plus one is two x."}, {"speaker": "Student 1", "start": 12, "end": 14, "text": "Yeah, okay."}, {"speaker": "Student 2", "start": 20, "end": 24, "text": "Um so does the squeeze theorem need both bounds"}], "chapters": [{"turn": 2, "heading": "00:20"}]}' > "$OUT/tutorial.json"
"$BIN" --selftest-transcript "$OUT/tutorial.json" "$OUT/tutorial-words.txt"
check "transcript: Contents names a chapter by its first words, and lists a student only for a question" \
  "$(grep '^contents' "$OUT/tutorial-words.txt" 2>/dev/null)" \
  $'contents\tchapter 00:20 Um so does the squeeze theorem need both… | question 00:20 Um so does the squeeze theorem need both bounds'
check "transcript: search reads the spoken words in one piece, without their maths in between" \
  "$(grep '^searched' "$OUT/tutorial-words.txt" 2>/dev/null)" \
  $'searched\tThe derivative of x squared plus one is two x. Yeah, okay. Um so does the squeeze theorem need both bounds'
check "maths: spoken maths becomes LaTeX, and Lectures shows notation rather than dollars" \
  "$(MEETINGS_DIR="$OUT/meetings" /usr/bin/python3 "$HERE/../engine/transcribe_meetings.py" --selftest-math)" "OK"
"$BIN" --selftest-math "$OUT/math.txt"
check "maths: Lectures renders x squared, a derivative, and f of x" \
  "$(grep -F $'shown\tx²' "$OUT/math.txt" >/dev/null && grep -F 'd/dx(3x²)' "$OUT/math.txt" >/dev/null && grep -F 'c · f(x)' "$OUT/math.txt" >/dev/null && grep -F '(a + b)²' "$OUT/math.txt" >/dev/null && grep -F 'dollars' "$OUT/math.txt" >/dev/null && print dollars || print ok)" "ok"
check "maths: a non-math sentence stays spoken" \
  "$(grep -F $'shown\tThe limit of a function is the value it approaches.' "$OUT/math.txt" >/dev/null && print yes || print no)" "yes"
check "maths: the LaTeX that study notes use reads as notation, spaced like a printed formula" \
  "$(grep '^command' "$OUT/math.txt" | cut -f2)" \
  $'g ≤ f ≤ h\nlim_(x→0) (sin x)/x = 1\n∫₀¹ x² dx = 1/3\nF⃗ = ma⃗\nd/dx xⁿ = nxⁿ⁻¹\nC_y = 2A_y - 3B_y\n(1, 2; 3, 4)\nx ∈ ℝ, x ∉ A\n30√2 ≈ 42.4 kN\ne^(x ln b)\n1/(2π) √(k/m)\n90°\n-3 + x\n|sin θ| ≤ 1'
check "notes: the page leaves out the title and file name above it, and shows code and times without their marks" \
  "$(grep -E '^(notes|script)' "$OUT/math.txt")" \
  $'notes\tWritten by Claude from the transcript (speech recognition). / Key terms / • Speed: v_y in m/s · 01:05 “fast” / \nscript\tsmall and low'
check "status: the settings show what's set" "$(got 'Ask to record on this Mac when a class starts') $(got '[popup] 10 min after it starts')" "yes yes"
check "status: Settings can choose the microphone" \
  "$(page_text "$OUT/status/status.txt" Recording | grep -c -E '^(Audio|Automatic uses this Mac.*|\[popup\] Automatic)$')" "3"
check "status: Settings has the rest of the audio controls" \
  "$(got 'Input volume') $(got '[popup] Standard (96 kbps)') $(got 'Warn when silent') $(got 'Stop when the lid closes')" \
  "yes yes no no"
check "status: Settings can set a global shortcut to start a recording" \
  "$(got 'Hotkeys') $(got 'Start recording') $(got 'No global shortcut') $(got 'Clear')" "yes yes yes yes"
check "status: Settings can hide the menu bar, change its icon, and open the menu editor" \
  "$(got 'Show Lectern in the menu bar') $(got '[popup] Microphone') $(got 'Show the red dot while recording') $(got 'Show the elapsed time while recording') $(got 'Customize menu…') $(got 'Drag buttons onto the idle and recording menus')" \
  "yes yes yes yes yes yes"
check "status: the menu bar has a pane of its own, and General no longer has it" \
  "$(page_text "$OUT/status/status.txt" "Menu bar" | grep -c -E '^(Show Lectern in the menu bar|Customize menu…)$') $(page_text "$OUT/status/status.txt" General | grep -c -F 'menu bar')" "2 0"
check "status: setup can be opened again" "$(got 'Rerun onboarding…') $(got 'Set up…')" "yes yes"
check "status: Settings has the naming scheme editor" \
  "$(got 'Edit naming scheme') $(got 'Opens the naming scheme editor') $(got 'Open')" \
  "yes yes yes"
N="$(cat "$OUT/status/naming.txt" 2>/dev/null)"
check "status: the naming scheme editor builds a name from typed text and blocks" \
  "$([[ "$N" == *'Naming scheme'* ]] && print yes || print no) $([[ "$N" == *'Date'* ]] && print yes || print no) $([[ "$N" == *'Content'* ]] && print yes || print no)" \
  "yes yes yes"
check "status: a schedule can be uploaded, pasted or read from Google Calendar" "$(got 'Upload schedule…') $(got 'Paste schedule') $(got 'Google Calendar…')" "yes yes yes"
check "status: without class times there is nothing to clear" "$(got 'Clear schedule')" "no"
SCHED="$(page_text "$OUT/status/status.txt" Schedule)"
INTEG="$(page_text "$OUT/status/status.txt" Integrations)"
sgot() { [[ "$SCHED" == *"$1"* ]] && print yes || print no }
ingot() { [[ "$INTEG" == *"$1"* ]] && print yes || print no }
check "status: Canvas can be connected from Integrations" \
  "$(ingot 'Canvas URL') $(ingot 'Access token') $(ingot 'Connect') $(ingot 'New Access Token')" "yes yes yes yes"
check "status: Schedule has no Canvas form" \
  "$(sgot 'Canvas URL') $(sgot 'Access token') $(sgot 'Connect') $(sgot 'New Access Token')" "no no no no"
check "status: without an upload there is no lecture schedule to reopen" "$(got 'Lecture schedule')" "no"
check "status: the schedule shows the class list" "$(sgot 'Class list') $(sgot 'Calculus') $(sgot 'Physics') $(sgot 'Praxis')" "yes yes yes yes"
C="$(cat "$OUT/status/status-collapsed.txt" 2>/dev/null)"
check "status: the class list collapses" \
  "$([[ "$C" == *'Class list'* ]] && print yes || print no) $(print -r -- "$C" | awk '$0=="Class list"{getline; print ($0=="Calculus" ? "open" : "collapsed"); exit}')" \
  "yes collapsed"
check "status: the app icon picker collapses to the colour in use" \
  "$([[ "$C" == *'Teal'* ]] && print yes || print no) $([[ "$C" == *'Graphite'* ]] && print yes || print no) $([[ "$C" == *'[popup] Dark'* ]] && print yes || print no)" "yes no no"
check "status: folders, the log and a manual accurate pass" \
  "$(got 'Transcripts') $(got 'Inbox') $(got 'Log') $(got 'Run now')" "yes yes yes yes"
# A held nightly lock is an accurate pass in progress, including one launchd started.
# $C is the collapsed class-list dump by now, so the lock lives under the caches folder.
python3 -c '
import fcntl, os, sys, time
p = sys.argv[1]
open(p, "a").close()
fd = os.open(p, os.O_RDWR)
fcntl.flock(fd, fcntl.LOCK_EX)
print("held", flush=True)
time.sleep(30)
' "$OUT/caches/meeting-transcriber-nightly.lock" &
LOCKPID=$!
for i in 1 2 3 4 5 6 7 8 9 10; do
  [[ -f "$OUT/caches/meeting-transcriber-nightly.lock" ]] || { sleep 0.1; continue }
  python3 -c 'import fcntl, os, sys
fd=os.open(sys.argv[1], os.O_RDONLY)
try:
    fcntl.flock(fd, fcntl.LOCK_EX|fcntl.LOCK_NB)
except BlockingIOError:
    sys.exit(0)
sys.exit(1)' "$OUT/caches/meeting-transcriber-nightly.lock" && break
  sleep 0.1
done
CACHES_DIR="$OUT/caches" LAUNCH_AGENTS_DIR="$A" WATCHDOG="$OUT/watchdog.sh" WORK_DIR="$OUT/work" \
  MODEL_CONFIG="$OUT/models-choice.json" FLUIDAUDIO_MODELS="$OUT/fluid-models" \
  HUGGINGFACE_HUB_CACHE="$OUT/hf-hub" "$BIN" --selftest-status "$OUT/status-running" $SET -appIconColour teal -appIconLook dark
kill "$LOCKPID" 2>/dev/null || true
wait "$LOCKPID" 2>/dev/null || true
R="$(cat "$OUT/status-running/status.txt" 2>/dev/null)"
RTODAY="$(page_text "$OUT/status-running/status.txt" Today)"
check "status: a running accurate pass shows on Today, and cannot be started twice" \
  "$([[ "$RTODAY" == *'Accurate pass'* ]] && print yes || print no) $([[ "$R" == *'Running…'* ]] && print yes || print no) $([[ "$R" == *'Run now'* ]] && print yes || print no)" \
  "yes yes no"
RJOBS="$(page_text "$OUT/status-running/status.txt" Activity)"
check "status: Activity shows a running accurate pass" \
  "$([[ "$RJOBS" == *'Accurate pass'* ]] && print yes || print no) $([[ "$RJOBS" == *'Processing'* ]] && print yes || print no)" \
  "yes yes"
# With the accurate pass off, finished drafts are not waiting for anything. The accurate job names a
# lecture with a dot in its time and an ending, while the draft pass is on another recording.
cp "$OUT/caches/meeting-transcriber.status" "$OUT/status-lines"
print -l "# fixture" "draft 1790000000 1800 Calc/2026-11-04 14.10 Calc – Limits and continuity.json" "accurate off" > "$OUT/caches/meeting-transcriber.status"
print '{"kind":"accurate","name":"2026-11-04 14.10 Calc – Limits and continuity.json","started":1790000000,"stage":"rereading","stages":["rereading","checking","writing"]}' > "$OUT/caches/meeting-transcriber-nightly.job"
# A held fast-pass lock plus a job file is a draft being written.
print '{"kind":"draft","name":"2026-11-04 14.10 Calculus.m4a","started":1790000000,"stage":"labeling","stages":["preparing","transcribing","naming","labeling","writing"]}' > "$OUT/caches/meeting-transcriber.job"
python3 -c '
import fcntl, os, sys, time
p = sys.argv[1]
open(p, "a").close()
fd = os.open(p, os.O_RDWR)
fcntl.flock(fd, fcntl.LOCK_EX)
print("held", flush=True)
other = os.open(sys.argv[2], os.O_RDWR | os.O_CREAT)
fcntl.flock(other, fcntl.LOCK_EX)
time.sleep(30)
' "$OUT/caches/meeting-transcriber.lock" "$OUT/caches/meeting-transcriber-nightly.lock" &
DRAFTPID=$!
for i in 1 2 3 4 5 6 7 8 9 10; do
  [[ -f "$OUT/caches/meeting-transcriber.lock" && -f "$OUT/caches/meeting-transcriber-nightly.lock" ]] || { sleep 0.1; continue }
  python3 -c 'import fcntl, os, sys
fd=os.open(sys.argv[1], os.O_RDONLY)
try:
    fcntl.flock(fd, fcntl.LOCK_EX|fcntl.LOCK_NB)
except BlockingIOError:
    sys.exit(0)
sys.exit(1)' "$OUT/caches/meeting-transcriber-nightly.lock" && break
  sleep 0.1
done
CACHES_DIR="$OUT/caches" LAUNCH_AGENTS_DIR="$A" WATCHDOG="$OUT/watchdog.sh" WORK_DIR="$OUT/work" \
  MODEL_CONFIG="$OUT/models-choice.json" FLUIDAUDIO_MODELS="$OUT/fluid-models" \
  HUGGINGFACE_HUB_CACHE="$OUT/hf-hub" "$BIN" --selftest-status "$OUT/status-draft" $SET -appIconColour teal -appIconLook dark
kill "$DRAFTPID" 2>/dev/null || true
wait "$DRAFTPID" 2>/dev/null || true
DJOBS="$(page_text "$OUT/status-draft/status.txt" Activity)"
DTOAST="$(cat "$OUT/status-draft/draft-toast.txt" 2>/dev/null)"
check "status: Activity shows the draft being written" \
  "$([[ "$DJOBS" == *'2026-11-04 14.10 Calculus'* ]] && print yes || print no) $([[ "$DJOBS" == *'Labeling speakers'* ]] && print yes || print no) $([[ "$DJOBS" == *'Draft'* ]] && print yes || print no)" \
  "yes yes yes"
check "status: Activity breaks the draft into transcription, naming, and labeling" \
  "$([[ "$DJOBS" == *'Preparing audio'* ]] && print yes || print no) $([[ "$DJOBS" == *'Transcribing'* ]] && print yes || print no) $([[ "$DJOBS" == *'Naming the lecture'* ]] && print yes || print no) $([[ "$DJOBS" == *'Labeling speakers'* ]] && print yes || print no) $([[ "$DJOBS" == *'Writing the transcript'* ]] && print yes || print no) $([[ "$DJOBS" == *'4 of 5'* ]] && print yes || print no)" \
  "yes yes yes yes yes yes"
DTODAY="$(page_text "$OUT/status-draft/status.txt" Today)"
check "status: Today names the draft step while it is running" \
  "$([[ "$DTODAY" == *'Labeling speakers'* ]] && print yes || print no) $([[ "$DTODAY" == *'2026-11-04 14.10 Calculus'* ]] && print yes || print no) $([[ "$DTODAY" == *'a.m4a'* ]] && print yes || print no)" \
  "yes yes no"
check "status: a running draft job shows the top-right toast" \
  "$([[ "$DTOAST" == *'Labeling speakers'* ]] && print yes || print no) $([[ "$DTOAST" == *'2026-11-04 14.10 Calculus'* ]] && print yes || print no)" \
  "yes yes"
check "status: Activity shows a draft and an accurate pass side by side, by their full names" \
  "$([[ "$DJOBS" == *'Calc – Limits and continuity'* ]] && print yes || print no) $([[ "$DJOBS" == *'Rereading the draft'* ]] && print yes || print no) $(print -r -- "$DJOBS" | grep -cx '2026-11-04 14')" \
  "yes yes 0"
check "status: with the accurate pass off, a finished draft is not waiting" \
  "$([[ "$DJOBS" == *'For the accurate pass'* ]] && print yes || print no)" "no"
rm -f "$OUT/caches/meeting-transcriber.job" "$OUT/caches/meeting-transcriber-nightly.job" "$OUT/meetings/Inbox/a.m4a" "$OUT/meetings/Inbox/b.m4a"
mv "$OUT/status-lines" "$OUT/caches/meeting-transcriber.status"
print '{"kind":"draft","name":"2026-11-04 14.10 Calculus.m4a","title":"Calc – Limits and continuity","transcript":"'"$T"'/Calc/2026-11-04 14.10 Calc – Limits and continuity.json","finished":'"$(date +%s)"'}' > "$OUT/caches/meeting-transcriber.ready"
CACHES_DIR="$OUT/caches" LAUNCH_AGENTS_DIR="$A" WATCHDOG="$OUT/watchdog.sh" WORK_DIR="$OUT/work" \
  MODEL_CONFIG="$OUT/models-choice.json" FLUIDAUDIO_MODELS="$OUT/fluid-models" \
  HUGGINGFACE_HUB_CACHE="$OUT/hf-hub" "$BIN" --selftest-status "$OUT/status-ready" $SET -appIconColour teal -appIconLook dark
RTOAST="$(cat "$OUT/status-ready/draft-toast.txt" 2>/dev/null)"
check "status: a finished draft shows that the transcript is ready" \
  "$([[ "$RTOAST" == *'Draft transcript ready'* ]] && print yes || print no) $([[ "$RTOAST" == *'Calc – Limits and continuity'* ]] && print yes || print no) $([[ "$RTOAST" == *'Open'* ]] && print yes || print no)" \
  "yes yes yes"
rm -f "$OUT/caches/meeting-transcriber.ready"
check "status: the rest of the settings" \
  "$(got 'Rerun onboarding…') $(got 'Advanced settings…') $(got 'Set up…') $(got 'Factory reset…')" "yes yes yes yes"
check "status: Check for Updates is in the Lectern menu and not in Settings" \
  "$(print -r -- "$S" | grep '^Lectern menu: ' | grep -c 'Check for Updates…') $(print -r -- "$S" | grep -v '^Lectern menu: ' | grep -c 'Check for Updates…')" "1 0"
check "status: Settings has when, where and at night, Claude and the classes, and no window for them" \
  "$(got $'\nTranscription\n') $(got $'\nDraft\n') $(got 'When this Mac is asleep') $(got 'Sort recordings with Claude Haiku') $(got 'Write study notes') $(got 'Class times') $(got 'Add a class') $(got 'More settings')" \
  "yes yes yes yes yes yes yes no"
MENU="$(cat "$OUT/status/menu.txt" 2>/dev/null)"
want=$'●  Record\nRecord system audio\nRecord for class\n  Calculus\n  Physics\n  Praxis\nOne-off recording\nOpen Lectern\nQuit'
check "menu: record, system audio, open the app, quit" "$MENU" "$want"
check "status: Today's menus offer the classes, a one-off, and system audio instead of the microphone" \
  "$(print -r -- "$S" | grep -m1 '^console menus: ' | sed -E 's/Automatic[^,]*,.*System audio/Automatic, …, System audio/; s/Automatic \([^)]*\)/Automatic/')" \
  "console menus: New recording, Calculus, Physics, Praxis, One-off recording, Automatic, …, System audio from one app"
check "status: the toolbar's Record menu offers the classes, a one-off and system audio, and the marks and slides while recording" \
  "$(print -r -- "$S" | grep '^toolbar menu')" \
  $'toolbar menu: Calculus, Physics, Praxis, One-off Recording, Record System Audio\ntoolbar menu while recording: Mark: Didn\'t follow, Mark: This matters, Mark: Deadline, Add Slides…, Stop & Save'
check "status: a right click on a class can record it, open its words and change its colour or icon" \
  "$(print -r -- "$S" | grep -m1 '^class menu: ')" "class menu: Record Calculus, Word List, Colour, Icon"
check "status: this macOS can draw every icon a class can have" \
  "$(print -r -- "$S" | grep -m1 '^class icons this macOS')" "class icons this macOS has no picture for: "
check "status: Today says where the sound comes from" "$(tgot '[popup] Automatic')" "yes"
check "status: the models page is a marketplace with a pair for this Mac" \
  "$(got 'Recommended for this Mac') $(got 'Draft marketplace') $(got 'Accurate pass marketplace') $(got 'Cohere Transcribe 2.0 Nano') $(got 'Parakeet Ultra') $(got 'Qwen3-ASR 1.7B 8-bit') $(got 'Lectern downloads the models you pick.')" \
  "yes yes yes yes yes yes yes"
check "status: cloud clients can be added for transcription" \
  "$(got 'Cloud clients') $(got 'Add a cloud client') $(got 'No cloud clients yet') $(got 'Speaker labels stay on this Mac')" \
  "yes yes yes yes"
check "status: downloaded models are listed, unused ones can be removed" \
  "$(got 'On this Mac') $(got 'Pyannote speaker labels') $(got 'Draft · Unused') $(got 'Remove unused') $(got 'Nothing downloaded yet')" \
  "yes yes yes yes no"
check "status: Qwen3-0.6B can be downloaded for lecture naming" \
  "$(got 'Lecture naming') $(got 'Qwen3-0.6B 4-bit') $(got 'Download')" "yes yes yes"
check "status: naming schemes include defaults and a custom builder" \
  "$(got 'Naming scheme') $(got '[popup] Current') $(got 'Course and lecture number') $(got 'Date, class, and 3-word topic') $(got 'Custom') $(got 'Preview') $(got '2026-10-19 MAT101 04')" \
  "yes yes yes yes yes yes yes"
check "status: a picture of the window" "$([[ -s "$OUT/status/status.png" ]] && print yes || print no)" "yes"
check "status: the settings offer the app icon's colours, and light or dark" \
  "$(got 'App icon') $(got 'Amber') $(got 'Graphite') $(got '[popup] Dark') $(got 'Finder and Launchpad keep the Amber icon.')" "yes yes yes yes yes"
check "status: Activity does not take the draft pass's time for the accurate pass's last run" \
  "$(print -r -- "$ACT" | grep -A1 -x 'Last run' | tail -1)" "Not known"
print '{"accurate": "g", "clients": [{"id": "g", "name": "Groq", "kind": "openai", "base_url": "https://example.com", "model": "m", "language": ""}]}' > "$OUT/clients-accurate.json"
touch "$OUT/caches/meeting-transcriber-nightly.ran"
CACHES_DIR="$OUT/caches" LAUNCH_AGENTS_DIR="$A" WATCHDOG="$OUT/watchdog.sh" WORK_DIR="$OUT/work" CLOUD_CLIENTS="$OUT/clients-accurate.json" \
  MODEL_CONFIG="$OUT/models-choice.json" FLUIDAUDIO_MODELS="$OUT/fluid-models" \
  HUGGINGFACE_HUB_CACHE="$OUT/hf-hub" "$BIN" --selftest-status "$OUT/status-cloud" $SET
CLOUDACT="$(page_text "$OUT/status-cloud/status.txt" Activity)"
check "status: Activity says so when a cloud client does the accurate pass, and when the pass last ran" \
  "$(print -r -- "$CLOUDACT" | grep -cx 'On Groq, as soon as a draft is ready') $(print -r -- "$CLOUDACT" | grep -c 'GPU host unreachable') $(print -r -- "$CLOUDACT" | grep -A1 -x 'Last run' | tail -1)" \
  "1 0 just now"
rm -f "$OUT/caches/meeting-transcriber-nightly.ran"
CACHES_DIR="$C" LAUNCH_AGENTS_DIR="$A" WATCHDOG="$OUT/watchdog.sh" WORK_DIR="$OUT/work" \
  MODEL_CONFIG="$OUT/models-choice.json" FLUIDAUDIO_MODELS="$OUT/fluid-models" \
  HUGGINGFACE_HUB_CACHE="$OUT/hf-hub" "$BIN" --selftest-status "$OUT/status-cleared" $SET -scheduleCleared YES
S2="$(cat "$OUT/status-cleared/status.txt" 2>/dev/null)"
got2() { [[ "$S2" == *"$1"* ]] && print yes || print no }
check "status: a cleared schedule says so, offers the calendar back, and can't be cleared again" \
  "$(got2 'The timetable is cleared') $(got2 'Use calendar') $(got2 'Clear schedule')" "yes yes no"
mkdir -p "$OUT/work-upload"
print '["Calculus","Physics","Praxis"]' > "$OUT/work-upload/class-list.json"
/usr/bin/python3 -c 'import json,sys; json.dump({"fileName":"schedule-loose.txt","text":open(sys.argv[1]).read()}, open(sys.argv[2],"w"))' \
  "$HERE/testdata/schedule-loose.txt" "$OUT/work-upload/schedule-upload.json"
CACHES_DIR="$C" LAUNCH_AGENTS_DIR="$A" WATCHDOG="$OUT/watchdog.sh" WORK_DIR="$OUT/work-upload" \
  MODEL_CONFIG="$OUT/models-choice.json" FLUIDAUDIO_MODELS="$OUT/fluid-models" \
  HUGGINGFACE_HUB_CACHE="$OUT/hf-hub" "$BIN" --selftest-status "$OUT/status-upload" $SET -appIconColour teal -appIconLook dark
SU="$(cat "$OUT/status-upload/status.txt" 2>/dev/null)"
check "status: an uploaded schedule can be reopened from Schedule, or cleared" \
  "$([[ "$SU" == *'Lecture schedule'* ]] && print yes || print no) $([[ "$SU" == *$'\nShow\n'* ]] && print yes || print no) $([[ "$SU" == *'schedule-loose.txt'* ]] && print yes || print no) $([[ "$SU" == *'Clear schedule'* ]] && print yes || print no)" \
  "yes yes yes yes"
rm -f "$OUT/meetings/Vocab/Calc.txt"
fi  # part window

if part setup; then
# The app icon's colours (app/icon/palettes.tsv): every drawing is in the bundle, the Dock is given the right one,
# clicks in the picker change it, and the picker fits the Settings card. The clicks save to a dictionary in the test,
# so this Mac's saved choice is neither read nor changed.
"$BIN" --selftest-icons "$OUT/icons"
I="$(cat "$OUT/icons/icons.txt" 2>/dev/null)"
goti() { [[ "$I" == *"$1"* ]] && print yes || print no }
check "icon: the colours of palettes.tsv, in its order" \
  "$(print -r -- "$I" | /usr/bin/grep -F thumbnail | cut -f1 | tr '\n' ' ')" \
  "$(/usr/bin/grep -v '^#' "$HERE/icon/palettes.tsv" | cut -f1 | tr '\n' ' ')"
check "icon: each colour has its light and its dark drawing in the app (after a new colour, run icon/make_icon.sh)" \
  "$(print -r -- "$I" | /usr/bin/grep -F thumbnail | /usr/bin/grep -v -c $'\tlight 512x512\tdark 512x512\tthumbnail ok$')" "0"
check "icon: the shipped colour on a light tile is left to macOS, in Dark Mode too" \
  "$(goti 'shipped colour, Automatic, Default style in Dark Mode: bundle icon') $(goti 'shipped colour, Automatic, Auto style in Light Mode: bundle icon')" "yes yes"
check "icon: Automatic goes dark with macOS's Dark icon style, and with its Auto style in Dark Mode" \
  "$(goti 'shipped colour, Automatic, Dark style: amber-dark') $(goti 'shipped colour, Automatic, Auto style in Dark Mode: amber-dark')" "yes yes"
check "icon: Light and Dark hold whatever macOS shows" \
  "$(goti 'shipped colour, Dark, Default style: amber-dark') $(goti 'other colour, Light, Dark style: coral-light')" "yes yes"
check "icon: with Clear and Tinted icons the bundle's icon stays, for macOS to recolour" \
  "$(goti 'other colour, Dark, Tinted style: bundle icon') $(goti 'other colour, Dark, Clear style: bundle icon')" "yes yes"
check "icon: before macOS 26, Dark Mode alone does not turn the icon dark" \
  "$(goti 'other colour, Automatic, Dark Mode before macOS 26: coral-light')" "yes"
check "icon: a click on a colour saves it, moves the ring and gives the Dock that drawing" \
  "$(goti 'click coral: saved coral, ring on coral, Dock given coral-light')" "yes"
check "icon: Dark turns the tiles and the Dock's drawing dark; the shipped colour on Light goes back to the bundle's icon" \
  "$(goti 'then Dark: saved dark, tiles dark, Dock given coral-dark') $(goti 'then amber and Light: ring on amber, Dock given bundle icon')" "yes yes"
check "icon: the picker is one row in a wide card and two in the narrowest, with a picture of each" \
  "$(goti 'picker 640 wide: 9 colours in 1 row') $(goti 'picker 396 wide: 9 colours in 2 rows') $([[ -s "$OUT/icons/picker-640.png" && -s "$OUT/icons/picker-396.png" ]] && print yes || print no)" "yes yes yes"

# First-run setup. The agents and the model choice are the temp copies, not this Mac's.
mkdir -p "$OUT/onb"
SETUP_FILE="$OUT/onb/setup.json" LAUNCH_AGENTS_DIR="$OUT/onb/agents" MODEL_CONFIG="$OUT/onb/models.json" \
  CLOUD_CLIENTS="$OUT/onb/cloud-clients.json" "$BIN" --selftest-onboarding "$OUT/onb"
if [[ -f "$OUT/onb/FAILED" ]]; then
  print "FAIL onboarding setup: $(cat "$OUT/onb/FAILED")"
  fail=1
fi
P="$OUT/onb/pages.txt"
TR="$OUT/onb/tour.txt"
has() { grep -F -q "$1" "$P" && print yes || print no }
# One page or scene, by its name in pages.txt or tour.txt. `says` answers yes, or the first words that are missing there;
# `omits` answers yes, or the first words that should not be there.
page() { /usr/bin/awk -v n="--- $1" '$0==n {on=1; next} /^--- /{on=0} on' "$P" "$TR"; }
says() {
  local text="$(page "$1")" words
  for words in "${@:2}"; do [[ "$text" == *"$words"* ]] || { print -r -- "no «$words» on $1"; return }; done
  print yes
}
omits() {
  local text="$(page "$1")" words
  [[ -n "$text" ]] || { print "no page $1"; return }
  for words in "${@:2}"; do [[ "$text" == *"$words"* ]] && { print -r -- "«$words» on $1"; return }; done
  print yes
}
# What a row of the models page says under its title.
under() { page "$1" | grep -A1 -x -F "$2" | tail -1 }
# A file with a line per check, from the app: OK, or the lines that don't start with ok.
check "onboarding: a new Mac is asked where recordings go, and told what macOS will ask" \
  "$(says first-save 'Where should recordings go?' 'turns them into text on this Mac' 'This Mac only' 'Another folder' 'iCloud Drive/Meetings' 'click Allow' 'Not now')" "yes"
check "onboarding: without iCloud Drive the page says so, and starts on this Mac" \
  "$(says first-save-no-icloud 'iCloud Drive is turned off on this Mac.' '~/Documents/Lectern')" "yes"
check "onboarding: a folder Lectern can't save in is named there" \
  "$(says first-save-refused "Lectern can't save in this folder." 'Files & Folders')" "yes"
check "onboarding: then which model, with the size of each choice and the 1:30 wake" \
  "$(says first-models 'Which model?' 'Cohere Transcribe 2.0 8-bit' 'Draft only' 'About 5.4 GB.' 'About 3.7 GB.' 'About 0.6 GB.' 'wake at 1:30 am?' 'awake and plugged in' 'download in the background')" "yes"
check "onboarding: the recommendation follows this Mac's memory" \
  "$(under first-models 'Cohere Transcribe 2.0' | cut -c1-25) $(under first-models-8gb 'Cohere Transcribe 2.0 8-bit' | cut -c1-25) $(under first-models-8gb 'Cohere Transcribe 2.0')" \
  "Recommended for this Mac. Recommended for this Mac. The same model in full size, made for Macs with 16 GB of memory. It gets no more of the words right. About 5.4 GB."
check "onboarding: a Mac with 8 GB gets a more accurate version overnight too" \
  "$(says first-models-8gb 'then a more accurate version overnight') $(says tour-8gb 'A more accurate version overnight' 'corrects the draft')" "yes yes"
check "onboarding: a Mac that uses one model twice is not promised better words" \
  "$(says setup-models-nano-twice 'The same model writes the draft and listens again overnight.') $(omits setup-models-nano-twice 'this model the overnight version') $(says tour-nano-twice 'A second look overnight') $(omits tour-nano-twice 'more accurate' 'corrects the draft')" "yes yes yes yes"
check "onboarding: with a GPU machine nothing waits for the night" "$(says setup-models-gpu 'then a more accurate version from your GPU machine.')" "yes"
check "onboarding: and its page has the model for a small GPU, not the one for a small Mac" \
  "$(under setup-models-gpu 'Cohere Transcribe 2.0 Nano' | cut -c1-55) $(omits setup-models-gpu '8-bit')" \
  "The same two steps with a smaller, less accurate model. yes"
check "onboarding: too little space is said before the download" \
  "$(says first-models-little-space 'This Mac has 3.1 GB free. This choice needs about 6.1 GB.')" "yes"
check "onboarding: a wake without the password is said, and setup can go on" \
  "$(says first-models-no-password 'The wake was not set, because macOS did not get your password.' 'Continue')" "yes"
check "onboarding: the two questions ask nothing else" \
  "$(omits first-save 'Class schedule' 'Claude' 'Which model?' 'Back') $(omits first-models 'Claude' 'Parakeet v2' 'marketplace' 'Where should recordings go?')" "yes yes"
check "onboarding: Set up… later is the same two pages, with Save" \
  "$(says setup-save 'Where should recordings go?' 'Cancel') $(says setup-models 'Which model?' 'Save') $(omits setup-save 'click Allow' 'Not now') $(omits setup-models 'download in the background')" "yes yes yes yes"
check "onboarding: the page says what another folder means for the recordings there are" \
  "$(says setup-save-moved 'What is transcribed already stays where it is.' 'any still waiting') $(omits setup-save 'any still waiting') $(says first-save-moved 'click Allow' 'any still waiting') $(omits first-save 'any still waiting')" "yes yes yes yes"
check "onboarding: a pair picked on the Models page has its row" \
  "$(says setup-models-own-pair 'Qwen3-ASR 1.7B 8-bit' 'Parakeet v2 writes the draft')" "yes"
check "onboarding: the wake says what the password is for, and when it has no use" \
  "$(says setup-models-wake-off 'your password to remove the 1:30 wake') $(omits setup-models-wake 'your password') $(says setup-models-wake-useless 'Nothing runs at night with this choice')" "yes yes yes"
check "onboarding: with a GPU machine only the draft's files count" \
  "$(under setup-models-gpu 'Cohere Transcribe 2.0' | grep -o 'About .*')" "About 0.6 GB."
I="$OUT/onb/icloud.txt"
check "onboarding: a folder chosen in iCloud Drive" \
  "$(sed -n 's/^custom: //p' "$I") | $(sed -n 's/^outside: //p' "$I") | $(sed -n 's/^empty: //p' "$I") | $(sed -n 's/^root: //p' "$I")" \
  "iCloud Drive/School/Lectures | iCloud Drive/Meetings | iCloud Drive/Meetings | iCloud Drive/Meetings"
check "onboarding: an app's iCloud folder gets a Meetings folder" \
  "$(sed -n 's/^app: //p' "$I")" "~/Library/Mobile Documents/iCloud~md~obsidian/Documents/Meetings"
check "onboarding: a new Mac is asked, an unfinished setup comes back, after Not now until something is recorded, an older Lectern isn't asked" \
  "$(paste -s -d '|' "$OUT/onb/launch.txt")" \
  "none: asks asks existing existing|unfinished: asks asks asks asks|not now: asks waits asks waits|finished: finished finished finished finished"
check "settings: when, where and at night, Claude and the classes: each choice, and what it says" \
  "$(report "$OUT/onb/more.txt")" "OK"
check "settings: pictures of those three" \
  "$([[ -s "$OUT/onb/more-settings.png" && -s "$OUT/onb/more-settings-dark.png" ]] && print yes || print no)" "yes"
check "onboarding: setup pages do not repeat Set up Lectern as a heading" \
  "$(has 'Set up Lectern')" "no"
T="$OUT/onb/terms.txt"
check "onboarding: words kept from a course file" \
  "$(yn 'Rotational kinematics' "$T") $(yn 'moment of inertia' "$T") $(yn 'parallel axis theorem' "$T") $(yn 'epsilon-delta' "$T") $(yn 'Jourawski' "$T")" \
  "y y y y y"
check "onboarding: ordinary lines and course codes left out" \
  "$(yn 'Introduction to the course' "$T") $(yn 'PHYS110' "$T") $(yn 'the and of' "$T")" \
  "n n n"
V="$OUT/onb/meetings/Vocab/Physics.txt"
check "onboarding: the class word list" \
  "$(yn 'moment of inertia' "$V") $(yn '@match: PHYS110, Physics' "$V") $(yn 'Introduction to the course' "$V")" \
  "y y n"
E="$OUT/onb/expect.json"
fastp="$OUT/onb/agents/com.$USER.meeting-transcriber.plist"
nightp="$OUT/onb/agents/com.$USER.meeting-transcriber.nightly.plist"
check "onboarding: fast pass timing and folder" \
  "$(gotp EnvironmentVariables.ONLY_ON_AC "$fastp") $(gotp EnvironmentVariables.TRANSCRIBE_WHEN "$fastp") $(gotp EnvironmentVariables.MEETINGS_DIR "$fastp") $(gotp EnvironmentVariables.DIARIZER "$fastp")" \
  "$(want onlyOnAC) $(want transcribeWhen) $(want meetingsDir) nemotron"
check "onboarding: the inbox the agent watches" "$(gotp WatchPaths.0 "$fastp")" "$(want inbox)"
check "onboarding: home machine and night window" \
  "$(gotp EnvironmentVariables.ACCURATE_HOST "$nightp") $(gotp EnvironmentVariables.NIGHT_START "$nightp") $(gotp EnvironmentVariables.NIGHT_END "$nightp")" \
  "$(want host) $(want nightStart) $(want nightEnd)"
dogp="$OUT/onb/agents/com.$USER.meeting-transcriber.watchdog.plist"
check "onboarding: Claude sorts but writes no notes, on both passes" \
  "$(gotp EnvironmentVariables.CLASSIFIER "$fastp") $(gotp EnvironmentVariables.NOTES "$fastp") $(gotp EnvironmentVariables.CLASSIFIER "$nightp") $(gotp EnvironmentVariables.NOTES "$nightp")" \
  "haiku 0 haiku 0"
check "onboarding: advanced values reach the passes and the watchdog" \
  "$(gotp EnvironmentVariables.DIARIZER "$nightp") $(gotp EnvironmentVariables.STUCK_MINUTES "$dogp") $(gotp EnvironmentVariables.STUCK_MINUTES "$fastp" 2>/dev/null || print none)" \
  "nemotron 200 none"
check "onboarding: skip the overnight pass" \
  "$(/usr/bin/jq -r '[.nightStart, .nightEnd, .transcribeWhen, .onlyOnAC] | join(" ")' "$OUT/onb/skip.json")" \
  "0 0 soon 0"
check "onboarding: no accurate pass means no home machine" "$(/usr/bin/jq -r .host "$OUT/onb/offhost.json")" ""
check "onboarding: model choice" "$(/usr/bin/jq -r '[.fast, .accurate] | join(" ")' "$OUT/onb/models.json")" "cohere-nano cohere2"
check "onboarding: setup saved" \
  "$(/usr/bin/jq -r '[.completed, .when, .appearance, .host, .classes[0].name] | join(" ")' "$OUT/onb/setup.json")" \
  "true plugged app lab@gpu Physics"
check "onboarding: pictures of the pages" \
  "$([[ -s "$OUT/onb/first-save.png" && -s "$OUT/onb/first-models.png" && -s "$OUT/onb/setup-models.png" && -s "$OUT/onb/dark-models.png" ]] && print yes || print no)" "yes"
check "onboarding: every button on every way through, and the timetable dropped on the walkthrough" \
  "$(report "$OUT/onb/flow.txt")" "OK"
check "onboarding: the walkthrough starts with the timetable, and can be skipped" \
  "$(says 'tour 0' 'Add your timetable' '.ics' 'on the Schedule page' 'Choose file…' 'You can record now.' 'Skip tour')" "yes"
check "onboarding: then recording, the draft, and the class folder" \
  "$(says 'tour 1' 'Click the microphone to record' 'macOS asks to use the microphone') $(says 'tour 2' 'A draft a few minutes after class' 'Stop & save' 'No transcription service gets the audio.') $(says 'tour 3' 'Filed under its class' 'stays unsorted')" "yes yes yes"
check "onboarding: it ends with the overnight version and opens Lectern" \
  "$(says 'tour 4' 'A more accurate version overnight' 'awake and plugged in' '[unclear]' 'Open Lectern') $(omits 'tour 4' 'Skip tour' 'Continue')" "yes yes"
check "onboarding: a line under the scenes says what is downloading, and what is in the way" \
  "$(says 'tour 0' 'Downloading what transcripts need: 310 MB of 626 MB') $(says tour-no-network 'Waiting for the network' 'Try again') $(says tour-hotspot 'on a hotspot' 'Download now') $(says tour-all-here 'Everything Lectern needs is on this Mac.')" "yes yes yes yes"
check "onboarding: none of those lines is cut off" "$([[ -e "$OUT/onb/cut.txt" ]] && cat "$OUT/onb/cut.txt" || print 'no list')" ""
check "onboarding: the classes of a timetable are named" "$(says tour-classes 'Your classes are in' 'CS110, MATH101, and PHYS110.' 'Check the week…')" "yes"
check "onboarding: pictures of the walkthrough" \
  "$([[ -s "$OUT/onb/tour-0.png" && -s "$OUT/onb/tour-1.png" && -s "$OUT/onb/tour-2.png" && -s "$OUT/onb/tour-3.png" && -s "$OUT/onb/tour-4.png" ]] && print yes || print no)" "yes"

# What setup leaves to the background: the order of the downloads, a step that fails, and the files themselves.
"$BIN" --selftest-downloads "$OUT/downloads.txt"
check "downloads: in order, again after a failure, stopped with the app" \
  "$(report "$OUT/downloads.txt")" "OK"
check "downloads: a cut model goes on where it stopped, and a recording without a model waits in the Inbox" \
  "$(MEETINGS_DIR="$OUT/meetings" /usr/bin/python3 "$HERE/../engine/transcribe_meetings.py" --selftest-downloads)" "OK"

# Advanced settings…: the rows, a bad number refused, and a save into setup.json and the agents.
mkdir -p "$OUT/adv"
SETUP_FILE="$OUT/adv/setup.json" LAUNCH_AGENTS_DIR="$OUT/adv/agents" "$BIN" --selftest-advanced "$OUT/adv"
A="$OUT/adv/advanced.txt"
check "advanced: every section, and the current value or the default" \
  "$(yn 'Speaker labels' "$A") $(yn 'Sorting into classes' "$A") $(yn 'Watchdog' "$A") $(yn '3.0' "$A") $(yn '[60]' "$A") $(yn 'pyannote (default)' "$A")" \
  "y y y y y y"
check "advanced: a word where a number goes is refused" "$(head -1 "$OUT/adv/advanced-save.txt")" "Wait for a file to finish (seconds): a whole number, please."
afast="$OUT/adv/agents/com.$USER.meeting-transcriber.plist"
check "advanced: saved to both passes; a cleared field goes back to the default" \
  "$(gotp EnvironmentVariables.SETTLE_SECONDS "$afast") $(gotp EnvironmentVariables.DIARIZER "$OUT/adv/agents/com.$USER.meeting-transcriber.nightly.plist") $(gotp EnvironmentVariables.CLASSIFY_MARGIN "$afast" 2>/dev/null || print default)" \
  "90 nemotron default"
check "advanced: the watchdog's threshold, and setup.json keeps them all" \
  "$(gotp EnvironmentVariables.DRAFT_DAYS "$OUT/adv/agents/com.$USER.meeting-transcriber.watchdog.plist") $(/usr/bin/jq -r '.advanced | to_entries | map("\(.key)=\(.value)") | sort | join(",")' "$OUT/adv/setup.json")" \
  "5 DIARIZER=nemotron,DRAFT_DAYS=5,SETTLE_SECONDS=90"

# Factory reset: Settings shows the button, and a reset puts choices back without touching recordings.
mkdir -p "$OUT/reset/agents" "$OUT/reset/work" "$OUT/reset/meetings/Inbox" "$OUT/reset/meetings/Transcripts" "$OUT/reset/meetings/Vocab"
SETUP_FILE="$OUT/reset/setup.json" LAUNCH_AGENTS_DIR="$OUT/reset/agents" MODEL_CONFIG="$OUT/reset/models.json" \
  WORK_DIR="$OUT/reset/work" NAMING_CONFIG="$OUT/reset/naming.json" CLOUD_CLIENTS="$OUT/reset/cloud-clients.json" \
  CANVAS_FILE="$OUT/reset/canvas.json" CANVAS_TOKEN_FILE="$OUT/reset/canvas-token.json" \
  MEETINGS_DIR="$OUT/reset/meetings" "$BIN" --selftest-factory-reset "$OUT/reset"
RESET="$(cat "$OUT/reset/reset.txt" 2>/dev/null)"
rhas() { [[ "$RESET" == *"$1"* ]] && print yes || print no }
check "factory reset: choices go back to the defaults, recordings and word lists stay" \
  "$(tail -1 "$OUT/reset/reset.txt" 2>/dev/null) $(rhas 'transcript stays: yes') $(rhas 'word list stays: yes') $(rhas 'cloud gone: yes') $(rhas 'canvas gone: yes') $(rhas 'classifier rules: yes') $(rhas 'settle default: yes') $(rhas 'settings reset row: yes')" \
  "OK yes yes yes yes yes yes yes"

# --apply-setup (what install.sh runs): setup.json's choices onto freshly written agents.
mkdir -p "$OUT/apply/agents"
for a in meeting-transcriber meeting-transcriber.nightly; do
  /usr/bin/plutil -create xml1 "$OUT/apply/agents/com.$USER.$a.plist"
  /usr/bin/plutil -insert EnvironmentVariables -dictionary "$OUT/apply/agents/com.$USER.$a.plist"
  /usr/bin/plutil -insert EnvironmentVariables.CLASSIFIER -string rules "$OUT/apply/agents/com.$USER.$a.plist"
done
print '{"completed": true, "save": "folder", "meetingsDir": "'"$OUT/apply/meetings"'", "claudeNotes": true, "advanced": {"SETTLE_SECONDS": "30"}, "when": "plugged"}' > "$OUT/apply/setup.json"
SETUP_FILE="$OUT/apply/setup.json" LAUNCH_AGENTS_DIR="$OUT/apply/agents" MODEL_CONFIG="$OUT/apply/models.json" \
  WORK_DIR="$OUT/apply" "$BIN" --apply-setup >/dev/null
apfast="$OUT/apply/agents/com.$USER.meeting-transcriber.plist"
check "apply-setup: notes on, sorting left as the agent had it, timing and advanced values" \
  "$(gotp EnvironmentVariables.NOTES "$apfast") $(gotp EnvironmentVariables.CLASSIFIER "$apfast") $(gotp EnvironmentVariables.ONLY_ON_AC "$apfast") $(gotp EnvironmentVariables.SETTLE_SECONDS "$apfast")" \
  "1 rules 1 30"

when_ok() {
  ROOT="${HERE:h}/engine" TRANSCRIBE_WHEN="$1" ONLY_ON_AC=0 /usr/bin/python3 -c '
import os, sys
sys.path.insert(0, os.environ["ROOT"])
import transcribe_meetings as t
when = os.environ["TRANSCRIBE_WHEN"]
if when == "overnight":
    ok = t.fast_pass_allowed() == (t.in_night_window() and t.on_ac_power())
elif when == "plugged":
    ok = t.fast_pass_allowed() == t.on_ac_power()
else:
    ok = t.fast_pass_allowed() is True
sys.exit(0 if ok else 1)
' && print yes || print no
}
check "onboarding: when a recording is transcribed" "$(when_ok soon) $(when_ok plugged) $(when_ok overnight)" "yes yes yes"
fi  # part setup

if part controls; then
# System audio: Inbox m4a format, lid rule, menu. A real capture runs only with LECTERN_TEST_CAPTURE=1 and the permission.
mkdir -p "$OUT/system-audio" "$OUT/system-audio-work"
WORK_DIR="$OUT/system-audio-work" "$BIN" --selftest-system-audio "$OUT/system-audio" $SET
check "system audio: writer, lid rule, menu" \
  "$(cat "$OUT/system-audio/system-audio-status.txt" 2>/dev/null)" "OK"
check "system audio: the app list drops Lectern and keeps one entry per app" \
  "$(cut -f1 "$OUT/system-audio/apps.txt" 2>/dev/null | tr '\n' ' ')" \
  "com.google.Chrome com.apple.Safari us.zoom.xos "
check "system audio: the menu offers system audio beside the microphone" \
  "$(grep -F -x "Record system audio" "$OUT/system-audio/menu.txt" >/dev/null && print yes || print no)" "yes"
check "system audio: permission is reported rather than captured silently" \
  "$(cat "$OUT/system-audio/permission.txt" 2>/dev/null)" \
  "$([[ "$(cat "$OUT/system-audio/permission.txt" 2>/dev/null)" == allowed ]] && print allowed || print needed)"

# The app's ID changed after 0.0.21: settings and login item come along, once.
"$BIN" --selftest-bundle-id "$OUT/bundle-id"
check "bundle ID: settings kept under the old one are copied once, and its login item goes" "$(cat "$OUT/bundle-id/status.txt" 2>/dev/null)" "OK"

# Global start-recording shortcut: store and read it, dump Settings, no real keypress.
mkdir -p "$OUT/hotkey"
"$BIN" --selftest-hotkey "$OUT/hotkey"
check "hotkey: store, display, Carbon register, keep the previous shortcut if the new one is taken" \
  "$(tail -1 "$OUT/hotkey/hotkey-status.txt" 2>/dev/null)" "OK"
HS="$(cat "$OUT/hotkey/settings.txt" 2>/dev/null)"
check "hotkey: Settings shows the stored shortcut in macOS style" \
  "$(grep -F -x '⌃⌥⌘R' "$OUT/hotkey/settings.txt" >/dev/null && print yes || print no) $([[ "$HS" == *'Hotkeys'* ]] && print yes || print no) $([[ "$HS" == *'Start recording'* ]] && print yes || print no)" \
  "yes yes yes"
check "hotkey: Settings shows None after the shortcut is cleared" \
  "$(grep -F -x 'None' "$OUT/hotkey/settings-cleared.txt" >/dev/null && print yes || print no) $(grep -F 'No global shortcut' "$OUT/hotkey/settings-cleared.txt" >/dev/null && print yes || print no)" \
  "yes yes"

# Menu bar: show or hide it, the idle icon, the recording dot and time, and which commands the menu offers.
mkdir -p "$OUT/menubar-on" "$OUT/menubar-off" "$OUT/menubar-hidden" "$OUT/menubar-icon" "$OUT/menubar-items" \
  "$OUT/menubar-order" "$OUT/menubar-legacy" "$OUT/menubar-stop" "$OUT/menubar-work" "$OUT/menubar-scan"
print '["Calculus","Physics","Praxis"]' > "$OUT/menubar-work/class-list.json"
print -r -- '{"url":"https://q.utoronto.ca","user":"Ada Lovelace","courses":[{"id":1,"name":"First Year Hub","code":"","className":"First Year Hub"},{"id":2,"name":"Building a Culture of Consent at the University of Toronto Consent, Communication, and Sexual Violence Prevention Education Module for Students","code":"","className":"Building a Culture of Consent at the University of Toronto Consent, Communication, and Sexual Violence Prevention Education Module for Students"},{"id":3,"name":"Classical Mechanics","code":"PHYS110","className":"PHYS110"},{"id":4,"name":"Physics","code":"PHYS110","className":"Physics"}]}' > "$OUT/menubar-work/canvas.json"
MENUBAR_ENV=(WORK_DIR="$OUT/menubar-work" CANVAS_FILE="$OUT/menubar-work/canvas.json")
env $MENUBAR_ENV "$BIN" --selftest-menubar "$OUT/menubar-on" $SET
env $MENUBAR_ENV "$BIN" --selftest-menubar "$OUT/menubar-off" $SET -menuBarDotOn NO -menuBarTimeOn NO
env $MENUBAR_ENV "$BIN" --selftest-menubar "$OUT/menubar-hidden" $SET -menuBarOn NO
env $MENUBAR_ENV "$BIN" --selftest-menubar "$OUT/menubar-icon" $SET -menuBarIcon waveform
env $MENUBAR_ENV "$BIN" --selftest-menubar "$OUT/menubar-items" $SET -menuBarItemSystemAudio NO -menuBarItemQuit NO
env $MENUBAR_ENV "$BIN" --selftest-menubar "$OUT/menubar-scan" $SET
"$BIN" --selftest-menubar "$OUT/menubar-order" $SET -menuBarItemOrder stop,quit,open,record \
  -menuBarItemSystemAudio NO -menuBarItemClass NO -menuBarItemOneOff NO -menuBarItemMarks NO -menuBarItemProblem NO
"$BIN" --selftest-menubar "$OUT/menubar-legacy" $SET -menuBarItemOrder '' -menuBarItemMarks NO
"$BIN" --selftest-menubar "$OUT/menubar-stop" $SET -menuBarItemMarks NO -menuBarItemProblem NO -menuBarItemOpen NO -menuBarItemQuit NO
ON="$(cat "$OUT/menubar-on/menubar.txt" 2>/dev/null)"
OFF="$(cat "$OUT/menubar-off/menubar.txt" 2>/dev/null)"
SCAN="$(cat "$OUT/menubar-scan/menu.txt" 2>/dev/null)"
PROBLEM="$(cat "$OUT/menubar-scan/menu-problem.txt" 2>/dev/null)"
PROGRESS="$(cat "$OUT/menubar-scan/menu-progress.txt" 2>/dev/null)"
check "menu bar: idle is the mic, with no time" \
  "$(print -r -- "$ON" | awk -F '\t' '$1=="idle" {print $2 "|" $3 "|" $4 "|" $5}')" "Record meeting||visible|mic"
check "menu bar: recording shows the recording label and the elapsed time" \
  "$(print -r -- "$ON" | awk -F '\t' '$1=="recording" {print $2}') $(print -r -- "$ON" | awk -F '\t' '$1=="recording" {print $3}' | grep -E '^ [0-9]{2}:[0-9]{2}$' >/dev/null && print yes || print no)" \
  "Recording yes"
check "menu bar: system audio shows Mac beside the time" \
  "$(print -r -- "$ON" | awk -F '\t' '$1=="system" {print $2}') $(print -r -- "$ON" | awk -F '\t' '$1=="system" {print $3}' | grep -E '^ Mac [0-9]{2}:[0-9]{2}$' >/dev/null && print yes || print no)" \
  "Recording system audio yes"
check "menu bar: with the dot and time off, recording still shows a red mark" \
  "$(print -r -- "$OFF" | awk -F '\t' '$1=="idle" {print $2 "|" $3 "|" $6}') $(print -r -- "$OFF" | awk -F '\t' '$1=="recording" {print $2 "|" $3 "|" $6}') $(print -r -- "$OFF" | awk -F '\t' '$1=="system" {print $2 "|" $3 "|" $6}')" \
  "Record meeting||idle Recording||red Recording system audio||red"
check "menu bar: the show setting hides the status item" \
  "$(awk -F '\t' '$1=="idle" {print $4}' "$OUT/menubar-hidden/menubar.txt")" "hidden"
check "menu bar: Settings can change the idle icon" \
  "$(awk -F '\t' '$1=="idle" {print $5}' "$OUT/menubar-icon/menubar.txt")" "waveform"
check "menu bar: Settings can leave commands off the menu" \
  "$(grep -F -x 'Record system audio' "$OUT/menubar-items/menu.txt" >/dev/null && print yes || print no) $(grep -F -x 'Quit' "$OUT/menubar-items/menu.txt" >/dev/null && print yes || print no) $(grep -F -x '●  Record' "$OUT/menubar-items/menu.txt" >/dev/null && print yes || print no)" \
  "no no yes"
check "menu bar: the customization window shows the palette and both menus" \
  "$(grep -F 'Available buttons' "$OUT/menubar-on/editor.txt" >/dev/null && print yes || print no) $(grep -F 'Idle menu' "$OUT/menubar-on/editor.txt" >/dev/null && print yes || print no) $(grep -F 'While recording' "$OUT/menubar-on/editor.txt" >/dev/null && print yes || print no) $(grep -F 'Stop & save' "$OUT/menubar-on/editor.txt" >/dev/null && print yes || print no) $([[ -s "$OUT/menubar-on/editor.png" ]] && print yes || print no)" \
  "yes yes yes yes yes"
check "menu bar: the recording menu keeps Stop & save and the marks" \
  "$(grep -F '■  Stop & save' "$OUT/menubar-on/menu-recording.txt" >/dev/null && print yes || print no) $(grep -F -x "Didn't follow" "$OUT/menubar-on/menu-recording.txt" >/dev/null && print yes || print no) $(grep -F -x 'This matters' "$OUT/menubar-on/menu-recording.txt" >/dev/null && print yes || print no) $(grep -F -x 'Deadline' "$OUT/menubar-on/menu-recording.txt" >/dev/null && print yes || print no)" \
  "yes yes yes yes"
check "menu bar: a saved order is the idle and recording menus" \
  "$(awk -F '\t' '$1=="idle" {print $2}' "$OUT/menubar-order/menu-order.txt") $(awk -F '\t' '$1=="recording" {print $2}' "$OUT/menubar-order/menu-order.txt") $(grep -v '^$' "$OUT/menubar-order/menu.txt" | paste -sd '|' -)" \
  "quit,open,record stop,quit,open Quit|Open Lectern|●  Record"
check "menu bar: older mark switches still hide the recording marks" \
  "$(grep -F '■  Stop & save' "$OUT/menubar-legacy/menu-recording.txt" >/dev/null && print yes || print no) $(grep -F -x "Didn't follow" "$OUT/menubar-legacy/menu-recording.txt" >/dev/null && print yes || print no)" \
  "yes no"
check "menu bar: Stop & save stays when the other recording items are off" \
  "$(grep -F '■  Stop & save' "$OUT/menubar-stop/menu-recording.txt" >/dev/null && print yes || print no) $(grep -F -x 'Open Lectern' "$OUT/menubar-stop/menu-recording.txt" >/dev/null && print yes || print no) $(grep -F -x 'Quit' "$OUT/menubar-stop/menu-recording.txt" >/dev/null && print yes || print no)" \
  "yes no no"
check "menu bar: Record for class keeps timetable names and drops Canvas hubs" \
  "$(print -r -- "$SCAN" | grep -F -x '  Calculus' >/dev/null && print yes || print no) $(print -r -- "$SCAN" | grep -F -x '  Physics' >/dev/null && print yes || print no) $(print -r -- "$SCAN" | grep -F 'First Year Hub' >/dev/null && print yes || print no) $(print -r -- "$SCAN" | grep -F 'Building a Culture of Consent' >/dev/null && print yes || print no) $(print -r -- "$SCAN" | grep -F -x '  PHYS110' >/dev/null && print yes || print no)" \
  "yes yes no no no"
check "menu bar: a long problem status becomes a short warning title" \
  "$(print -r -- "$PROBLEM" | grep -F -x '⚠  Unsaved recordings…' >/dev/null && print yes || print no) $(print -r -- "$PROBLEM" | grep -F 'Application Support/Lectern' >/dev/null && print yes || print no)" \
  "yes no"
check "menu bar: a running accurate pass is not a warning" \
  "$(print -r -- "$PROGRESS" | grep -F '⚠' >/dev/null && print yes || print no) $(print -r -- "$PROGRESS" | grep -F 'Accurate pass running' >/dev/null && print yes || print no)" \
  "no no"

# Microphone input: AirPods must not beat this Mac's mic; a USB desk mic wins. No recording.
mkdir -p "$OUT/mic-input"
"$BIN" --selftest-key-clicks "$OUT/key-clicks"
check "typing is turned down in a copy" "$(cat "$OUT/key-clicks/key-clicks-status.txt" 2>/dev/null)" "OK"
"$BIN" --selftest-mic-input "$OUT/mic-input"
check "mic input: ranking prefers the room mic over AirPods" \
  "$(cat "$OUT/mic-input/mic-input-status.txt" 2>/dev/null)" "OK"
check "mic input: a live built-in mic is preferred over connected Bluetooth" \
  "$(python3 - "$OUT/mic-input/inputs.txt" <<'PY'
import sys
text = open(sys.argv[1]).read().splitlines()
preferred = text[0].split(": ", 1)[-1] if text else ""
rows = [line.split("\t") for line in text[1:] if "\t" in line]
kinds = {row[2] for row in rows if len(row) > 2}
transports = {row[1] for row in rows if len(row) > 1}
if "builtIn" in kinds and ("blue" in transports or "blea" in transports):
    pref = next((row for row in rows if row[0] == preferred), None)
    print("yes" if pref and pref[2] != "wearable" else "no")
else:
    print("yes")
PY
)" "yes"
fi  # part controls

if part feedback; then
# Help → Report a problem… and Suggest something…: a form on GitHub with the version, macOS and this Mac's chip and memory
# filled in, and nothing else. What should be in it is asked of macOS and Info.plist, not of Lectern.
# A class, a lecture and a recording that failed are there to be named, so a field that names one fails the check of either link.
mkdir -p "$OUT/feedback-meetings/"{Vocab,Failed,Transcripts/Secretclass}
print "@match: Secretclass" > "$OUT/feedback-meetings/Vocab/Secretclass.txt"
print -n xxxx > "$OUT/feedback-meetings/Failed/2026-11-04 14.10 Secretclass.m4a"
print '{"segments": []}' > "$OUT/feedback-meetings/Transcripts/Secretclass/2026-11-03 14.10 Secretclass.json"
MEETINGS_DIR="$OUT/feedback-meetings" LECTERN_TEST_LINKS="$OUT/links.txt" "$BIN" --selftest-feedback "$OUT/feedback"
# Each link as GitHub reads it: the address, then every field with its value, in order.
fields_of() {
  /usr/bin/python3 -c '
import sys
from urllib.parse import parse_qsl, urlsplit
for link in open(sys.argv[1], encoding="utf-8").read().splitlines():
    print(urlsplit(link)._replace(query="").geturl())
    for name, value in parse_qsl(urlsplit(link).query, keep_blank_values=True):
        print(f"  {name}: {value}")
' "$1"
}
FORM="https://github.com/Julian-Schwabecher/lectern/issues/new"
VERSION="$(gotp CFBundleShortVersionString "$HERE/Info.plist") ($(gotp CFBundleVersion "$HERE/Info.plist"))"
MAC="$(/usr/sbin/sysctl -n machdep.cpu.brand_string), $(( ($(/usr/sbin/sysctl -n hw.memsize) + 536870912) / 1073741824 )) GB"
check "feedback: the Help menu has the tour, the guide, and both ways to write to the developer" \
  "$(cat "$OUT/feedback/help.txt")" \
  $'How Lectern works…\nLectern Guide\nReport a problem…\nSuggest something…'
check "feedback: a problem opens its form with the version, macOS and the Mac, an idea with the version, and nothing else is in either link" \
  "$(fields_of "$OUT/links.txt")" \
  "$FORM
  template: problem.yml
  version: $VERSION
  macos: $(/usr/bin/sw_vers -productVersion)
  mac: $MAC
$FORM
  template: idea.yml
  version: $VERSION"
check "feedback: signs that mean something in a link arrive as they are and add no field, and what is not known is left out" \
  "$(fields_of "$OUT/feedback/odd.txt")" \
  "$FORM
  template: problem.yml
  version: 1.0+2 (3)
  macos: 27 & 3=4
  mac: Puce é #1?/%20, 8 GB
$FORM
  template: idea.yml
  version: 1.0+2 (3)
$FORM
  template: problem.yml"
# GitHub fills in an input or a textarea whose id is the name in the link. It drops any other name without a word.
forms_take() {
  /usr/bin/python3 -c '
import re, sys
from pathlib import Path
from urllib.parse import parse_qsl, urlsplit
for link in open(sys.argv[1], encoding="utf-8").read().splitlines():
    (_, form), *fields = parse_qsl(urlsplit(link).query)
    path = Path(sys.argv[2]) / form
    if not path.is_file():
        print(f"{form}: no such form")
        continue
    kinds = {}
    for block in re.split(r"(?m)^  - (?=type:)", path.read_text(encoding="utf-8"))[1:]:
        kind, name = re.match(r"type: *(\w+)", block), re.search(r"(?m)^    id: *([\w-]+)", block)
        if name:
            kinds[name[1]] = kind[1]
    print(f"{form}:", *(f"{name}={kinds.get(name)}" for name, _ in fields))
' "$1" "$2"
}
check "feedback: each form in .github/ISSUE_TEMPLATE has every field of its link, as a text field that GitHub fills in" \
  "$(forms_take "$OUT/links.txt" "$HERE/../.github/ISSUE_TEMPLATE")" \
  $'problem.yml: version=input macos=input mac=input\nidea.yml: version=input'
fi  # part feedback

if part files; then
# One-off events: `@noclass` vocab, Inbox folder, and a file name that carries the event.
"$BIN" --selftest-event "Career Fair" "$OUT/event.json"
check "event: a career fair gets a safe name and an @noclass word list" \
  "$(/usr/bin/jq -r '[.name, .class, (.vocab | gsub("\n"; " ") | sub(" +$"; ""))] | join(" | ")' "$OUT/event.json")" \
  "Career Fair | false | @noclass @match: Career Fair"
"$BIN" --selftest-event "Calc" "$OUT/event-class.json"
check "event: a class name is refused" \
  "$(/usr/bin/jq -r '.class' "$OUT/event-class.json")|$(/usr/bin/jq -r '.vocab // empty' "$OUT/event-class.json")" "true|"
mkdir -p "$OUT/meetings/Inbox/Career Fair"
print -n 'xxxx' > "$OUT/meetings/Inbox/Career Fair/2026-10-23 10.00 Career Fair.m4a"
print -n 'xxxx' > "$OUT/meetings/Inbox/2026-10-23 10.00 Career Fair.m4a"
print -n 'xxxx' > "$OUT/meetings/Inbox/2026-10-22 14.00 Calc.m4a"
check "event: Inbox folder and file name file as the event, a class name still files as the class" \
  "$(MEETINGS_DIR="$OUT/meetings" /usr/bin/python3 -c '
import os, sys
from pathlib import Path
sys.path.insert(0, os.environ["ROOT"] if "ROOT" in os.environ else "'"${HERE:h}/engine"'")
import transcribe_meetings as t
inbox = t.INBOX
print(t.detect_class(inbox / "Career Fair" / "2026-10-23 10.00 Career Fair.m4a"),
      t.detect_class(inbox / "2026-10-23 10.00 Career Fair.m4a"),
      t.detect_class(inbox / "2026-10-22 14.00 Calc.m4a"))
')" "Career Fair Career Fair Calculus"
check "name: a generic recording is named from what was said, a class recording from the class" \
  "$(MEETINGS_DIR="$OUT/meetings" /usr/bin/python3 -c '
import os, sys
sys.path.insert(0, "'"${HERE:h}/engine"'")
import transcribe_meetings as t
print(t.auto_name("2026-12-19 01.20 Meeting", None, "Welcome to the fall career fair in the gym."))
print(t.auto_name("2026-10-22 14.00 Meeting", "Calculus", ""))
print(t.auto_name("2026-10-23 10.00 One-off", "One-off", "Welcome to the engineering career fair."))
')" $'2026-12-19 01.20 fall career fair gym\n2026-10-22 14.00 Calculus\n2026-10-23 10.00 engineering career fair'
check "name: a local topic fills a generic lecture name, and a typed title or old topic stays" \
  "$(MEETINGS_DIR="$OUT/meetings" NAMING_CONFIG="$OUT/naming.json" /usr/bin/python3 "$HERE/../engine/transcribe_meetings.py" --selftest-namer | tail -1)" "OK"
check "name: Qwen3-0.6B reply parsing" \
  "$(/usr/bin/python3 "$HERE/../engine/namer.py" --selftest)" "OK"
check "name: naming schemes clip content and keep token order" \
  "$(/usr/bin/python3 "$HERE/../engine/naming.py" --selftest)" "OK"
check "json: a new transcript gets a stable id, title, start, and kind" \
  "$(MEETINGS_DIR="$OUT/meetings" /usr/bin/python3 -c '
import json, os, sys
from pathlib import Path
sys.path.insert(0, "'"${HERE:h}/engine"'")
import transcribe_meetings as t
folder = Path(os.environ["MEETINGS_DIR"]) / "Transcripts" / "One-off"
folder.mkdir(parents=True, exist_ok=True)
turns = [t.Turn("Speaker 1", 0.0, 1.0, "Welcome to the career fair.", None)]
t.write_outputs("2026-10-23 10.00 One-off", Path("2026-10-23 10.00 One-off.m4a"), turns, 1.0, folder, cls="One-off")
first = json.loads((folder / "2026-10-23 10.00 One-off.json").read_text())
t.write_outputs("2026-10-23 10.00 One-off", Path("2026-10-23 10.00 One-off.m4a"), turns, 1.0, folder, cls="One-off")
again = json.loads((folder / "2026-10-23 10.00 One-off.json").read_text())
renamed = t.rename_lecture(folder / "2026-10-23 10.00 One-off.json", "2026-10-23 10.00 engineering career fair")
after = json.loads(renamed.read_text())
klass = t.identity_fields("2026-11-04 14.10 Calculus", "Calculus")
loose = t.identity_fields("notes", None)
print(first["id"] == again["id"] == after["id"], first["kind"], after["title"], after["started_at"], klass["kind"], loose["kind"], loose["started_at"], "source" in first and first["class"] == "One-off")
' | tail -1)" "True one-off engineering career fair 2026-10-23T10:00:00 class unsorted None True"
fi  # part files

if part transfer; then
# Transfer assistant: Otter pairing, a DOCX/TXT source, a VTT source, unmatched files, text-only import.
check "transfer: pairing, unmatched files, and text-only import" \
  "$(MEETINGS_DIR="$OUT/transfer-meetings" /usr/bin/python3 "$HERE/../engine/transcribe_meetings.py" --selftest-transfer | tail -1)" "OK"
mkdir -p "$OUT/transfer-otter" "$OUT/transfer-zoom/2026-09-25 14.00 Calculus" "$OUT/transfer-ui"
print -n 'ID3' > "$OUT/transfer-otter/Calc_otter_ai.mp3"
print 'Fri, Sep 25, 2026 11:12AM • 47:08' > "$OUT/transfer-otter/Calc_transcript.txt"
print $'September 25, 2026\n\nSUMMARY KEYWORDS\nlimit, derivative' > "$OUT/transfer-otter/Calc_summary.txt"
print -n 'xxxx' > "$OUT/transfer-otter/readme.pdf"
print -n 'm4a' > "$OUT/transfer-zoom/2026-09-25 14.00 Calculus/audio_only.m4a"
print $'WEBVTT\n\n00:00:00.000 --> 00:00:02.000\nThe squeeze theorem needs both bounds.\n' \
  > "$OUT/transfer-zoom/2026-09-25 14.00 Calculus/GMT20260925-140000_Recording.transcript.vtt"
MEETINGS_DIR="$OUT/meetings" WORK_DIR="$OUT/work" "$BIN" --selftest-transfer "$OUT/transfer-otter" "$OUT/transfer-ui"
TU="$(cat "$OUT/transfer-ui/integrations.txt" 2>/dev/null)"
tgot() { [[ "$TU" == *"$1"* ]] && print yes || print no }
check "transfer ui: an Otter folder previews on Integrations" \
  "$(tgot 'Transfer / Import') $(tgot 'Otter.ai') $(tgot 'Calc') $(tgot 'Calc_otter_ai.mp3') $(tgot 'Calc_transcript.txt') $(tgot 'readme.pdf') $(tgot 'Import')" \
  "yes yes yes yes yes yes yes"
MEETINGS_DIR="$OUT/meetings" WORK_DIR="$OUT/work" "$BIN" --selftest-transfer "$OUT/transfer-zoom" "$OUT/transfer-zoom-ui"
ZU="$(cat "$OUT/transfer-zoom-ui/integrations.txt" 2>/dev/null)"
check "transfer ui: a Zoom VTT export is recognised" \
  "$([[ "$ZU" == *'Zoom'* ]] && print yes || print no) $([[ "$ZU" == *'audio_only.m4a'* ]] && print yes || print no) $([[ "$ZU" == *'.vtt'* ]] && print yes || print no)" \
  "yes yes yes"

# The link to the iPhone and iPad: what Integrations says in each of its states. Nothing here reaches iCloud.
"$BIN" --selftest-phone-card "$OUT/phone" "${SET[@]}"
phone() { page_text "$OUT/phone/$1.txt" Integrations | sed -n '/^iPhone and iPad$/,/^Canvas$/p'; }
pgot() { [[ "$(phone "$1")" == *"$2"* ]] && print yes || print no }
check "phone link: a build that can't have it says why, and offers nothing else" \
  "$(pgot unavailable "This copy of Lectern can't use the link.") $(pgot unavailable 'Check now') $(pgot unavailable 'Off until')" "yes no no"
check "phone link: off, it says what turning it on does" \
  "$(pgot off 'through your private iCloud and wait there until this Mac has them') $(pgot off 'names, times and rooms of your classes and one-off events') $(pgot off 'Google Calendar') $(pgot off 'asks iCloud nothing') $(pgot off 'Check now')" "yes yes yes yes no"
check "phone link: it says so when it turned itself off" \
  "$(pgot turned-itself-off 'Another Apple Account is signed in, so the link was turned off.') $(pgot turned-itself-off 'Check now')" "yes no"
check "phone link: starting, iCloud has not answered yet" "$(pgot starting 'iCloud has not answered yet.') $(pgot starting 'last answered')" "yes no"
check "phone link: on, it says when iCloud answered and what turning it off does" \
  "$(pgot working 'iCloud last answered 5 min ago.') $(pgot working 'Check now') $(pgot working 'Waiting in iCloud') $(pgot working 'Turning this off removes this Mac and its class times from your iCloud.')" "yes yes no yes"
check "phone link: what is on its way, and how many wait" \
  "$(pgot arriving 'On its way to this Mac') $(pgot arriving '2026-11-04 14.10 Calculus.m4a') $(pgot arriving '3 recordings')" "yes yes yes"
check "phone link: trouble says what is wrong and when iCloud answered last" \
  "$(pgot trouble 'The link does not work now') $(pgot trouble 'This Mac is offline. iCloud last answered 2 h ago.') $(pgot trouble '1 recording') $(pgot trouble 'Check now')" "yes yes yes yes"
check "phone link: Factory reset says that it goes too, when it is on" \
  "$(sed -n 1p "$OUT/phone/reset.txt" | grep -c 'this Mac is removed from your iCloud') $(sed -n 2p "$OUT/phone/reset.txt" | grep -c 'iPhone')" "1 0"

# Live draft cache and the ready marker that skips the Inbox settle wait.
check "live draft: ready marker and cache reuse" \
  "$(MEETINGS_DIR="$OUT/meetings" /usr/bin/python3 "$HERE/../engine/transcribe_meetings.py" --selftest-live)" "OK"

# Older JSON with no word times: fill them so click-a-word can seek.
check "backfill: missing word times are written into existing JSON" \
  "$(MEETINGS_DIR="$OUT/backfill" /usr/bin/python3 "$HERE/../engine/transcribe_meetings.py" --selftest-backfill-words)" "OK"

# Acoustic measurements written into the transcript JSON. The pipeline scripts run on the
# system Python; the app uses Lectern's private 3.12 for the agents.
check "acoustics: peak, loudness, clipping, and rumble land in the JSON" \
  "$(MEETINGS_DIR="$OUT/meetings" /usr/bin/python3 "$HERE/../engine/transcribe_meetings.py" --selftest-acoustics)" "OK"

# Model download is the app's job after it is built. A dry run against empty caches lists what is missing.
check "models: download is a dry run until the app asks for the files" \
  "$(FLUIDAUDIO_MODELS="$OUT/empty-fluid" HUGGINGFACE_HUB_CACHE="$OUT/empty-hf" MODEL_CATALOG="$HERE/../engine/models.json" \
     /usr/bin/python3 "$HERE/../engine/models.py" download --draft --dry-run --fast cohere-nano --accurate cohere2 --diarizer pyannote)" \
  "missing draft:cohere-nano, diarizer:pyannote"
check "models: status lists the same missing files as a dry-run download" \
  "$(FLUIDAUDIO_MODELS="$OUT/empty-fluid" HUGGINGFACE_HUB_CACHE="$OUT/empty-hf" MODEL_CATALOG="$HERE/../engine/models.json" \
     /usr/bin/python3 "$HERE/../engine/models.py" status --draft --fast cohere-nano --accurate cohere2 --diarizer pyannote)" \
  "missing draft:cohere-nano, diarizer:pyannote"

# Course-folder copies: current JSON and SRT beside the Markdown, never .fast.json.
check "publish: JSON and SRT go to the course folder, and the accurate pass overwrites them" \
  "$(MEETINGS_DIR="$OUT/publish" /usr/bin/python3 "$HERE/../engine/transcribe_meetings.py" --selftest-publish)" "OK"
check "json: draft, draft-only, and accurate files name the models and whether the lecture is finished" \
  "$(MEETINGS_DIR="$OUT/json" /usr/bin/python3 "$HERE/../engine/transcribe_meetings.py" --selftest-json)" "OK"
check "schema: transcripts the pipeline writes match docs/schema/transcript-v<N>.schema.json" \
  "$(/usr/bin/python3 "$HERE/testdata/check_transcript.py")" "OK"

# Current lectures only: paths, draft vs accurate, quality, unsorted, rename.
check "index: Transcripts/index.json lists current lectures and follows a rename" \
  "$(MEETINGS_DIR="$OUT/index" /usr/bin/python3 "$HERE/../engine/transcribe_meetings.py" --selftest-index | tail -1)" "OK"
check "confidence: draft scores survive, and a rewritten word loses them" \
  "$(/usr/bin/python3 "$HERE/../engine/transcribe_meetings.py" --selftest-confidence)" "OK"
check "accurate pass: an older transcript is redone only while its recording exists" \
  "$(MEETINGS_DIR="$OUT/redo" /usr/bin/python3 "$HERE/../engine/transcribe_meetings.py" --selftest-redo)" "OK"
check "accurate pass: reads long stretches, gives each word to its speaker, and keeps the draft only where it fails" \
  "$(MEETINGS_DIR="$OUT/accurate" /usr/bin/python3 "$HERE/../engine/transcribe_meetings.py" --selftest-accurate 2>/dev/null)" "OK"
# The system Python has no numpy, so only the worker's own one checks the cuts in real audio arrays.
WORKER_PY="$HOME/Library/Application Support/Lectern/venv/bin/python"
[[ -x "$WORKER_PY" ]] && check "accurate pass: cuts the recording at its pauses" \
  "$("$WORKER_PY" -B "$HERE/../engine/accurate_worker.py" --selftest 2>/dev/null)" "OK"
check "split: sentences, paragraphs and subtitles, and new words where the draft had none" \
  "$(/usr/bin/python3 "$HERE/../engine/transcribe_meetings.py" --selftest-split)" "OK"
check "chapters: backfill writes breaks onto accurate transcripts only" \
  "$(MEETINGS_DIR="$OUT/chapters" /usr/bin/python3 "$HERE/../engine/transcribe_meetings.py" --selftest-chapters | tail -1)" "OK"
check "questions: lecture transcripts keep other speakers only when they ask a question" \
  "$(MEETINGS_DIR="$OUT/questions" /usr/bin/python3 "$HERE/../engine/transcribe_meetings.py" --selftest-questions | tail -1)" "OK"
check "slot: transcript JSON keeps course, meeting, room, and scheduled start" \
  "$(MEETINGS_DIR="$OUT/meetings" /usr/bin/python3 -c '
import json, sys
from pathlib import Path
sys.path.insert(0, "'"${HERE:h}/engine"'")
import transcribe_meetings as t
out = Path("'"$OUT"'") / "slot-json"
slot = {"class": "Calculus", "course": "MATH101", "kind": "lecture", "room": "Hall 1130",
        "scheduled_start": "2026-10-22T14:00:00-04:00"}
turns = [t.Turn("Speaker 1", 0.0, 1.0, "Limits.", None)]
t.write_outputs("lecture", Path("lecture.m4a"), turns, 1, out, cls="Calculus", slot=slot)
data = json.loads((out / "lecture.json").read_text())
print(data.get("class"), data.get("course"), data.get("kind"), data.get("meeting"), data.get("room"), data.get("scheduled_start") == slot.get("scheduled_start"))
')" \
  "Calculus MATH101 class lecture Hall 1130 True"
fi  # part transfer

if part cloud; then
# Cloud clients: parsers, a mock API, and the Models page store.
check "cloud: parsers and mock clients" \
  "$(CLOUD_CLIENTS="$OUT/cloud-py/cloud-clients.json" /usr/bin/python3 "$HERE/../engine/cloud_clients.py" --selftest)" "OK"
# Clients files from before OpenAI's whisper-1 ends. Only the first has something to move.
mkdir -p "$OUT/cloud/saved" "$OUT/cloud/before"
print -r -- '{"draft":"a","accurate":"b","later":{"n":1},"clients":[
  {"id":"a","name":"OpenAI","kind":"openai","base_url":"https://api.openai.com/v1","model":"whisper-1","language":"en","check":"ok","check_detail":"The key worked.","extra":[1,"x"]},
  {"id":"b","name":"Slash","kind":"openai","base_url":"https://API.OpenAI.com/v1/","model":"whisper-1","language":"en"},
  {"id":"c","name":"Mini","kind":"openai","base_url":"https://api.openai.com/v1","model":"gpt-4o-mini-transcribe","language":"en"},
  {"id":"d","name":"Campus","kind":"openai","base_url":"https://whisper.example/v1","model":"whisper-1","language":"en"}]}' > "$OUT/cloud/before/openai.json"
print -r -- '{"draft":null,"clients":[{"id":"c","name":"Mini","kind":"openai","base_url":"https://api.openai.com/v1","model":"gpt-4o-mini-transcribe","language":"en"}]}' > "$OUT/cloud/before/other-model.json"
print -r -- '{"draft":"d","clients":[{"id":"d","name":"Campus","kind":"openai","base_url":"https://api.openai.com.example/v1","model":"whisper-1","language":"en"}]}' > "$OUT/cloud/before/other-server.json"
print -r -- '{"draft":"a","clients":[{"id":"a","kind":"openai","base_url":"https://api.openai.com/v1","model":"whisper-1"' > "$OUT/cloud/before/broken.json"
# JSON, but without the name every client has: Lectern cannot read that one either
print -r -- '{"draft":"a","clients":[{"id":"a","kind":"openai","base_url":"https://api.openai.com/v1","model":"whisper-1","language":"en"}]}' > "$OUT/cloud/before/no-name.json"
cp "$OUT/cloud/before/"*.json "$OUT/cloud/saved/"
CLOUD_CLIENTS="$OUT/cloud/cloud-clients.json" WORK_DIR="$OUT/cloud" "$BIN" --selftest-cloud "$OUT/cloud"
check "cloud: a saved OpenAI client moves from whisper-1 to gpt-transcribe, and nothing else in the file changes" \
  "$(/usr/bin/jq -S -c . "$OUT/cloud/saved/openai.json" 2>&1)" \
  "$(/usr/bin/jq -S -c '.clients[0].model = "gpt-transcribe" | .clients[1].model = "gpt-transcribe"' "$OUT/cloud/before/openai.json")"
check "cloud: a clients file with nothing to move, or that cannot be read, is left as it is" \
  "$(for f in other-model other-server broken no-name; do cmp "$OUT/cloud/before/$f.json" "$OUT/cloud/saved/$f.json" 2>&1 && print -n "$f "; done)" "other-model other-server broken no-name "
check "cloud: a saved client can be assigned, then removed" \
  "$(cat "$OUT/cloud/cloud.txt" 2>/dev/null)" \
  $'clients: Campus Whisper · whisper-1\ndraft: Campus Whisper\naccurate: this Mac\nkey stored: yes\nkey in clients file: no\nready: Ready\naccurate after assign: Campus Whisper\nafter remove: 0 none none'
check "cloud: setup picks the provider first, then only the fields that provider needs" \
  "$(grep -F 'step 1: pick the provider' "$OUT/cloud/setup.txt" >/dev/null && grep -F 'openai: API key' "$OUT/cloud/setup.txt" >/dev/null && grep -F 'custom: Name, Base URL, Model, API key' "$OUT/cloud/setup.txt" >/dev/null && grep -F 'whisper-large-v3' "$OUT/cloud/setup.txt" >/dev/null && grep -F 'openai defaults: gpt-transcribe https://api.openai.com/v1' "$OUT/cloud/setup.txt" >/dev/null && grep -F 'custom defaults: whisper-1' "$OUT/cloud/setup.txt" >/dev/null && print yes || print no)" "yes"
check "cloud: the Models page lists the saved client" \
  "$(grep -F 'Campus Whisper' "$OUT/cloud/models.txt" >/dev/null && grep -F 'Cloud clients' "$OUT/cloud/models.txt" >/dev/null && grep -F 'Ready' "$OUT/cloud/models.txt" >/dev/null && print yes || print no)" "yes"
CLOUD_CHECK_PORT="$(python3 -c 'import socket; s=socket.socket(); s.bind(("127.0.0.1", 0)); print(s.getsockname()[1]); s.close()')"
python3 - "$CLOUD_CHECK_PORT" <<'PY' &
import json, sys
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
port = int(sys.argv[1])
class H(BaseHTTPRequestHandler):
    def log_message(self, *_a): return
    def do_GET(self):
        if not self.path.startswith("/v1/models"):
            self.send_response(404); self.end_headers(); return
        ok = (self.headers.get("Authorization") or "") == "Bearer good-key"
        payload = b'{"data":[]}' if ok else b'{"error":"invalid api key"}'
        self.send_response(200 if ok else 401)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(payload)))
        self.end_headers()
        self.wfile.write(payload)
ThreadingHTTPServer(("127.0.0.1", port), H).serve_forever()
PY
CLOUD_CHECK_PID=$!
for i in 1 2 3 4 5 6 7 8 9 10; do
  curl -sf -H "Authorization: Bearer good-key" "http://127.0.0.1:$CLOUD_CHECK_PORT/v1/models" >/dev/null && break
  sleep 0.1
done
"$BIN" --selftest-cloud-check "http://127.0.0.1:$CLOUD_CHECK_PORT/v1" good-key "$OUT/cloud-ok.txt"
"$BIN" --selftest-cloud-check "http://127.0.0.1:$CLOUD_CHECK_PORT/v1" bad-key "$OUT/cloud-bad.txt"
kill "$CLOUD_CHECK_PID" 2>/dev/null || true
check "cloud: a working key is marked ready" \
  "$(sed -n '1p' "$OUT/cloud-ok.txt" 2>/dev/null)" "ok"
check "cloud: a refused key is reported and not treated as ready" \
  "$(sed -n '1p' "$OUT/cloud-bad.txt" 2>/dev/null) $(grep -F 'refused the key' "$OUT/cloud-bad.txt" >/dev/null && print yes || print no)" \
  "refused yes"
fi  # part cloud

if part canvas; then
# Canvas: paste a token, list classes, write a unique word list per class from the documents.
CANVAS_PORT="$(python3 -c 'import socket; s=socket.socket(); s.bind(("127.0.0.1", 0)); print(s.getsockname()[1]); s.close()')"
python3 "$HERE/testdata/canvas/serve.py" "$CANVAS_PORT" &
CANVAS_PID=$!
for i in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20; do
  curl -sf -H "Authorization: Bearer test-token" "http://127.0.0.1:$CANVAS_PORT/api/v1/users/self" >/dev/null && break
  sleep 0.1
done
mkdir -p "$OUT/canvas/meetings/Vocab" "$OUT/canvas-bad"
CANVAS_FILE="$OUT/canvas/canvas.json" CANVAS_TOKEN_FILE="$OUT/canvas/canvas-token.json" \
  MEETINGS_DIR="$OUT/canvas/meetings" WORK_DIR="$OUT/canvas" \
  "$BIN" --selftest-canvas "http://127.0.0.1:$CANVAS_PORT" "Bearer test-token" "$OUT/canvas"
CANVAS_FILE="$OUT/canvas-bad/canvas.json" CANVAS_TOKEN_FILE="$OUT/canvas-bad/canvas-token.json" \
  MEETINGS_DIR="$OUT/canvas-bad/meetings" WORK_DIR="$OUT/canvas-bad" \
  "$BIN" --selftest-canvas "http://127.0.0.1:$CANVAS_PORT" "wrong-token" "$OUT/canvas-bad"
kill "$CANVAS_PID" 2>/dev/null || true
wait "$CANVAS_PID" 2>/dev/null || true
C="$OUT/canvas/canvas.txt"
cg() { grep -F -q "$1" "$C" && print yes || print no }
check "canvas: the token lists the active classes" \
  "$(cg 'user: Ada Lovelace') $(cg 'classes: CHEM100, PHYS110') $(cg 'HIST900')" "yes yes no"
check "canvas: a course code is read the way a timetable names it" \
  "$(grep '^codes: ' "$C")" "codes: MATH101 MATH101 MATH101 MATH101 MATH101 MATH101 MATH1300 CS61A MAT186 CS1570 COMPSCI1026A MATH1ZA3 MATH100 - - - - MATH1A MATH1A CHEM1AL PHYS2 18.06 6.S081 21M.301 15-112 - - - - - -"
check "canvas: a course that is known already keeps its class" \
  "$(grep '^known: ' "$C")" "known: General Chemistry, PHYS110"
check "canvas: the token is stored apart from the account file" \
  "$(cg 'token stored: yes') $(cg 'token in account file: no')" "yes yes"
check "canvas: Connect lists classes and does not pull documents yet" \
  "$(cg 'files after connect: 0')" "yes"
PHYS="$OUT/canvas/meetings/Vocab/PHYS110.txt"
CHEM="$OUT/canvas/meetings/Vocab/CHEM100.txt"
check "canvas: each class keeps the words only its documents use" \
  "$(yn 'moment of inertia' "$PHYS") $(yn 'Jourawski' "$PHYS") $(yn 'angular momentum' "$PHYS") $(yn 'stoichiometry' "$CHEM") $(yn 'molar mass' "$CHEM") $(yn 'free body diagram' "$PHYS") $(yn 'free body diagram' "$CHEM")" \
  "y y y y y n n"
check "canvas: a word list names the class for the calendar" \
  "$(yn '@match: PHYS110, Classical Mechanics' "$PHYS") $(yn '@about: Classical Mechanics' "$PHYS")" "y y"
check "canvas: a bad token is refused" \
  "$(grep -F -q 'Invalid access token' "$OUT/canvas-bad/canvas.txt" && print yes || print no)" "yes"
check "canvas: a failed Connect does not save a token" \
  "$([[ -f "$OUT/canvas-bad/canvas-token.json" ]] && print yes || print no) $([[ -f "$OUT/canvas-bad/canvas.json" ]] && print yes || print no)" "no no"
CANVAS_INTEG="$(page_text "$OUT/canvas/integrations.txt" Integrations)"
CANVAS_SCHED="$(page_text "$OUT/canvas/integrations.txt" Schedule)"
check "canvas: Integrations lists the connected classes" \
  "$([[ "$CANVAS_INTEG" == *'Ada Lovelace'* ]] && print yes || print no) $([[ "$CANVAS_INTEG" == *'PHYS110'* ]] && print yes || print no) $([[ "$CANVAS_INTEG" == *'Make word lists'* ]] && print yes || print no) $([[ "$CANVAS_INTEG" == *'Remove'* ]] && print yes || print no) $([[ "$CANVAS_INTEG" == *'Classes'* ]] && print yes || print no)" "yes yes yes yes yes"
CANVAS_SHUT="$(page_text "$OUT/canvas/integrations-collapsed.txt" Integrations)"
check "canvas: the class list collapses" \
  "$([[ "$CANVAS_SHUT" == *'Classes'* ]] && print yes || print no) $([[ "$CANVAS_SHUT" == *'PHYS110'* ]] && print yes || print no) $([[ "$CANVAS_SHUT" == *'Remove'* ]] && print yes || print no) $([[ "$CANVAS_SHUT" == *'Make word lists'* ]] && print yes || print no)" \
  "yes no no yes"
check "canvas: Schedule has no Canvas form" \
  "$([[ "$CANVAS_SCHED" == *'No timetable yet'* ]] && print yes || print no) $([[ "$CANVAS_SCHED" == *'Canvas URL'* ]] && print yes || print no) $([[ "$CANVAS_SCHED" == *'Make word lists'* ]] && print yes || print no) $([[ "$CANVAS_SCHED" == *'Connect'* ]] && print yes || print no)" "yes no no no"
check "canvas: Schedule keeps to the timetable: Canvas courses are listed in Integrations only" \
  "$([[ "$CANVAS_SCHED" == *'Classical Mechanics'* || "$CANVAS_SCHED" == *'PHYS110'* ]] && print yes || print no) $([[ "$CANVAS_INTEG" == *'Classical Mechanics'* ]] && print yes || print no)" \
  "no yes"
check "canvas: the token file is private" \
  "$(python3 -c 'import os,sys; print(oct(os.stat(sys.argv[1]).st_mode & 0o777))' "$OUT/canvas/canvas-token.json")" "0o600"
check "canvas: Make word lists keeps each class's documents under Meetings/Canvas" \
  "$([[ -f "$OUT/canvas/meetings/Canvas/PHYS110/Slides/week-1.pdf" ]] && print yes || print no) $([[ -f "$OUT/canvas/meetings/Canvas/PHYS110/Resources/week-1.txt" ]] && print yes || print no) $([[ -f "$OUT/canvas/meetings/Canvas/PHYS110/syllabus.html" ]] && print yes || print no) $([[ -f "$OUT/canvas/meetings/Canvas/CHEM100/Resources/week-1.html" ]] && print yes || print no) $([[ -e "$OUT/canvas/meetings/Canvas/PHYS110/Resources/lecture.mp4" ]] && print yes || print no)" \
  "yes yes yes yes no"
check "canvas: saved course files do not contain the token" \
  "$(grep -R -F -q 'test-token' "$OUT/canvas/meetings/Canvas" && print yes || print no)" "no"
check "canvas: Dictionary lists a class and the terms gathered from its documents" \
  "$(grep -F -q 'Dictionary' "$OUT/canvas/integrations.txt" && grep -F -q 'PHYS110' "$OUT/canvas/integrations.txt" && grep -F -q 'moment of inertia' "$OUT/canvas/integrations.txt" && grep -F -x -q 'Syllabus' "$OUT/canvas/integrations.txt" && print yes || print no)" "yes"

# Dictionary tab: one list per class, terms from the word list, refresh from that class's documents.
mkdir -p "$OUT/dictionary/meetings/Vocab" "$OUT/dictionary/meetings/Canvas/Calculus" "$OUT/dictionary-out"
print -l '@match: MATH101, Calculus' '@about: MATH101 Calculus I' 'epsilon-delta' 'squeeze theorem: squeeze thm' > "$OUT/dictionary/meetings/Vocab/Calculus.txt"
print -l '<h1>Applications of derivatives</h1>' '<ul>' '<li>related rates</li>' '<li>implicit differentiation</li>' '</ul>' > "$OUT/dictionary/meetings/Canvas/Calculus/syllabus.html"
MEETINGS_DIR="$OUT/dictionary/meetings" WORK_DIR="$OUT/dictionary" \
  "$BIN" --selftest-dictionary "$OUT/dictionary-out"
D="$(cat "$OUT/dictionary-out/dictionary.txt" 2>/dev/null)"
dg() { [[ "$D" == *"$1"* ]] && print yes || print no }
check "dictionary: the tab lists a class and its terms" \
  "$(dg 'Dictionary') $(dg 'Calculus') $(dg 'epsilon-delta') $(dg 'squeeze theorem')" \
  "yes yes yes yes"
check "dictionary: a hand-edited term keeps that source, and an alias stays readable" \
  "$(dg 'Hand-edited word list') $(dg 'squeeze theorem: squeeze thm')" "yes yes"
check "dictionary: refresh adds terms from the class syllabus" \
  "$(grep -F -q 'related rates' "$OUT/dictionary-out/after.txt" && grep -F -q $'related rates\tsyllabus' "$OUT/dictionary-out/after.txt" && print yes || print no)" "yes"
check "dictionary: the pipeline still reads Meetings/Vocab/<Class>.txt for that class" \
  "$(MEETINGS_DIR="$OUT/dictionary/meetings" /usr/bin/python3 -c '
import sys
from pathlib import Path
sys.path.insert(0, "'"${HERE:h}/engine"'")
import transcribe_meetings as t
dest = Path("'"$OUT"'") / "dictionary" / "merged-vocab.txt"
built = t.build_vocab("Calculus", dest)
text = dest.read_text() if built else ""
print("epsilon-delta" in text, "related rates" in text, "implicit differentiation" in text)
')" "True True True"

python3 "$HERE/testdata/canvas/serve.py" "$CANVAS_PORT" &
CANVAS_PID=$!
for i in 1 2 3 4 5 6 7 8 9 10; do
  curl -sf -H "Authorization: Bearer test-token" "http://127.0.0.1:$CANVAS_PORT/api/v1/users/self" >/dev/null && break
  sleep 0.1
done
CANVAS_FILE="$OUT/canvas/canvas.json" CANVAS_TOKEN_FILE="$OUT/canvas/canvas-token.json" \
  MEETINGS_DIR="$OUT/canvas/meetings" WORK_DIR="$OUT/canvas" \
  "$BIN" --selftest-canvas-remove CHEM100 "$OUT/canvas"
kill "$CANVAS_PID" 2>/dev/null || true
wait "$CANVAS_PID" 2>/dev/null || true
R="$OUT/canvas/canvas-remove.txt"
rgone() { grep -F -q "$1" "$R" && print yes || print no }
CANVAS_GONE="$(page_text "$OUT/canvas/integrations-removed.txt" Integrations)"
check "canvas: a removed course stays gone after Check classes" \
  "$(rgone 'after remove: PHYS110') $(rgone 'after refresh: PHYS110') $(rgone 'removed vocab: no') $(rgone 'removed files: no') $([[ "$CANVAS_GONE" == *'CHEM100'* ]] && print yes || print no) $([[ "$CANVAS_GONE" == *'PHYS110'* ]] && print yes || print no)" \
  "yes yes yes yes no yes"

check "slides: an attached PPTX is read, beats course PDFs, moves with the audio, and rewrites markers" \
  "$(MEETINGS_DIR="$OUT/slides" /usr/bin/python3 "$HERE/../engine/transcribe_meetings.py" --selftest-slides | tail -1)" "OK"

check "canvas: slide matching uses the saved PDFs when the class has no @folder slides" \
  "$(MEETINGS_DIR="$OUT/canvas/meetings" /usr/bin/python3 -c '
import sys
from pathlib import Path
from types import SimpleNamespace
sys.path.insert(0, "'"${HERE:h}/engine"'")
import slides
turns = [
    SimpleNamespace(start=0, text="Today rotational kinematics moment of inertia parallel axis theorem angular velocity Jourawski shear stress torsion of circular shafts radius of gyration centroid polar moment"),
    SimpleNamespace(start=130, text="Now rolling without slipping conservation of angular momentum gyroscope precession static friction kinetic friction rolling resistance instantaneous axis wheel rim contact point"),
]
got = slides.markers(turns, None, cls="PHYS110")
print("week-1.pdf" in " ".join(got.values()), "p. 1" in " ".join(got.values()), "p. 2" in " ".join(got.values()))
')" "True True True"
fi  # part canvas

if part marks; then
# Empty pipeline folders: what the window part puts in its own is not wanted here.
C="$OUT/caches-marks"; A="$OUT/agents-marks"; mkdir -p "$C" "$A"
[[ -e "$OUT/watchdog.sh" ]] || print -l '#!/bin/zsh -f' 'print "All good."' > "$OUT/watchdog.sh"
# These checks are about files and times, so the two recordings below get a tone and not the sound of the room.
/usr/bin/python3 -c '
import math, struct, sys, wave
with wave.open(sys.argv[1], "wb") as f:
    f.setparams((1, 2, 16000, 0, "NONE", ""))
    f.writeframes(b"".join(struct.pack("<h", round(8000 * math.sin(i / 6))) for i in range(5 * 16000)))
' "$OUT/tone.wav"
# Recording marks: three timestamps beside the saved audio.
mkdir -p "$OUT/marks"
LECTERN_FILE_MIC="$OUT/tone.wav" "$BIN" --selftest-marks "$OUT/marks"
check "marks: the sidecar beside the recording holds the three marks" \
  "$(cat "$OUT/marks/selftest-marks-status.txt" 2>/dev/null | grep -F FAILED >/dev/null && print failed || print ok)" "ok"
MARKS="$(find "$OUT/marks" -name '*.marks.json' | head -1)"
check "marks: didn't follow, this matters, deadline" \
  "$(/usr/bin/jq -r '[.marks[].label] | join(",")' "$MARKS" 2>/dev/null)" \
  "didn't follow,this matters,deadline"
CAPTURE="$(find "$OUT/marks" -name '*.capture.json' | head -1)"
check "capture: the sidecar beside the recording names mode, input, bitrate, volume, silent spans" \
  "$(/usr/bin/jq -r '[.mode, ((.input.name // "") != ""), (.bitrate|tostring), ((.volume == null) or (.volume|type=="number")), (.silent_spans|type)] | join("|")' "$CAPTURE" 2>/dev/null)" \
  "mic|true|96000|true|array"
check "capture: the transcriber keeps those fields" \
  "$(MEETINGS_DIR="$OUT/meetings" /usr/bin/python3 "$HERE/../engine/transcribe_meetings.py" --selftest-capture)" "OK"

# Missed classes: a past timetable slot with no matching recording, and the matches that clear it.
MISSED="$OUT/missed"
mkdir -p "$MISSED/meetings/Inbox" "$MISSED/meetings/Processed/Calculus" "$MISSED/meetings/Failed" \
  "$MISSED/meetings/Transcripts/Calculus" "$MISSED/meetings/Vocab"
print "@match: Calc, MATH101\n@remind: lectures, tutorials" > "$MISSED/meetings/Vocab/Calculus.txt"
print "@match: Physics, PHYS110" > "$MISSED/meetings/Vocab/Physics.txt"
/usr/bin/python3 - "$MISSED/case.json" <<'PY'
import json, sys
json.dump({
  "now": "2026-10-22T18:00:00-04:00",
  "slots": [
    {"start": "2026-10-22T14:00:00-04:00", "end": "2026-10-22T15:00:00-04:00",
     "course": "MATH101", "kind": "lecture", "room": "Hall 1130", "className": "Calculus"},
    {"start": "2026-10-22T16:00:00-04:00", "end": "2026-10-22T17:00:00-04:00",
     "course": "PHYS110", "kind": "lecture", "room": "Sci 102", "className": "Physics"},
    {"start": "2026-10-22T17:30:00-04:00", "end": "2026-10-22T19:00:00-04:00",
     "course": "MATH101", "kind": "tutorial", "room": "Hall B025", "className": "Calculus"},
    {"start": "2026-10-23T14:00:00-04:00", "end": "2026-10-23T15:00:00-04:00",
     "course": "MATH101", "kind": "lecture", "room": "Hall 1130", "className": "Calculus"}
  ]
}, open(sys.argv[1], "w"))
PY
MEETINGS_DIR="$MISSED/meetings" "$BIN" --selftest-missed "$MISSED" "$OUT/missed-none.json"
check "missed: a past slot with no recording is listed" \
  "$(/usr/bin/jq -r '[.missed[].key] | join(" | ")' "$OUT/missed-none.json")" \
  "MATH101 lecture 2026-10-22 14:00 | PHYS110 lecture 2026-10-22 16:00"
check "missed: an in-progress slot and a future slot stay off the list" \
  "$(/usr/bin/jq -r '[.missed[].key] | join(" | ")' "$OUT/missed-none.json" | grep -E '17:30|2026-10-23' >/dev/null && print yes || print no)" "no"
check "missed: the lookback is the calendar month, plus the month before" \
  "$(/usr/bin/jq -r '[.lookback, .lookbackStart] | join(" ")' "$OUT/missed-none.json")" "month 2026-09-01"
/usr/bin/python3 - "$MISSED/case-month.json" <<'PY'
import json, sys
json.dump({
  "now": "2026-10-22T18:00:00-04:00",
  "slots": [
    {"start": "2026-08-31T14:00:00-04:00", "end": "2026-08-31T15:00:00-04:00",
     "course": "MATH101", "kind": "lecture", "room": "Hall 1130", "className": "Calculus"},
    {"start": "2026-09-15T14:00:00-04:00", "end": "2026-09-15T15:00:00-04:00",
     "course": "MATH101", "kind": "lecture", "room": "Hall 1130", "className": "Calculus"},
    {"start": "2026-10-01T14:00:00-04:00", "end": "2026-10-01T15:00:00-04:00",
     "course": "MATH101", "kind": "lecture", "room": "Hall 1130", "className": "Calculus"}
  ]
}, open(sys.argv[1], "w"))
PY
cp "$MISSED/case-month.json" "$MISSED/case.json"
MEETINGS_DIR="$MISSED/meetings" "$BIN" --selftest-missed "$MISSED" "$OUT/missed-month.json"
check "missed: this month and last month are kept, earlier months are not" \
  "$(/usr/bin/jq -r '[.missed[].key] | join(" | ")' "$OUT/missed-month.json")" \
  "MATH101 lecture 2026-09-15 14:00 | MATH101 lecture 2026-10-01 14:00"
/usr/bin/python3 - "$MISSED/case.json" <<'PY'
import json, sys
json.dump({
  "now": "2026-10-22T18:00:00-04:00",
  "slots": [
    {"start": "2026-10-22T14:00:00-04:00", "end": "2026-10-22T15:00:00-04:00",
     "course": "MATH101", "kind": "lecture", "room": "Hall 1130", "className": "Calculus"},
    {"start": "2026-10-22T16:00:00-04:00", "end": "2026-10-22T17:00:00-04:00",
     "course": "PHYS110", "kind": "lecture", "room": "Sci 102", "className": "Physics"},
    {"start": "2026-10-22T17:30:00-04:00", "end": "2026-10-22T19:00:00-04:00",
     "course": "MATH101", "kind": "tutorial", "room": "Hall B025", "className": "Calculus"},
    {"start": "2026-10-23T14:00:00-04:00", "end": "2026-10-23T15:00:00-04:00",
     "course": "MATH101", "kind": "lecture", "room": "Hall 1130", "className": "Calculus"}
  ]
}, open(sys.argv[1], "w"))
PY

print -n 'audio' > "$MISSED/meetings/Inbox/2026-10-22 14.05 Calculus.m4a"
/usr/bin/python3 - "$MISSED/meetings/Inbox/2026-10-22 14.05 Calculus.slot.json" <<'PY'
import json, sys
json.dump({"class": "Calculus", "course": "MATH101", "kind": "lecture", "room": "Hall 1130",
           "scheduled_start": "2026-10-22T14:00:00-04:00"}, open(sys.argv[1], "w"))
PY
MEETINGS_DIR="$MISSED/meetings" "$BIN" --selftest-missed "$MISSED" "$OUT/missed-sidecar.json"
check "missed: an Inbox recording with the slot sidecar matches, even before it is filed" \
  "$(/usr/bin/jq -r '[.missed[].key] | join(" | ")' "$OUT/missed-sidecar.json")" \
  "PHYS110 lecture 2026-10-22 16:00"
check "missed: the sidecar match is recorded" \
  "$(/usr/bin/jq -r '.matched | join(" | ")' "$OUT/missed-sidecar.json")" \
  "MATH101 lecture 2026-10-22 14:00"

rm -f "$MISSED/meetings/Inbox/2026-10-22 14.05 Calculus.m4a" "$MISSED/meetings/Inbox/2026-10-22 14.05 Calculus.slot.json"
print -n 'audio' > "$MISSED/meetings/Inbox/2026-10-22 14.10 Calc.m4a"
MEETINGS_DIR="$MISSED/meetings" "$BIN" --selftest-missed "$MISSED" "$OUT/missed-name.json"
check "missed: a name that another app wrote has its start, also the second time" "$(/usr/bin/jq -r .otherNames "$OUT/missed-name.json")" "14:10 14:10 14:10"
check "missed: a name is read again when the Mac is in another time zone" "$(/usr/bin/jq -r .moved "$OUT/missed-name.json")" true
check "missed: a dropped file whose start and @match name line up with the slot counts as recorded" \
  "$(/usr/bin/jq -r '[.missed[].key] | join(" | ")' "$OUT/missed-name.json")" \
  "PHYS110 lecture 2026-10-22 16:00"

print -n 'audio' > "$MISSED/meetings/Failed/2026-10-22 16.02 Physics.m4a"
print -n 'audio' > "$MISSED/meetings/Processed/Calculus/2026-10-22 14.12 Calculus.m4a"
MEETINGS_DIR="$MISSED/meetings" "$BIN" --selftest-missed "$MISSED" "$OUT/missed-failed.json"
check "missed: a failed recording and a second copy of the lecture still count as recorded" \
  "$(/usr/bin/jq -r '[.missed[].key] | join(" | ")' "$OUT/missed-failed.json")" ""

/usr/bin/python3 - "$MISSED/case-active.json" "$MISSED/case.json" <<'PY'
import json, sys
d = json.load(open(sys.argv[2]))
d["slots"] = [s for s in d["slots"] if s["course"] == "PHYS110"]
d["recording"] = {"className": "Physics", "course": "PHYS110", "kind": "lecture",
                  "start": "2026-10-22T16:05:00-04:00", "slotStart": "2026-10-22T16:00:00-04:00"}
json.dump(d, open(sys.argv[1], "w"))
PY
rm -rf "$MISSED/meetings/Inbox" "$MISSED/meetings/Failed" "$MISSED/meetings/Processed"
mkdir -p "$MISSED/meetings/Inbox"
cp "$MISSED/case-active.json" "$MISSED/case.json"
MEETINGS_DIR="$MISSED/meetings" "$BIN" --selftest-missed "$MISSED" "$OUT/missed-active.json"
check "missed: a slot is not missed while a recording for it is running" \
  "$(/usr/bin/jq -r '[.missed[].key] | join(" | ")' "$OUT/missed-active.json")" ""

/usr/bin/python3 - "$MISSED/case.json" <<'PY'
import json, sys
json.dump({"now": "2026-10-22T18:00:00-04:00", "slots": []}, open(sys.argv[1], "w"))
PY
MEETINGS_DIR="$MISSED/meetings" "$BIN" --selftest-missed "$MISSED" "$OUT/missed-empty.json"
check "missed: no timetable lists nothing" \
  "$(/usr/bin/jq -r '[.missed[].key] | join(" | ")' "$OUT/missed-empty.json")" ""

# Slots that moved, unnamed recordings, classes from before Lectern, and a class that is still going.
M2="$OUT/missed2"; mkdir -p "$M2/meetings/Inbox" "$M2/meetings/Vocab" "$M2/meetings/Transcripts/Calculus"
print "@match: Calc, MATH101" > "$M2/meetings/Vocab/Calculus.txt"
/usr/bin/python3 - "$M2" <<'PY'
import json, sys
from pathlib import Path
root = Path(sys.argv[1])
def slot(day, start, end, course="MATH101", cls="Calculus", kind="lecture", room=""):
    return {"start": f"{day}T{start}:00-04:00", "end": f"{day}T{end}:00-04:00", "course": course,
            "kind": kind, "room": room, "className": cls}
json.dump({"now": "2026-10-22T14:30:00-04:00", "since": "2026-10-12T09:00:00-04:00", "slots": [
    slot("2026-10-05", "14:00", "15:00"),                                  # before the first recording
    slot("2026-10-13", "14:10", "15:00"),                                  # was 14:00 when it was recorded
    slot("2026-10-14", "10:00", "11:00", kind="tutorial"), slot("2026-10-14", "11:00", "12:00"),
    slot("2026-10-15", "14:00", "15:00", "PHYS110", "Physics"),            # recorded as Meeting, 3 min early
    slot("2026-10-16", "14:00", "15:00", "PHYS110", "Physics"),            # really missed
    slot("2026-10-22", "09:00", "17:00", "Open house", "Open house", "event"),   # all day, over a class
    slot("2026-10-22", "14:00", "15:00"), slot("2026-10-22", "16:00", "17:00", "PHYS110", "Physics"),
    slot("2026-10-23", "09:00", "10:00", "CHEM100", "CHEM100", "tutorial", "Lab 2"),   # named by its code
    slot("2026-10-27", "18:00", "19:00", "Guest talk", "Guest talk", "event", "Hall 1130"),
    slot("2026-10-29", "14:00", "15:00"),
]}, open(root / "case.json", "w"))
side = lambda start, kind="lecture": json.dumps({"class": "Calculus", "course": "MATH101", "kind": kind, "room": "",
                                                 "scheduled_start": f"{start}:00-04:00"})
inbox = root / "meetings/Inbox"
for name in ("2026-10-13 14.05 Calculus", "2026-10-14 10.55 Calculus", "2026-10-15 13.57 Meeting"):
    (inbox / f"{name}.m4a").write_text("audio")
(inbox / "2026-10-13 14.05 Calculus.slot.json").write_text(side("2026-10-13T14:00"))
(inbox / "2026-10-14 10.55 Calculus.slot.json").write_text(side("2026-10-14T10:00", "tutorial"))
PY
MEETINGS_DIR="$M2/meetings" TZ=America/Toronto "$BIN" --selftest-missed "$M2" "$OUT/missed2.json"
# A whole term: 180 classes against 600 recordings. The window asks again every 15 seconds.
M3="$OUT/missed3"; mkdir -p "$M3/meetings/Processed" "$M3/meetings/Vocab"
print "@match: Calc, MATH101" > "$M3/meetings/Vocab/Calculus.txt"
/usr/bin/python3 - "$M3" <<'PY'
import datetime as dt, json, sys
from pathlib import Path
root = Path(sys.argv[1])
codes = [("MATH101", "Calculus"), ("PHYS110", "Physics"), ("CHEM120", "Chemistry"), ("HIST130", "History")]
slots, day = [], dt.date(2026, 11, 2)
while len(slots) < 180:
    for hour, (course, cls) in zip((9, 10, 11, 12, 14), codes + codes[:1]):
        slots.append({"start": f"{day}T{hour:02}:00:00-05:00", "end": f"{day}T{hour:02}:50:00-05:00", "course": course,
                      "kind": "lecture", "room": "", "className": cls})
    day += dt.timedelta(days=1)
slots = slots[:180]
json.dump({"now": "2026-12-21T18:00:00-05:00", "since": "2026-09-08T09:00:00-04:00", "slots": slots}, open(root / "case.json", "w"))
out = root / "meetings/Processed"
for i, s in enumerate(slots):
    if i in (7, 100):
        continue   # the two missed ones
    start = dt.datetime.fromisoformat(s["start"])
    name = f"{start:%Y-%m-%d %H.%M} {s['className']}"
    (out / f"{name}.m4a").write_text("audio")
    if i % 2:
        (out / f"{name}.slot.json").write_text(json.dumps({"class": s["className"], "course": s["course"],
                                                           "kind": "lecture", "scheduled_start": s["start"]}))
for i in range(422):   # the months before
    start = dt.datetime(2026, 9, 8, 9) + dt.timedelta(hours=3 * i)
    (out / f"{start:%Y-%m-%d %H.%M} Meeting {i}.m4a").write_text("audio")
PY
MEETINGS_DIR="$M3/meetings" TZ=America/Toronto "$BIN" --selftest-missed "$M3" "$OUT/missed3.json"
check "missed: a whole term finds the two that were missed" \
  "$(/usr/bin/jq -r '[(.recordings | tostring)] + [.missed[].key] | join(" | ")' "$OUT/missed3.json")" \
  "600 | CHEM120 lecture 2026-11-03 11:00 | MATH101 lecture 2026-11-22 09:00"
check "missed: a whole term is quick" "$(/usr/bin/jq '.seconds < 5' "$OUT/missed3.json")" "true"
check "missed: a corrected time and an unnamed recording count, a tutorial does not cover the lecture after it" \
  "$(/usr/bin/jq -r '[.missed[].key] | join(" | ")' "$OUT/missed2.json")" \
  "MATH101 lecture 2026-10-14 11:00 | PHYS110 lecture 2026-10-16 14:00"
check "missed: a class that is still going stays on the schedule" \
  "$(/usr/bin/jq -r '.forward | join(" | ")' "$OUT/missed2.json")" \
  "Open house event 2026-10-22 09:00 | MATH101 lecture 2026-10-22 14:00 | PHYS110 lecture 2026-10-22 16:00 | CHEM100 tutorial 2026-10-23 09:00 | Guest talk event 2026-10-27 18:00 | MATH101 lecture 2026-10-29 14:00"
check "schedule: a class says when it is, how it is listed, and where" \
  "$(/usr/bin/jq -r '.lines | join(" | ")' "$OUT/missed2.json")" \
  "On now, since 09:00 | On now, since 14:00 · MATH101 lecture | Today 16:00 · PHYS110 lecture | Tomorrow 09:00 · Tutorial · Lab 2 | Tue 18:00 · Hall 1130 | Thu Oct 29, 14:00 · MATH101 lecture"
check "schedule: under Today the day is left out" \
  "$(/usr/bin/jq -r '.todayLines[1:3] | join(" | ")' "$OUT/missed2.json")" \
  "On now, since 14:00 · MATH101 lecture | 16:00 · PHYS110 lecture"
check "schedule: with two on now, Record means the one that started last" \
  "$(/usr/bin/jq -r '.onNow' "$OUT/missed2.json")" "MATH101 lecture 2026-10-22 14:00"

# One recording is one class: its transcript shows on that class and on no other, whatever the file is called.
M4="$OUT/missed4"; mkdir -p "$M4/meetings/Vocab" "$M4/meetings/Processed/Calculus" "$M4/meetings/Transcripts/Calculus"
print "@match: Calc, MATH101" > "$M4/meetings/Vocab/Calculus.txt"
print "@match: Physics, PHYS110" > "$M4/meetings/Vocab/Physics.txt"
/usr/bin/python3 - "$M4" <<'PY'
import json, sys
from pathlib import Path
root = Path(sys.argv[1])
def slot(day, start, end, course="MATH101", cls="Calculus", kind="lecture"):
    return {"start": f"{day}T{start}:00-04:00", "end": f"{day}T{end}:00-04:00", "course": course, "kind": kind, "room": "", "className": cls}
def pick(name, at, now="2026-10-22T15:20"):
    return {"name": name, "at": f"{at}:00-04:00", "now": f"{now}:00-04:00"}
physics = ("PHYS110", "Physics")
json.dump({"now": "2026-10-22T15:20:00-04:00", "since": "2026-10-19T09:00:00-04:00", "recordNamed": "Calculus", "slots": [
    slot("2026-10-20", "14:00", "15:00"), slot("2026-10-20", "15:00", "16:00", kind="tutorial"),   # only the tutorial was recorded
    slot("2026-10-21", "10:00", "11:00"),                                  # a transcript whose name has no time
    slot("2026-10-21", "12:00", "13:00", *physics),                        # recorded as Meeting, never sorted
    slot("2026-10-21", "14:00", "15:00"),                                  # New recording, for something else
    slot("2026-10-21", "16:00", "17:00", *physics),                        # recorded as Meeting, sorted into Calculus
    slot("2026-10-22", "09:00", "10:00", *physics),
    slot("2026-10-22", "15:00", "16:00"), slot("2026-10-22", "15:30", "16:30", kind="tutorial"),
], "picks": [
    pick("Physics", "2026-10-22T15:10"),                                   # nothing changed since
    pick("Physics", "2026-10-22T14:50"),                                   # Calculus started
    pick("Calculus", "2026-10-22T14:50"),                                  # its own class started
    pick("Physics", "2026-10-22T09:30", "2026-10-22T10:05"),               # its own class ended
    pick("Physics", "2026-10-21T18:00", "2026-10-22T08:00"),               # yesterday
]}, open(root / "case.json", "w"))
home = root / "meetings"
def recording(audio, transcript, side=None, **about):
    (home / "Processed" / f"{audio}.m4a").write_text("audio")
    if side:
        (home / "Processed" / f"{audio}.slot.json").write_text(json.dumps(side))
    name = audio.split("/")[-1]
    (home / "Transcripts" / f"{transcript}.json").write_text(json.dumps({
        "source": f"{name}.m4a", "audio": f"Processed/{audio}.m4a", "started_at": f"{name[:10]}T{name[11:16].replace('.', ':')}:00",
        "turns": [], **about}))
tutorial = {"class": "Calculus", "course": "MATH101", "kind": "tutorial", "scheduled_start": "2026-10-20T15:00:00-04:00"}
recording("Calculus/2026-10-20 14.55 Calculus", "Calculus/2026-10-20 14.55 Calculus – Limits", tutorial, **{"class": "Calculus"})
(home / "Transcripts/Calculus/2026-10-21 Calculus Squeeze theorem.json").write_text(json.dumps({
    "source": "gone.m4a", "class": "Calculus", "course": "MATH101", "meeting": "lecture", "started_at": "2026-10-21T00:00:00",
    "scheduled_start": "2026-10-21T10:00:00-04:00", "turns": []}))
recording("2026-10-21 12.02 Meeting", "2026-10-21 12.02 Meeting – Moment of inertia")
recording("2026-10-21 14.01 Meeting", "2026-10-21 14.01 Meeting – Club budget", {"kind": "none"})
recording("Calculus/2026-10-21 16.01 Meeting", "Calculus/2026-10-21 16.01 Calculus – Chain rule", **{"class": "Calculus"})
PY
MEETINGS_DIR="$M4/meetings" TZ=America/Toronto "$BIN" --selftest-missed "$M4" "$OUT/missed4.json"
check "missed: a class shows its own transcript, also without a time in the name or a class" \
  "$(/usr/bin/jq -r '.transcripts | join(" | ")' "$OUT/missed4.json")" \
  "MATH101 tutorial 2026-10-20 15:00: 2026-10-20 14.55 Calculus – Limits.json | MATH101 lecture 2026-10-21 10:00: 2026-10-21 Calculus Squeeze theorem.json | PHYS110 lecture 2026-10-21 12:00: 2026-10-21 12.02 Meeting – Moment of inertia.json"
check "missed: the tutorial after it, New recording, and a lecture of another class leave a class missed" \
  "$(/usr/bin/jq -r '[.missed[].key] | join(" | ")' "$OUT/missed4.json")" \
  "MATH101 lecture 2026-10-20 14:00 | MATH101 lecture 2026-10-21 14:00 | PHYS110 lecture 2026-10-21 16:00 | PHYS110 lecture 2026-10-22 09:00"
check "schedule: a recording is for the class that is on, not for the one about to start" \
  "$(/usr/bin/jq -r '.recordFor' "$OUT/missed4.json")" "MATH101 lecture 2026-10-22 15:00"
check "schedule: a class picked by hand holds until it ends, another class starts, or the day is over" \
  "$(/usr/bin/jq -r '.picks | map(if . then "y" else "-" end) | join("")' "$OUT/missed4.json")" "y-y--"

# Today and Schedule show the missed class, with Add recording. The window has the real clock, so this is done in a time
# zone where it is morning now: a class of a few hours ago is then on this day, in this week and in this month.
export TZ="$(/usr/bin/python3 -c '
import datetime
ahead = (9 - datetime.datetime.now(datetime.timezone.utc).hour + 12) % 24 - 12
print(f"Etc/GMT{-ahead:+d}" if ahead else "UTC")')"
mkdir -p "$OUT/work-missed" "$OUT/meetings-missed/Vocab" "$OUT/meetings-missed/Inbox" \
  "$OUT/meetings-missed/Transcripts" "$OUT/meetings-missed/Processed"
print "@match: Calc, MATH101" > "$OUT/meetings-missed/Vocab/Calculus.txt"
print '["Calculus"]' > "$OUT/work-missed/class-list.json"
print '[]' > "$OUT/work-missed/classes.json"
# A slot that ended two hours ago.
/usr/bin/python3 - "$OUT/work-missed/past-classes.json" <<'PY'
import json, sys, datetime
start = datetime.datetime.now().astimezone() - datetime.timedelta(hours=3)
end = start + datetime.timedelta(hours=1)
# Swift's JSONEncoder default Date is seconds since 2001-01-01.
epoch = datetime.datetime(2001, 1, 1, tzinfo=datetime.timezone.utc)
def swift(d):
    return (d.astimezone(datetime.timezone.utc) - epoch).total_seconds()
json.dump([{
    "start": swift(start), "end": swift(end), "course": "MATH101", "kind": "lecture",
    "room": "Hall 1130", "className": "Calculus"
}], open(sys.argv[1], "w"))
PY
CACHES_DIR="$C" LAUNCH_AGENTS_DIR="$A" WATCHDOG="$OUT/watchdog.sh" WORK_DIR="$OUT/work-missed" \
  MEETINGS_DIR="$OUT/meetings-missed" MODEL_CONFIG="$OUT/models-choice.json" FLUIDAUDIO_MODELS="$OUT/fluid-models" \
  HUGGINGFACE_HUB_CACHE="$OUT/hf-hub" "$BIN" --selftest-status "$OUT/status-missed" $SET -missedSince 0 -appIconColour teal -appIconLook dark
SM="$(cat "$OUT/status-missed/status.txt" 2>/dev/null)"
check "missed: Schedule shows a month calendar, the class, and Add recording" \
  "$([[ "$SM" == *'Missed'* ]] && [[ "$SM" == *'1 missed'* ]] && [[ "$SM" == *'Calculus'* ]] && [[ "$SM" == *'No recording'* ]] && [[ "$SM" == *'Add recording…'* ]] && [[ "$SM" == *'Previous month'* ]] && [[ "$SM" == *"$(date +'%B %Y')"* ]] && print yes || print no)" \
  "yes"
check "missed: the week on Schedule says so on the class itself" \
  "$(print -r -- "$SM" | grep '^\[class\] ' | sed -E 's/, [A-Z][a-z]+day [0-9:–]+//')" "[class] Calculus, Hall 1130, No recording"
print -n 'audio' > "$OUT/meetings-missed/Inbox/classmate.m4a"
/usr/bin/python3 - "$OUT/meetings-missed/Inbox/classmate.slot.json" "$OUT/work-missed/past-classes.json" <<'PY'
import json, sys, datetime
slots = json.load(open(sys.argv[2]))
epoch = datetime.datetime(2001, 1, 1, tzinfo=datetime.timezone.utc)
start = epoch + datetime.timedelta(seconds=slots[0]["start"])
iso = start.astimezone().isoformat(timespec="seconds")
json.dump({"class": "Calculus", "course": "MATH101", "kind": "lecture", "room": "Hall 1130",
           "scheduled_start": iso}, open(sys.argv[1], "w"))
PY
CACHES_DIR="$C" LAUNCH_AGENTS_DIR="$A" WATCHDOG="$OUT/watchdog.sh" WORK_DIR="$OUT/work-missed" \
  MEETINGS_DIR="$OUT/meetings-missed" MODEL_CONFIG="$OUT/models-choice.json" FLUIDAUDIO_MODELS="$OUT/fluid-models" \
  HUGGINGFACE_HUB_CACHE="$OUT/hf-hub" "$BIN" --selftest-status "$OUT/status-missed-cleared" $SET -missedSince 0 -appIconColour teal -appIconLook dark
SC="$(cat "$OUT/status-missed-cleared/status.txt" 2>/dev/null)"
check "missed: a matching Inbox recording clears the gap" \
  "$([[ "$SC" == *'No recording'* ]] && print yes || print no)" "no"
check "missed: the class then counts as recorded" \
  "$(print -r -- "$SC" | grep '^\[class\] ' | grep -c 'Recorded, not transcribed yet')" "1"
# Its transcript, under a name with no time in it.
rm -f "$OUT/meetings-missed/Inbox"/classmate.*
mkdir -p "$OUT/meetings-missed/Transcripts/Calculus"
/usr/bin/python3 - "$OUT/meetings-missed/Transcripts/Calculus" "$OUT/work-missed/past-classes.json" <<'PY'
import json, sys, datetime
from pathlib import Path
slots = json.load(open(sys.argv[2]))
epoch = datetime.datetime(2001, 1, 1, tzinfo=datetime.timezone.utc)
start = (epoch + datetime.timedelta(seconds=slots[0]["start"])).astimezone()
(Path(sys.argv[1]) / f"{start:%Y-%m-%d} Calculus Squeeze theorem.json").write_text(json.dumps({
    "engine": "qwen3-asr", "class": "Calculus", "course": "MATH101", "meeting": "lecture", "source": "gone.m4a", "duration": 60,
    "started_at": f"{start:%Y-%m-%d}T00:00:00", "scheduled_start": start.isoformat(timespec="seconds"), "turns": []}))
PY
CACHES_DIR="$C" LAUNCH_AGENTS_DIR="$A" WATCHDOG="$OUT/watchdog.sh" WORK_DIR="$OUT/work-missed" \
  MEETINGS_DIR="$OUT/meetings-missed" MODEL_CONFIG="$OUT/models-choice.json" FLUIDAUDIO_MODELS="$OUT/fluid-models" \
  HUGGINGFACE_HUB_CACHE="$OUT/hf-hub" "$BIN" --selftest-status "$OUT/status-missed-read" $SET -missedSince 0 -appIconColour teal -appIconLook dark
check "missed: once its transcript is there the class opens it, also when the file name has no time" \
  "$(grep '^\[class\] ' "$OUT/status-missed-read/status.txt" 2>/dev/null | sed -E 's/, [A-Z][a-z]+day [0-9:–]+//')" "[class] Calculus, Hall 1130, Recorded"
export TZ=America/Toronto

# The matched class slot, written beside the recording and copied into the transcript JSON.
mkdir -p "$OUT/slot"
LECTERN_FILE_MIC="$OUT/tone.wav" "$BIN" --selftest-slot "$OUT/slot"
check "slot: the sidecar beside the recording holds the matched meeting" \
  "$(cat "$OUT/slot/Calculus-status.txt" 2>/dev/null | grep -F FAILED >/dev/null && print failed || print ok)" "ok"
SLOT="$(find "$OUT/slot" -name '*.slot.json' | head -1)"
check "slot: course, lecture, room, class, and a scheduled start" \
  "$(/usr/bin/jq -r '[.course, .kind, .room, .class, (.scheduled_start | test("^[0-9]{4}-[0-9]{2}-[0-9]{2}T"))] | join(",")' "$SLOT" 2>/dev/null)" \
  "MATH101,lecture,Hall 1130,Calculus,true"
fi  # part marks

if part launches; then
# A new Mac's first launches, with the code a launch runs and the buttons a person has: both questions, a timetable, a
# recording and the launch after it, then the same after Not now, and with a recording before any answer. Each new Mac gets
# a home folder, the second without iCloud Drive at first, and starts without settings: the app tested here is a copy, so
# those are its own.
FIRST="$OUT/first"
[[ -e "$OUT/watchdog.sh" ]] || print -l '#!/bin/zsh -f' 'print "All good."' > "$OUT/watchdog.sh"
OWN="$(gotp CFBundleIdentifier "${BIN:h:h}/Info.plist")"
mkdir -p "$FIRST"/{a,c,d,e,f,g,h,i,j,k,l,m}"/Library/Mobile Documents/com~apple~CloudDocs"
forget() { [[ "$OWN" == com.lectern.(selftest|testbed).* ]] && /usr/bin/defaults delete "$OWN" >/dev/null 2>&1 }
launch() {
  local h="$FIRST/$1"
  mkdir -p "$h/agents" "$h/Library/Logs" "$h/Library/Caches"
  env -u MEETINGS_DIR CFFIXED_USER_HOME="$h" LAUNCH_AGENTS_DIR="$h/agents" NAMING_CONFIG="$h/naming.json" WATCHDOG="$OUT/watchdog.sh" \
    "$BIN" --selftest-first-launch "$h" "$2" 2>/dev/null
  report "$h/$2.txt"
}
forget
check "first launch: the folder, the model, a timetable and a recording, then Lectern opens" "$(launch a finish)" "done"
check "first launch: the next one asks nothing, and Set up… and the replay change only what was changed" "$(launch a again)" "done"
forget
check "first launch: Not now leaves a Lectern that records" "$(launch b not-now)" "done"
mkdir -p "$FIRST/b/Library/Mobile Documents/com~apple~CloudDocs"
check "first launch: after that the menu offers the questions, and another folder takes the recording along" "$(launch b later)" "done"
forget
check "first launch: a recording from before the first answer goes where the answer says" "$(launch c early)" "done"
forget
check "first launch: Lectern can quit before that answer" "$(launch d quits)" "done"
check "first launch: the next launch asks again, and those recordings still go along" "$(launch d returns)" "done"
forget
check "first launch: so do the recordings of version 0.0.18, which never asked" "$(launch e older)" "done"
forget
check "first launch: what another Mac has waiting in iCloud Drive stays there, whichever folder is chosen" "$(launch f shared)" "done"
forget
check "first launch: also after Not now, and when setup is finished later" "$(launch g shared-later)" "done"
forget
check "first launch: after an update, what waits on this Mac goes along" "$(launch h updated-local)" "done"
forget
check "first launch: after an update, what waits in iCloud Drive stays, and that is said" "$(launch i updated-cloud)" "done"
forget
check "first launch: what version 0.0.18 recorded still goes along after Not now" "$(launch j older-not-now)" "done"
forget
check "first launch: this Mac's recordings follow every change of the folder" "$(launch k changes)" "done"
forget
check "first launch: beside another Mac's recordings, only this Mac's go along" "$(launch l shared-own)" "done"
forget
check "first launch: also one from before the first answer" "$(launch m shared-first)" "done"
# An Intel Mac reads its saved answers in another way, and the launch after setup is the first with any.
forget
mkdir -p "$FIRST/n/Library/Mobile Documents/com~apple~CloudDocs"
check "first launch: an Intel Mac's first one" "$(LECTERN_INTEL=1 launch n finish)" "done"
check "first launch: and the one after setup" "$(LECTERN_INTEL=1 launch n again)" "done"
forget
fi  # part launches

if part intel; then
# An Intel Mac, played by LECTERN_INTEL=1: one transcript, at night. Its agents and choices are the temp copies.
I="$OUT/intel"
mkdir -p "$I/agents" "$I/caches"
intel() {
  LECTERN_INTEL="$1" SETUP_FILE="$I/setup.json" LAUNCH_AGENTS_DIR="$I/agents" MODEL_CONFIG="$I/models.json" WORK_DIR="$I/work" CACHES_DIR="$I/caches" \
    CLOUD_CLIENTS="$I/cloud-clients.json" "$BIN" --selftest-intel "$2"
}
rest() { [[ -s "$1" ]] || { print "nothing written"; return }; grep -v '^ok' "$1" || print OK }
intel 1 "$I/on"
check "intel: the night, the jobs, Set up… and the walkthrough" "$(rest "$I/on/intel.txt")" "OK"
check "intel: Settings → General" "$(rest "$I/on/more-intel.txt")" "OK"
check "intel: a picture of each page" "$([[ -s "$I/on/intel-models.png" && -s "$I/on/intel-tour.png" ]] && print yes || print no)" "yes"
intel 0 "$I/off"
check "intel: the same rules on Apple Silicon" "$(rest "$I/off/intel.txt")" "OK"
[[ -n "${SELFTEST_KEEP:-}" ]] && cp -R "$I/on" "$SELFTEST_KEEP"
fi  # part intel

(( fail )) && { print "selftest: FAILED"; exit 1 }
print "selftest: OK"
