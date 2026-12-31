#!/bin/bash
# Can what has changed reach the Mac tests? Prints run=true or run=false, and why on stderr.
#   mac-tests-needed.sh            a pull request: the merge GitHub makes of it, checked out two commits deep. The first
#                                  parent is the base, so nothing from the pull request's text is needed.
#   mac-tests-needed.sh <commit>   a push: what is new since that commit
# Whatever it does not know or cannot read means run=true. .github/test-triggers.py tries it out.
set -uo pipefail
export LC_ALL=C   # file contents are looked at as bytes
answer() { printf '%s\n' "$2" >&2; echo "run=$1"; exit 0; }

if [[ $# -gt 0 ]]; then
  base="$(git rev-parse -q --verify "$1^{commit}")" || answer true "The commit before this push is not here to compare with."
else
  git rev-parse -q --verify 'HEAD^2^{commit}' >/dev/null || answer true "This is not a merge, so there is no base to compare with."
  base='HEAD^1'
fi
list="$(mktemp)" || answer true "No room for the list of changes."
trap 'rm -f "$list"' EXIT
# Without --no-renames a file moved out of app/ would only show its new name.
git diff --name-status --no-renames -z "$base" HEAD > "$list" || answer true "The changes cannot be listed."
[[ -s "$list" ]] || answer true "No changes found."

shell='^#![[:space:]]*/bin/(zsh|bash|sh)([^[:alnum:]_]|$)'
while IFS= read -r -d '' status && IFS= read -r -d '' path; do
  name="$(printf %q "$path")"
  # What no build script and no test reads. The README, docs/, examples/ and the issue forms are not here: tests read them.
  # Of docs/ only the update feed of Lectern for Windows is.
  case "$path" in
    .github/workflows/mac-tests.yml) answer true "$name is these tests." ;;
    windows/*|bench/*|reports/*|research_notes/*|.github/workflows/*|.github/PULL_REQUEST_TEMPLATE.md|CONTRIBUTING.md|SECURITY.md|LICENSE) ;;
    .github/windows-tests-needed.sh|docs/windows-update.json) ;;
    *) answer true "$name can matter to the Mac." ;;
  esac
  # The README and the website may link to it (package:site-links).
  [[ "$status" == [AM] ]] || answer true "$name is gone or of another kind."
  [[ "$(git cat-file -t "HEAD:$path")" == blob ]] || answer true "$name cannot be read."
  first="$(git cat-file blob "HEAD:$path" | head -c 40 | head -n 1 | tr -d '\0')"
  [[ "$path" == *.sh || "$first" =~ $shell ]] || continue
  # install:scripts-parse checks every script in the repo, wherever it is. No Mac runs these, so for bash the same check is
  # made here. Only a script that fails it, or one for another shell, goes to the Macs.
  [[ "$first" == '#!/bin/bash' && "$(git ls-tree HEAD -- "$path")" == 100755\ * ]] &&
    said="$(git cat-file blob "HEAD:$path" | bash -n 2>&1)" && [[ -z "$said" ]] || answer true "$name is a script that needs a look."
done < "$list"
answer false "Nothing the Mac tests read has changed."
