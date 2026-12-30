#!/usr/bin/env bash
# Which parts of Lectern for Windows this branch has, as name=yes|no for the workflow's steps. A part that is missing
# is a notice on the run's page, not a failure.
cd "$(dirname "$0")/../.."
has() {
  if [[ -n "$2" ]]; then echo "$1=yes"; else echo "$1=no"; echo "::notice::Skipped, not on this branch yet: $3" >&2; fi
}
program="$(cat windows/app/Lectern.App/Program.cs 2>/dev/null)"
switch() { [[ "$program" == *"\"--$1\""* ]] && echo yes; }
has windows_tests "$(ls windows/app/Lectern.Windows.Tests/*.csproj 2>/dev/null)" "Lectern.Windows.Tests"
has selftest "$(switch selftest)" "Lectern.exe --selftest"
has exe_tests "$(ls windows/app/tests-of-the-exe.ps1 2>/dev/null)" "windows/app/tests-of-the-exe.ps1"
# Before the window is there, the switch only says that there is nothing to draw.
has uitest "$(grep -q "nothing to draw yet" windows/app/Lectern.App/UiTest.cs 2>/dev/null || switch uitest)" "Lectern.exe --uitest"
has engine "$(ls windows/engine/test.py 2>/dev/null)" "windows/engine/test.py"
# The clip needs the whole way: the app's agent, its --quit for the uninstaller, and an engine that runs on Windows.
has agent "$([[ -n "$(switch agent)" && -n "$(switch quit)" && -f osdep.py ]] && echo yes)" "a clip through the installed app (--agent, --quit and the engine)"
