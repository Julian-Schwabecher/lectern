#!/bin/bash
# Can what has changed reach the Windows tests? Prints run=true or run=false, and why on stderr.
#   windows-tests-needed.sh            a pull request: the merge GitHub makes of it, checked out two commits deep
#   windows-tests-needed.sh <commit>   a push: what is new since that commit
# Whatever it does not know or cannot read means run=true. .github/test-triggers.py tries it out.
set -uo pipefail
answer() { printf '%s\n' "$2" >&2; echo "run=$1"; exit 0; }

if [[ $# -gt 0 ]]; then
  base="$(git rev-parse -q --verify "$1^{commit}")" || answer true "The commit before this push is not here to compare with."
else
  git rev-parse -q --verify 'HEAD^2^{commit}' >/dev/null || answer true "This is not a merge, so there is no base to compare with."
  base='HEAD^1'
fi
list="$(mktemp)" || answer true "No room for the list of changes."
trap 'rm -f "$list"' EXIT
# Without --no-renames a file moved out of windows/ would only show its new name.
git diff --name-only --no-renames -z "$base" HEAD > "$list" || answer true "The changes cannot be listed."
[[ -s "$list" ]] || answer true "No changes found."

while IFS= read -r -d '' path; do
  name="$(printf %q "$path")"
  case "$path" in
    # A release takes its notes and its installer from the same commit (windows/release.py), so notes need a run.
    windows/releases/*) answer true "$name is part of a release for Windows." ;;
    windows/*.md) ;;   # at any depth
    windows/*) answer true "$name is Lectern for Windows." ;;
    # From the Mac's folders, what the tests in windows/app read: the cases for both apps, timetables, a made-up Canvas and the
    # stand-in for the account server. And what build.py puts into the installer.
    app/testdata/shared/*|app/testdata/parser-db/*|app/testdata/schedule-week.ics|app/testdata/schedule-acorn.ics|app/testdata/canvas/*|app/testbed/fakes/account_server.py) answer true "$name is read by the tests." ;;
    docs/schema/recording-files-v1.schema.json|tools/shared_names.py) answer true "$name makes names in Lectern for Windows." ;;
    docs/images/icon-64.png|docs/images/icon-256.png|LICENSE) answer true "$name is read by the build or the tests." ;;
    .github/workflows/windows-tests.yml|.github/windows-tests-needed.sh) answer true "$name is these tests." ;;
    # The Mac app, the website and what is only read by people. Of engine/ only what the Mac alone uses is.
    app/*|bench/*|docs/*|examples/*|research_notes/*|server/*|tools/*) ;;
    .github/ISSUE_TEMPLATE/*|.github/workflows/*|.github/*.md|.github/mac-tests-*.sh|.github/test-triggers.py) ;;
    README.md|CONTRIBUTING.md|SECURITY.md|install.sh) ;;
    engine/patches/*|engine/accurate-tools.txt|engine/install-*.sh|engine/watchdog.sh|engine/record-meeting) ;;
    *) answer true "$name can matter to Windows." ;;
  esac
done < "$list"
answer false "Nothing the Windows tests read has changed."
