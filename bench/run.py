# Transcribe a benchmark set with the production worker's model class (no hotwords, no penalty: the
# plain first pass). Long clips (> 30 s) are cut into pieces at pauses exactly as for lectures.
#   bench_run.py <mlx|cuda> <worker_dir> <set_dir> <out.jsonl>
import json, os, pathlib, sys, time
backend, worker_dir, set_dir, out = sys.argv[1], sys.argv[2], pathlib.Path(sys.argv[3]), sys.argv[4]
os.environ["ACCURATE_BACKEND"] = backend
sys.path.insert(0, worker_dir)
import accurate_worker as w
import soundfile as sf

model = w.CUDAModel() if backend == "cuda" else w.MLXModel()
refs = [json.loads(l) for l in open(set_dir / "refs.jsonl")]
t0, audio_s = time.time(), 0.0
with open(out, "w") as f:
    for r in refs:
        a, _ = sf.read(set_dir / f"{r['id']}.wav", dtype="float32")
        audio_s += len(a) / w.SR
        spans = w.pieces(a, 0.0, len(a) / w.SR, w.PIECE)
        texts = model.transcribe([w.clip(a, s, e) for s, e in spans], None)
        f.write(json.dumps({"id": r["id"], "hyp": " ".join(t for t in texts if t)}) + "\n")
        f.flush()
print(f"{backend} {set_dir.name}: {len(refs)} items, {audio_s / 60:.1f} min audio in {time.time() - t0:.0f} s",
      file=sys.stderr)
