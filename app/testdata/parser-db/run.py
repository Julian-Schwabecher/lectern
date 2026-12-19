#!/usr/bin/env python3
"""Run every case in the schedule parser testing database."""
import json, os, subprocess, sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent
BIN = ROOT.parents[1] / "build" / "MeetingRecorder.app" / "Contents" / "MacOS" / "MeetingRecorder"
CATALOG = json.loads((ROOT / "catalog.json").read_text())

def main():
    if not BIN.exists():
        sys.exit(f"Build the app first: {BIN}")
    out_dir = ROOT / "results"
    out_dir.mkdir(exist_ok=True)
    failed = 0
    summary = []
    for case in CATALOG["cases"]:
        source = ROOT / case["source"]
        vocab = ROOT / "vocab" / case["vocab"]
        out = out_dir / f"{case['id']}.json"
        env = os.environ.copy()
        env["MEETINGS_DIR"] = str(vocab)
        proc = subprocess.run(
            [str(BIN), "--selftest-import", str(source), case["asOf"], str(out), "-reminderOn", "YES", "-reminderMinutes", "10"],
            env=env, capture_output=True, text=True,
        )
        got = []
        if out.exists():
            got = [slot["key"] for slot in json.loads(out.read_text()).get("slots", [])]
        expect = case.get("expect") or []
        # An empty expect list means the case is recorded, not yet judged.
        judged = bool(expect) or case.get("judgeEmpty", False)
        ok = (not judged) or sorted(got) == sorted(expect)
        if judged and not ok:
            failed += 1
        status = "pass" if ok and judged else ("record" if not judged else "fail")
        summary.append({"id": case["id"], "status": status, "expected": len(expect), "got": len(got), "exit": proc.returncode})
        print(f"{status:6} {case['id']}: expected {len(expect)}, got {len(got)}")
        if status == "fail":
            missing = [k for k in expect if k not in got]
            extra = [k for k in got if k not in expect]
            if missing:
                print("       missing:", "; ".join(missing[:8]), ("…" if len(missing) > 8 else ""))
            if extra:
                print("       extra:", "; ".join(extra[:8]), ("…" if len(extra) > 8 else ""))
    (out_dir / "summary.json").write_text(json.dumps(summary, indent=2) + "\n")
    print(f"{len(cases_passed(summary))} passed, {failed} failed, {sum(1 for s in summary if s['status']=='record')} recorded")
    return 1 if failed else 0

def cases_passed(summary):
    return [s for s in summary if s["status"] == "pass"]

if __name__ == "__main__":
    sys.exit(main())
