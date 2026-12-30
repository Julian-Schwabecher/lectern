"""app/sign.sh and app/check-signature.sh: what a build is signed with, and what is refused before Apple sees it."""
from __future__ import annotations

import shutil
import subprocess
from pathlib import Path

from bed import APP, BUILT_APP, Box, case, expect, same
from suites.scripts import programs, stub, stub_calls

CHECK = APP / "check-signature.sh"
INSIDE = "Contents/Frameworks/Sparkle.framework"
DEBUG = """<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict><key>com.apple.security.get-task-allow</key><true/></dict></plist>
"""


def codesign(box: Box, *args) -> str:
    done = box.run(["/usr/bin/codesign", *args])
    return done.stdout + done.stderr


def small_app(box: Box) -> Path:
    """An app with one program in it: the check looks at every program the same way."""
    app = box.root / "Small.app"
    (app / "Contents/MacOS").mkdir(parents=True)
    (app / "Contents/Resources").mkdir()
    box.write("Small.app/Contents/Info.plist", '<?xml version="1.0"?><plist version="1.0"><dict><key>CFBundleIdentifier</key>'
              "<string>com.lectern.testbed.small</string><key>CFBundleExecutable</key><string>Small</string></dict></plist>")
    box.write("Small.app/Contents/Resources/run.sh", "#!/bin/sh\n")
    shutil.copy(BUILT_APP / "Contents/MacOS/embed", app / "Contents/MacOS/Small")
    return app


def refused(box: Box, app: Path) -> list[str]:
    """What check-signature.sh says is wrong, without the processor."""
    done = box.run([CHECK, app], ok=False)
    first, *lines = done.stderr.splitlines()
    same((done.stdout, first), ("", f"{app.name} does not have the signature Apple's notary service asks for:"), "what it says first")
    return [line.strip().removeprefix("Contents/MacOS/Small (arm64): ") for line in lines]


@case("signing", "ad-hoc")
def ad_hoc(box: Box):
    "Without a certificate the app is signed ad hoc, all of it, and without the hardened runtime, in which it could not load Sparkle."
    app = box.root / "Lectern.app"
    subprocess.run(["/bin/cp", "-c", "-R", str(BUILT_APP), str(app)], check=True)
    with (app / "Contents/Resources/Pipeline/runtime.py").open("a") as f:
        f.write("# changed\n")
    box.run(["/usr/bin/codesign", "--verify", app], ok=False)
    for identity in (None, "-"):
        box.run([APP / "sign.sh", app], env={"LECTERN_SIGN_IDENTITY": identity})
        codesign(box, "--verify", "--deep", "--strict", app)
        for program in programs():
            shown = codesign(box, "-dv", app / program.relative_to(BUILT_APP))
            expect("flags=0x2(adhoc)" in shown, f"{program.name} is not plainly ad hoc: {shown}")
    bundle_id = box.run(["/usr/bin/plutil", "-extract", "CFBundleIdentifier", "raw", app / "Contents/Info.plist"]).stdout.strip()
    expect(f"\nIdentifier={bundle_id}\n" in codesign(box, "-dv", app), "the app is not signed with its bundle identifier")
    same("[Key]" in codesign(box, "-d", "--entitlements", "-", app), False, "it has entitlements")


@case("signing", "with-a-certificate")
def certificate(box: Box):
    "With a certificate everything gets the hardened runtime and a timestamp, the inside first, and only Lectern gets Lectern's entitlements."
    app = box.root / "Lectern.app"
    for name in ("fluidaudiocli", "embed"):
        box.write(f"Lectern.app/Contents/MacOS/{name}", "")
    shutil.copy(BUILT_APP / "Contents/Info.plist", app / "Contents")
    box.run(["/usr/bin/plutil", "-replace", "CFBundleIdentifier", "-string", "com.example.lectern", app / "Contents/Info.plist"])
    stub(box, "codesign")
    box.run([APP / "sign.sh", app], env={"LECTERN_SIGN_IDENTITY": "Some Certificate"})
    how, versions = "codesign --force --sign Some Certificate --options runtime --timestamp", app / INSIDE / "Versions/B"
    same(stub_calls(box), [
        f"{how} {app}/Contents/MacOS/fluidaudiocli",
        f"{how} {app}/Contents/MacOS/embed",
        f"{how} --preserve-metadata=entitlements {versions}/XPCServices/Downloader.xpc",
        f"{how} {versions}/XPCServices/Installer.xpc",
        f"{how} {versions}/Autoupdate",
        f"{how} {versions}/Updater.app",
        f"{how} {app / INSIDE}",
        f"{how} --identifier com.example.lectern --entitlements {APP}/entitlements/Lectern.entitlements {app}"], "codesign calls")


@case("signing", "that-fails")
def fails(box: Box):
    "When one part cannot be signed, sign.sh stops there with an error."
    app = small_app(box)
    stub(box, "codesign", "[[ $* != *Downloader.xpc ]]")
    box.run([APP / "sign.sh", app], ok=False)
    same([c.rpartition("/")[2] for c in stub_calls(box)], ["Downloader.xpc"], "what it tried to sign")


@case("signing", "check-refuses-the-ad-hoc-build")
def refuses_build(box: Box):
    "The check refuses the build as everyone makes it, and names every program in it."
    said = refused(box, BUILT_APP)
    want = {str(p.relative_to(BUILT_APP)) for p in programs()}
    for problem in ("ad hoc signature, not Developer ID", "no hardened runtime", "no secure timestamp"):
        same({line.rpartition(" (")[0] for line in said if line.endswith(problem)}, want, f"programs with: {problem}")


AD_HOC, NO_RUNTIME, NO_TIME = "ad hoc signature, not Developer ID", "no hardened runtime", "no secure timestamp"


def check_refuses(box: Box, options: list[str], says: list[str]):
    "The check names exactly what is wrong with a signature."
    app = small_app(box)
    debug = box.write("debug.entitlements", DEBUG)
    codesign(box, "--force", "--sign", "-", *[debug if o == "DEBUG" else o for o in options], app)
    same(refused(box, app), says, "what is wrong")


for name, spec in {
    "no-hardened-runtime": ([], [AD_HOC, NO_RUNTIME, NO_TIME]),
    "an-ad-hoc-hardened-app": (["--options", "runtime"], [AD_HOC, NO_TIME]),
    "get-task-allow": (["--options", "runtime", "--entitlements", "DEBUG"], [AD_HOC, NO_TIME, "has the get-task-allow entitlement"]),
}.items():
    case("signing", f"check-refuses-{name}", args=spec)(check_refuses)


@case("signing", "check-refuses-unsigned-and-changed")
def refuses_broken(box: Box):
    "The check refuses a program without a signature, and an app that was changed after it was signed."
    app = small_app(box)
    codesign(box, "--remove-signature", app / "Contents/MacOS/Small")
    unsigned, seal = refused(box, app)
    same(unsigned, "not signed", "about the program")
    expect(seal.startswith("the signature does not verify: "), seal)
    codesign(box, "--force", "--sign", "-", "--options", "runtime", app)
    box.write("Small.app/Contents/Resources/run.sh", "#!/bin/sh\nexit 1\n")
    said = refused(box, app)
    expect(any(line.startswith("the signature does not verify: ") for line in said), f"it does not see the change: {said}")
    expect("usage: " in box.run([CHECK, box.root / "missing.app"], ok=False).stderr, "it does not say how to use it")


@case("signing", "check-accepts")
def accepts(box: Box):
    "The check accepts a good signature, and refuses a second team or a time that is only the Mac's own. codesign is a stand-in: only Apple gives out a Developer ID."
    app = small_app(box)
    shutil.copy(app / "Contents/MacOS/Small", app / "Contents/MacOS/Other")
    stub(box, "codesign", """[[ $* == *--entitlements* || $* == *--verify* ]] && exit 0
print -u2 "Executable=x\nCodeDirectory v=20500 size=1 flags=0x10000(runtime) hashes=1+1 location=embedded"
[[ -n "$LOCAL_TIME" ]] && print -u2 "Signed Time=1 Jan 2027 at 10:00:00" || print -u2 "Timestamp=1 Jan 2027 at 10:00:00"
[[ $* == */Other ]] && print -u2 "TeamIdentifier=${OTHER_TEAM:-TEAM000001}" || print -u2 "TeamIdentifier=TEAM000001"
print -u2 "Sealed Resources=none" """)
    same(box.run([CHECK, app]).stdout, "Small.app: 2 programs and libraries, all with a Developer ID signature of team TEAM000001, "
         "the hardened runtime and a secure timestamp\n", "what it says")
    for env, says in (({"OTHER_TEAM": "TEAM000002"}, ["signed by more than one team: TEAM000001, TEAM000002"]),
                      ({"LOCAL_TIME": "1"}, ["Contents/MacOS/Other (arm64): no secure timestamp", "no secure timestamp"])):
        done = box.run([CHECK, app], env=env, ok=False)
        said = [line.strip().removeprefix("Contents/MacOS/Small (arm64): ") for line in done.stderr.splitlines()[1:]]
        same(sorted(said), sorted(says), f"with {env}")
