#!/usr/bin/env bash
# A quick check on Linux, in Docker: makes the installer with Inno Setup under Wine and runs test_install.py there, with
# the stand-in and, if the branch has all it takes, with the real app and models. Wine is not Windows. It has no Task
# Scheduler and no sound card, so this finds mistakes early and proves nothing; .github/workflows/windows-tests.yml does.
#   windows/setup/wine.sh            needs Docker, Python 3.11 and the .NET 10 SDK; a minute, the first time three
set -euo pipefail
cd "$(dirname "$0")"
IMAGE="tobix/wine@sha256:1ef4f824150a7c35dcd75b75c5746baa3b269f97e61a96afe79bee48f7773e7e"
export VERSION RUNTIME
VERSION="$(sed -n 's/.*<Version>\(.*\)<.*/\1/p' ../app/Directory.Build.props)"

python3 build.py --payload-only
dotnet publish stub -c Release -o out/stub --nologo -v quiet
RUNTIME="$(cat out/payload/runtime/version.txt)"
python3 - <<'PY'
import build, pathlib
cache = pathlib.Path("cache")
build.fetch("innosetup.exe", *build.INNO, cache)
# President Kennedy's inaugural address, a work of the US government.
build.fetch("speech.wav", "https://raw.githubusercontent.com/ggml-org/whisper.cpp/v1.8.0/samples/jfk.wav",
            "59dfb9a4acb36fe2a2affc14bacbee2920ff435cb13cc314a08c13f66ba7860e", cache)
PY
echo "And so my fellow Americans, ask not what your country can do for you, ask what you can do for your country." > out/speech.txt
mkdir -p cache/models

# wine <name> <commands>: a new Windows folder each time, four threads.
in_wine() {
  docker run --rm --name "lectern-$1-$$" --cpus 4 --memory 8g --user "$(id -u):$(id -g)" -e HOME=/tmp/home \
    -e WINEPREFIX=/tmp/home/wine -e LC_ALL=C.UTF-8 -e WINEDEBUG=-all -e DISPLAY=:9 -e VERSION -e RUNTIME \
    -v "$(readlink -f .):/setup" -v "$(readlink -f cache):/cache" -w /setup --entrypoint bash "$IMAGE" -c '
    set -e
    mkdir -p "$HOME"
    Xvfb :9 >/dev/null 2>&1 &
    sleep 1
    # Without this Wine asks, in a window nobody sees, whether to download Mono. Only here: .NET needs mscoree later.
    WINEDLLOVERRIDES="mscoree,mshtml=" wineboot -i; wineserver -w
    test() {
      timeout 600 wine out/payload/runtime/python/python.exe -B test_install.py "out/Lectern-Setup-$VERSION.exe" --work "C:\\test" --yes "$@" \
        || { grep -v "File entry\|^.\{23\}   \|directory:" /tmp/home/wine/drive_c/test/*.log | tail -60; exit 1; }
    }
    '"$2"
}

in_wine compile '
  wine /cache/innosetup.exe /VERYSILENT /SUPPRESSMSGBOXES /CURRENTUSER /PORTABLE=1 "/DIR=C:\\inno"
  wine "C:\\inno\\ISCC.exe" /DFast "/DAppVersion=$VERSION" "/DRuntimeVersion=$RUNTIME" "/DPayload=Z:\\setup\\out\\payload" "/OZ:\\setup\\out" /Qp Lectern.iss'
in_wine stub 'test --stub out/stub' > out/stub.log 2>&1 & stub=$!
app=
if ./parts.sh 2>/dev/null | grep -q agent=yes; then
  in_wine app '
    mkdir -p "$WINEPREFIX/drive_c/users/$(ls "$WINEPREFIX/drive_c/users" | grep -v Public)/AppData/Local/Lectern"
    ln -s /cache/models "$WINEPREFIX/drive_c/users/$(ls "$WINEPREFIX/drive_c/users" | grep -v Public)/AppData/Local/Lectern/Models"
    test --clip /cache/speech.wav --says out/speech.txt' > out/app.log 2>&1 & app=$!
fi
code=0
wait "$stub" || code=1
cat out/stub.log
if [[ -n "$app" ]]; then wait "$app" || code=1; grep -v "^ALSA" out/app.log; fi
exit "$code"
