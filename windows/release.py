#!/usr/bin/env python3
"""Releases Lectern for Windows: takes the installer GitHub built from a commit on main, signs it, publishes it, and then
gives it to people's Lecterns with docs/windows-update.json. windows/RELEASING.md has the steps around it.

    windows/release.py --make-key          once: the key that signs updates, outside the repository
    windows/release.py --public-key        its public half, which the app holds
    windows/release.py 0.1.1               checks everything and prints the commands. Changes nothing on GitHub
    windows/release.py 0.1.1 --publish     runs them, and publishes the feed last
    --commit <sha>   not the newest commit on main that the Windows tests built an installer from, but this one
    --prerelease     GitHub's page calls it a pre-release. The feed offers it all the same

Nothing on this computer goes into a release but the key: the version, the notes and the installer are those of the commit.
Whatever stops it, run the same command again: it goes on where it stopped. It needs git, gh and openssl, and runs on Linux.
"""
import argparse
import base64
import hashlib
import json
import os
import re
import shlex
import subprocess
import sys
import tempfile
import zipfile
from datetime import datetime, timezone
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
REPO = "Julian-Schwabecher/lectern"
API = f"repos/{REPO}"
WORKFLOW = "windows-tests.yml"
ARTIFACT = "Lectern-Setup"
FEED = "docs/windows-update.json"
FEED_URL = "https://julian-schwabecher.github.io/lectern/windows-update.json"
MIN_BUILD = 19041   # Windows 10 2004, as in setup/Lectern.iss
OUT = ROOT / "windows/setup/out/release"
KEY = Path(os.environ.get("LECTERN_WINDOWS_KEY") or Path.home() / ".config/lectern/windows-update-key.pem").absolute()
P256 = bytes.fromhex("3059301306072a8648ce3d020106082a8648ce3d030107034200")   # how every public key of this kind begins


def stop(why: str):
    raise SystemExit(f"Stopped: {why}")


def run(*command, data: bytes = None, env: dict = None, ok: bool = True) -> bytes:
    done = subprocess.run([str(c) for c in command], input=data, capture_output=True, cwd=ROOT, env={**os.environ, **(env or {})})
    if ok and done.returncode:
        stop(f"{shlex.join(str(c) for c in command[:4])} … failed:\n{done.stderr.decode(errors='replace').strip()}")
    return done.stdout if ok or not done.returncode else None


def git(*args, **more) -> str:
    said = run("git", *args, **more)
    return None if said is None else said.decode().strip()


def gh_json(path: str):
    return json.loads(run("gh", "api", path))


def numbers(version: str) -> list:
    return [int(part) for part in version.split(".")]


def sha256(path: Path) -> str:
    with path.open("rb") as file:
        return hashlib.file_digest(file, "sha256").hexdigest()


# ---------------------------------------------------------------- the key

def make_key():
    if ROOT in KEY.resolve().parents:
        stop(f"{KEY} is inside the repository, where it could be committed.")
    if KEY.exists():
        stop(f"{KEY} is there already. The Lecterns out there trust only that one, so it is never replaced.")
    made = run("openssl", "genpkey", "-algorithm", "EC", "-pkeyopt", "ec_paramgen_curve:P-256")
    KEY.parent.mkdir(parents=True, exist_ok=True, mode=0o700)
    with os.fdopen(os.open(KEY, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600), "wb") as file:
        file.write(made)
    print(f"The key is in {KEY}. Back it up now, as windows/RELEASING.md says. Its public half, for the app:")
    print(public_key())


def public_key() -> str:
    if not KEY.is_file():
        stop(f"there is no key in {KEY}. windows/release.py --make-key makes one; if there was one, put its backup there.")
    if KEY.stat().st_mode & 0o077:
        stop(f"others can read the key. Run: chmod 600 {shlex.quote(str(KEY))}")
    der = run("openssl", "pkey", "-in", KEY, "-pubout", "-outform", "DER")
    if not der.startswith(P256) or len(der) != 91:
        stop(f"{KEY} is not an ECDSA P-256 key.")
    return base64.b64encode(der).decode()


def signed_text(version: str, size: int, sha: str) -> bytes:
    """What the signature is over. The app puts the same lines together from the feed."""
    return "".join(f"{line}\n" for line in ("lectern-windows-update", 1, version, size, sha, MIN_BUILD)).encode()


def sign(text: bytes) -> str:
    return base64.b64encode(run("openssl", "dgst", "-sha256", "-sign", KEY, data=text)).decode()


# ---------------------------------------------------------------- what is on GitHub

def fetch() -> tuple:
    """main and website as they are on GitHub now."""
    git("fetch", "-q", "origin", *(f"+refs/heads/{b}:refs/remotes/origin/{b}" for b in ("main", "website")))
    main, site = (git("rev-parse", f"refs/remotes/origin/{b}") for b in ("main", "website"))
    if git("merge-base", "--is-ancestor", site, main, ok=False) is None:
        stop("website has commits that main lacks. Merge website into main first, or the next release of the Mac app can't be pushed.")
    return main, site


def file_at(commit: str, path: str) -> str:
    if not git("ls-tree", commit, "--", path):
        return None
    return run("git", "show", f"{commit}:{path}").decode("utf-8")


def is_out(site: str, version: str) -> bool:
    """Does the feed have this version? Stops when it has a newer one."""
    feed = file_at(site, FEED)
    if feed is None:
        return False
    listed = json.loads(feed)["version"]
    if numbers(listed) > numbers(version):
        stop(f"{version} is not newer than {listed}, which is out, so no Lectern would install it.")
    return listed == version


def tested_run(main: str, commit: str) -> dict:
    """The newest run of the Windows tests on main that built an installer, or the one of this commit. It has to have passed.
    A push that can't matter to Windows has a run too, which passes and builds nothing: that one is passed over."""
    found = gh_json(f"{API}/actions/workflows/{WORKFLOW}/runs?branch=main&per_page=50" + (f"&head_sha={commit}" if commit else ""))
    # A fork's branch may be called main too, and its pull request has runs here.
    runs = [r for r in found["workflow_runs"] if r["head_branch"] == "main" and r["event"] in ("push", "workflow_dispatch")
            and (r["head_repository"] or {}).get("full_name") == REPO and (not commit or r["head_sha"] == commit)]
    if not runs:
        stop(f"the Windows tests have not run on main for {commit or 'any commit'}.")
    for newest in runs:
        if newest["conclusion"] != "success":
            stop(f"the Windows tests of {newest['head_sha'][:9]} have not passed ({newest['conclusion'] or newest['status']}): {newest['html_url']}")
        if git("merge-base", "--is-ancestor", newest["head_sha"], main, ok=False) is None:
            stop(f"{newest['head_sha'][:9]} is not on main.")
        if installers(newest):
            return newest
    stop(f"no Windows tests of {commit[:9] if commit else 'main'} have an installer. Start them: gh workflow run {WORKFLOW} --ref main")


def installers(tests: dict) -> list:
    """The installers a run built, the newest last. GitHub keeps the files for 14 days and lists them longer."""
    listed = gh_json(f"{API}/actions/runs/{tests['id']}/artifacts?per_page=100")["artifacts"]
    return sorted((a for a in listed if a["name"] == ARTIFACT), key=lambda a: a["created_at"])


def release_of(tag: str) -> dict:
    """The release with this tag, also a draft, or None."""
    return next((r for r in gh_json(f"{API}/releases?per_page=100") if r["tag_name"] == tag), None)


def check_tag(tag: str, commit: str, must: bool = False):
    there = (git("ls-remote", "origin", f"refs/tags/{tag}") or "").split("\t")[0]
    if (there or must) and there != commit:
        stop(f"the tag {tag} is on {there[:9] or 'nothing'}, not on {commit[:9]}. Release a higher version.")


def has_only(release: dict, name: str, size: int, sha: str) -> bool:
    return [(a["name"], a["state"], a["size"], a["digest"]) for a in release["assets"]] == [(name, "uploaded", size, f"sha256:{sha}")]


def download(tests: dict, name: str) -> Path:
    """The installer of this run, once GitHub's checksum for it is right."""
    found = [a for a in installers(tests) if not a["expired"]]
    if not found:
        stop(f"GitHub no longer has the installer of {tests['html_url']} (it keeps one for 14 days). Run those tests again.")
    want = found[-1]["digest"]
    OUT.mkdir(parents=True, exist_ok=True)
    packed = OUT / f"{ARTIFACT}.zip"
    if not packed.exists() or f"sha256:{sha256(packed)}" != want:
        print("Downloading the installer from GitHub …", flush=True)
        with packed.open("wb") as file:
            if subprocess.run(["gh", "api", f"{API}/actions/artifacts/{found[-1]['id']}/zip"], stdout=file).returncode:
                stop("the installer could not be downloaded.")
        if f"sha256:{sha256(packed)}" != want:
            stop("the download is not the file GitHub built: its checksum is another one.")
    with zipfile.ZipFile(packed) as z:
        if z.namelist() != [name]:
            stop(f"the tests built {', '.join(z.namelist())}, not {name}.")
        z.extract(name, OUT)
    return OUT / name


# ---------------------------------------------------------------- publishing

def publish_feed(version: str, feed: str):
    """One commit on website with the feed and nothing else, so that no unfinished page goes out with it, and its merge
    into main. Both are pushed or neither. The files on this computer stay as they are."""
    main, site = fetch()
    if is_out(site, version):
        return
    blob = git("hash-object", "-w", "--stdin", data=feed.encode())

    def commit(message: str, *parents: str) -> str:
        with tempfile.TemporaryDirectory() as folder:
            index = {"GIT_INDEX_FILE": f"{folder}/index"}
            git("read-tree", parents[0], env=index)
            git("update-index", "--add", "--cacheinfo", f"100644,{blob},{FEED}", env=index)
            tree = git("write-tree", env=index)
        return git("commit-tree", tree, *(arg for p in parents for arg in ("-p", p)), "-m", message)

    new_site = commit(f"Lectern for Windows {version} is out.", site)
    new_main = commit(f"Merge the update feed of Lectern for Windows {version}.", main, new_site)
    git("push", "-q", "--atomic", "origin", f"{new_site}:refs/heads/website", f"{new_main}:refs/heads/main")


def release(version: str, commit: str, publish: bool, prerelease: bool):
    if not re.fullmatch(r"(0|[1-9]\d*)(\.(0|[1-9]\d*)){2}", version):
        stop(f"{version} is not a version like 0.1.1.")
    tag, name = f"windows-v{version}", f"Lectern-Setup-{version}.exe"
    main, site = fetch()
    if is_out(site, version):
        print(f"Lectern for Windows {version} is out already, and so is its feed. There is nothing to do.")
        return
    if commit:
        commit = git("rev-parse", "-q", "--verify", f"{commit}^{{commit}}", ok=False) or stop(f"there is no commit {commit}.")
    tests = tested_run(main, commit)
    commit = tests["head_sha"]

    built = re.search(r"<Version>([^<]+)</Version>", file_at(commit, "windows/app/Directory.Build.props") or "")
    if not built or built[1] != version:
        stop(f"{commit[:9]} is version {built[1] if built else 'unknown'}, not {version}. The version is in windows/app/Directory.Build.props.")
    notes = (file_at(commit, f"windows/releases/{version}.md") or "").strip()
    if notes.partition("\n")[0] != f"# Lectern for Windows {version}" or not notes.partition("\n")[2].strip() or "TODO" in notes:
        stop(f"windows/releases/{version}.md in {commit[:9]} has to begin with “# Lectern for Windows {version}”, say something, and have no TODO.")
    public = public_key()
    if git("grep", "-qF", "-e", public, commit, "--", "windows/app", ok=False) is None:
        stop(f"the app in {commit[:9]} does not hold the public half of your key, so it could never install the update after this one.")
    check_tag(tag, commit)

    installer = download(tests, name)
    size, sha = installer.stat().st_size, sha256(installer)
    there = release_of(tag)
    if there and not there["draft"] and not has_only(there, name, size, sha):
        stop(f"{tag} is published with other files than the ones built from {commit[:9]}. Release a higher version.")
    if there and there["draft"] and {a["name"] for a in there["assets"]} - {name}:
        stop(f"the draft of {tag} has files that don't belong to it. Look at it on GitHub.")

    text = signed_text(version, size, sha)
    feed = {"format": 1, "version": version, "published": datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ"),
            "url": f"https://github.com/{REPO}/releases/download/{tag}/{name}", "size": size, "sha256": sha,
            "min_build": MIN_BUILD, "notes": notes, "signature": sign(text)}
    notes_file = OUT / f"{version}.md"
    notes_file.write_text(notes + "\n", "utf-8")
    print(f"Lectern for Windows {version} from {commit}\n  tests    {tests['html_url']}\n  file     {installer}\n  size     {size}\n  SHA-256  {sha}")

    # A draft first: nobody sees the release before its file is there and right. --latest=false every time, because
    # "latest" is the Mac's.
    create = ["gh", "release", "create", tag, "--repo", REPO, "--draft", "--latest=false", "--target", commit,
              "--title", f"Lectern for Windows {version}", "--notes-file", str(notes_file)]
    upload = ["gh", "release", "upload", tag, str(installer), "--repo", REPO, "--clobber"]
    show = ["gh", "release", "edit", tag, "--repo", REPO, "--draft=false", "--latest=false", "--target", commit,
            f"--prerelease={str(prerelease).lower()}"]
    todo = [create, upload, show] if not there else [upload, show] if there["draft"] else []
    if not publish:
        (OUT / "windows-update.json").write_text(json.dumps(feed, indent=2, ensure_ascii=False) + "\n", "utf-8")
        print("\nNothing is published. With --publish this runs, and then the feed goes to website and main:")
        for command in todo:
            print("  " + shlex.join(command))
        return
    for command in todo:
        print("  " + shlex.join(command), flush=True)
        if command is show and not has_only(release_of(tag) or {"assets": []}, name, size, sha):
            stop(f"the file in the draft of {tag} is not the one that was signed. Run this again.")
        run(*command)

    there = release_of(tag)
    if not there or there["draft"] or not has_only(there, name, size, sha):
        stop(f"{tag} is not public with its file, so the feed stays as it is. Run this again.")
    check_tag(tag, commit, must=True)
    latest = gh_json(f"{API}/releases/latest")["tag_name"]
    if not re.fullmatch(r"v[\d.]+", latest):
        stop(f"GitHub calls {latest} the latest release, which has to be the Mac's. Run gh release edit v<the Mac's version> --latest and then this again.")
    feed["published"] = there["published_at"]
    publish_feed(version, json.dumps(feed, indent=2, ensure_ascii=False) + "\n")
    print(f"Lectern for Windows {version} is out. In a few minutes the feed has it: {FEED_URL}\nYour own main is behind now: git pull")


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("version", nargs="?")
    parser.add_argument("--publish", action="store_true")
    parser.add_argument("--commit")
    parser.add_argument("--prerelease", action="store_true")
    parser.add_argument("--make-key", action="store_true")
    parser.add_argument("--public-key", action="store_true")
    args = parser.parse_args()
    if args.make_key:
        make_key()
    elif args.public_key:
        print(public_key())
    elif args.version:
        release(args.version, args.commit, args.publish, args.prerelease)
    else:
        parser.error("say which version, like 0.1.1")


if __name__ == "__main__":
    main()
