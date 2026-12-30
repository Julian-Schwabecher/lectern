#!/usr/bin/env python3
"""Does a provisioning profile let Lectern use iCloud? macOS ends an app at launch when its profile does not allow what its signature
asks for, so this is looked at before signing (sign.sh) and again in the signed app (check-signature.sh). Nothing is sent to Apple.

  icloud_profile.py sign  <profile> <bundle ID> <container> <environment> <identity> [<entitlements> <file to write>]
  icloud_profile.py check <profile> <bundle ID> <container> <the app's entitlements> <the certificate that signed it>

`sign` adds the iCloud entitlements to those in <entitlements>. Everything that is wrong is printed, one sentence a line, with exit 1.
What a profile holds: https://developer.apple.com/documentation/technotes/tn3125-inside-code-signing-provisioning-profiles
"""
from __future__ import annotations

import hashlib
import plistlib
import re
import subprocess
import sys
from datetime import datetime, timezone
from pathlib import Path

APP_ID, TEAM = "com.apple.application-identifier", "com.apple.developer.team-identifier"
CONTAINERS, SERVICES = "com.apple.developer.icloud-container-identifiers", "com.apple.developer.icloud-services"
ENVIRONMENT = "com.apple.developer.icloud-container-environment"


def read(path: str) -> dict:
    """The property list inside the profile, which is a signed message. Not with `security cms -D`: that leaves the certificate that signed
    the message in the login keychain. -noverify: whether Apple signed it is for macOS to say."""
    done = subprocess.run(["/usr/bin/openssl", "smime", "-verify", "-noverify", "-inform", "DER", "-in", path], capture_output=True)
    try:
        profile = plistlib.loads(done.stdout)
        profile["ExpirationDate"].date(), profile["Entitlements"].items()
        return profile
    except Exception:
        raise SystemExit("The provisioning profile can't be read. Download it again from Apple's developer website.")


def listed(value) -> list:
    """An entitlement that a profile gives as one value or as several."""
    return value if isinstance(value, list) else [] if value is None else [value]


def wrong(profile: dict, bundle_id: str, container: str, environment: str) -> list[str]:
    """Why an app with this bundle ID may not use this container with this profile."""
    allows, says = profile["Entitlements"], []
    ends = profile["ExpirationDate"]
    if ends <= datetime.now(timezone.utc).replace(tzinfo=None):
        says.append(f"The provisioning profile ended on {ends:%Y-%m-%d}. Make a new one.")
    for_everyone = profile.get("ProvisionsAllDevices") is True and not profile.get("ProvisionedDevices")
    if environment == "Production" and not for_everyone:
        says.append("The provisioning profile is not a Developer ID one, so the app would open on no other Mac.")
    if environment == "Development" and not profile.get("ProvisionedDevices"):
        says.append("The provisioning profile is not a development one, and only those can use the Development environment.")
    app_id = str(allows.get(APP_ID, ""))
    allowed = app_id.partition(".")[2]
    if not allowed:
        says.append("The provisioning profile is not for a Mac app.")
    elif "*" in allowed:
        says.append(f"The provisioning profile is for all apps that fit {allowed}. iCloud needs one for {bundle_id} alone.")
    elif allowed != bundle_id:
        says.append(f"The provisioning profile is for {allowed}, and this app is {bundle_id}.")
    if not allows.get(TEAM):
        says.append("The provisioning profile names no team.")
    if container not in listed(allows.get(CONTAINERS)):
        says.append(f"The provisioning profile does not allow the iCloud container {container}. Assign it to the App ID, then make the profile again.")
    if not {"*", "CloudKit"} & set(listed(allows.get(SERVICES))):
        says.append("The provisioning profile does not allow CloudKit. Turn on iCloud with CloudKit for the App ID, then make the profile again.")
    if environment not in listed(allows.get(ENVIRONMENT)):
        says.append(f"The provisioning profile does not allow the {environment} environment of iCloud.")
    return says


def entitlements(profile: dict, container: str, environment: str) -> dict:
    """What the app's signature has to ask for. The team and the App ID's prefix, which can differ from it, are the profile's."""
    allows = profile["Entitlements"]
    return {APP_ID: allows.get(APP_ID), TEAM: allows.get(TEAM), CONTAINERS: [container], SERVICES: ["CloudKit"], ENVIRONMENT: environment}


def holds(profile: dict, sha1: str) -> bool:
    return sha1 in {hashlib.sha1(c).hexdigest().upper() for c in profile.get("DeveloperCertificates", [])}


def signer(identity: str) -> str:
    """The SHA-1 of the certificate that codesign takes for this name or number."""
    said = subprocess.run(["security", "find-identity", "-v", "-p", "codesigning"], capture_output=True, text=True).stdout
    found = {sha1.upper() for sha1, name in re.findall(r'^\s*\d+\) ([0-9A-Fa-f]{40}) "(.*)"', said, re.M)
             if identity.upper() == sha1.upper() or identity in name}
    if not found:
        raise SystemExit("The identity in LECTERN_SIGN_IDENTITY is not in the keychain, or its certificate is not valid. See: security find-identity -v -p codesigning")
    if len(found) > 1:
        raise SystemExit("LECTERN_SIGN_IDENTITY fits more than one identity in the keychain. Use the long number in front of the right one: "
                         "security find-identity -v -p codesigning")
    return found.pop()


def sign(path: str, bundle_id: str, container: str, environment: str, identity: str, base: str = "", out: str = "") -> list[str]:
    profile = read(path)
    says = wrong(profile, bundle_id, container, environment)
    if not holds(profile, signer(identity)):
        says.append("The provisioning profile does not hold the certificate in LECTERN_SIGN_IDENTITY. Edit the profile, choose that certificate, and download it again.")
    if out and not says:
        with open(out, "wb") as f:
            plistlib.dump({**plistlib.loads(Path(base).read_bytes()), **entitlements(profile, container, environment)}, f)
    return says


def check(path: str, bundle_id: str, container: str, claimed: str, certificate: str) -> list[str]:
    profile = read(path)
    says = wrong(profile, bundle_id, container, "Production")
    asks = plistlib.loads(Path(claimed).read_bytes())
    for key, value in entitlements(profile, container, "Production").items():
        if asks.get(key) != value:
            says.append(f"The app's {key} is {asks.get(key, 'missing')}, and has to be {value}.")
    # Without a certificate the app is signed ad hoc, which check-signature.sh says already.
    if Path(certificate).exists() and not holds(profile, hashlib.sha1(Path(certificate).read_bytes()).hexdigest().upper()):
        says.append("The provisioning profile does not hold the certificate that signed the app.")
    return says


if __name__ == "__main__":
    problems = {"sign": sign, "check": check}[sys.argv[1]](*sys.argv[2:])
    if problems:
        raise SystemExit("\n".join(problems))
