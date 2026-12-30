"""When a built app may be used again: only when nothing that goes into it has changed (build.sh --inputs, ci-build.sh)."""
import os
import re
import shutil
from pathlib import Path

from bed import APP, REPO, Box, case, expect, same


def listed(text: str) -> set[str]:
    return {line.split("  ", 1)[1].removeprefix("./") for line in text.splitlines()}


def repo_copy(box: Box) -> Path:
    """The files the app is built from, and some it is not built from, in the sandbox."""
    repo = box.root / "repo"
    for name in listed(box.run([APP / "build.sh", "--inputs"]).stdout) | {"README.md", "app/testbed.sh", "app/release.sh", "app/testbed/run.py", "app/testbed/bed.py"}:
        (repo / name).parent.mkdir(parents=True, exist_ok=True)
        shutil.copy(REPO / name, repo / name)
    return repo


@case("building", "inputs-that-change")
def inputs_change(box: Box):
    "Whatever goes into the app counts when it is edited, added, taken away or gets another mode, and tests and texts do not."
    repo = repo_copy(box)
    inputs = lambda: box.run(["/bin/zsh", repo / "app/build.sh", "--inputs"]).stdout
    before = inputs()
    for name in ("app/main.swift", "app/Info.plist", "app/icon/Lectern.icns", "app/icon/tiles/11/navy-dark.png", "app/icon/palettes.tsv", "transcribe_meetings.py",
                 "models.json", "watchdog.sh", "tools/embed.swift", "app/sign.sh", "app/entitlements/Lectern.entitlements", "app/build.sh", "app/ci-build.sh"):
        path = repo / name
        was, mode = path.read_bytes(), path.stat().st_mode
        path.write_bytes(was + b"\n")
        expect(inputs() != before, f"{name} was edited and does not count")
        path.write_bytes(was)
        path.chmod(mode ^ 0o100)
        expect(inputs() != before, f"{name} has another mode and does not count")
        path.chmod(mode)
        if name != "app/build.sh":   # which makes the list
            path.unlink()
            expect(inputs() != before, f"{name} is gone and does not count")
        path.write_bytes(was)
        path.chmod(mode)
        same(inputs(), before, f"the list with {name} as it was")
    for name in ("app/new.swift", "new.py", "new folder/a file"):
        path = box.write(f"repo/{name}", "new")
        expect(name in listed(inputs()), f"{name} is new and does not count")
        path.unlink()
    (repo / "app/linked.swift").symlink_to("main.swift")
    expect("app/linked.swift" in listed(inputs()), "a link does not count")
    (repo / "app/linked.swift").unlink()
    for name in ("README.md", "docs/new.md", "app/testbed/suites/new.py", "app/testdata/new.json", "app/testbed.sh", "app/release.sh",
                 "app/build/Lectern.app/Contents/Info.plist", ".github/workflows/mac-tests.yml", "app/__pycache__/x.pyc", "app/icon/.DS_Store"):
        box.write(f"repo/{name}", "changed")
        same(inputs(), before, f"the list after a change to {name}")


@case("building", "every-file-build-sh-names-counts")
def named_files_count(box: Box):
    "Every file of the repo that build.sh, sign.sh and ci-build.sh name is one of the inputs."
    counts = listed(box.run([APP / "build.sh", "--inputs"]).stdout)
    folders = {str(parent) for name in counts for parent in Path(name).parents}
    named = set()
    for script in ("build.sh", "sign.sh", "ci-build.sh"):
        for root, name in re.findall(r"\$\{?(HERE|ROOT)\}?/([\w.][\w./-]*)", (APP / script).read_text()):
            named.add(f"app/{name}" if root == "HERE" else name)
    bundled = re.search(r"^for f in (.+); do$", (APP / "build.sh").read_text(), re.M)
    named |= set(bundled[1].split())
    expect({"app/main.swift", "app/icon/tiles/11", "tools/embed.swift", "transcribe_meetings.py"} <= named, f"it only found {sorted(named)}")
    # What the build makes, and the speech tool, which GitHub's Macs do without.
    missing = {n for n in named - counts - folders if not f"{n}/".startswith(("app/build/", "vendor/"))}
    same(sorted(missing), [], "files that are named and do not count")


@case("building", "app-from-other-code-is-not-tested")
def other_code(box: Box):
    "The test bed takes an app only when it was built from the files as they are, whatever the times of the files say."
    repo = repo_copy(box)
    said = lambda: box.run(["/usr/bin/python3", "-c", "import run; print(run.stale_build())"], cwd=repo / "app/testbed").stdout.strip()
    same(said(), "The app is not built.", "without an app")
    box.write("repo/app/build/Lectern.app/Contents/MacOS/Lectern", "")
    same(said(), "Nothing says what the app was built from.", "with an app of before the list")
    box.write("repo/app/build/Lectern.app.inputs", box.run(["/bin/zsh", repo / "app/build.sh", "--inputs"]).stdout)
    same(said(), "", "with an app of this code, older than the files")
    main = repo / "app/main.swift"
    times = main.stat()
    main.write_text(main.read_text() + "\n")
    os.utime(main, (0, times.st_mtime))
    same(said(), "The build is older than app/main.swift.", "after an edit that kept the time")
    (repo / "models.py").unlink()
    same(said(), "The build is older than app/main.swift, models.py.", "after a file was taken away")
