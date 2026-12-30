#!/usr/bin/env bash
# A quick check on Linux, in Docker: makes the installer with Inno Setup under Wine, installs, updates and removes it
# there with a stand-in for Lectern.exe. Wine is not Windows. It has no real Task Scheduler and doesn't run the app's
# windows, so this finds mistakes early and proves nothing; .github/workflows/windows-tests.yml does the proving.
#   windows/setup/wine.sh            needs Docker, Python 3.11 and the .NET 10 SDK
set -euo pipefail
cd "$(dirname "$0")"
IMAGE="tobix/wine@sha256:1ef4f824150a7c35dcd75b75c5746baa3b269f97e61a96afe79bee48f7773e7e"
python3 build.py --payload-only
dotnet publish stub -c Release -o out/stub --nologo -v quiet
VERSION="$(sed -n 's/.*<Version>\(.*\)<.*/\1/p' ../app/Directory.Build.props)"
RUNTIME="$(cat out/payload/runtime/version.txt)"
python3 - <<'PY'
import build, pathlib
build.fetch("innosetup.exe", *build.INNO, pathlib.Path("cache"))
PY
docker run --rm --cpus 8 --memory 8g --user "$(id -u):$(id -g)" -e HOME=/tmp/home -e WINEPREFIX=/tmp/home/wine \
  -e LC_ALL=C.UTF-8 -e WINEDEBUG=-all -e WINEDLLOVERRIDES="mscoree,mshtml=" -e VERSION="$VERSION" -e RUNTIME="$RUNTIME" -v "$PWD:/setup" -w /setup --entrypoint bash "$IMAGE" -c '
  set -e
  mkdir -p "$HOME"
  export DISPLAY=:9; Xvfb :9 >/dev/null 2>&1 &
  sleep 1
  wineboot -i; wineserver -w
  wine cache/innosetup.exe /VERYSILENT /SUPPRESSMSGBOXES /CURRENTUSER /PORTABLE=1 "/DIR=C:\\inno"
  wine "C:\\inno\\ISCC.exe" /DFast "/DAppVersion=$VERSION" "/DRuntimeVersion=$RUNTIME" "/DPayload=Z:\\setup\\out\\payload" "/OZ:\\setup\\out" /Qp Lectern.iss
  wine out/payload/runtime/python/python.exe -B test_install.py "out/Lectern-Setup-$VERSION.exe" --stub out/stub --work "C:\\lectern-test" --yes \
    || { cat /tmp/home/wine/drive_c/lectern-test/*.log | grep -v "^.\{23\}   \(Dest\|Source\|Time\|Installing\|Success\|Non-def\|Incremen\|Uninst\)\|-- File entry\|Creating directory" | tail -${LINES_OF_LOG:-60}; exit 1; }
'
