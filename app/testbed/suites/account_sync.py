"""The optional account: what the engine decides, against a server and folders that exist only in memory (account_sync_tests.swift)."""
import re

from bed import Box, case, expect, same

PARTS = ("basics", "edits", "deletions", "agreeing", "epochs", "records", "lies", "network", "memory", "cuts", "cuts-lost", "random", "random-restored")


def engine(box: Box, part: str):
    "One part of the engine's own checks."
    done = box.app("--selftest-account-sync", box.out, env={"LECTERN_ACCOUNT_PART": part}, ok=None)
    lines = done.stdout.splitlines()
    expect(lines and re.fullmatch(r"\d+ checks, \d+ failed", lines[-1]),
           f"the checks did not get to their end, exit {done.returncode}: {done.stdout[-300:]} {done.stderr[-300:]}")
    failed = [n for n, line in enumerate(lines) if line.startswith("FAIL")]
    # What went wrong in a random story is in the lines below it.
    same(["\n".join(lines[n:n + 12]) for n in failed], [], "failed checks")
    counted = sum(line.startswith("ok   ") for line in lines)
    expect(int(lines[-1].split()[0]) == counted > 0, f"not every check was counted: {lines[-1]}")
    same(done.returncode, 0, "exit code")


for name in PARTS:
    case("account_sync", f"engine-{name}", timeout=180, args=(name,))(engine)


@case("account_sync", "engine-parts")
def parts(box: Box):
    "Every part of those checks is run here, and a part that is not there is no success."
    said = box.app("--selftest-account-sync", box.out, env={"LECTERN_ACCOUNT_PART": "nothing"}, ok=False).stdout
    same(said.split("There are: ")[1].split(), list(PARTS), "the parts")
