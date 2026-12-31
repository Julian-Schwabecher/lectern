#!/usr/bin/env python3
"""Tests windows/release.py from end to end with a key of its own, a repository of its own, and a stand-in for gh. Nothing leaves this
computer. It needs git and openssl:  python3 windows/test_release.py
"""
import base64
import hashlib
import io
import json
import os
import shutil
import subprocess
import sys
import tempfile
import unittest
import zipfile
from pathlib import Path

HERE = Path(__file__).resolve().parent
R = "Julian-Schwabecher/lectern"
FEED = "docs/windows-update.json"

# GitHub as far as release.py asks it. Its state is a file, and "break" there names a command that fails.
GH = r'''#!/usr/bin/env python3
import hashlib, json, os, subprocess, sys
from pathlib import Path
home = Path(os.environ["GH_HOME"]); file = home / "state.json"; state = json.loads(file.read_text())
args = sys.argv[1:]
def answer(value): print(json.dumps(value)); sys.exit()
if args[0] == "api":
    path = args[1].removeprefix("repos/Julian-Schwabecher/lectern/")
    if path.startswith("actions/workflows/windows-tests.yml/runs?branch=main"):
        sha = path.partition("head_sha=")[2]
        answer({"workflow_runs": [r for r in state["runs"] if not sha or r["head_sha"] == sha]})
    if path.startswith("actions/runs/"): answer({"artifacts": state["artifacts"] if path.startswith("actions/runs/7/") else []})
    if path.startswith("actions/artifacts/"): sys.stdout.buffer.write((home / "artifact.zip").read_bytes()); sys.exit()
    if path.startswith("releases?"): answer(state["releases"])
    if path == "releases/latest": answer({"tag_name": state["latest"]})
    sys.exit(f"unknown: {path}")
with (home / "calls").open("a") as calls: calls.write(" ".join(args) + "\n")
what, tag, flags = args[1], args[2], args[3:]
if state["break"] == what: sys.exit("HTTP 502")
release = next((r for r in state["releases"] if r["tag_name"] == tag), None)
if what == "create":
    assert release is None and "--draft" in flags
    state["releases"].insert(0, {"tag_name": tag, "draft": True, "prerelease": False, "assets": [], "published_at": None})
elif what == "upload":
    data = Path(flags[0]).read_bytes()
    if state["break"] == "bytes": data += b"!"
    release["assets"] = [{"name": Path(flags[0]).name, "state": "uploaded", "size": len(data), "digest": "sha256:" + hashlib.sha256(data).hexdigest()}]
elif what == "edit":
    release.update(draft=False, prerelease="--prerelease=true" in flags, published_at="2027-01-02T03:04:05Z")
    subprocess.run(["git", "-C", home / "github.git", "tag", tag, flags[flags.index("--target") + 1]], check=True)
    if "--latest=false" not in flags: state["latest"] = tag
file.write_text(json.dumps(state))
if state["break"] == "after-" + what: sys.exit("the connection was lost")
'''


# ---- ECDSA P-256 by hand, so that openssl is not its own witness

P = 2**256 - 2**224 + 2**192 + 2**96 - 1
N = 0xFFFFFFFF00000000FFFFFFFFFFFFFFFFBCE6FAADA7179E84F3B9CAC2FC632551
G = (0x6B17D1F2E12C4247F8BCE6E563A440F277037D812DEB33A0F4A13945D898C296, 0x4FE342E2FE1A7F9B8EE7EB4A7C0F9E162BCE33576B315ECECBB6406837BF51F5)


def add(a, b):
    if a is None or b is None:
        return a or b
    if a[0] == b[0] and (a[1] + b[1]) % P == 0:
        return None
    slope = (3 * a[0] ** 2 - 3) * pow(2 * a[1], -1, P) if a == b else (b[1] - a[1]) * pow(b[0] - a[0], -1, P)
    x = (slope * slope - a[0] - b[0]) % P
    return x, (slope * (a[0] - x) - a[1]) % P


def times(k, point):
    total = None
    while k:
        if k & 1:
            total = add(total, point)
        point, k = add(point, point), k >> 1
    return total


def by_hand(public: bytes, text: bytes, signature: bytes) -> bool:
    key = int.from_bytes(public[-64:-32], "big"), int.from_bytes(public[-32:], "big")
    assert signature[0] == 0x30 and signature[1] == len(signature) - 2 and signature[2] == 2
    r = int.from_bytes(signature[4:4 + signature[3]], "big")
    rest = signature[4 + signature[3]:]
    assert rest[0] == 2 and rest[1] == len(rest) - 2
    s = int.from_bytes(rest[2:], "big")
    w = pow(s, -1, N)
    point = add(times(int.from_bytes(hashlib.sha256(text).digest(), "big") * w % N, G), times(r * w % N, key))
    return 0 < r < N and 0 < s < N and point is not None and point[0] % N == r


class Release(unittest.TestCase):
    def setUp(self):
        self.box = Path(tempfile.mkdtemp(prefix="lectern-release-"))
        self.addCleanup(shutil.rmtree, self.box)
        self.repo, self.key = self.box / "repo", self.box / "home/key.pem"
        (self.box / "bin").mkdir()
        (self.box / "bin/gh").write_text(GH)
        (self.box / "bin/gh").chmod(0o755)
        self.env = {"PATH": f"{self.box / 'bin'}:{os.environ['PATH']}", "HOME": str(self.box), "GH_HOME": str(self.box), "LECTERN_WINDOWS_KEY": str(self.key),
                    "GIT_CONFIG_GLOBAL": "/dev/null", "GIT_CONFIG_SYSTEM": "/dev/null", "PYTHONDONTWRITEBYTECODE": "1",
                    **{f"GIT_{who}_{what}": "test@example.com" for who in ("AUTHOR", "COMMITTER") for what in ("NAME", "EMAIL")}}
        self.git("init", "-q", "--bare", "-b", "main", self.box / "github.git", at=self.box)
        self.git("init", "-q", "-b", "main", self.repo, at=self.box)
        self.git("remote", "add", "origin", self.box / "github.git")
        (self.repo / "windows").mkdir()
        shutil.copy(HERE / "release.py", self.repo / "windows")
        self.made = self.release("--make-key")
        self.public = self.release("--public-key").strip()
        self.write("docs/index.html", "the website")
        self.write("docs/appcast.xml", "the Mac's feed")
        self.write("windows/app/Update.cs", f'const string Key = "{self.public}";')
        self.commit("one")
        self.git("push", "-q", "origin", "HEAD:main", "HEAD:website")
        self.state = {"runs": [], "artifacts": [], "releases": [], "latest": "v0.0.22", "break": ""}
        self.tested = self.version("0.1.1")
        self.write("docs/guide.html", "about a Lectern for the Mac that is not out")   # main goes on after the tests
        self.commit("unfinished")
        self.git("push", "-q", "origin", "HEAD:main")

    def git(self, *args, at=None):
        return subprocess.run(["git", *map(str, args)], cwd=at or self.repo, env=self.env, check=True, capture_output=True, text=True).stdout.strip()

    def github(self, *args):
        return self.git(*args, at=self.box / "github.git")

    def write(self, path, text):
        (self.repo / path).parent.mkdir(parents=True, exist_ok=True)
        (self.repo / path).write_text(text)

    def commit(self, message):
        self.git("add", "-A")
        self.git("commit", "-qm", message)
        return self.git("rev-parse", "HEAD")

    def version(self, version, notes=None, **run):
        """A version on main whose installer GitHub has built."""
        self.write("windows/app/Directory.Build.props", f"<Project><Version>{version}</Version></Project>")
        self.write(f"windows/releases/{version}.md", notes or f"# Lectern for Windows {version}\n\n- “Quotes”, ünd <b> & more\n")
        sha = self.commit(version)
        self.git("push", "-q", "origin", "HEAD:main")
        self.state["runs"].insert(0, {"id": 7, "head_sha": sha, "head_branch": "main", "event": "push", "conclusion": "success", "status": "completed",
                                      "html_url": "https://github.com/run/7", "head_repository": {"full_name": R}, **run})
        self.installer = f"MZ the installer of {version}".encode() * 1000
        self.artifact(f"Lectern-Setup-{version}.exe")
        return sha

    def artifact(self, name):
        packed = io.BytesIO()
        with zipfile.ZipFile(packed, "w") as z:
            z.writestr(name, self.installer)
        (self.box / "artifact.zip").write_bytes(packed.getvalue())
        self.state["artifacts"] = [{"id": 9, "name": "Lectern-Setup", "expired": False, "created_at": "2027-01-01T00:00:00Z",
                                    "digest": "sha256:" + hashlib.sha256(packed.getvalue()).hexdigest()}]
        self.save()

    def save(self, **change):
        self.state.update(change)
        (self.box / "state.json").write_text(json.dumps(self.state))

    def load(self):
        self.state = json.loads((self.box / "state.json").read_text())
        return self.state

    def release(self, *args, stops=None):
        done = subprocess.run([sys.executable, self.repo / "windows/release.py", *args], env=self.env, capture_output=True, text=True, cwd=self.box)
        if stops is None:
            self.assertEqual(done.returncode, 0, done.stderr)
        else:
            self.assertEqual(done.returncode, 1, done.stdout + done.stderr)
            self.assertIn(stops, done.stderr)
            self.assertNotIn("Traceback", done.stderr)
        return done.stdout

    def calls(self):
        return (self.box / "calls").read_text().splitlines() if (self.box / "calls").exists() else []

    def heads(self):
        return self.github("for-each-ref", "--format=%(refname) %(objectname)")

    def refused(self, says, *args):
        """It stops before it changes anything on GitHub."""
        before, calls = self.heads(), self.calls()
        self.release("0.1.1", "--publish", *args, stops=says)
        self.assertEqual((self.heads(), self.calls()), (before, calls))

    def feed(self):
        return json.loads(self.github("show", f"website:{FEED}"))

    def is_whole(self, version="0.1.1"):
        """The release is out, right, and in the feed, and nothing else went out with it."""
        feed, state = self.feed(), self.load()
        sha = hashlib.sha256(self.installer).hexdigest()
        name = f"Lectern-Setup-{version}.exe"
        self.assertEqual({k: v for k, v in feed.items() if k != "signature"}, {
            "format": 1, "version": version, "published": "2027-01-02T03:04:05Z", "url": f"https://github.com/{R}/releases/download/windows-v{version}/{name}",
            "size": len(self.installer), "sha256": sha, "min_build": 19041, "notes": f"# Lectern for Windows {version}\n\n- “Quotes”, ünd <b> & more"})
        self.assertTrue(self.vouched(feed))
        self.assertEqual([(r["tag_name"], r["draft"], r["assets"][0]["digest"]) for r in state["releases"][:1]], [(f"windows-v{version}", False, f"sha256:{sha}")])
        self.assertEqual(state["latest"], "v0.0.22")
        self.assertEqual(self.github("diff", "--name-only", "website^", "website"), FEED)
        self.github("merge-base", "--is-ancestor", "website", "main")
        self.assertEqual(self.github("show", f"main:{FEED}"), self.github("show", f"website:{FEED}"))
        self.assertEqual(self.github("show", "main:docs/guide.html"), "about a Lectern for the Mac that is not out")
        self.assertNotIn("guide.html", self.github("ls-tree", "-r", "--name-only", "website"))

    def vouched(self, feed):
        """What the app does with the feed, by openssl and by hand. Both have to agree."""
        text = f"lectern-windows-update\n1\n{feed['version']}\n{feed['size']}\n{feed['sha256']}\n{feed['min_build']}\n".encode()
        public, signature = base64.b64decode(self.public), base64.b64decode(feed["signature"])
        for name, data in (("public.der", public), ("signature", signature), ("text", text)):
            (self.box / name).write_bytes(data)
        said = subprocess.run(["openssl", "dgst", "-sha256", "-verify", "public.der", "-keyform", "DER", "-signature", "signature", "text"], cwd=self.box, capture_output=True)
        self.assertEqual(said.returncode == 0, by_hand(public, text, signature))
        return said.returncode == 0

    # ---- the way it should go

    def test_release(self):
        before = self.heads()
        said = self.release("0.1.1")
        self.assertEqual((self.heads(), self.calls()), (before, []), "without --publish it changes something")
        self.assertIn(f"gh release create windows-v0.1.1 --repo {R} --draft --latest=false --target {self.tested}", said)
        self.release("0.1.1", "--publish")
        self.is_whole()
        self.assertEqual([c.split()[1] for c in self.calls()], ["create", "upload", "edit"])
        self.assertTrue(all("--latest=false" in c for c in self.calls() if " upload " not in c))
        self.assertEqual(self.github("rev-parse", "windows-v0.1.1"), self.tested)
        self.assertEqual(self.git("status", "--porcelain", "--untracked-files=no"), "")

    def test_again_and_the_next_one(self):
        self.release("0.1.1", "--publish")
        before, calls = self.heads(), self.calls()
        self.assertIn("nothing to do", self.release("0.1.1", "--publish"))
        self.assertEqual((self.heads(), self.calls()), (before, calls))
        self.git("pull", "-q", "origin", "main")
        self.load()
        self.version("0.1.2")
        self.release("0.1.2", "--publish", "--prerelease")
        self.is_whole("0.1.2")
        self.assertTrue(self.state["releases"][0]["prerelease"])
        self.refused("0.1.1 is not newer than 0.1.2")

    def test_goes_on_where_it_stopped(self):
        for at in ("create", "after-create", "upload", "after-upload", "edit", "after-edit"):
            with self.subTest(at):
                if self.calls():
                    self.doCleanups()
                    self.setUp()
                self.save(**{"break": at})
                self.release("0.1.1", "--publish", stops="failed")
                self.assertNotIn(FEED, self.github("ls-tree", "-r", "--name-only", "main"))
                self.load()
                self.save(**{"break": ""})
                self.release("0.1.1", "--publish")
                self.is_whole()

    def test_push_is_refused(self):
        hook = self.box / "github.git/hooks/update"
        hook.write_text('#!/bin/sh\n[ "$1" != refs/heads/main ]\n')
        hook.chmod(0o755)
        before = self.github("rev-parse", "main", "website")
        self.release("0.1.1", "--publish", stops="git push")
        self.assertEqual(self.github("rev-parse", "main", "website"), before, "only one of the two branches has the feed")
        hook.unlink()
        self.release("0.1.1", "--publish")
        self.is_whole()

    # ---- wrong version, wrong commit

    def test_version(self):
        self.version("0.1.2")
        self.refused("is version 0.1.2, not 0.1.1")
        for odd in ("0.1", "v0.1.1", "0.1.01", "0.1.1-beta"):
            self.release(odd, "--publish", stops="is not a version")
        self.release("0.1.1", "--publish", "--commit", self.tested[:12], stops="the tests built Lectern-Setup-0.1.2.exe, not Lectern-Setup-0.1.1.exe")
        self.artifact("Lectern-Setup-0.1.1.exe")
        self.release("0.1.1", "--publish", "--commit", self.tested[:12])   # an older commit, by name
        self.assertEqual(self.github("rev-parse", "windows-v0.1.1"), self.tested)

    def test_notes(self):
        for notes in ("# Lectern 0.1.1\n\n- One\n", "# Lectern for Windows 0.1.1\n", "# Lectern for Windows 0.1.1\n\nTODO\n"):
            self.version("0.1.1", notes)
            self.refused("has to begin with")

    def test_commit(self):
        self.refused("have not run on main", "--commit", self.git("rev-parse", "origin/main"))
        self.refused("there is no commit", "--commit", "abcdef123")
        run = self.state["runs"][0]
        for change, says in (({"conclusion": "failure"}, "have not passed (failure)"), ({"conclusion": None, "status": "in_progress"}, "have not passed (in_progress)"),
                             ({"event": "pull_request"}, "have not run on main"), ({"head_repository": {"full_name": "someone/lectern"}}, "have not run on main"),
                             ({"head_repository": None}, "have not run on main"), ({"head_branch": "other"}, "have not run on main")):
            self.save(runs=[{**run, **change}])
            self.refused(says)
        self.git("switch", "-qc", "aside", self.tested)
        self.write("windows/x", "x")
        self.save(runs=[{**run, "head_sha": self.commit("aside")}])
        self.refused("is not on main")

    def test_a_run_that_built_nothing(self):
        """After a push that can't matter to Windows, the newest run has passed without an installer."""
        idle = {**self.state["runs"][0], "id": 8, "head_sha": self.git("rev-parse", "origin/main")}
        self.save(runs=[idle])
        self.refused("have an installer")
        self.save(runs=[idle, {**self.state["runs"][0], "id": 7, "head_sha": self.tested}])
        self.refused("have an installer", "--commit", idle["head_sha"])
        self.release("0.1.1", "--publish")
        self.is_whole()
        self.assertEqual(self.github("rev-parse", "windows-v0.1.1"), self.tested)

    # ---- files that are not what they should be

    def test_tampered(self):
        whole = (self.box / "artifact.zip").read_bytes()
        (self.box / "artifact.zip").write_bytes(whole.replace(b"MZ", b"MX", 1))
        self.refused("its checksum is another one")
        (self.box / "artifact.zip").write_bytes(whole)
        self.save(**{"break": "bytes"})   # on its way up
        self.release("0.1.1", "--publish", stops="is not the one that was signed")
        self.assertTrue(self.load()["releases"][0]["draft"])
        self.save(**{"break": ""})
        self.release("0.1.1", "--publish")
        self.is_whole()
        feed = self.feed()
        for change in ({"version": "0.1.9"}, {"size": feed["size"] + 1}, {"sha256": "0" * 64}, {"min_build": 1}):
            self.assertFalse(self.vouched({**feed, **change}), change)

    def test_what_is_there_already(self):
        self.save(releases=[{"tag_name": "windows-v0.1.1", "draft": False, "assets": [{"name": "Lectern-Setup-0.1.1.exe", "state": "uploaded", "size": 1, "digest": "sha256:0"}]}])
        self.refused("is published with other files")
        self.save(releases=[], artifacts=[{**self.state["artifacts"][0], "expired": True}])
        self.refused("no longer has the installer")
        self.artifact("Lectern-Setup-0.1.1.exe")
        self.github("tag", "windows-v0.1.1", "main")
        self.refused("the tag windows-v0.1.1 is on")

    def test_latest_is_the_macs(self):
        self.save(latest="windows-v0.1.0")
        self.release("0.1.1", "--publish", stops="the latest release, which has to be the Mac's")
        self.assertNotIn(FEED, self.github("ls-tree", "-r", "--name-only", "website"))
        self.load()
        self.save(latest="v0.0.22")
        self.release("0.1.1", "--publish")
        self.is_whole()

    def test_website_has_more_than_main(self):
        self.git("switch", "-qc", "site", "origin/website")
        self.write("docs/index.html", "a repair")
        self.commit("repair")
        self.git("push", "-q", "origin", "HEAD:website")
        self.refused("website has commits that main lacks")

    # ---- the key

    def test_key(self):
        secret = self.key.read_text()
        self.assertEqual(self.key.stat().st_mode & 0o777, 0o600)
        self.assertIn(self.public, self.made)
        self.assertNotIn("PRIVATE", self.made + self.release("0.1.1"))
        self.release("--make-key", stops="is there already")
        self.assertEqual(self.key.read_text(), secret)
        self.key.chmod(0o640)
        self.refused("others can read the key")
        self.key.unlink()
        self.refused("there is no key")
        self.release("--make-key")
        self.refused("does not hold the public half")
        self.env["LECTERN_WINDOWS_KEY"] = str(self.repo / "key.pem")
        self.release("--make-key", stops="is inside the repository")
        self.assertFalse((self.repo / "key.pem").exists())


if __name__ == "__main__":
    unittest.main()
