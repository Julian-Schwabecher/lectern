"""When a built app may be used again: only when nothing that goes into it has changed (build.sh --inputs, ci-build.sh)."""
import os
import re
import shutil
from pathlib import Path

from bed import APP, ENGINE, REPO, Box, case, expect, same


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
    inputs = lambda: set(box.run(["/bin/zsh", repo / "app/build.sh", "--inputs"]).stdout.splitlines())
    before = inputs()
    names = {"app/main.swift", "app/Info.plist", "app/icon/Lectern.icns", "app/icon/tiles/11/navy-dark.png", "app/icon/palettes.tsv", "engine/transcribe_meetings.py",
             "engine/models.json", "engine/watchdog.sh", "tools/embed.swift", "tools/pdftext.swift", "app/sign.sh", "app/entitlements/Lectern.entitlements", "app/build.sh", "app/ci-build.sh"}
    # All of them at once: the list has a line for each file, so it says which one it missed.
    changed = lambda: listed("\n".join(before ^ inputs()))
    was = {name: (repo / name).read_bytes() for name in names}
    for name in names:
        (repo / name).write_bytes(was[name] + b"\n")
    same(sorted(changed()), sorted(names), "what counts as changed after an edit")
    for name in names:
        (repo / name).write_bytes(was[name])
        (repo / name).chmod((repo / name).stat().st_mode ^ 0o100)
    same(sorted(changed()), sorted(names), "what counts as changed after another mode")
    for name in names:
        (repo / name).chmod((repo / name).stat().st_mode ^ 0o100)
    same(inputs(), before, "the list with every file as it was")
    gone = names - {"app/build.sh"}   # which makes the list
    for name in gone:
        (repo / name).unlink()
    same(sorted(changed()), sorted(gone), "what counts as changed when files are gone")
    for name in gone:
        shutil.copy(REPO / name, repo / name)
    new = {"app/new.swift", "engine/new.py", "new.py", "new folder/a file"}
    for name in new:
        box.write(f"repo/{name}", "new")
    (repo / "app/linked.swift").symlink_to("main.swift")
    for name in ("README.md", "docs/new.md", "app/testbed/suites/new.py", "app/testdata/new.json", "app/testbed.sh", "app/release.sh", "ci-reports/testbed.log",
                 "app/build/Lectern.app/Contents/Info.plist", ".github/workflows/mac-tests.yml", "app/__pycache__/x.pyc", "app/icon/.DS_Store"):
        box.write(f"repo/{name}", "changed")
    same(sorted(changed()), sorted(new | {"app/linked.swift"}), "what counts of new files, and of changed tests and texts")


@case("building", "every-file-build-sh-names-counts")
def named_files_count(box: Box):
    "Every file of the repo that build.sh, sign.sh and ci-build.sh name is one of the inputs."
    counts = listed(box.run([APP / "build.sh", "--inputs"]).stdout)
    folders = {str(parent) for name in counts for parent in Path(name).parents}
    named = set()
    for script in ("build.sh", "sign.sh", "ci-build.sh"):
        for root, name in re.findall(r"\$\{?(HERE|ROOT|ENGINE)\}?/([\w.][\w./-]*)", (APP / script).read_text()):
            named.add({"HERE": "app/", "ROOT": "", "ENGINE": "engine/"}[root] + name)
    bundled = re.search(r"^for f in (.+); do$", (APP / "build.sh").read_text(), re.M)
    named |= {f"engine/{name}" for name in bundled[1].split()}
    expect({"app/main.swift", "app/icon/tiles/11", "tools/embed.swift", "tools/pdftext.swift", "engine/transcribe_meetings.py", "engine/install-agents.sh"} <= named, f"it only found {sorted(named)}")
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
    (repo / "engine/models.py").unlink()
    same(said(), "The build is older than app/main.swift, engine/models.py.", "after a file was taken away")


@case("building", "kept-app-is-checked")
def kept_app(box: Box):
    "GitHub's Macs take a kept app only when it is whole, signed and built from these files. Any other is built again."
    repo = box.root / "repo/app"
    (repo / "build").mkdir(parents=True)
    shutil.copy(APP / "ci-build.sh", repo)
    box.write("repo/app/build.sh", """#!/bin/zsh -f
case $1 in --inputs) print these files ;; --not-inputs) print docs ;; *) print BUILT; mkdir -p ${0:A:h}/build/Lectern.app; : > ${0:A:h}/build/Lectern.app.inputs ;; esac
""").chmod(0o755)
    app = box.root / "made/Lectern.app"
    (app / "Contents/MacOS").mkdir(parents=True)
    shutil.copy(APP / "Info.plist", app / "Contents")
    shutil.copy("/usr/bin/true", app / "Contents/MacOS/Lectern")
    (app / "Contents/Resources").mkdir()
    (app / "Contents/Resources/file").write_text("x")
    (app / "Contents/Resources/link").symlink_to("file")
    box.run(["/usr/bin/codesign", "--force", "--sign", "-", app])

    def said(files: str) -> str:
        box.write("made/Lectern.app.inputs", files + "\n")
        shutil.rmtree(repo / "build", ignore_errors=True)   # the script takes it away before it builds
        (repo / "build").mkdir()
        box.run(["/usr/bin/tar", "-cf", repo / "build/app.tar", "-C", box.root / "made", "Lectern.app", "Lectern.app.inputs"])
        # The build itself can't start in here, where one sandbox holds another, so only what it says before counts.
        return box.run(["/bin/zsh", "-f", repo / "ci-build.sh"], env={"GITHUB_ACTIONS": "true"}, ok=None).stdout
    expect("Took the kept app" in said("these files"), "the right app was not taken")
    expect((repo / "build/Lectern.app/Contents/Resources/link").is_symlink(), "a link did not stay one")
    again = "::warning::The kept app is not what it should be"
    expect(again in said("other files"), "an app of other files was taken")
    (app / "Contents/Info.plist").write_text("changed")
    expect(again in said("these files"), "an app with a broken signature was taken")
