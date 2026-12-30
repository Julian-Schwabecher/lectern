#!/bin/zsh -f
# Watchdog for the transcriber: a notification when recordings get stuck. Every 30 min it checks
#   - the pipeline's launchd agents: not loaded, or the last run failed
#     (exit 78 = launchd could not start the program at all),
#   - that the fast pass still finishes runs (it rewrites a status file each time),
#   - what the transcriber says stops it: macOS keeps it out of the folder, or its model is missing,
#   - that opening the recordings folder does not take longer than OPEN_SECONDS (30): macOS may be asking about it,
#   - that a pass that is running still gets somewhere (it rewrites a job file at each step),
#   - recordings that sat in Meetings/Inbox for over STUCK_MINUTES (default 120).
#     A status line "overnight" means they are only transcribed at night, so each one gets a day more.
#     "night FROM TO DONE" is a Mac with an Intel processor. Its night can be too short for all of them, so they are
#     late only when none was done in that time either (DONE is when the last one was),
#   - lectures (2 min or longer) still a fast draft after DRAFT_DAYS (default 3) days.
#     A status line "accurate off" means that pass was turned off, so a draft is not late.
#     "accurate on NAME" is the cloud client it runs on, which needs no night and no power.
#     "accurate waits" means its model is not on this Mac yet, which counts unless a GPU machine has it.
# A problem must turn up on two checks in a row before it notifies (the first check after a wake
# can run before the transcriber has caught up), then again at most every REPEAT_HOURS (6; 24
# for drafts). Plain zsh and system tools only, so it keeps working when Homebrew's Python
# breaks: on 2026-10-13 a brew upgrade stopped both transcriber agents for 8 days without a word.
# macOS doesn't let zsh under launchd into iCloud Drive, so the Inbox and the drafts are read
# from the status file the transcriber writes (~/Library/Caches/meeting-transcriber.status).
#
#   watchdog.sh             one check (what launchd runs)
#   watchdog.sh --dry-run   print what is wrong right now; no notification, no state kept
#   watchdog.sh --install   write and (re)load the launchd agent com.$USER.meeting-transcriber.watchdog
zmodload zsh/datetime
zmodload -F zsh/stat b:zstat

HERE="${0:A:h}"
U="${USER:-$(id -un)}"
LABEL="com.$U.meeting-transcriber.watchdog"
LOG="$HOME/Library/Logs/meeting-transcriber.log"
STATUS="${WATCHDOG_STATUS:-$HOME/Library/Caches/meeting-transcriber.status}"
STATE="$HOME/Library/Caches/meeting-transcriber-watchdog.state"
# Advanced settings… in the app writes the thresholds into the installed agent. --install keeps those, and --dry-run,
# which Today shows, judges by them. One in the environment goes first.
if [[ $1 == (--install|--dry-run) && -f "$HOME/Library/LaunchAgents/$LABEL.plist" ]]; then
  for k in STUCK_MINUTES STALE_MINUTES DRAFT_DAYS REPEAT_HOURS; do
    [[ -n "${(P)k:-}" ]] && continue
    v="$(/usr/bin/plutil -extract "EnvironmentVariables.$k" raw "$HOME/Library/LaunchAgents/$LABEL.plist" 2>/dev/null || true)"
    [[ $v == <->(|.<->) ]] && typeset -g "$k=$v"
  done
fi
STUCK_MINUTES="${STUCK_MINUTES:-120}"
STALE_MINUTES="${STALE_MINUTES:-60}"
DRAFT_DAYS="${DRAFT_DAYS:-3}"
REPEAT_HOURS="${REPEAT_HOURS:-6}"
HUNG_HOURS=6
OPEN_SECONDS=30
# What to do about macOS. The names it shows are in these two sentences only.
ASKS="macOS may be asking whether python3 (it may be shown as python3.12) may open %s. Look for that question, also behind other windows, and click Allow. If there is none, the folder is slow to open."
UNLOADED="If Lectern's background items (they may be shown as python3) are off in System Settings → General → Login Items & Extensions, turn them on. Then quit Lectern and open it again."
FAST=com.$U.meeting-transcriber
AGENTS=($FAST $FAST.nightly com.$U.voicememo-import com.$U.voicememo-sync)

log() { print -r -- "$(strftime '%Y-%m-%d %H:%M:%S' $EPOCHSECONDS) watchdog: $1" }
when() { strftime '%b %d %H:%M' $1 }

if [[ $1 == --install ]]; then
  plist="$HOME/Library/LaunchAgents/$LABEL.plist"
  mkdir -p "${plist:h}"
  cat > "$plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key><string>$LABEL</string>
  <key>ProgramArguments</key>
  <array>
    <string>/bin/zsh</string>
    <string>-f</string>
    <string>$HERE/watchdog.sh</string>
  </array>
  <key>EnvironmentVariables</key>
  <dict>
    <!-- No Homebrew on purpose: the watchdog has to outlive a broken brew. -->
    <key>PATH</key><string>/usr/bin:/bin:/usr/sbin:/sbin</string>
    <key>STUCK_MINUTES</key><string>$STUCK_MINUTES</string>
    <key>STALE_MINUTES</key><string>$STALE_MINUTES</string>
    <key>DRAFT_DAYS</key><string>$DRAFT_DAYS</string>
    <key>REPEAT_HOURS</key><string>$REPEAT_HOURS</string>
  </dict>
  <key>StartInterval</key><integer>1800</integer>
  <key>RunAtLoad</key><true/>
  <key>StandardOutPath</key><string>$LOG</string>
  <key>StandardErrorPath</key><string>$LOG</string>
</dict>
</plist>
EOF
  launchctl bootout "gui/$(id -u)/$LABEL" 2>/dev/null
  launchctl bootstrap "gui/$(id -u)" "$plist" || exit 1
  print "Installed $LABEL (checks every 30 min, writes to $LOG)"
  exit 0
fi

typeset -A found  # problem key -> sentence for the notification

# 1. The launchd agents: loaded, and their last run exited 0.
listing=$(launchctl list)
fast_pid= night_pid= told=
for a in $AGENTS; do
  [[ -e $HOME/Library/LaunchAgents/$a.plist ]] || continue  # e.g. no phone importer installed
  line=$(print -r -- $listing | awk -F'\t' -v l=$a '$3 == l')
  row=(${(ps:\t:)line})  # PID, status, label
  [[ $a == $FAST ]] && fast_pid=${row[1]:#-}
  [[ $a == $FAST.nightly ]] && night_pid=${row[1]:#-}
  name=${a#com.$U.}
  case ${row[2]} in
    0) ;;
    '')
      found[agent:$a]="$name is not loaded."
      # Lectern loads these two, not the importers. Once is enough when both are missing.
      [[ $a == $FAST* && -z $told ]] && found[agent:$a]+=" $UNLOADED" told=1 ;;
    78) found[agent:$a]="$name cannot start (exit 78)." ;;
    77) found[agent:$a]="$name was refused access (exit 77; Full Disk Access?)." ;;
    -*) found[agent:$a]="$name was killed (signal ${row[2]#-})." ;;
    *) found[agent:$a]="$name failed (exit ${row[2]})." ;;
  esac
done

# 2. The fast pass rewrites the status file after every run (every 10 min while awake). Judge
#    that only once the Mac has been awake longer than STALE_MINUTES: during sleep it wakes for
#    seconds at a time, too short for the transcriber to get its turn.
written=0 installed=0
[[ -e $STATUS ]] && { zstat -A s +mtime -- $STATUS; written=$s }
[[ -e $HOME/Library/LaunchAgents/$FAST.plist ]] && { zstat -A s +mtime -- $HOME/Library/LaunchAgents/$FAST.plist; installed=$s }
woke=$(sysctl -n kern.waketime 2>/dev/null); woke=${${woke#*sec = }%%,*}  # "{ sec = 1792602528, usec = …"
if (( ! woke )); then woke=$(sysctl -n kern.boottime); woke=${${woke#*sec = }%%,*}; fi
limit=$(( STALE_MINUTES * 60 ))
if [[ -z $fast_pid ]] && (( EPOCHSECONDS - woke > limit && EPOCHSECONDS - written > limit )); then
  if (( written )); then
    found[stale]="The transcriber hasn't finished a run since $(when $written)."
  elif (( installed && EPOCHSECONDS - installed > limit )); then   # on a new Mac its first run is still to come
    found[stale]="The transcriber has never written ${STATUS/#$HOME/~}."
  fi
fi

# A pass at work is not late: a week of recordings takes hours. But each of its steps is written down, and one that
# stands still for HUNG_HOURS won't end. launchd starts no other run of that pass meanwhile. The hours are
# counted in checks, two an hour while the Mac is awake: on the clock a night with the lid shut would count too.
newest() { local t=0 f; for f; do [[ -e $f ]] && zstat -A s +mtime -- $f && (( s > t )) && t=$s; done; print $t }
CACHES=${STATUS:h}/meeting-transcriber
typeset -A at still  # pass -> when it last got somewhere, and how many checks have found it there
if [[ -r $STATE ]]; then
  while IFS=$'\t' read -r k f l; do [[ $k == at:* ]] && at[${k#at:}]=$f still[${k#at:}]=$l; done < $STATE
fi
hung() {  # pass, when it last got somewhere, and the process of a fast pass: a new one has not had its hours yet
  [[ ${at[$1]} == $2/$3 ]] || at[$1]=$2/$3 still[$1]=0
  (( EPOCHSECONDS - woke > 1500 )) && (( still[$1] += 1 ))
  (( still[$1] > HUNG_HOURS * 2 ))
}
# Run now starts the accurate pass from the app, and launchd knows nothing of it. Its lock tells.
night_runs() {
  [[ -n $night_pid ]] && return 0
  [[ -e $CACHES-nightly.lock ]] || return 1
  lockf -s -k -t 0 $CACHES-nightly.lock true
  (( $? == 75 ))
}
# A pass opens the recordings folder first, and says so in a file that it keeps locked until the folder is open. While
# macOS asks somebody whether it may, it stands still there. That run is not stuck: it goes on after the answer. The file
# of a run that was killed has no lock.
opens() {
  [[ -e $1 ]] || return 1
  lockf -s -k -n -t 0 $1 true 2>/dev/null
  (( $? == 75 ))
}
typeset -A opening
for pass in fast nightly; do
  [[ $pass == fast ]] && mark=$CACHES.opening || mark=$CACHES-nightly.opening
  opens $mark || continue
  opening[$pass]=1
  zstat -A s +mtime -- $mark 2>/dev/null || continue   # just now it was let in
  folder=$(head -n 1 $mark 2>/dev/null)
  (( EPOCHSECONDS - s > OPEN_SECONDS )) && found[opening]=${ASKS/\%s/${folder:-the recordings folder}}
done
moved=$(newest $STATUS $CACHES.job)
if [[ -z $fast_pid || -n ${opening[fast]} ]]; then
  unset 'at[fast]'
elif hung fast $moved $fast_pid; then
  (( moved )) && since="since $(when $moved)" || since="for $HUNG_HOURS hours"
  found[hung:fast]="The transcriber is stuck: it has done nothing $since. Restart the Mac to end that run."
fi
moved=$(newest $CACHES-nightly.job)
if [[ -n ${opening[nightly]} ]]; then
  unset 'at[nightly]'
elif (( moved )) && night_runs; then
  hung nightly $moved &&
    found[hung:nightly]="The accurate pass is stuck: it has done nothing since $(when $moved). Restart the Mac to end that run."
else
  unset 'at[nightly]'
  [[ -n $night_pid && $(ps -o etime= -p $night_pid) == *-* ]] &&  # "1-02:14:09": between two lectures for a day
    found[hung:nightly]="The accurate pass is stuck: it has been running for more than a day. Restart the Mac to end that run."
fi

# 3. and 4. From the status file: recordings the last run left in the Inbox that had already
#    waited STUCK_MINUTES by then, and drafts the accurate pass hasn't replaced in DRAFT_DAYS.
stuck=0 oldest=0 old_drafts=0 accurate= client= hours= last_done=0 patience=$(( STUCK_MINUTES * 60 ))
if (( written )); then
  while read -r kind t rest; do
    case $kind in
      overnight)  # above the recordings. After a day and STUCK_MINUTES a whole night has gone by.
        (( patience += 86400 )) ;;
      night)
        hours="${(l:2::0:)t}:00 and ${(l:2::0:)rest%% *}:00" last_done=${rest##* } ;;
      inbox)
        (( written - t > patience )) || continue
        (( stuck += 1 ))
        (( oldest == 0 || t < oldest )) && oldest=$t ;;
      draft)
        (( ${rest%% *} >= 120 && EPOCHSECONDS - t > DRAFT_DAYS * 86400 )) && (( old_drafts += 1 )) ;;
      accurate)
        accurate=$t
        [[ $t == on ]] && client=$rest ;;
      blocked)
        found[blocked]="$t $rest" ;;
    esac
  done < $STATUS
fi
[[ $accurate == off ]] && old_drafts=0
[[ -n $hours ]] && (( written - last_done <= patience )) && stuck=0
(( stuck == 1 )) && found[inbox]="1 recording has waited in Meetings/Inbox since $(when $oldest)."
(( stuck > 1 )) && found[inbox]="$stuck recordings have waited in Meetings/Inbox since $(when $oldest)."
[[ -n $hours && -n ${found[inbox]} ]] && found[inbox]+=" This Mac transcribes them between $hours, when it is awake and on power."
wait_note="after $DRAFT_DAYS days: the accurate pass needs the Mac awake on power 01:00-07:00. If it had that, the log says what went wrong."
[[ -n $client ]] && wait_note="after $DRAFT_DAYS days: $client has not done the accurate pass. Run it by hand in Lectern to see why."
if [[ $accurate == waits ]] && ! plutil -extract EnvironmentVariables.ACCURATE_HOST raw -o - \
    "$HOME/Library/LaunchAgents/$FAST.nightly.plist" 2>/dev/null | grep -q .; then
  wait_note="after $DRAFT_DAYS days: the overnight model is not on this Mac yet. Open Lectern to see why."
fi
(( old_drafts == 1 )) && found[drafts]="1 lecture is still a fast draft $wait_note"
(( old_drafts > 1 )) && found[drafts]="$old_drafts lectures are still fast drafts $wait_note"

order=(${(o)${(k)found}:#(stale|inbox|drafts)} stale inbox drafts)  # causes first

if [[ $1 == --dry-run ]]; then
  for k in $order; do (( ${+found[$k]} )) && print -r -- ${found[$k]}; done
  (( $#found )) || print "All good."
  exit 0
fi

# Two checks in a row, then at most every REPEAT_HOURS. State: key, first seen, last notified.
typeset -A first last
if [[ -r $STATE ]]; then
  while IFS=$'\t' read -r k f l; do [[ $k == at:* ]] || first[$k]=$f last[$k]=$l; done < $STATE
fi
due=()
for k in $order; do
  (( ${+found[$k]} )) || continue
  if (( ! ${+first[$k]} )); then
    first[$k]=$EPOCHSECONDS last[$k]=0
    log "seen, will notify if still there next check: ${found[$k]}"
    continue
  fi
  [[ $k == drafts ]] && every=86400 || every=$(( REPEAT_HOURS * 3600 ))
  if (( EPOCHSECONDS - last[$k] >= every )); then
    due+=${found[$k]}
    last[$k]=$EPOCHSECONDS
  fi
done
for k in ${(k)first}; do
  (( ${+found[$k]} )) && continue
  log "cleared: $k"
  unset "first[$k]" "last[$k]"
done
mkdir -p "${STATE:h}"
{
  for k in ${(k)first}; do print -r -- "$k"$'\t'"${first[$k]}"$'\t'"${last[$k]}"; done
  for k in ${(k)at}; do print -r -- "at:$k"$'\t'"${at[$k]}"$'\t'"${still[$k]}"; done
} > $STATE

if (( $#due )); then
  log "notify: ${(j: :)due}"
  osascript -e 'on run argv' -e 'display notification (item 2 of argv) with title (item 1 of argv)' \
    -e 'end run' "Lectern needs a look" "${(j: :)due}" >/dev/null
fi
exit 0
