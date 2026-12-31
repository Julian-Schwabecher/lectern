"""app/sign.sh and app/check-signature.sh: what a build is signed with, and what is refused before Apple sees it."""
from __future__ import annotations

import plistlib
import shutil
import subprocess
from datetime import datetime
from hashlib import sha1
from pathlib import Path

from bed import APP, BUILT_APP, Box, case, expect, same
from suites.scripts import programs, stub, stub_calls

CHECK = APP / "check-signature.sh"
NO_LINK = "It has no link to the iPhone and iPad: it was signed without a provisioning profile.\n"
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
    expect(not (app / "Contents/embedded.provisionprofile").exists(), "it has a provisioning profile")


@case("signing", "with-a-certificate")
def certificate(box: Box):
    "With a certificate everything gets the hardened runtime and a timestamp, the inside first, and only Lectern gets Lectern's entitlements."
    app = box.root / "Lectern.app"
    for name in ("fluidaudiocli", "embed", "pdftext"):
        box.write(f"Lectern.app/Contents/MacOS/{name}", "")
    shutil.copy(BUILT_APP / "Contents/Info.plist", app / "Contents")
    box.run(["/usr/bin/plutil", "-replace", "CFBundleIdentifier", "-string", "com.example.lectern", app / "Contents/Info.plist"])
    stub(box, "codesign")
    said = box.run([APP / "sign.sh", app], env={"LECTERN_SIGN_IDENTITY": "Some Certificate"}).stdout
    same(said, "This build has no link to the iPhone and iPad: LECTERN_PROVISIONING_PROFILE is not set.\n", "what it says")
    how, versions = "codesign --force --sign Some Certificate --options runtime --timestamp", app / INSIDE / "Versions/B"
    same(stub_calls(box), [
        f"{how} {app}/Contents/MacOS/fluidaudiocli",
        f"{how} {app}/Contents/MacOS/embed",
        f"{how} {app}/Contents/MacOS/pdftext",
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
         "the hardened runtime and a secure timestamp\n" + NO_LINK, "what it says")
    for env, says in (({"OTHER_TEAM": "TEAM000002"}, ["signed by more than one team: TEAM000001, TEAM000002"]),
                      ({"LOCAL_TIME": "1"}, ["Contents/MacOS/Other (arm64): no secure timestamp", "no secure timestamp"])):
        done = box.run([CHECK, app], env=env, ok=False)
        said = [line.strip().removeprefix("Contents/MacOS/Small (arm64): ") for line in done.stderr.splitlines()[1:]]
        same(sorted(said), sorted(says), f"with {env}")


# ---------------------------------------------------------------- the link to the iPhone and iPad

BUNDLE_ID, TEAM_ID, PREFIX = "com.example.lectern", "TEAM000001", "PREFIX0001"   # the prefix of an old App ID is not the team
CONTAINER = plistlib.loads((APP / "Info.plist").read_bytes())["LecternCloudContainer"]
ICLOUD = "com.apple.developer.icloud-"
ASKS = {"com.apple.application-identifier": f"{PREFIX}.{BUNDLE_ID}", "com.apple.developer.team-identifier": TEAM_ID,
        f"{ICLOUD}container-identifiers": [CONTAINER], f"{ICLOUD}services": ["CloudKit"], f"{ICLOUD}container-environment": "Production"}


def certificate_made(box: Box, name: str) -> bytes:
    """A certificate that nobody trusts, with its key beside it."""
    made = box.root / name
    box.run(["/usr/bin/openssl", "req", "-x509", "-newkey", "rsa:2048", "-nodes", "-subj", f"/CN={name}", "-days", "2",
             "-keyout", f"{made}.key", "-out", f"{made}.pem"])
    box.run(["/usr/bin/openssl", "x509", "-in", f"{made}.pem", "-outform", "DER", "-out", f"{made}.cer"])
    return Path(f"{made}.cer").read_bytes()


def profile_made(box: Box, *, allows: dict | None = None, **changes) -> Path:
    """A Developer ID profile like Apple's: a property list in a signed message. None takes something out."""
    entitlements = {**ASKS, f"{ICLOUD}services": "*", "keychain-access-groups": [f"{PREFIX}.*"], **(allows or {})}
    profile = {"Name": "Lectern", "ProvisionsAllDevices": True, "TeamIdentifier": [TEAM_ID],
               "ExpirationDate": datetime(2044, 12, 30), "DeveloperCertificates": [(box.root / "mine.cer").read_bytes()],
               "Entitlements": {k: v for k, v in entitlements.items() if v is not None}, **changes}
    plain, signed = box.root / "profile.plist", box.root / "Lectern.provisionprofile"
    plain.write_bytes(plistlib.dumps({k: v for k, v in profile.items() if v is not None}))
    box.run(["/usr/bin/openssl", "smime", "-sign", "-binary", "-nodetach", "-outform", "DER", "-in", plain, "-signer", box.root / "mine.pem",
             "-inkey", box.root / "mine.key", "-out", signed])
    return signed


DEVELOPMENT = {"ProvisionsAllDevices": None, "ProvisionedDevices": ["00000000-0000000000000000"],
               "allows": {f"{ICLOUD}container-environment": ["Development", "Production"]}}


def with_profile(box: Box) -> Path:
    """An app to sign, a certificate in a keychain that is a stand-in, and a codesign that keeps the entitlements it is given."""
    mine, other = (sha1(certificate_made(box, name)).hexdigest().upper() for name in ("mine", "other"))
    app = box.root / "Lectern.app"
    (app / "Contents").mkdir(parents=True)
    shutil.copy(APP / "Info.plist", app / "Contents")
    box.run(["/usr/bin/plutil", "-replace", "CFBundleIdentifier", "-string", BUNDLE_ID, app / "Contents/Info.plist"])
    stub(box, "security", f"""print '  1) {mine} "Developer ID Application: Test ({TEAM_ID})"'
print '  2) {other} "Apple Development: Test (OTHER)"'
print '     2 valid identities found'""")
    stub(box, "codesign", f"""[[ $* == *--entitlements* && $* != *preserve* ]] && cp "${{@[$(( ${{@[(i)--entitlements]}} + 1 ))]}}" {box.root}/asked
[[ -f {app}/Contents/embedded.provisionprofile ]] || print 'no profile yet' >> "$BED_CALLS/stubs.log"
exit 0""")
    box.env.update({"LECTERN_SIGN_IDENTITY": "Developer ID Application: Test", "LECTERN_PROVISIONING_PROFILE": str(box.root / "Lectern.provisionprofile")})
    return app


def codesign_calls(box: Box) -> list[str]:
    return [c for c in stub_calls(box) if not c.startswith("security ")]


def signs_with_profile(box: Box, environment: str, changes: dict, identity: str):
    "With a certificate and a profile, only the app itself asks for iCloud, with the profile's team, and has the profile inside before it is signed."
    app = with_profile(box)
    if environment == "Development":
        changes = {**changes, "DeveloperCertificates": [(box.root / "other.cer").read_bytes()]}
    profile = profile_made(box, **changes)
    done = box.run([APP / "sign.sh", f"{app}/"], env={"LECTERN_SIGN_IDENTITY": identity, "LECTERN_CLOUD_ENVIRONMENT": environment})
    same(done.stdout, f"This build can link to the iPhone and iPad, through the {environment} environment of iCloud.\n", "what it says")
    how, versions = f"codesign --force --sign {identity} --options runtime --timestamp", app / INSIDE / "Versions/B"
    same(codesign_calls(box), [
        f"{how} --preserve-metadata=entitlements {versions}/XPCServices/Downloader.xpc",
        f"{how} {versions}/XPCServices/Installer.xpc",
        f"{how} {versions}/Autoupdate",
        f"{how} {versions}/Updater.app",
        f"{how} {app / INSIDE}",
        f"{how} --identifier {BUNDLE_ID} --entitlements {app}.entitlements {app}"], "codesign calls")
    base = plistlib.loads((APP / "entitlements/Lectern.entitlements").read_bytes())
    same(plistlib.loads((box.root / "asked").read_bytes()), {**base, **ASKS, f"{ICLOUD}container-environment": environment}, "entitlements")
    same((app / "Contents/embedded.provisionprofile").read_bytes(), profile.read_bytes(), "the profile in the app")
    expect(not Path(f"{app}.entitlements").exists(), "it leaves the entitlements behind")
    # The same app without the profile: nothing of it is left.
    box.run([APP / "sign.sh", app], env={"LECTERN_PROVISIONING_PROFILE": None})
    same(codesign_calls(box)[-2], f"codesign --force --sign Developer ID Application: Test --options runtime --timestamp --identifier {BUNDLE_ID} "
         f"--entitlements {APP}/entitlements/Lectern.entitlements {app}", "the last call without a profile")
    expect(not (app / "Contents/embedded.provisionprofile").exists(), "the old profile is still in the app")


for name, spec in {
    "with-a-profile": ("Production", {}, "Developer ID Application: Test"),
    "for-development": ("Development", DEVELOPMENT, "Apple Development: Test"),
}.items():
    case("signing", name, args=spec)(signs_with_profile)


def profile_refused(box: Box, changes: dict, env: dict, says: list[str]):
    "sign.sh says in a sentence why a profile does not fit, before it signs anything, and build.sh before it compiles."
    app = with_profile(box)
    profile_made(box, **changes)
    if "DAMAGED" in env:
        (box.root / "Lectern.provisionprofile").write_bytes((box.root / "profile.plist").read_bytes())
    for command in ([APP / "sign.sh", app], [APP / "sign.sh", "--check", BUNDLE_ID], [APP / "build.sh", "--check-signing"]):
        done = box.run(command, env={"BUNDLE_ID": BUNDLE_ID, **env}, ok=False)
        same((done.stdout, done.stderr.replace(str(box.root), "").splitlines()), ("", says), f"what {command[0].name} says")
    same(codesign_calls(box), [], "codesign calls")
    expect(not (app / "Contents/embedded.provisionprofile").exists(), "the profile is in the app")


IT = "The provisioning profile"
for name, spec in {
    "expired": ({"ExpirationDate": datetime(2026, 1, 2)}, {}, [f"{IT} ended on 2026-01-02. Make a new one."]),
    "of-development": (DEVELOPMENT, {}, [f"{IT} is not a Developer ID one, so the app would open on no other Mac."]),
    "of-the-app-store": ({"ProvisionsAllDevices": None}, {}, [f"{IT} is not a Developer ID one, so the app would open on no other Mac."]),
    "of-another-app": ({"allows": {"com.apple.application-identifier": f"{PREFIX}.com.example.other"}}, {},
                       [f"{IT} is for com.example.other, and this app is {BUNDLE_ID}."]),
    "of-every-app": ({"allows": {"com.apple.application-identifier": f"{PREFIX}.com.example.*"}}, {},
                     [f"{IT} is for all apps that fit com.example.*. iCloud needs one for {BUNDLE_ID} alone."]),
    "of-an-iphone-app": ({"allows": {"com.apple.application-identifier": None}}, {}, [f"{IT} is not for a Mac app."]),
    "without-a-team": ({"allows": {"com.apple.developer.team-identifier": None}}, {}, [f"{IT} names no team."]),
    "without-the-container": ({"allows": {f"{ICLOUD}container-identifiers": ["iCloud.com.example.other"]}}, {},
                              [f"{IT} does not allow the iCloud container {CONTAINER}. Assign it to the App ID, then make the profile again."]),
    "without-cloudkit": ({"allows": {f"{ICLOUD}services": ["CloudDocuments"]}}, {},
                         [f"{IT} does not allow CloudKit. Turn on iCloud with CloudKit for the App ID, then make the profile again."]),
    "without-production": ({"allows": {f"{ICLOUD}container-environment": "Development"}}, {}, [f"{IT} does not allow the Production environment of iCloud."]),
    "with-other-certificates": ({"DeveloperCertificates": []}, {},
                                [f"{IT} does not hold the certificate in LECTERN_SIGN_IDENTITY. Edit the profile, choose that certificate, and download it again."]),
    "damaged": ({}, {"DAMAGED": "1"}, [f"{IT} can't be read. Download it again from Apple's developer website."]),
    "missing": ({}, {"LECTERN_PROVISIONING_PROFILE": "/nowhere"}, ["The file in LECTERN_PROVISIONING_PROFILE can't be read: /nowhere"]),
    "without-an-identity": ({}, {"LECTERN_SIGN_IDENTITY": None}, ["LECTERN_PROVISIONING_PROFILE is set and LECTERN_SIGN_IDENTITY is not. A profile only works with a certificate it holds."]),
    "with-an-unknown-identity": ({}, {"LECTERN_SIGN_IDENTITY": "Nobody"}, ["The identity in LECTERN_SIGN_IDENTITY is not in the keychain, or its certificate is not valid. See: security find-identity -v -p codesigning"]),
    "with-two-identities": ({}, {"LECTERN_SIGN_IDENTITY": "Test"}, ["LECTERN_SIGN_IDENTITY fits more than one identity in the keychain. Use the long number in front of the right one: security find-identity -v -p codesigning"]),
    "of-developer-id-for-development": ({"allows": {f"{ICLOUD}container-environment": ["Development", "Production"]}}, {"LECTERN_CLOUD_ENVIRONMENT": "Development"},
                                        [f"{IT} is not a development one, and only those can use the Development environment."]),
    "that-development-needs": ({}, {"LECTERN_CLOUD_ENVIRONMENT": "Development", "LECTERN_PROVISIONING_PROFILE": None},
                               ["LECTERN_CLOUD_ENVIRONMENT is Development, which needs a development profile in LECTERN_PROVISIONING_PROFILE."]),
    "for-an-unknown-environment": ({}, {"LECTERN_CLOUD_ENVIRONMENT": "production"}, ["LECTERN_CLOUD_ENVIRONMENT is Production or Development, not production."]),
}.items():
    case("signing", f"refuses-a-profile-{name}", args=spec)(profile_refused)


def signed_with_cloud(box: Box) -> Path:
    """The small app with a profile inside, and a codesign that says all is well: $BED_ASKS holds what each program asks for."""
    certificate_made(box, "mine")
    certificate_made(box, "other")
    app = small_app(box)
    for key, value in (("CFBundleIdentifier", BUNDLE_ID), ("LecternCloudContainer", CONTAINER)):
        box.run(["/usr/bin/plutil", "-replace", key, "-string", value, app / "Contents/Info.plist"])
    shutil.copy(app / "Contents/MacOS/Small", app / "Contents/MacOS/Other")
    shutil.copy(profile_made(box), app / "Contents/embedded.provisionprofile")
    (box.root / "asks").mkdir()
    (box.root / "asks/Small").write_bytes(plistlib.dumps(ASKS))
    stub(box, "codesign", f"""asks={box.root}/asks/${{@[-1]:t}}
if [[ $* == *--entitlements* ]]; then [[ ! -f $asks ]] || cat $asks; exit 0; fi
for o in "$@"; do [[ $o == --extract-certificates=* ]] && cp {box.root}/${{SIGNER:-mine}}.cer "${{o#*=}}0"; done
[[ $* == *--extract* || $* == *--verify* ]] && exit 0
print -u2 "Executable=x\nCodeDirectory v=20500 size=1 flags=0x10000(runtime) hashes=1+1 location=embedded"
print -u2 "Timestamp=1 Jan 2027 at 10:00:00\nTeamIdentifier={TEAM_ID}\nSealed Resources=none" """)
    return app


@case("signing", "check-accepts-the-link")
def accepts_link(box: Box):
    "The check accepts an app whose profile allows what it asks for, and says that it has the link."
    said = box.run([CHECK, signed_with_cloud(box)]).stdout.splitlines()
    same(said[1:], ["It can link to the iPhone and iPad: its provisioning profile allows the iCloud container."], "what it says")


def link_refused(box: Box, given: dict, says: list[str]):
    "The check refuses an app that macOS would end at launch, or that would use the wrong iCloud."
    app = signed_with_cloud(box)
    embedded = app / "Contents/embedded.provisionprofile"
    if "profile" in given:
        shutil.copy(profile_made(box, **given["profile"]), embedded)
    if "asks" in given:
        (box.root / "asks/Small").write_bytes(plistlib.dumps(given["asks"]))
    if "inside" in given:
        (box.root / "asks/Other").write_bytes(plistlib.dumps(given["inside"]))
        shutil.copy(embedded, app / "Contents/Resources/other.provisionprofile")
    if "without" in given:
        embedded.unlink()
    done = box.run([CHECK, app], env=given.get("env"), ok=False)
    same(sorted(line.strip().removeprefix("Contents/MacOS/Small (arm64): ") for line in done.stderr.splitlines()[1:]), sorted(says), "what is wrong")


for name, spec in {
    "without-a-profile": ({"without": 1}, ["asks for iCloud without a provisioning profile, so macOS would not open the app"]),
    "with-only-a-profile": ({"asks": {"com.apple.security.device.audio-input": True}}, ["does not ask for iCloud, and there is a provisioning profile"]),
    "that-ended": ({"profile": {"ExpirationDate": datetime(2026, 1, 2)}}, [f"{IT} ended on 2026-01-02. Make a new one."]),
    "of-another-app": ({"profile": {"allows": {"com.apple.application-identifier": f"{PREFIX}.com.example.other"}}},
                       [f"{IT} is for com.example.other, and this app is {BUNDLE_ID}.",
                        f"The app's com.apple.application-identifier is {PREFIX}.{BUNDLE_ID}, and has to be {PREFIX}.com.example.other."]),
    "of-development": ({"asks": {**ASKS, f"{ICLOUD}container-environment": "Development"}},
                       [f"The app's {ICLOUD}container-environment is Development, and has to be Production."]),
    "of-another-team": ({"asks": {**ASKS, "com.apple.developer.team-identifier": "TEAM000002"}},
                        [f"The app's com.apple.developer.team-identifier is TEAM000002, and has to be {TEAM_ID}."]),
    "to-another-container": ({"asks": {**ASKS, f"{ICLOUD}container-identifiers": ["iCloud.com.example.other"]}},
                             [f"The app's {ICLOUD}container-identifiers is ['iCloud.com.example.other'], and has to be ['{CONTAINER}']."]),
    "with-another-certificate": ({"env": {"SIGNER": "other"}}, [f"{IT} does not hold the certificate that signed the app."]),
    "in-a-program-inside": ({"inside": ASKS}, ["Contents/MacOS/Other (arm64): has entitlements that only the app itself may have",
                                               "Contents/Resources/other.provisionprofile: a provisioning profile that is not the app's"]),
}.items():
    case("signing", f"check-refuses-a-link-{name}", args=spec)(link_refused)
