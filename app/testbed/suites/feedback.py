"""Report a problem…: the form on GitHub gets a few facts about this Mac, and nothing about a lecture or a person.
The links of the Help menu are checked in app/selftest.sh, part feedback."""
from __future__ import annotations

import os
import plistlib
import pwd
import re
import socket
import subprocess
from urllib.parse import parse_qsl, unquote_plus, urlsplit

from bed import APP, Box, case, expect, same, tone
from suites.windows import drive, page


def asked(*cmd: str) -> str:
    """What macOS itself says, outside the sandbox and its fakes."""
    return subprocess.run(cmd, capture_output=True, text=True).stdout.strip()


@case("feedback", "says-nothing-about-a-lecture")
def says_nothing(box: Box):
    "Report a problem… beside a recording that failed opens the form with the version, macOS and the Mac. The recording, its class, its folder, the reason and the names of the person and the Mac stay here."
    file, reason = "2026-11-04 14.10 Calculus Secret Topic.m4a", "no speech recognised in Hidden Folder"
    box.write("meetings/Vocab/Calculus.txt", "@match: Calc, MATH101\n")
    tone(box.meetings / "Failed" / file, 1)
    box.json("caches/meeting-transcriber-failed.json", {file: {"reason": reason, "folder": "Hidden Folder"}})
    links = box.root / "links.txt"
    dumps = drive(box, "page Activity", "dump activity", "click Report a problem…", env={"LECTERN_TEST_LINKS": links})
    same(page(dumps["activity"], "Failed", "Accurate pass"), [file, f"Moved to Failed: {reason}", "Try again"], "Failed on the page with the button")

    opened = links.read_text(encoding="utf-8").splitlines() if links.exists() else []
    same(len(opened), 1, "how many links one click opens")
    link = urlsplit(opened[0])
    same(link._replace(query="").geturl(), "https://github.com/Julian-Schwabecher/lectern/issues/new", "the page")
    info = plistlib.loads((APP / "Info.plist").read_bytes())
    fields = parse_qsl(link.query, keep_blank_values=True)
    same(fields, [("template", "problem.yml"),
                  ("version", f"{info['CFBundleShortVersionString']} ({info['CFBundleVersion']})"),
                  ("macos", asked("/usr/bin/sw_vers", "-productVersion")),
                  ("mac", f"{asked('/usr/sbin/sysctl', '-n', 'machdep.cpu.brand_string')}, {round(int(asked('/usr/sbin/sysctl', '-n', 'hw.memsize')) / 2**30)} GB")],
         "the fields of the form")

    # The list above already leaves no room for these. They are named so that a field added to it one day cannot bring them in.
    told = set(re.findall(r"\w+", unquote_plus(link.query).lower()))
    private = set(re.findall(r"[a-z]{3,}", f"{file} {reason}".lower())) - {"m4a"}
    expect({"calculus", "secret", "topic", "hidden", "folder", "speech"} <= private, f"the words to look for: {private}")
    same(sorted(told & private), [], "words of the recording in the link")
    me = pwd.getpwuid(os.getuid())
    # Whole values only: an account may be called "mac", and that is also the name of a field.
    names = {me.pw_name, me.pw_gecos, socket.gethostname(), asked("/usr/sbin/scutil", "--get", "ComputerName"), asked("/usr/sbin/scutil", "--get", "LocalHostName")} - {""}
    same(sorted(names & {value for _, value in fields}), [], "names of the person and the Mac in the link")
