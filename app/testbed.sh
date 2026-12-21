#!/bin/zsh -f
# Lectern test bed. Isolated sandboxes, no desktop control.
#   app/testbed.sh                 default suites
#   app/testbed.sh --list          print case ids
#   app/testbed.sh parser          one suite
#   app/testbed.sh parser-found-civil
#   app/testbed.sh --failed        rerun last failures
#   app/testbed.sh --suite transcribe
set -euo pipefail
HERE="${0:A:h}"
exec /usr/bin/python3 "$HERE/testbed/run.py" "$@"
