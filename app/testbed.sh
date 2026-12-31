#!/bin/zsh -f
# Lectern's test bed: every case in its own sandbox, one report. Nothing on this Mac is changed.
#   app/testbed.sh                 the default suites
#   app/testbed.sh --build         build the app first when the code is newer
#   app/testbed.sh parser 'ui-*'   suites, case ids or patterns
#   app/testbed.sh --failed        what failed the last time it ran
#   app/testbed.sh --all           also the suites that need the speech models or the microphone
#   app/testbed.sh --coverage      and list the code no case reaches
#   app/testbed.sh --part 1/3      a third of the work, so that several Macs share a run
#   app/testbed.sh --without-linux leave out what a Linux machine runs in the same run on GitHub
#   app/testbed.sh --learn-linux <folder>  which cases those are, from reports of runs on Linux
#   app/testbed.sh --times <folder> learn how long each case takes from GitHub's reports
#   app/testbed.sh --known         the bugs that are not fixed yet
#   app/testbed.sh --list
# app/testbed/README.md says what each suite covers and how to add a case.
set -euo pipefail
HERE="${0:A:h}"
exec /usr/bin/python3 "$HERE/testbed/run.py" "$@"
