# On the GPU host (bench-venv): benchmark audio with human references, as 16 kHz wav + refs.jsonl.
# Audio bytes are decoded with soundfile (datasets' own decoder would need torchcodec).
#   ted_long  TED-LIUM 3 test talks, whole (distil-whisper/tedlium-long-form)
#   ami_sdm   AMI meetings, single distant microphone: 250 random 2-30 s utterances (seed 7)
import io, json, pathlib, random, sys
import numpy as np, soundfile as sf
from datasets import load_dataset, Audio

B = pathlib.Path.home() / "meeting-asr/bench"

def decode(audio):
    a, sr = sf.read(io.BytesIO(audio["bytes"]), dtype="float32")
    if a.ndim > 1:
        a = a.mean(axis=1)
    assert sr == 16000, sr
    return a

def save(name, rows):
    d = B / name
    d.mkdir(parents=True, exist_ok=True)
    with open(d / "refs.jsonl", "w") as f:
        for i, (a, text) in enumerate(rows):
            sf.write(d / f"{i:04d}.wav", a, 16000)
            f.write(json.dumps({"id": f"{i:04d}", "ref": text, "seconds": round(len(a) / 16000, 2)}) + "\n")
    print(name, len(rows), "items,", round(sum(len(a) for a, _ in rows) / 16000 / 60, 1), "min", flush=True)

which = sys.argv[1:]
if "ted_long" in which:
    ds = load_dataset("distil-whisper/tedlium-long-form", split="test").cast_column("audio", Audio(decode=False))
    save("ted_long", [(decode(ex["audio"]), ex["text"]) for ex in ds])
if "ami_sdm" in which:
    ds = load_dataset("edinburghcstr/ami", "sdm", split="test").cast_column("audio", Audio(decode=False))
    dur = [e - b for b, e in zip(ds["begin_time"], ds["end_time"])]
    idx = [i for i, s in enumerate(dur) if 2 <= s <= 30 and ds[i]["text"].strip()]
    random.Random(7).shuffle(idx)
    save("ami_sdm", [(decode(ds[i]["audio"]), ds[i]["text"]) for i in idx[:250]])
