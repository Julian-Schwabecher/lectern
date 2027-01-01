"""Tests install_accurate.py with two small packages instead of torch. Needs the network. Runs on Linux too, there with
the Python it is started with; on Windows with the one from the installer, if it was made."""
from __future__ import annotations

import os
import shutil
import subprocess
import sys
import tempfile
import urllib.request
from pathlib import Path

import test_accurate_once

HERE = Path(__file__).resolve().parent
OURS = HERE / "out/payload/runtime/python/python.exe"
PYTHON = str(OURS) if os.name == "nt" and OURS.is_file() else sys.executable
IDNA = "https://files.pythonhosted.org/packages/58/a2/bb081bab032533a855d44de1d56f8e8426114ff1ba5d1f07a438a0a654f8/idna-3.20-py3-none-any.whl"
# Of the wheels on PyPI. The list has to name one for every package.
SHA256 = {
    "idna==3.20": "ab7ae7122974553370f0bdb919e1a960b2cd1bc1ef0276416d896db81c14582c",
    "idna==3.10": "946d195a0d259cbba61165e88e65941f16e9b36ea6ddb97f00452bae8b1287d3",
    "packaging==26.3": "d7193f7c8e4e93f444fde0262bf90af30e16fa0ad0ad44cb553c87339b23cd1c",
    "packaging==26.2": "5fc45236b9446107ff2415ce77c807cee2862cb6fac22b8a73826d0693b0980e",
}
failed = []


def listed(*packages: str) -> str:
    return "".join(f"{p} --hash=sha256:{SHA256[p]}\n" for p in packages)


def check(what: str, good: object, detail: str = "") -> None:
    print(("  ok    " if good else "  FAIL  ") + what + ("" if good else f"\n{detail}"), flush=True)
    if not good:
        failed.append(what)


def main() -> int:
    with tempfile.TemporaryDirectory(prefix="lectern é ") as folder:  # a user's name can have an accent in it
        engine, support = Path(folder) / "engine", Path(folder) / "support"
        engine.mkdir()
        shutil.copyfile(HERE / "install_accurate.py", engine / "install_accurate.py")
        packages = engine / "accurate-cuda.txt"
        venv = support / "venv"
        inside = venv / ("Scripts/python.exe" if os.name == "nt" else "bin/python")

        def install(uses: str, *args: str) -> tuple[int, str]:
            env = {**os.environ, "LECTERN_SUPPORT": str(support), "LECTERN_ACCURATE_CHECK": uses, "PYTHONUTF8": "1"}
            done = subprocess.run([PYTHON, str(engine / "install_accurate.py"), *args], env=env, text=True,
                                  encoding="utf-8", stdout=subprocess.PIPE, stderr=subprocess.STDOUT, timeout=300)
            return done.returncode, done.stdout

        def version() -> str:
            return subprocess.run([str(inside), "-c", "import importlib.metadata as m; print(m.version('idna'))"],
                                  capture_output=True, text=True).stdout.strip()

        packages.write_text(listed("idna==3.20", "packaging==26.3"))
        check("nothing is there at first", install("", "--check")[0] == 1)

        # What an install that was stopped leaves: half a file, and half of venv.new.
        wheels = support / "Caches/accurate-wheels"
        wheels.mkdir(parents=True)
        whole = urllib.request.urlopen(IDNA, timeout=60).read()
        (wheels / (IDNA.rsplit("/", 1)[1] + ".part")).write_bytes(whole[:len(whole) // 2])
        (support / "venv.new").mkdir()
        (support / "venv.new/half").write_text("")
        code, said = install("import idna, packaging")
        check("goes on after a stop", code == 0 and version() == "3.20", said)
        check("leaves nothing behind", not wheels.exists() and not list(support.glob("venv.*")), said)
        check("is there now", install("", "--check")[0] == 0)
        code, said = install("import idna")
        check("a second time has nothing to do", code == 0 and "everything was there" in said, said)

        packages.write_text(listed("idna==3.10", "packaging==26.3"))
        code, said = install("import nothing_like_this")
        check("tools that don't start are not used", code == 1 and version() == "3.20", said)
        code, said = install("import idna")
        check("a new list replaces the tools", code == 0 and version() == "3.10", said)

        venv.rename(support / "venv.old")
        code, said = install("import idna")
        check("stopped between the two renames", code == 0 and "everything was there" in said and version() == "3.10", said)

        packages.write_text(listed("idna==3.10") + "lectern-no-such-package==1.0\n")
        code, said = install("import idna")
        check("a package that is not there is an error", code == 1 and version() == "3.10", said)
        packages.write_text("--index-url http://127.0.0.1:9/simple\n" + listed("idna==3.10", "packaging==26.2"))
        code, said = install("import idna")
        check("no answer is 75", code == 75 and version() == "3.10", said)
    if test_accurate_once.main():
        failed.append("once")
    print(f"{len(failed)} failed" if failed else "All good")
    return bool(failed)


if __name__ == "__main__":
    sys.exit(main())
