"""Tests that install_accurate.py fetches every package once, and only the files that the list names by their SHA-256. With a package
index of its own on this PC and made-up packages. Runs on Linux too, as test_accurate.py."""
from __future__ import annotations

import hashlib
import http.server
import io
import os
import shutil
import subprocess
import sys
import tempfile
import threading
import zipfile
from pathlib import Path

HERE = Path(__file__).resolve().parent
OURS = HERE / "out/payload/runtime/python/python.exe"
PYTHON = str(OURS) if os.name == "nt" and OURS.is_file() else sys.executable


def wheel(name: str) -> bytes:
    made, info = io.BytesIO(), f"{name}-1.0.dist-info"
    with zipfile.ZipFile(made, "w") as z:
        z.writestr(f"{name}.py", "")
        z.writestr(f"{info}/METADATA", f"Metadata-Version: 2.1\nName: {name}\nVersion: 1.0\n")
        z.writestr(f"{info}/WHEEL", "Wheel-Version: 1.0\nGenerator: test\nRoot-Is-Purelib: true\nTag: py3-none-any\n")
        z.writestr(f"{info}/RECORD", "")
    return made.getvalue()


WHEELS = {f"/files/{name}-1.0-py3-none-any.whl": wheel(name) for name in ("lecternone", "lecterntwo", "lecternthree")}
OURS_ALONE = [path for path in WHEELS if "three" not in path]  # the third is on the server, but never in our list
fetched: list[str] = []


class Index(http.server.BaseHTTPRequestHandler):
    def answer(self, body: bytes, kind: str) -> None:
        self.send_response(200)
        self.send_header("Content-Type", kind)
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        if self.command == "GET":
            self.wfile.write(body)

    def do_GET(self) -> None:
        if self.path in WHEELS:
            if self.command == "GET":
                fetched.append(self.path)
            return self.answer(WHEELS[self.path], "application/octet-stream")
        if self.path == "/constraints.txt":
            return self.answer(b"lecternthree==1.0\n", "text/plain")
        name = self.path.strip("/").split("/")[-1]
        links = [f'<a href="{path}#sha256={hashlib.sha256(data).hexdigest()}">{path.split("/")[-1]}</a>'
                 for path, data in WHEELS.items() if f"/{name}-" in path]
        self.answer(f"<!DOCTYPE html><html><body>{''.join(links)}</body></html>".encode(), "text/html")

    do_HEAD = do_GET

    def log_message(self, *_: object) -> None:
        pass


def main() -> int:
    server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Index)
    threading.Thread(target=server.serve_forever, daemon=True).start()
    hashes = [hashlib.sha256(data).hexdigest() for data in WHEELS.values()]
    bad = 0
    right, wrong = (f" \\\n    --hash=sha256:{sha}" for sha in (hashes[1], "0" * 64))
    for what, second, constraint, code, times in (
            ("every package is fetched once", right, False, 0, 1),
            ("a file that the list does not name is refused", wrong, False, 1, 0),
            ("a package without a SHA-256 in the list is refused", "", False, 1, 0),
            ("a constraint in the user's pip settings adds no package", right, True, 0, 1)):
        with tempfile.TemporaryDirectory(prefix="lectern once ") as folder:
            engine, support = Path(folder) / "engine", Path(folder) / "support"
            engine.mkdir()
            shutil.copyfile(HERE / "install_accurate.py", engine / "install_accurate.py")
            (engine / "accurate-cuda.txt").write_text(
                f"--index-url http://127.0.0.1:{server.server_port}/simple\n"
                f"lecternone==1.0 \\\n    --hash=sha256:{'1' * 64} \\\n    --hash=sha256:{hashes[0]}\nlecterntwo==1.0{second}\n")
            fetched.clear()
            env = {**os.environ, "LECTERN_SUPPORT": str(support), "LECTERN_ACCURATE_CHECK": "import lecternone, lecterntwo", "PYTHONUTF8": "1",
                   "PIP_NO_CACHE_DIR": "1"}
            if constraint:  # by address, because pip splits this setting at spaces
                env["PIP_CONSTRAINT"] = f"http://127.0.0.1:{server.server_port}/constraints.txt"
            done = subprocess.run([PYTHON, str(engine / "install_accurate.py")], env=env, text=True, encoding="utf-8",
                                  stdout=subprocess.PIPE, stderr=subprocess.STDOUT, timeout=120)
            good = done.returncode == code and sorted(fetched) == sorted(OURS_ALONE * times) and (support / "venv").exists() == (code == 0)
            print(("  ok    " if good else "  FAIL  ") + what + ("" if good else f"\n{done.returncode} {fetched}\n{done.stdout}"), flush=True)
            bad += not good
    return bool(bad)


if __name__ == "__main__":
    sys.exit(main())
