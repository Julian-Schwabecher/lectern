#!/usr/bin/env python3
"""Run every case in the schedule parser testing database."""
import json, os, shutil, subprocess, sys, tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parent
APP = ROOT.parents[1]
CANDIDATES = [
    APP / "build" / "Lectern.app" / "Contents" / "MacOS" / "Lectern",
    Path.home() / "Applications" / "Lectern.app" / "Contents" / "MacOS" / "Lectern",
]
BIN = next((p for p in CANDIDATES if p.exists()), CANDIDATES[0])
CATALOG = json.loads((ROOT / "catalog.json").read_text())
SET = ["-reminderOn", "YES", "-reminderMinutes", "10"]


def snapshot_bin(dest_dir: Path) -> Path:
    src = next((p for p in CANDIDATES if p.exists()), None)
    if src is None:
        sys.exit(f"Build the app first: app/build.sh --build-only ({BIN})")
    app = src.parents[2]
    dest_app = dest_dir / "Lectern.app"
    if dest_app.exists():
        shutil.rmtree(dest_app)
    shutil.copytree(app, dest_app, symlinks=True)
    return dest_app / "Contents" / "MacOS" / "Lectern"


def main():
    out_dir = ROOT / "results"
    out_dir.mkdir(exist_ok=True)
    snap = tempfile.TemporaryDirectory()
    bin_path = snapshot_bin(Path(snap.name))
    failed = 0
    gaps = 0
    summary = []
    for case in CATALOG["cases"]:
        source = ROOT / case["source"]
        vocab = ROOT / "vocab" / case["vocab"]
        out = out_dir / f"{case['id']}.json"
        env = os.environ.copy()
        env["MEETINGS_DIR"] = str(vocab)
        proc = subprocess.run(
            [str(bin_path), "--selftest-import", str(source), case["asOf"], str(out), *SET],
            env=env, capture_output=True, text=True,
        )
        got = []
        if out.exists():
            got = [slot["key"] for slot in json.loads(out.read_text()).get("slots", [])]
        expect = case.get("expect") or []
        judged = bool(expect) or case.get("judgeEmpty", False)
        ok = (not judged) or sorted(got) == sorted(expect)
        known_gap = bool(case.get("knownGap"))
        if judged and not ok and not known_gap:
            failed += 1
        if judged and not ok and known_gap:
            gaps += 1
        if not judged:
            status = "record"
        elif ok:
            status = "pass"
        elif known_gap:
            status = "gap"
        else:
            status = "fail"
        summary.append({
            "id": case["id"], "status": status, "expected": len(expect),
            "got": len(got), "exit": proc.returncode,
        })
        print(f"{status:6} {case['id']}: expected {len(expect)}, got {len(got)}")
        if status in ("fail", "gap"):
            missing = [k for k in expect if k not in got]
            extra = [k for k in got if k not in expect]
            if missing:
                print("       missing:", "; ".join(missing[:8]), ("…" if len(missing) > 8 else ""))
            if extra:
                print("       extra:", "; ".join(extra[:8]), ("…" if len(extra) > 8 else ""))
    (out_dir / "summary.json").write_text(json.dumps(summary, indent=2) + "\n")
    passed = sum(1 for s in summary if s["status"] == "pass")
    recorded = sum(1 for s in summary if s["status"] == "record")
    print(f"{passed} passed, {failed} failed, {gaps} gaps, {recorded} recorded")
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
