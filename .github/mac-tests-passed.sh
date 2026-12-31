#!/bin/bash
# Have the very files of this commit passed the Mac tests before? Prints run=false if they have, or else run=true, and why on stderr.
# A merge of a pull request that was up to date has the same files as the pull request, and testing them again only
# keeps the Macs from others. A run that passed leaves an artifact named after git's number for all its files (the tree).
# Whatever cannot be read means run=true. A run of a fork does not count: it can say what it likes.
set -uo pipefail
answer() { printf '%s\n' "$2" >&2; echo "run=$1"; exit 0; }

tree="$(git rev-parse -q --verify 'HEAD^{tree}')" || answer true "The files have no number."
passed="$(gh api "repos/$GITHUB_REPOSITORY/actions/artifacts?name=passed-$tree&per_page=100" --jq '
  [.artifacts[] | select((.expired | not) and .workflow_run.head_repository_id == .workflow_run.repository_id
    and .workflow_run.repository_id != null)] | first | .workflow_run.id // empty')" || answer true "GitHub does not say what has passed."
[[ "$passed" =~ ^[0-9]+$ ]] || answer true "These files have not passed yet."
answer false "The same files passed in run $passed."
