#!/usr/bin/env python3
"""Your corrected reference clips -> a benchmark set (refs.jsonl) plus what the pipeline
itself produced for the same stretches, ready for score.py.

  reference.py [MEETINGS_DIR]

Reads iCloud Meetings/Reference/clips.json and every "<n> <Class> <date>.md" marked
`status: done`. Writes into Reference/audio16k/ (next to the 16 kHz clips):
  refs.jsonl          the corrected text ([mm:ss] markers and speaker names removed)
  hyp_pipeline.jsonl  what the current accurate transcript says there
  hyp_draft.jsonl     what the fast draft says there
"""

import json
import pathlib
import re
import sys

M = pathlib.Path(sys.argv[1] if len(sys.argv) > 1 else
                 pathlib.Path.home() / "Library/Mobile Documents/com~apple~CloudDocs/Meetings")
R = M / "Reference"
LINE = re.compile(r"^\[\d{1,2}:\d{2}(?::\d{2})?\]\s*[^:]{1,40}:\s*")


def window_text(transcript: pathlib.Path, start: float, end: float) -> str:
    """What a transcript says between two moments: the words said there, or whole turns where it
    has no word times. Side comments a lecture's transcript leaves out were said too."""
    d, said = json.loads(transcript.read_text()), []
    for t in d.get("all_turns") or d["turns"]:
        if t.get("words"):
            said += [w["text"] for w in t["words"] if start <= (w["start"] + w["end"]) / 2 < end]
        elif t["end"] > start + 0.5 and t["start"] < end - 0.5:
            said.append(t["text"])
    return " ".join(said)


def main():
    clips = json.loads((R / "clips.json").read_text())
    out = R / "audio16k"
    rows = {"refs": [], "hyp_pipeline": [], "hyp_draft": []}
    for c in clips:
        md = R / c["md"]
        text = md.read_text() if md.exists() else ""
        if not re.search(r"^status:\s*done\s*$", text, re.M | re.I):
            continue
        body = text.split("\n---\n", 1)[-1]
        ref = " ".join(LINE.sub("", l).strip() for l in body.splitlines() if l.strip())
        base = M / "Transcripts" / c["lecture"]
        rows["refs"].append({"id": c["id"], "ref": ref, "seconds": c["seconds"], "lecture": c["lecture"]})
        rows["hyp_pipeline"].append({"id": c["id"], "hyp": window_text(base.with_name(base.name + ".json"), c["start"], c["end"])})
        fast = base.with_name(base.name + ".fast.json")
        rows["hyp_draft"].append({"id": c["id"], "hyp": window_text(fast, c["start"], c["end"]) if fast.exists() else ""})
    for name, items in rows.items():
        (out / f"{name}.jsonl").write_text("".join(json.dumps(i) + "\n" for i in items))
    print(f"{len(rows['refs'])} of {len(clips)} clips corrected -> {out}")


if __name__ == "__main__":
    main()
