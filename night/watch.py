"""watch.py <out.jsonl> <page.html>: the Mac's memory every 3 seconds, and once a minute how long a fresh browser needs for a page."""
import json, os, re, subprocess, sys, tempfile, threading, time
out, page = open(sys.argv[1], "a", buffering=1), os.path.abspath(sys.argv[2])
CHROME = "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome"
def sh(*a): return subprocess.run(a, capture_output=True, text=True).stdout
def pages():
    while True:
        t = time.time()
        with tempfile.TemporaryDirectory(ignore_cleanup_errors=True) as d:
            try:
                subprocess.run([CHROME, "--headless=new", "--no-first-run", f"--user-data-dir={d}", f"--screenshot={d}/p.png", "file://" + page],
                               stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, timeout=55); ok = os.path.exists(f"{d}/p.png")
            except subprocess.TimeoutExpired: ok = False
        out.write(json.dumps({"at": t, "page_s": round(time.time() - t, 2), "ok": ok}) + "\n")
        time.sleep(max(0, 60 - (time.time() - t)))
threading.Thread(target=pages, daemon=True).start()
size = os.sysconf("SC_PAGE_SIZE")
while True:
    v = {k.strip('"'): int(n) for k, n in re.findall(r'^(.+?):\s+(\d+)\.', sh("vm_stat"), re.M)}
    ps = [l.split(None, 1) for l in sh("ps", "-axo", "rss=,command=").splitlines()]
    rss = lambda what: round(sum(int(r) for r, c in ps if what in c) / 1000)
    out.write(json.dumps({"at": time.time(), "swap_mb": float(re.search(r"used = ([\d.]+)M", sh("sysctl", "-n", "vm.swapusage"))[1]),
        "level": int(sh("sysctl", "-n", "kern.memorystatus_level") or -1), "pressure": int(sh("sysctl", "-n", "kern.memorystatus_vm_pressure_level") or -1),
        "swapouts": v.get("Swapouts"), "swapins": v.get("Swapins"), "compressed_mb": round(v.get("Pages occupied by compressor", 0) * size / 1e6),
        "chrome_mb": rss("Google Chrome"), "lectern_mb": rss("Contents/MacOS/Lectern"), "worker_mb": rss("accurate_worker.py")}) + "\n")
    time.sleep(3)
