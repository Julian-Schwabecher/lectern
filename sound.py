"""First 15 minutes of three public AMI meetings (one distant microphone), and the three in a row as one long recording."""
import io, re, sys, numpy as np, pyarrow.parquet as pq, soundfile as sf
from huggingface_hub import HfFileSystem
WANT = ["ES2004b", "IS1009b", "TS3003b"]
fs, rows = HfFileSystem(), {k: [] for k in WANT}
files = sorted(fs.glob("datasets/edinburghcstr/ami/sdm/test/*.parquet") or fs.glob("datasets/edinburghcstr/ami/sdm/test-*.parquet"))
for f in files:
    h = pq.ParquetFile(fs.open(f, block_size=8 << 20))
    for g in range(h.num_row_groups):
        m = h.read_row_group(g, columns=["meeting_id", "end_time"]).to_pylist()
        if any(x["meeting_id"] in rows and x["end_time"] <= 900 for x in m):
            for x in h.read_row_group(g).to_pylist():
                if x["meeting_id"] in rows and x["end_time"] <= 900: rows[x["meeting_id"]].append(x)
long = []
for k in WANT:
    a = np.zeros(900 * 16000, "float32"); assert rows[k], k
    for x in sorted(rows[k], key=lambda x: x["begin_time"]):
        s, sr = sf.read(io.BytesIO(x["audio"]["bytes"]), dtype="float32"); assert sr == 16000
        b = int(x["begin_time"] * sr); s = s[:len(a) - b]; a[b:b + len(s)] = s
    sf.write(f"{sys.argv[1]}/{k}.wav", a, 16000); long.append(a); print(k, len(rows[k]), "utterances")
sf.write(f"{sys.argv[1]}/long.wav", np.concatenate(long), 16000)
