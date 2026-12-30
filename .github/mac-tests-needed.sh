#!/bin/bash
# Can what a pull request changes reach the Mac tests? Prints run=true or run=false, and why on stderr.
# It looks at the merge GitHub makes of a pull request, checked out two commits deep: the first parent is the base,
# so nothing from the pull request's text is needed. Whatever it does not know or cannot read means run=true.
set -uo pipefail
export LC_ALL=C   # file contents are looked at as bytes
answer() { printf '%s\n' "$2" >&2; echo "run=$1"; exit 0; }

git rev-parse -q --verify 'HEAD^2^{commit}' >/dev/null || answer true "This is not a merge, so there is no base to compare with."
list="$(mktemp)" || answer true "No room for the list of changes."
trap 'rm -f "$list"' EXIT
# Without --no-renames a file moved out of app/ would only show its new name.
git diff --name-status --no-renames -z 'HEAD^1' HEAD > "$list" || answer true "The changes cannot be listed."
[[ -s "$list" ]] || answer true "No changes found."

shell='^#![[:space:]]*/bin/(zsh|bash|sh)([^[:alnum:]_]|$)'
while IFS= read -r -d '' status && IFS= read -r -d '' path; do
  name="$(printf %q "$path")"
  # What no build script and no test reads. The README, docs/, examples/ and the issue forms are not here: tests read them.
  case "$path" in
    .github/workflows/mac-tests.yml) answer true "$name is these tests." ;;
    windows/*|bench/*|reports/*|research_notes/*|.github/workflows/*|.github/PULL_REQUEST_TEMPLATE.md|CONTRIBUTING.md|SECURITY.md|LICENSE) ;;
    *) answer true "$name can matter to the Mac." ;;
  esac
  # The README and the website may link to it (package:site-links).
  [[ "$status" == [AM] ]] || answer true "$name is gone or of another kind."
  # install:scripts-parse checks every script in the repo, wherever it is.
  [[ "$path" != *.sh ]] || answer true "$name is a script."
  [[ "$(git cat-file -t "HEAD:$path")" == blob ]] || answer true "$name cannot be read."
  [[ ! "$(git cat-file blob "HEAD:$path" | head -c 40 | head -n 1 | tr -d '\0')" =~ $shell ]] || answer true "$name is a script."
done < "$list"
answer false "Nothing the Mac tests read has changed."
