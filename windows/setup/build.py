#!/usr/bin/env python3
"""Builds Lectern-Setup-<version>.exe.

    python windows/setup/build.py                    everything, into windows/setup/out
    python windows/setup/build.py --payload-only     what goes into it, without the installer
    python windows/setup/build.py --app <folder>     with an app that is already published

Needs Python 3.11 and the .NET 10 SDK. Everything else is downloaded, checked against the SHA-256 below and kept in
windows/setup/cache. The payload can be made on Linux too; the installer needs Windows, because its compiler does.
"""
from __future__ import annotations

import argparse
import ast
import hashlib
import json
import os
import re
import shutil
import struct
import subprocess
import sys
import tarfile
import urllib.request
import zipfile
from pathlib import Path

HERE = Path(__file__).resolve().parent
REPO = HERE.parents[1]
APP = REPO / "windows/app"

GITHUB = "https://github.com/"
PYPI = "https://files.pythonhosted.org/packages/"
# name: (address, SHA-256). Python is the version install-runtime.sh gives the Mac. A new pin gives the runtime a new
# version, and the next update of Lectern replaces it as a whole.
PINS = {
    "python.tar.gz": (GITHUB + "astral-sh/python-build-standalone/releases/download/20261215/"
                      "cpython-3.12.16%2B20261215-x86_64-pc-windows-msvc-install_only_stripped.tar.gz",
                      "51ce1061f62891598a63d3adefd55d4e6381ac82f2d2dbc7fe352511789831da"),
    # LGPL and shared: ffmpeg.exe and ffprobe.exe use the same DLLs, which halves the size. BtbN keeps the last
    # build of a month for two years, the others for two weeks: pin only the last of a month.
    "ffmpeg.zip": (GITHUB + "BtbN/FFmpeg-Builds/releases/download/autobuild-2026-11-30-12-45/"
                   "ffmpeg-n9.1-7-gb19b76de55-win64-lgpl-shared-9.1.zip",
                   "6a8af335105d39a89a4314b03d913e5e2d37a54301ba3c88e9d4a02b04fdced7"),
    "sherpa_onnx.whl": (PYPI + "3a/a0/496e2d83b04c884fe992bcccce93fc586b11769de85df724111fac96cfec/"
                        "sherpa_onnx-2.0.4-cp312-cp312-win_amd64.whl",
                        "ede4c032ce527c953138c226e91228ed987c790987b7ac8c11b37da37ef66779"),
    "sherpa_onnx_core.whl": (PYPI + "17/1c/c257f40d17c228c627961f7d65fbb2aa4397c7393cb6779b99eeb32f9947/"
                             "sherpa_onnx_core-2.0.4-py3-none-win_amd64.whl",
                             "c4ae7a06bedc35b52f1278c2dbddd5d33758ae0573a11357bcf87577c8502574"),
    # Cohere Transcribe on the processor. The same two are in windows/engine/speech.txt.
    "transcribe_cpp.whl": (PYPI + "a0/92/2350316ca99dde116d9e596161ad06df46899e982db027a5da379b22cb34/"
                           "transcribe_cpp-0.6.0-py3-none-any.whl",
                           "332a5bd73a62b6d63d6b2f06e4b52d9b3c2322de3674ba34609e75947cfae6b1"),
    "transcribe_cpp_native.whl": (PYPI + "c1/f5/ec28c26e2b922bf108620beff7526b222820f6ed9608ab3216de38f7cb8f/"
                                  "transcribe_cpp_native-0.6.0-py3-none-win_amd64.whl",
                                  "962831b15077339d2b2fbf3a70d8ade163e67941577f5ffbee3797e5a7d20d4f"),
    # sherpa-onnx takes sound as numpy arrays, and does not name numpy among what it needs.
    "numpy.whl": (PYPI + "3c/a1/accf6d4f0c80c5d9ba9735d6b1550e444180599f34dec69ca01360f717ad/"
                  "numpy-2.5.3-cp312-cp312-win_amd64.whl",
                  "0a59a421a32580a009e8a1751345bf829631b990dc1794b80514ab722b435def"),
    # Slides in a PDF. Pure Python, and it needs nothing else.
    "pypdf.whl": (PYPI + "22/9e/d1dfa9f3fe72390050fff365c34137aab93f9d46771046fdd33ba0281ada/"
                  "pypdf-7.4.2-py3-none-any.whl",
                  "50c057d2928b337757944aff50d9da4f72666381f9f94f3684f490f1380bd3f7"),
    # Microsoft's C++ runtime, which torch expects and a new Windows does not have.
    "msvc_runtime.whl": (PYPI + "98/33/be9ef68901200813fc174a06758b4ae48ca4eb58fa783280dd879d5fd048/"
                         "msvc_runtime-14.51.36231-cp312-cp312-win_amd64.whl",
                         "89f70d1a37bb64164cdb09d02dd82d6b1400e1310be2995b4ed5a9f23efe2222"),
    # The licences that the packages above leave out.
    "onnxruntime-LICENSE.txt": ("https://raw.githubusercontent.com/microsoft/onnxruntime/v1.28.2/LICENSE", "2f07c72751aed99790b8a4869cf2311df85a860b22ded05fa22803587a48922c"),
    "onnxruntime-ThirdPartyNotices.txt": (
        "https://raw.githubusercontent.com/microsoft/onnxruntime/v1.28.2/ThirdPartyNotices.txt", "0e07b95f3a8d6230037707c5c4a2b554d12c4cb67369669ac255635528ffcee2"),
}
# CC BY 4.0 asks for the name, the licence, a link to both and what was changed. The engine downloads these; none is in the installer.
MODEL_CREDITS = """What Lectern downloads when it is asked to, none of which is in this folder:

Parakeet Ultra by Moondream (https://huggingface.co/moondream/parakeet-ultra), made from Parakeet TDT 0.6B v3 by NVIDIA
(https://huggingface.co/nvidia/parakeet-tdt-0.6b-v3). Licence: CC BY 4.0, https://creativecommons.org/licenses/by/4.0/.
Changed: converted to ONNX with 8-bit weights by the sherpa-onnx project.

Parakeet TDT 0.6B v2 by NVIDIA (https://huggingface.co/nvidia/parakeet-tdt-0.6b-v2). Licence: CC BY 4.0,
https://creativecommons.org/licenses/by/4.0/. Changed: converted to GGUF with 8-bit weights by handy-computer.

WeSpeaker ResNet34-LM, trained on VoxCeleb, by the WeSpeaker project (https://github.com/wenet-e2e/wespeaker). Licence: CC BY 4.0,
https://creativecommons.org/licenses/by/4.0/. Changed: converted to ONNX.

Cohere Transcribe 2.0 and 2.0 Nano by Cohere and Cohere Labs (https://huggingface.co/CohereLabs). Licence: Apache 2.0.
Changed: converted to GGUF with 8-bit weights by handy-computer, for PCs without an NVIDIA card.

pyannote segmentation 3.0 by pyannote (https://huggingface.co/pyannote/segmentation-3.0). Licence: MIT.

Qwen3-0.6B by the Qwen team (https://huggingface.co/Qwen/Qwen3-0.6B), which names lectures. Licence: Apache 2.0.
Changed: converted to GGUF with 4-bit weights by Unsloth (https://huggingface.co/unsloth/Qwen3-0.6B-GGUF).

It runs in llama.cpp, Copyright (c) 2023-2026 The ggml authors (https://github.com/ggml-org/llama.cpp). Licence: MIT,
https://github.com/ggml-org/llama.cpp/blob/master/LICENSE. Your PC gets it from the project's own release, with the model.
"""
INNO = (GITHUB + "jrsoftware/issrc/releases/download/is-7_1_1/innosetup-7.1.1-x64.exe",
        "8a5a6711c3766a6e5fb74f280ba0e3551e719ce94538d901fdbd1f8f9920b3f0")

# Left out of Python: windows, tests, and what only a compiler needs. ensurepip stays, the accurate pass needs a venv.
NOT_PYTHON = ("tcl", "include", "libs", "Scripts", "Lib/test", "Lib/tkinter", "Lib/idlelib", "Lib/turtledemo",
              "Lib/pydoc_data", "DLLs/tcl86t.dll", "DLLs/tk86t.dll", "DLLs/_tkinter.pyd")
MSVC = ("msvcp140.dll", "msvcp140_1.dll", "msvcp140_2.dll", "msvcp140_atomic_wait.dll", "msvcp140_codecvt_ids.dll",
        "concrt140.dll")
# The engine starts with these; what they import comes along.
ENGINE = ("transcribe_meetings", "models", "accurate_worker", "account_shelf")
NOT_ENGINE = ("test.py", "conftest.py")


def fetch(name: str, url: str, sha: str, cache: Path) -> Path:
    dest = cache / name
    if dest.is_file() and hashlib.sha256(dest.read_bytes()).hexdigest() == sha:
        return dest
    print(f"  downloading {name}", flush=True)
    cache.mkdir(parents=True, exist_ok=True)
    part = dest.with_name(name + ".part")
    for attempt in range(4):
        try:
            with urllib.request.urlopen(url, timeout=60) as answer, open(part, "wb") as out:
                shutil.copyfileobj(answer, out, 1 << 20)
            break
        except OSError as error:
            if attempt == 3:
                sys.exit(f"{name}: {error}")
    got = hashlib.sha256(part.read_bytes()).hexdigest()
    if got != sha:
        part.unlink()
        sys.exit(f"{name}: the SHA-256 is {got}, not {sha}")
    part.replace(dest)
    return dest


def engine_modules(folder: Path = REPO) -> list[Path]:
    """The Python files the engine consists of, also those imported inside a function. A new module comes along by
    itself; one that is not found is not ours."""
    own = {p.stem: p for p in (folder / "engine").glob("*.py")}
    own |= {p.stem: p for p in (folder / "windows/engine").glob("*.py")
            if p.name not in NOT_ENGINE and not p.name.startswith("test_")}
    found: dict[str, Path] = {}
    todo = [name for name in ENGINE if name in own]
    todo += [p.stem for p in own.values() if p.parent != folder / "engine"]
    while todo:
        name = todo.pop()
        if name in found:
            continue
        found[name] = own[name]
        for node in ast.walk(ast.parse(own[name].read_text("utf-8"))):
            names = [a.name for a in node.names] if isinstance(node, ast.Import) else \
                [node.module] if isinstance(node, ast.ImportFrom) and node.module else []
            todo += [n.split(".")[0] for n in names if n.split(".")[0] in own]
    return sorted(found.values())


def copy_engine(dest: Path) -> None:
    dest.mkdir(parents=True)
    extra = [p for p in (REPO / "windows/engine").glob("*") if p.suffix in (".txt", ".json")]
    for file in [*engine_modules(), REPO / "engine/models.json", *extra, HERE / "install_accurate.py"]:
        shutil.copyfile(file, dest / file.name)


def unzip(archive: Path, dest: Path, keep) -> None:
    """keep(name) gives the place of a file below dest, or None."""
    with zipfile.ZipFile(archive) as z:
        for info in z.infolist():
            place = None if info.is_dir() else keep(info.filename)
            if place is None:
                continue
            target = (dest / place).resolve()
            if not target.is_relative_to(dest.resolve()):
                sys.exit(f"{archive.name}: {info.filename} is outside its folder")
            target.parent.mkdir(parents=True, exist_ok=True)
            with z.open(info) as src, open(target, "wb") as out:
                shutil.copyfileobj(src, out, 1 << 20)


def wheel_file(name: str) -> str | None:
    # *.data holds second copies of the DLLs for a command line nobody uses here.
    # Lectern does not use a graphics card through Vulkan, and that DLL needs one that not every Windows has.
    if ".data/" in name or name.endswith((".lib", ".h", ".pdb", "/ggml-vulkan.dll")) or "/tests/" in name:
        return None
    return name


def make_runtime(dest: Path, files: dict[str, Path]) -> None:
    python = dest / "python"
    dest.mkdir(parents=True)
    with tarfile.open(files["python.tar.gz"]) as tar:
        tar.extractall(dest, filter="data")
    for name in NOT_PYTHON:
        path = python / name
        shutil.rmtree(path) if path.is_dir() else path.unlink(missing_ok=True)
    for path in python.glob("DLLs/_test*.pyd"):
        path.unlink()
    for cache in list(python.rglob("__pycache__")):
        shutil.rmtree(cache)
    packages = python / "Lib/site-packages"
    for wheel in ("sherpa_onnx.whl", "sherpa_onnx_core.whl", "transcribe_cpp.whl", "transcribe_cpp_native.whl", "numpy.whl", "pypdf.whl"):
        unzip(files[wheel], packages, wheel_file)
    unzip(files["msvc_runtime.whl"], python,
          lambda n: Path(n).name if ".data/data/" in n and "/Scripts/" not in n and Path(n).name in MSVC else None)
    unzip(files["ffmpeg.zip"], dest / "bin",
          lambda n: Path(n).name if "/bin/" in n and not n.endswith("ffplay.exe") else None)


# Never started by Lectern, or only when the accurate pass's tools are installed.
NOT_COMPILED = r"[\\/](?:ensurepip|lib2to3|site-packages[\\/]pip)[\\/]"


def compile_python(payload: Path) -> None:
    """Puts Python's compiled copies beside the engine and the runtime. Without them half of each start is compiling: the
    engine keeps Python from writing them, for the sake of the Mac app's signature. checked-hash: a copy counts as long as
    its script has the same contents, whatever Setup, a time zone or a wrong clock made of the dates."""
    print("Compiled copies", flush=True)
    python = payload / "runtime/python/python.exe" if sys.platform == "win32" else shutil.which("python3.12")
    if not python:
        print("  none: here that needs python3.12, the version of the runtime. Lectern works without, but starts slower")
        return
    for folder in (payload / "runtime/python/Lib", payload / "engine"):
        if folder.is_dir():
            subprocess.run([str(python), "-B", "-m", "compileall", "-q", "-j", "0", "-x", NOT_COMPILED, "-s", str(payload),
                            "--invalidation-mode", "checked-hash", str(folder)], check=True)


def make_licences(dest: Path, runtime: Path, files: dict[str, Path]) -> None:
    dest.mkdir(parents=True)
    shutil.copyfile(REPO / "LICENSE", dest / "Lectern.txt")
    shutil.copyfile(runtime / "python/LICENSE.txt", dest / "Python.txt")
    unzip(files["ffmpeg.zip"], dest, lambda n: "ffmpeg.txt" if n.count("/") == 1 and n.endswith("LICENSE.txt") else None)
    unzip(files["sherpa_onnx.whl"], dest, lambda n: "sherpa-onnx.txt" if n.endswith("licenses/LICENSE") else None)
    unzip(files["transcribe_cpp_native.whl"], dest,
          lambda n: "transcribe.cpp/" + n.split("/licenses/")[1].replace("/", "-") if "/licenses/" in n else None)
    unzip(files["numpy.whl"], dest,
          lambda n: "numpy/" + n.split("/licenses/")[1].replace("/", "-") if "/licenses/" in n else None)
    unzip(files["pypdf.whl"], dest, lambda n: "pypdf.txt" if n.endswith("licenses/LICENSE") else None)
    unzip(files["msvc_runtime.whl"], dest, lambda n: "Microsoft C++ runtime.txt" if n.endswith("licenses/LICENSE") else None)
    for name in ("onnxruntime-LICENSE.txt", "onnxruntime-ThirdPartyNotices.txt"):
        shutil.copyfile(files[name], dest / name)
    dotnet = shutil.which("dotnet")
    for name in ("LICENSE.txt", "ThirdPartyNotices.txt"):
        source = Path(os.environ.get("DOTNET_ROOT") or Path(dotnet or "").resolve().parent) / name
        if source.is_file():
            shutil.copyfile(source, dest / f"dotnet-{name}")
    (dest / "README.txt").write_text(
        "Lectern comes with other people's programs. Their licences are in this folder.\n\n"
        "ffmpeg and ffprobe are used under the LGPL, as separate programs with their own DLLs, which you may replace.\n"
        f"The build: {PINS['ffmpeg.zip'][0]}\n"
        "Its source: https://github.com/FFmpeg/FFmpeg at commit b19b76de55, built with\n"
        "https://github.com/BtbN/FFmpeg-Builds at tag autobuild-2026-11-30-12-45.\n\n"
        + MODEL_CREDITS, "utf-8")


def pe_imports(file: Path) -> list[str]:
    """The DLLs a Windows program or DLL cannot start without."""
    data = file.read_bytes()
    pe = struct.unpack_from("<I", data, 0x3C)[0]
    sections, optional = struct.unpack_from("<H", data, pe + 6)[0], struct.unpack_from("<H", data, pe + 20)[0]
    wide = struct.unpack_from("<H", data, pe + 24)[0] == 0x20B
    table = struct.unpack_from("<I", data, pe + 24 + (112 if wide else 96) + 8)[0]
    parts = [struct.unpack_from("<IIII", data, pe + 24 + optional + 40 * i + 8) for i in range(sections)]

    def at(address: int) -> int:
        for _, start, size, raw in parts:
            if start <= address < start + size:
                return address - start + raw
        raise ValueError(f"{file.name}: address {address:#x} is in no section")

    names, entry = [], at(table) if table else None
    while entry is not None:
        name = struct.unpack_from("<I", data, entry + 12)[0]
        if not name:
            break
        start = at(name)
        names.append(data[start:data.index(b"\0", start)].decode("ascii").lower())
        entry += 20
    return names


# Every Windows 10 and 11 has these. A name that is missing here is looked at before it is added: GitHub's machines
# have the C++ runtime and much else that a new PC lacks, so the tests there don't notice.
WINDOWS = set("""advapi32 avicap32 avrt bcrypt bcryptprimitives cfgmgr32 comctl32 comdlg32 crypt32 d2d1 d3d11 d3d12 d3d9 dbghelp
dcomp dnsapi dwmapi dwrite dxgi dxva2 gdi32 gdiplus imm32 iphlpapi kernel32 mf mfplat mfreadwrite mfuuid mscms msi msimg32
msvcrt ncrypt netapi32 normaliz ntdll ole32 oleaut32 opengl32 pathcch powrprof propsys psapi rpcrt4 secur32 setupapi shcore
shell32 shlwapi ucrtbase urlmon user32 userenv usp10 uxtheme version wbemuuid winhttp wininet winmm wintrust wldp
ws2_32 wtsapi32 cabinet""".split())


def missing_dlls(runtime: Path) -> list[str]:
    """What the runtime needs and neither brings along nor finds in every Windows."""
    bad = []
    beside_python = {p.name.lower() for p in (runtime / "python").glob("*.dll")}
    libs = {p.name.lower() for p in runtime.rglob("*.libs/*.dll")}  # numpy adds this folder itself
    for file in sorted(p for p in runtime.rglob("*") if p.suffix.lower() in (".exe", ".dll", ".pyd")):
        near = {p.name.lower() for p in file.parent.glob("*.dll")}
        for name in pe_imports(file):
            stem = name.removesuffix(".dll").removesuffix(".drv")
            if name in near | beside_python | libs or name.startswith(("api-ms-win-", "ext-ms-win-")) or stem in WINDOWS:
                continue
            bad.append(f"{file.relative_to(runtime)} needs {name}")
    return bad


def runtime_version() -> str:
    recipe = json.dumps([sorted(PINS.items()), NOT_PYTHON, MSVC, NOT_COMPILED])
    return hashlib.sha256(recipe.encode()).hexdigest()[:16]


def write_sizes(payload: Path) -> None:
    """What Setup needs to know before it starts: how many MB the parts take on a disk that counts in 4 KB."""
    def mb(*folders: str) -> int:
        files = [p for name in folders for p in (payload / name).rglob("*") if p.is_file()]
        return sum(-(-p.stat().st_size // 4096) * 4096 for p in files) // (1 << 20) + 1
    (payload / "sizes.iss").write_text(
        f"#define AppMB {mb('app', 'engine', 'licences')}\n#define RuntimeMB {mb('runtime')}\n", "ascii")


def make_icon(dest: Path) -> None:
    """An .ico is a small table in front of PNGs."""
    pictures = [(size, (REPO / f"docs/images/icon-{size}.png").read_bytes()) for size in (64, 256)]
    head, body = struct.pack("<HHH", 0, 1, len(pictures)), b""
    for size, png in pictures:
        head += struct.pack("<BBBBHHII", size % 256, size % 256, 0, 0, 1, 32, len(png), 6 + 16 * len(pictures) + len(body))
        body += png
    dest.write_bytes(head + body)


def version() -> str:
    return re.search(r"<Version>([^<]+)</Version>", (APP / "Directory.Build.props").read_text("utf-8"))[1]


def compiler(cache: Path) -> Path:
    """Inno Setup, inside the cache and nowhere else on the PC."""
    folder = cache / "inno-7.1.1"
    if not (folder / "ISCC.exe").is_file():
        setup = fetch("innosetup.exe", *INNO, cache)
        subprocess.run([str(setup), "/VERYSILENT", "/SUPPRESSMSGBOXES", "/NORESTART", "/CURRENTUSER", "/PORTABLE=1",
                        f"/DIR={folder}"], check=True)
    return folder / "ISCC.exe"


def make_programs(payload: Path, app: Path | None) -> None:
    print("App", flush=True)
    if app:
        shutil.copytree(app, payload / "app")
    else:
        subprocess.run(["dotnet", "publish", str(APP / "Lectern.App"), "-c", "Release", "-o", str(payload / "app"),
                        "-p:DebugType=none"], check=True)
    if not (payload / "app/Lectern.exe").is_file():
        sys.exit("The app has no Lectern.exe")
    print("Engine", flush=True)
    copy_engine(payload / "engine")
    print("  " + " ".join(sorted(p.name for p in (payload / "engine").iterdir())))


def main() -> None:
    ask = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ask.add_argument("--app", type=Path, help="a published app, instead of publishing it here")
    ask.add_argument("--out", type=Path, default=HERE / "out")
    ask.add_argument("--cache", type=Path, default=HERE / "cache")
    ask.add_argument("--payload-only", action="store_true")
    ask.add_argument("--runtime-only", action="store_true", help="only Python and ffmpeg, for the engine's tests")
    ask.add_argument("--fast", action="store_true", help="hardly compressed, for a test")
    args = ask.parse_args()
    out, cache = args.out.resolve(), args.cache.resolve()
    payload = out / "payload"
    if payload.exists():
        shutil.rmtree(payload)
    payload.mkdir(parents=True)

    print("Downloads", flush=True)
    files = {name: fetch(name, url, sha, cache) for name, (url, sha) in PINS.items()}
    if not args.runtime_only:
        make_programs(payload, args.app)
    print("Runtime", flush=True)
    make_runtime(payload / "runtime", files)
    if bad := missing_dlls(payload / "runtime"):
        sys.exit("A new PC could not start this:\n  " + "\n  ".join(bad))
    compile_python(payload)
    # Written last. Setup replaces a runtime that has another version, or none.
    (payload / "runtime/version.txt").write_text(runtime_version(), "ascii")
    if args.runtime_only:
        return
    make_licences(payload / "licences", payload / "runtime", files)
    make_icon(payload / "Lectern.ico")
    write_sizes(payload)
    size = sum(p.stat().st_size for p in payload.rglob("*") if p.is_file())
    print(f"Payload: {size / 1e6:.0f} MB in {payload}", flush=True)
    if args.payload_only:
        return
    if sys.platform != "win32":
        sys.exit("The installer's compiler needs Windows. windows/setup/wine.sh does this step in Docker.")
    command = [str(compiler(cache)), f"/DAppVersion={version()}", f"/DRuntimeVersion={runtime_version()}",
               f"/DPayload={payload}", f"/O{out}", *(["/DFast"] if args.fast else []), "/Qp", str(HERE / "Lectern.iss")]
    subprocess.run(command, check=True)
    print(out / f"Lectern-Setup-{version()}.exe")


if __name__ == "__main__":
    main()
