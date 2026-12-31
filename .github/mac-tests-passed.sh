#!/bin/bash
# Have the files of this commit passed the Mac tests before? Prints run=false if they have, or else run=true, and why on stderr.
#   mac-tests-passed.sh [the commit before this push]
# A merge of a pull request that was up to date has the same files as the pull request, and testing them again only
# keeps the Macs from others. A run that passed leaves an artifact named after git's number for all its files (the tree).
# With the commit before the push, it is also enough that its files have passed and nothing the Mac tests read is new since.
# Whatever cannot be read means run=true. A run of a fork does not count: it can say what it likes.
set -uo pipefail
answer() { printf '%s\n' "$2" >&2; echo "run=$1"; exit 0; }

# The run in which the files of a commit passed, or nothing. It fails when that cannot be found out.
passed() {
  local tree
  tree="$(git rev-parse -q --verify "$1^{tree}")" || return 1
  gh api "repos/$GITHUB_REPOSITORY/actions/artifacts?name=passed-$tree&per_page=100" --jq '
    [.artifacts[] | select((.expired | not) and .workflow_run.head_repository_id == .workflow_run.repository_id
      and .workflow_run.repository_id != null)] | first | .workflow_run.id // empty'
}

run="$(passed HEAD)" || answer true "GitHub does not say what has passed."
[[ ! "$run" =~ ^[0-9]+$ ]] || answer false "The same files passed in run $run."
if [[ -n "${1:-}" && "$("$(dirname "$0")/mac-tests-needed.sh" "$1")" == run=false ]]; then
  run="$(passed "$1")" || answer true "GitHub does not say what has passed."
  [[ ! "$run" =~ ^[0-9]+$ ]] || answer false "What was there before this push passed in run $run."
fi
answer true "These files have not passed yet."
