"""probe.py <name> <model folder> <wav> <out.json> [seconds]: one recording through Lectern's own accurate pass, with the
Mac's memory looked at every two seconds. PROBE_CPU=1 runs without the graphics chip."""
import json, os, re, subprocess, sys, threading, time
name, model, wav, out = sys.argv[1:5]; t0 = time.time()
os.environ["ACCURATE_BACKEND"], os.environ["ACCURATE_MODEL"] = "mlx", model
import mlx.core as mx, soundfile as sf
if os.environ.get("PROBE_CPU"): mx.set_default_device(mx.cpu)
import accurate_worker as w
assert w.COHERE, model
def sh(*a): return subprocess.run(a, capture_output=True, text=True).stdout
def look():
    v = {k.strip('"'): int(n) for k, n in re.findall(r'^(.+?):\s+(\d+)\.', sh("vm_stat"), re.M)}
    page = os.sysconf("SC_PAGE_SIZE")
    return {"t": round(time.time() - t0), "swap_mb": float(re.search(r"used = ([\d.]+)M", sh("sysctl", "-n", "vm.swapusage"))[1]),
            "level": int(sh("sysctl", "-n", "kern.memorystatus_level") or -1), "pressure": int(sh("sysctl", "-n", "kern.memorystatus_vm_pressure_level") or -1),
            "swapouts": v.get("Swapouts"), "swapins": v.get("Swapins"), "compressed_mb": round(v.get("Pages occupied by compressor", 0) * page / 1e6)}
seen, done = [look()], threading.Event()
def watch():
    while not done.wait(2): seen.append(look())
threading.Thread(target=watch, daemon=True).start()
m = w.load_accurate_model(); t1 = time.time(); seen.append(look() | {"loaded": True})
a, sr = sf.read(wav, dtype="float32"); assert sr == w.SR
if len(sys.argv) > 5: a = a[:int(sys.argv[5]) * sr]
a = w.loud_enough(a); turns = w.transcribe_recording(m, a, [], None); t2 = time.time(); done.set(); seen.append(look())
text = " ".join(t["text"] for t in turns); f, l = seen[0], seen[-1]
r = {"name": name, "audio_s": len(a) // sr, "load_s": round(t1 - t0, 1), "took_s": round(t2 - t1, 1), "x": round(len(a) / sr / (t2 - t1), 2),
     "words": len(text.split()), "mlx_peak_gb": round(mx.get_peak_memory() / 1e9, 2), "swap_before_mb": f["swap_mb"], "swap_max_mb": max(s["swap_mb"] for s in seen),
     "swapouts": l["swapouts"] - f["swapouts"], "swapins": l["swapins"] - f["swapins"], "lowest_free_level": min(s["level"] for s in seen),
     "highest_pressure": max(s["pressure"] for s in seen)}
json.dump(r | {"text": text, "seen": seen}, open(out, "w")); print("RESULT", json.dumps(r), flush=True)
