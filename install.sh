#!/bin/zsh
# Lectern installer. The base install is the minimum that transcribes anything you put in
# iCloud Drive/Meetings/Inbox: the FluidAudio CLI, the Meetings folders and one launchd agent
# for the fast pass. Everything else is a part you choose:
#
#   accurate   overnight accurate pass on this Mac (Qwen3-ASR, ~2.5 GB download)
#   gpu        the accurate pass on your own NVIDIA GPU machine over SSH instead (asks for the login)
#   watchdog   a notification when recordings get stuck or an agent stops
#   recorder   the menu bar Record button + record reminder (MeetingRecorder.app)
#   importer   imports iPhone/iPad Voice Memos automatically (needs Full Disk Access)
#   sorting    sort unsorted recordings with Claude Haiku (sends ~1,000 words of transcript)
#   notes      study notes with Claude after the accurate pass (sends the transcript text)
#
#   ./install.sh                         ask about each part (Enter keeps what you have now)
#   ./install.sh --minimal               the base install only, no questions (parts already
#                                        installed are kept; --remove takes them out)
#   ./install.sh --with watchdog,recorder   the base install plus these parts, no questions
#   ./install.sh --remove watchdog       take parts out again (your recordings are not touched)
#   ./install.sh --status                what is installed
#   --rebuild    rebuild the recorder/importer apps even if installed (macOS then asks
#                for the microphone / Full Disk Access again)
#   --upgrade    upgrade the Python packages of the accurate pass
#
# Settings go in as environment variables (see docs/GUIDE.md "Settings"), e.g.
#   DIARIZER=nemotron ./install.sh --minimal
# Re-running keeps every setting and part you have unless you change it.
set -euo pipefail

HERE="${0:A:h}"
U="${USER:-$(id -un)}"
LABEL="com.$U.meeting-transcriber"
AGENTS_DIR="$HOME/Library/LaunchAgents"
PLIST="$AGENTS_DIR/$LABEL.plist"
NPLIST="$AGENTS_DIR/$LABEL.nightly.plist"
MEETINGS_DIR="${MEETINGS_DIR:-$HOME/Library/Mobile Documents/com~apple~CloudDocs/Meetings}"
LOG="$HOME/Library/Logs/meeting-transcriber.log"
ALL_PARTS=(accurate gpu watchdog recorder importer sorting notes)

bold() { print -P "%B$1%b" }
say() { print -r -- "$1" }
die() { print -u2 -r -- "install.sh: $1"; exit 1 }

# ------------------------------------------------------------ arguments
mode=ask; with=(); remove=(); rebuild=0; upgrade=0
while (( $# )); do
  case $1 in
    --minimal) mode=minimal ;;
    --with) mode=with; with+=(${(s:,:)2}); shift ;;
    --with=*) mode=with; with+=(${(s:,:)${1#--with=}}) ;;
    --remove) remove+=(${(s:,:)2}); shift ;;
    --remove=*) remove+=(${(s:,:)${1#--remove=}}) ;;
    --rebuild) rebuild=1 ;;
    --upgrade) upgrade=1 ;;
    --status) mode=status ;;
    -h|--help) sed -n '2,26p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) die "unknown option $1 (see ./install.sh --help)" ;;
  esac
  shift
done
for p in $with $remove; do (( ${ALL_PARTS[(Ie)$p]} )) || die "unknown part '$p' (parts: ${(j:, :)ALL_PARTS})"; done

# ------------------------------------------------------------ what is installed now
env_of() { /usr/bin/plutil -extract "EnvironmentVariables.$2" raw "$1" 2>/dev/null || true }
installed() {
  case $1 in
    accurate) [[ -f $NPLIST && -z "$(env_of $NPLIST ACCURATE_HOST)" ]] ;;
    gpu)      [[ -f $NPLIST && -n "$(env_of $NPLIST ACCURATE_HOST)" ]] ;;
    watchdog) [[ -f $AGENTS_DIR/$LABEL.watchdog.plist ]] ;;
    recorder) [[ -d $HOME/Applications/MeetingRecorder.app ]] ;;
    importer) [[ -d $HOME/Applications/VoiceMemoImporter.app ]] ;;
    # Agents installed before these were settings ran with Claude on (the old defaults).
    sorting)  [[ -f $PLIST ]] && [[ "$(env_of $PLIST CLASSIFIER)" != rules ]] ;;
    notes)    [[ -f $PLIST ]] && [[ "$(env_of $PLIST NOTES)" != 0 ]] ;;
  esac
}
describe() {
  case $1 in
    accurate) say "Accurate pass on this Mac: re-transcribes each draft with Qwen3-ASR 1.7B overnight while
  plugged in (01:00-07:00). Better words, about 5-6 min per lecture. Downloads ~2.5 GB." ;;
    gpu)      say "Accurate pass on your own Linux machine with an NVIDIA GPU, over SSH, whenever a draft
  waits (~100 s per lecture on an RTX 3090). The audio goes to that machine. Setup: docs/GUIDE.md." ;;
    watchdog) say "Watchdog: a notification when a recording is stuck, an agent stops, or drafts wait
  too long. Plain zsh, checks every 30 min." ;;
    recorder) say "Menu bar recorder: a mic icon in the menu bar with Record, a status window, and a
  reminder to record when a class on your calendar starts. Asks for mic and calendar access." ;;
    importer) say "Voice Memos importer: memos recorded on your iPhone/iPad are copied into the Inbox
  within 5 minutes. You grant it Full Disk Access once, by hand." ;;
    sorting)  say "Claude sorting: when neither the file name nor your timetable says the class, ~1,000
  words of the transcript go to Claude Haiku (Claude Code CLI) to pick one. Off = local rules only." ;;
    notes)    say "Claude notes: after the accurate pass, the transcript text goes to Claude to write study
  notes (summary, key terms, formulas, deadlines, Anki cards)." ;;
  esac
}

if [[ $mode == status ]]; then
  bold "Lectern on this Mac"
  printf "  %-9s %s\n" base "$([[ -f $PLIST ]] && print installed || print 'not installed')"
  for p in $ALL_PARTS; do printf "  %-9s %s\n" $p "$(installed $p && print on || print off)"; done
  exit 0
fi

# ------------------------------------------------------------ requirements
[[ "$(uname -m)" == arm64 ]] || die "Lectern needs a Mac with Apple Silicon (M1 or later)."
command -v swift >/dev/null || die "Swift is missing: run  xcode-select --install  and try again."
command -v ffmpeg >/dev/null || [[ -x /opt/homebrew/bin/ffmpeg ]] || die "ffmpeg is missing: brew install ffmpeg"
# The agents run Homebrew's version-pinned Python, never the `python3` on PATH: a brew upgrade
# once left /opt/homebrew/bin/python3 unlinked and launchd could not start the agent for a week.
PYTHON=""
for v in 3.14 3.13 3.12; do
  candidate="/opt/homebrew/opt/python@$v/bin/python$v"
  [[ -x "$candidate" ]] && { PYTHON="$candidate"; break }
done
[[ -n $PYTHON ]] || die "Homebrew Python 3.12 or newer is missing: brew install python@3.12"

# ------------------------------------------------------------ choose the parts
typeset -A want
for p in $ALL_PARTS; do installed $p && want[$p]=1 || want[$p]=0; done
have_claude=0
[[ -x "${CLAUDE_BIN:-$HOME/.local/bin/claude}" ]] || command -v claude >/dev/null && have_claude=1

case $mode in
  minimal) ;;  # keep what is there, add nothing
  with) for p in $with; do want[$p]=1; [[ $p == accurate ]] && want[gpu]=0; [[ $p == gpu ]] && want[accurate]=0; done ;;
  ask)
    if [[ ! -t 0 ]]; then
      say "No terminal to ask in: installing the base and keeping the parts you have. Use --with to add parts."
    else
      bold "Lectern: choose what to install"
      say "The base (fast transcription of anything in iCloud Drive/Meetings/Inbox) is always installed."
      say "For each part: y = yes, n = no, Enter = keep what you have now [shown in capitals]."
      for p in $ALL_PARTS; do
        [[ $p == gpu && ${want[accurate]} == 1 ]] && continue      # one accurate pass or the other
        [[ $p == (sorting|notes) && $have_claude == 0 ]] && { want[$p]=0; continue }
        [[ $p == notes && ${want[accurate]} == 0 && ${want[gpu]} == 0 ]] && { want[$p]=0; continue }
        print
        describe $p
        hint=$([[ ${want[$p]} == 1 ]] && print "Y/n" || print "y/N")
        read "answer?  Install $p? [$hint] "
        case ${answer:l} in y|yes) want[$p]=1 ;; n|no) want[$p]=0 ;; esac
        [[ $p == accurate && ${want[accurate]} == 1 ]] && want[gpu]=0
      done
      (( have_claude )) || { print; say "(The Claude sorting and notes parts need the Claude Code CLI; skipped.)" }
    fi ;;
esac
for p in $remove; do want[$p]=0; done
[[ ${want[accurate]} == 1 && ${want[gpu]} == 1 ]] && die "choose accurate (this Mac) or gpu (another machine), not both"

ACCURATE_HOST="${ACCURATE_HOST:-$(env_of $NPLIST ACCURATE_HOST)}"
if (( ${want[gpu]} )) && [[ -z $ACCURATE_HOST ]]; then
  [[ -t 0 ]] || die "the gpu part needs ACCURATE_HOST=user@host"
  read "ACCURATE_HOST?  SSH login of the GPU machine (user@host): "
  [[ -n $ACCURATE_HOST ]] || die "no GPU host given"
fi
(( ${want[gpu]} )) || ACCURATE_HOST=""
CLASSIFIER=$( (( ${want[sorting]} )) && print haiku || print rules )
NOTES=$( (( ${want[notes]} )) && print 1 || print 0 )
DIARIZER="${DIARIZER:-$(env_of $PLIST DIARIZER)}"; DIARIZER="${DIARIZER:-pyannote}"
ASR_MODEL="${ASR_MODEL:-$(env_of $PLIST ASR_MODEL)}"; ASR_MODEL="${ASR_MODEL:-v2}"
NIGHT_START="${NIGHT_START:-$(env_of $NPLIST NIGHT_START)}"; NIGHT_START="${NIGHT_START:-1}"
NIGHT_END="${NIGHT_END:-$(env_of $NPLIST NIGHT_END)}"; NIGHT_END="${NIGHT_END:-7}"
# The other settings (docs/GUIDE.md "Settings") go into the agents only when given, or when the
# agent already had them; otherwise the transcriber's defaults apply.
OPTIONAL=(SETTLE_SECONDS ONLY_ON_AC VOCAB_MIN_SIM CLASSIFIER_MIN_CONFIDENCE CLASSIFIER_TIMEOUT
          CLASSIFIER_MODEL CLAUDE_BIN CLASSIFY_MARGIN CLASSIFY_MIN_SCORE CLASSIFY_BREADTH
          TIMETABLE_WINDOW TIMETABLE_MIN ACCURATE_MODEL ACCURATE_REMOTE_DIR ACCURATE_WAIT_MINUTES
          SLIDE_TERMS NOTES_MODEL NOTES_PER_RUN)
extra_keys() {  # extra_keys OLD_PLIST: <key>/<string> lines for the optional settings
  local k v
  for k in $OPTIONAL; do
    v="${(P)k:-$(env_of $1 $k)}"
    [[ -n $v ]] && print -r -- "    <key>$k</key><string>$v</string>"
  done
  return 0
}
FAST_EXTRA="$(extra_keys $PLIST)"
NIGHT_EXTRA="$(extra_keys $NPLIST)"

# ------------------------------------------------------------ base install
print; bold "Base install"
if [[ ! -d "$HERE/vendor/FluidAudio" ]]; then
  git clone --depth 1 https://github.com/FluidInference/FluidAudio "$HERE/vendor/FluidAudio"
fi
if [[ ! -x "$HERE/vendor/FluidAudio/.build/release/fluidaudiocli" ]]; then
  say "Building the FluidAudio CLI (a few minutes the first time)…"
  (cd "$HERE/vendor/FluidAudio" && swift build -c release --product fluidaudiocli)
fi
mkdir -p "$MEETINGS_DIR"/{Inbox,Transcripts,Processed,Vocab} "$AGENTS_DIR" "${LOG:h}"
# Seed per-class vocab files from vocab/, if any (never overwrites your edits). Examples to copy
# are in examples/vocab/.
for f in "$HERE"/vocab/*.txt(N); do
  [[ -e "$MEETINGS_DIR/Vocab/${f:t}" ]] || cp "$f" "$MEETINGS_DIR/Vocab/"
done
chmod +x "$HERE/transcribe_meetings.py" "$HERE/record-meeting" "$HERE/watchdog.sh"

reload() {  # reload LABEL PLIST
  launchctl bootout "gui/$(id -u)/$1" 2>/dev/null || true
  launchctl bootstrap "gui/$(id -u)" "$2"
}
unload() {  # unload LABEL: stop and delete the agent
  launchctl bootout "gui/$(id -u)/$1" 2>/dev/null || true
  rm -f "$AGENTS_DIR/$1.plist"
}

cat > "$PLIST" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key><string>$LABEL</string>
  <key>ProgramArguments</key>
  <array>
    <string>$PYTHON</string>
    <string>$HERE/transcribe_meetings.py</string>
  </array>
  <key>EnvironmentVariables</key>
  <dict>
    <key>PATH</key><string>/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin</string>
    <key>MEETINGS_DIR</key><string>$MEETINGS_DIR</string>
    <key>DIARIZER</key><string>$DIARIZER</string>
    <key>ASR_MODEL</key><string>$ASR_MODEL</string>
    <key>CLASSIFIER</key><string>$CLASSIFIER</string>
    <key>NOTES</key><string>$NOTES</string>
$FAST_EXTRA
  </dict>
  <!-- Run when something lands in the Inbox, at login/wake, and every 10 min as a fallback. -->
  <key>WatchPaths</key><array><string>$MEETINGS_DIR/Inbox</string></array>
  <key>StartInterval</key><integer>600</integer>
  <key>RunAtLoad</key><true/>
  <key>Nice</key><integer>5</integer>
  <key>StandardOutPath</key><string>$LOG</string>
  <key>StandardErrorPath</key><string>$LOG</string>
</dict>
</plist>
EOF
reload "$LABEL" "$PLIST"
say "  fast pass: $LABEL"

# ------------------------------------------------------------ parts
print; bold "Parts"
part() { printf "  %-9s %s\n" "$1" "$2" }

# Accurate pass (this Mac or a GPU host): one nightly agent. It checks every 30 min; on this Mac it
# works only between NIGHT_START and NIGHT_END on AC power, with a GPU host whenever a draft waits.
if (( ${want[accurate]} || ${want[gpu]} )); then
  if (( ${want[accurate]} )); then
    # mlx-audio venv for Qwen3-ASR. Python 3.12: ML wheels lag newer Pythons.
    [[ -x "$HERE/vendor/venv/bin/python" ]] || "$(command -v python3.12 || print $PYTHON)" -m venv "$HERE/vendor/venv"
    if (( upgrade )) || ! "$HERE/vendor/venv/bin/python" -c "import mlx_audio, soundfile, sentencepiece" 2>/dev/null; then
      say "  Installing the accurate pass's Python packages…"
      "$HERE/vendor/venv/bin/pip" install -q -U mlx-audio soundfile sentencepiece
    fi
  fi
  cat > "$NPLIST" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key><string>$LABEL.nightly</string>
  <key>ProgramArguments</key>
  <array>
    <string>$PYTHON</string>
    <string>$HERE/transcribe_meetings.py</string>
    <string>--nightly</string>
  </array>
  <key>EnvironmentVariables</key>
  <dict>
    <key>PATH</key><string>/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin</string>
    <key>MEETINGS_DIR</key><string>$MEETINGS_DIR</string>
    <key>DIARIZER</key><string>$DIARIZER</string>
    <key>NIGHT_START</key><string>$NIGHT_START</string>
    <key>NIGHT_END</key><string>$NIGHT_END</string>
    <key>ACCURATE_HOST</key><string>$ACCURATE_HOST</string>
    <key>CLASSIFIER</key><string>$CLASSIFIER</string>
    <key>NOTES</key><string>$NOTES</string>
$NIGHT_EXTRA
  </dict>
  <key>StartInterval</key><integer>1800</integer>
  <key>Nice</key><integer>10</integer>
  <key>StandardOutPath</key><string>$LOG</string>
  <key>StandardErrorPath</key><string>$LOG</string>
</dict>
</plist>
EOF
  reload "$LABEL.nightly" "$NPLIST"
  if (( ${want[gpu]} )); then part gpu "on: accurate pass on $ACCURATE_HOST"
  else part accurate "on: overnight on this Mac, $(printf %02d:00 $NIGHT_START)-$(printf %02d:00 $NIGHT_END) on power"; fi
else
  unload "$LABEL.nightly"
  part accurate "off: the fast drafts are the transcripts"
fi

if (( ${want[watchdog]} )); then
  if "$HERE/watchdog.sh" --install >/dev/null; then part watchdog on; else part watchdog "NOT installed: watchdog.sh --install failed"; fi
else
  unload "$LABEL.watchdog"; part watchdog off
fi

if (( ${want[recorder]} )); then
  if installed recorder && (( ! rebuild )); then
    part recorder "on (kept; --rebuild to rebuild it)"
  else
    if "$HERE/app/build.sh" --login >/dev/null; then
      part recorder "on: the mic icon in the menu bar (~/Applications/MeetingRecorder.app)"
    else
      part recorder "NOT installed: app/build.sh failed (message above)"
    fi
  fi
elif ls "$HOME/Library/Application Support/MeetingRecorder" 2>/dev/null | grep -q '^meeting-.*\.m4a$'; then
  part recorder "kept: a recording is in progress or unsaved in ~/Library/Application Support/MeetingRecorder"
elif installed recorder || [[ -f $AGENTS_DIR/com.$U.meeting-recorder.plist ]]; then
  osascript -e 'quit app "MeetingRecorder"' 2>/dev/null || true
  unload "com.$U.meeting-recorder"
  rm -rf "$HOME/Applications/MeetingRecorder.app"
  part recorder "off (removed; unsaved recordings in ~/Library/Application Support/MeetingRecorder stay)"
else
  part recorder off
fi

if (( ${want[importer]} )); then
  if installed importer && (( ! rebuild )); then
    part importer "on (kept; a rebuild would need Full Disk Access granted again)"
  else
    if "$HERE/importer/build.sh" >/dev/null; then part importer "on: now grant Full Disk Access (System Settings > Privacy & Security > Full Disk Access > + > ~/Applications/VoiceMemoImporter.app)"
    else part importer "NOT installed: importer/build.sh failed (message above)"; fi
  fi
elif installed importer; then
  unload "com.$U.voicememo-import"; unload "com.$U.voicememo-sync"
  rm -rf "$HOME/Applications/VoiceMemoImporter.app"
  part importer "off (removed)"
else
  part importer off
fi

part sorting "$( (( ${want[sorting]} )) && print 'on: Claude Haiku for unsorted recordings' || print 'off: timetable and word lists only')"
part notes "$( (( ${want[notes]} )) && print 'on: study notes with Claude' || print off)"

# ------------------------------------------------------------ next steps
print; bold "Next"
say "  Drop a recording into: $MEETINGS_DIR/Inbox"
say "  Transcripts appear in: $MEETINGS_DIR/Transcripts"
say "  Add your classes: copy a file from examples/vocab/ into $MEETINGS_DIR/Vocab/"
say "  Log: $LOG"
(( ${want[accurate]} )) && say "  To have the Mac wake for the accurate pass: sudo pmset repeat wakeorpoweron MTWRFSU 01:30:00"
say "  Add or remove parts any time: ./install.sh (asks), --with <part>, --remove <part>, --status"
if (( ${want[sorting]} || ${want[notes]} )); then
  say "  Note: some courses forbid uploading course material to AI services. Check before using sorting/notes."
fi
