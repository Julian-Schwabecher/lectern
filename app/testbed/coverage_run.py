"""`app/testbed.sh --coverage`: which lines and functions the cases reach, in the app and in the pipeline.

The app is compiled once more with counters in it, and the pipeline runs in a venv that has coverage.py. Both are
kept in cache/. The report is results/coverage.json, and results/coverage-missing.txt lists what nothing reached.
"""
from __future__ import annotations

import json
import re
import shutil
import subprocess
from pathlib import Path

from bed import APP, BUILT_APP, CACHE, ENGINE, REPO, RESULTS, RUN, pipeline_python

VENV = CACHE / "coverage-python"
APP_COPY = CACHE / "coverage-app/Lectern.app"
MODULES = sorted(p for p in ENGINE.glob("*.py"))


def tool(name: str) -> str:
    return subprocess.run(["xcrun", "--find", name], capture_output=True, text=True, check=True).stdout.strip()


def build_app() -> None:
    """build.sh's own compiler call, with counters in place of -O."""
    binary = APP_COPY / "Contents/MacOS/Lectern"
    sources = list(APP.glob("*.swift"))
    if binary.exists() and binary.stat().st_mtime > max(p.stat().st_mtime for p in sources):
        return
    print("building the app with coverage counters (a minute or two)…", flush=True)
    shutil.rmtree(APP_COPY, ignore_errors=True)
    APP_COPY.parent.mkdir(parents=True, exist_ok=True)
    subprocess.run(["/bin/cp", "-c", "-R", str(BUILT_APP), str(APP_COPY)], check=True)
    binary.unlink()   # so a build that fails is not taken for one with counters
    script = (APP / "build.sh").read_text()
    call = re.search(r"^swiftc (?:.*\\\n)+.*$", script, re.M)
    settings = re.findall(r"^(?:SPARKLE_VERSION|SPARKLE_DIR|MACOS_TARGET)=.*$", script, re.M)
    text = call.group(0).replace(" -O ", " -Onone -profile-generate -profile-coverage-mapping ", 1)
    done = subprocess.run(["/bin/zsh", "-fc", f'set -eu\nHERE="{APP}"\nROOT="{REPO}"\nOUT="{APP_COPY}"\n' + "\n".join(settings) + "\n" + text],
                          capture_output=True, text=True)
    if done.returncode:
        raise SystemExit(f"the coverage build failed: {done.stderr[-1500:]}")


def make_venv() -> None:
    if (VENV / "bin/coverage").exists():
        return
    subprocess.run([pipeline_python(), "-m", "venv", str(VENV)], check=True)
    subprocess.run([str(VENV / "bin/python3"), "-m", "pip", "install", "-q", "coverage"], check=True)
    site = next((VENV / "lib").glob("python*/site-packages"))
    (site / "testbed_coverage.pth").write_text("import coverage; coverage.process_startup()\n")


class Recorder:
    def __init__(self) -> None:
        build_app()
        make_venv()
        self.app, self.python = APP_COPY, str(VENV / "bin/python3")
        self.swift_data, self.python_data = RUN.folder / "coverage-swift", RUN.folder / "coverage-python"
        self.swift_data.mkdir()
        self.python_data.mkdir()
        rc = RUN.folder / "coveragerc"
        rc.write_text(f"[run]\nparallel = True\nsource = {REPO}\ndata_file = {self.python_data}/data\n"
                      "sigterm = True\n[report]\nomit =\n  */app/*\n  */tools/*\n  */bench/*\n")
        self.rc = rc
        self.env = {"LLVM_PROFILE_FILE": str(self.swift_data / "%p-%m.profraw"), "COVERAGE_PROCESS_START": str(rc)}
        # The self-tests call /usr/bin/python3, which has no coverage.py.
        copy = RUN.folder / "selftest.sh"
        copy.write_text((APP / "selftest.sh").read_text().replace('HERE="${0:A:h}"', f'HERE="{APP}"')
                        .replace("/usr/bin/python3", self.python))
        RUN.selftest = copy

    def report(self) -> None:
        files, missing = {}, []
        raw = list(self.swift_data.glob("*.profraw"))
        if raw:
            merged = RUN.folder / "app.profdata"
            listing = RUN.folder / "profiles.txt"
            listing.write_text("\n".join(map(str, raw)))
            subprocess.run([tool("llvm-profdata"), "merge", "-sparse", "--failure-mode=all", "-f", str(listing), "-o", str(merged)], check=True)
            out = subprocess.run([tool("llvm-cov"), "export", str(APP_COPY / "Contents/MacOS/Lectern"),
                                  f"-instr-profile={merged}"], capture_output=True, text=True, check=True).stdout
            data = json.loads(out)["data"][0]
            for f in data["files"]:
                s = f["summary"]
                files[f"app/{Path(f['filename']).name}"] = [s["lines"]["covered"], s["lines"]["count"]]
            reached: dict[tuple, bool] = {}
            for fn in data["functions"]:
                if "closure" not in fn["name"]:
                    key = (Path(fn["filenames"][0]).name, fn["regions"][0][0], fn["name"].split(":")[-1])
                    reached[key] = reached.get(key, False) or fn["count"] > 0
            names = [k for k, hit in sorted(reached.items()) if not hit]
            plain = subprocess.run(["xcrun", "swift-demangle", "-simplified", "-compact"], input="\n".join(k[2] for k in names),
                                   capture_output=True, text=True).stdout.splitlines()
            # Swift writes a closure's name inside its function's. Only whole functions are worth a line here.
            missing += [f"app/{k[0]}:{k[1]}  {n}" for k, n in zip(names, plain)
                        if not re.search(r"closure #|implicit |default argument|\.(getter|setter|modify|read)\b", n)]
        if any(self.python_data.iterdir()):
            cov = [str(VENV / "bin/coverage")]
            rc = f"--rcfile={self.rc}"
            subprocess.run([*cov, "combine", "-q", rc, str(self.python_data)], check=False, capture_output=True)
            out = RUN.folder / "python.json"
            subprocess.run([*cov, "json", "-q", rc, "-i", "-o", str(out)], check=True, capture_output=True)
            for path, f in json.loads(out.read_text())["files"].items():
                name = Path(path).name
                files[name] = [f["summary"]["covered_lines"], f["summary"]["num_statements"]]
                missing += [f"{name}:{d['start_line']}  {fn}" for fn, d in f.get("functions", {}).items()
                            if fn and d["summary"]["num_statements"] and not d["summary"]["covered_lines"]]
        groups = {"app": [v for k, v in files.items() if k.startswith("app/")],
                  "pipeline": [v for k, v in files.items() if not k.startswith("app/")]}
        totals = {g: round(100 * sum(c for c, _ in v) / max(sum(n for _, n in v), 1), 1) for g, v in groups.items() if v}
        RESULTS.mkdir(parents=True, exist_ok=True)
        (RESULTS / "coverage.json").write_text(json.dumps({"percent": totals, "files": files}, indent=1) + "\n")
        (RESULTS / "coverage-missing.txt").write_text("\n".join(missing) + "\n")
        print("\ncoverage, percent of lines")
        for name, (covered, count) in sorted(files.items(), key=lambda kv: kv[1][0] / max(kv[1][1], 1)):
            print(f"  {100 * covered / max(count, 1):5.1f}  {name}")
        print("  " + ", ".join(f"{g} {p}%" for g, p in totals.items()) + f"; {len(missing)} functions never reached "
              f"are in {RESULTS / 'coverage-missing.txt'}")
