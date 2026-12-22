"""Lecture recordings: which class a file name goes to, and what a search in the app finds."""
import shutil
from pathlib import Path

from bed import PARSER, Box, case, lecture_cases, once, same

VOCAB = PARSER / "vocab" / "lectures" / "Vocab"
LECTURES = lecture_cases()


def filed(box: Box, spec: dict, name: str, want):
    shutil.copytree(VOCAB, box.vocab, dirs_exist_ok=True)
    src = box.inbox / name
    src.parent.mkdir(parents=True, exist_ok=True)
    src.write_bytes(b"audio")
    same(box.python("import transcribe_meetings as t\nout(t.detect_class(Path(sys.argv[1])))", src), want, name)


def seed(meetings: Path, spec: dict) -> Path:
    """A finished lecture whose words are its catalog keywords."""
    folder = meetings / "Transcripts" / spec["className"]
    folder.mkdir(parents=True, exist_ok=True)
    stem = Path(spec["recording"]).stem + " – " + spec["id"]
    import json
    (folder / f"{stem}.json").write_text(json.dumps({
        "engine": "qwen3-asr", "class": spec["className"], "duration": 8,
        "quality": {"rating": "good", "why": "clear"},   # the accurate pass always writes one, and the search looks at it too
        "turns": [{"speaker": "Instructor", "start": 0, "end": 8,
                   "text": "Today we continue with " + " and ".join(spec["keywords"]) + "."}],
    }))
    (folder / f"{stem}.md").write_text(f"# {spec['className']}\n")
    return folder / f"{stem}.json"


def found(box: Box, query: str):
    """The search names exactly the lectures that say the word, out of all of them."""
    def library() -> Path:
        shared = Box("lecture-library")
        for spec in LECTURES:
            seed(shared.meetings, spec)
        return shared.meetings
    meetings = once("lecture-library", library)
    out = box.out / "search.txt"
    box.app("--selftest-lecture-search", query, out, env={"MEETINGS_DIR": meetings})
    want = sorted(s["id"] for s in LECTURES
                  if query.lower() in f"{' '.join(s['keywords'])} {s['className']} {s['id']}".lower())
    got = sorted(line.rsplit("– ", 1)[-1].strip() for line in out.read_text().splitlines() if line.strip())
    same(got, want, f"lectures found for {query!r}")


for spec in LECTURES:
    case("lectures", f"{spec['id']}-named", args=(spec, spec["recording"], spec["className"]))(filed)
    case("lectures", f"{spec['id']}-generic", args=(spec, spec["genericRecording"], None))(filed)
    case("lectures", f"{spec['id']}-folder", args=(spec, f"{spec['className']}/{spec['genericRecording']}", spec["className"]))(filed)
for word in sorted({k for s in LECTURES for k in s["keywords"]} | {"no-such-phrase-xyz"}):
    case("lectures", f"search-{word.replace(' ', '-')}", args=(word,))(found)
