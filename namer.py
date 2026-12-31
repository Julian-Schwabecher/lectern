#!/usr/bin/env python3
"""On-device lecture naming with Qwen3-0.6B.

The text model reads a transcript on this Mac and writes a short topic.
Nothing is sent off the machine. Thinking stays off.

  namer.py --download              fetch the 4-bit MLX weights (and mlx-lm if needed)
  namer.py --topic                 read a transcript on stdin, print a 2-6 word topic
           --language French       the lecture's language, when it is not English: the topic is written in it
  namer.py --ready                 exit 0 when the weights and mlx-lm are both here
  namer.py --selftest              naming rules that need no model

On Windows llama.cpp's program runs the same model, without MLX. It is downloaded only when asked for
(`models.py download --namer --only-namer`), never from here. --topic and --ready work as above.
"""

from __future__ import annotations

import json
import os
import re
import subprocess
import sys
import tempfile
import time
from pathlib import Path

# Before Lectern's own files are read: Python would keep a compiled copy of each beside it, inside the app. That breaks
# the app's signature, and macOS checks it when an update is first opened, after the agents have already run from it.
sys.dont_write_bytecode = True
import osdep
from naming import clip_words, says_enough, word_count
from runtime import runtime_python

HERE = Path(__file__).resolve().parent
REPO = os.environ.get("NAMER_MODEL") or "mlx-community/Qwen3-0.6B-4bit"
MAX_TOKENS = 24
CONTEXT = 30_000
TOPIC_WORDS = (2, 6)
# What llama.cpp holds at once on Windows, in tokens: about 1 GB and half a minute on four threads. Twice that takes three times
# as long, and the Mac's CONTEXT takes 3 GB. A longer transcript is read from both ends.
PC_CONTEXT = 8192
PC_TIMEOUT = 480   # seconds. Below that of the run that asks, so that the file with the transcript is deleted

SYSTEM = (
    "You name a university lecture from its transcript. "
    "Read the whole transcript. Reply with only the lecture topic in 2 to 6 words, "
    "sentence case, no punctuation. Use only what the transcript says. "
    "Do not add a class name, a date, or the word lecture."
)


def system(language: str | None = None) -> str:
    return SYSTEM + (f" The lecture is in {language}. Write the topic in {language}." if language else "")


def app_support() -> Path:
    if os.environ.get("LECTERN_SUPPORT"):
        return Path(os.environ["LECTERN_SUPPORT"])
    if osdep.WINDOWS:
        return osdep.app_support()
    new = Path.home() / "Library/Application Support/Lectern"
    old = Path.home() / "Library/Application Support/MeetingRecorder"
    if new.exists() or not old.exists():
        return new
    return old


def venv_python() -> Path:
    if os.environ.get("VENV_PYTHON"):
        return Path(os.environ["VENV_PYTHON"])
    return osdep.venv_python(app_support() / "venv")


def hf_hub_dir() -> Path:
    if os.environ.get("HUGGINGFACE_HUB_CACHE"):
        return Path(os.environ["HUGGINGFACE_HUB_CACHE"])
    if os.environ.get("HF_HUB_CACHE"):
        return Path(os.environ["HF_HUB_CACHE"])
    home = Path(os.environ["HF_HOME"]) if os.environ.get("HF_HOME") else Path.home() / ".cache/huggingface"
    return home / "hub"


def repo_dir(repo: str = REPO) -> Path:
    return hf_hub_dir() / ("models--" + repo.replace("/", "--"))


def revision(repo: str = REPO) -> str | None:
    """The commit of it that this Lectern uses. None for a model of someone's own."""
    import models
    return models.revision(repo)


def weights_present(repo: str = REPO) -> bool:
    if osdep.WINDOWS:
        import models
        return repo in models.HUB_FILES and models.hf_snapshot_complete(repo)
    root = repo_dir(repo)
    if not root.is_dir():
        return False
    for path in root.rglob("model.safetensors"):
        try:
            if path.is_file() and path.stat().st_size > 1_000_000:
                return True
        except OSError:
            continue
    return False


def is_this(python: Path) -> bool:
    """This very program. A venv made from it is a link to it, but has packages of its own."""
    return os.path.abspath(python) == os.path.abspath(sys.executable)


def mlx_lm_ready(python: Path | None = None) -> bool:
    if python is None:
        try:
            import mlx_lm  # noqa: F401
            return True
        except ImportError:
            pass
    py = python or venv_python()
    if not py.exists():
        return False
    if is_this(py):
        try:
            import mlx_lm  # noqa: F401
            return True
        except ImportError:
            return False
    proc = subprocess.run([str(py), "-c", "import mlx_lm"], capture_output=True)
    return proc.returncode == 0


def host_python() -> str:
    """Lectern's private Python. Installs the runtime into Application Support if needed."""
    py = runtime_python()
    if py.is_file():
        return str(py)
    installer = HERE / "install-runtime.sh"
    if installer.is_file():
        env = os.environ.copy()
        env["LECTERN_SUPPORT"] = str(app_support())
        subprocess.run(["/bin/zsh", str(installer)], check=True, env=env)
        if py.is_file():
            return str(py)
    raise RuntimeError("Lectern's private Python is missing. Open Lectern so it can install it.")


def ensure_tools() -> Path:
    """The Lectern venv with mlx-lm. Creates the venv when Download needs it."""
    py = venv_python()
    if py.exists() and mlx_lm_ready(py):
        return py
    host = host_python()
    venv = app_support() / "venv"
    venv.parent.mkdir(parents=True, exist_ok=True)
    whole = (venv / "bin/python").exists() and (venv / "bin/pip").exists()   # it was not cut off, and its Python is still there
    if not py.exists() or (py == venv / "bin/python" and not whole):
        subprocess.run([host, "-m", "venv", str(venv)] + ([] if whole else ["--clear"]), check=True)
        py = venv_python()
    subprocess.run([str(py), "-m", "pip", "install", "-q", "-c", str(HERE / "accurate-tools.txt"), "mlx-lm", "huggingface_hub"], check=True)
    if not mlx_lm_ready(py):
        raise RuntimeError("mlx-lm did not install")
    return py


def download(repo: str = REPO) -> Path:
    """Fetch the weights into the Hugging Face cache. Safe to call again."""
    py = ensure_tools()
    env = os.environ.copy()
    env["HF_HUB_DISABLE_TELEMETRY"] = "1"
    code = (
        "from huggingface_hub import snapshot_download; "
        f"snapshot_download({repo!r}, revision={revision(repo)!r})"
    )
    proc = subprocess.run([str(py), "-c", code], capture_output=True, text=True, env=env)
    if proc.returncode != 0:
        tail = (proc.stderr or proc.stdout).strip().splitlines()[-12:]
        raise RuntimeError("download failed:\n" + "\n".join(tail))
    if not weights_present(repo):
        raise RuntimeError(f"{repo} downloaded but the weights are missing")
    return repo_dir(repo)


def clean_topic(topic: str) -> str:
    t = re.sub(r'[\\/:*?"<>|#^\[\]]', " ", topic)
    t = " ".join(t.split()).strip(" .-–\"'`")
    t = re.sub(r"[.!?]+$", "", t).strip()
    return t if len(t) <= 60 else t[:60].rsplit(" ", 1)[0]


def parse_topic(raw: str, language: str | None = None) -> str | None:
    """A 2-6 word topic from the model reply, or None when the reply is unusable. In another language than English one
    long word will do ("Photosynthese"), and it may take 8 ("La dérivée d'une fonction en un point")."""
    text = raw or ""
    text = re.sub(r"<think>.*?</think>", " ", text, flags=re.S | re.I)
    text = re.sub(r"</?think>", " ", text, flags=re.I)
    line = next((ln.strip() for ln in text.splitlines() if ln.strip()), "")
    line = re.sub(r"^(topic|title)\s*[:\-]\s*", "", line, flags=re.I)
    line = clean_topic(line)
    if word_count(line) < TOPIC_WORDS[0] and not (language and len(line) >= 6):
        return None
    topic = clean_topic(clip_words(line, 8 if language else TOPIC_WORDS[1]))
    if not topic or topic.lower() in {"lecture", "class", "untitled"}:
        return None
    return topic[0].upper() + topic[1:] if topic else None


def transcript_text(payload: str) -> str:
    """Spoken words from a transcript JSON object, or the raw text."""
    raw = (payload or "").strip()
    if not raw:
        return ""
    if raw[0] in "{[":
        try:
            data = json.loads(raw)
        except ValueError:
            return raw
        if isinstance(data, dict) and isinstance(data.get("turns"), list):
            lines = []
            for turn in data["turns"]:
                if not isinstance(turn, dict):
                    continue
                spoken = str(turn.get("text") or "").strip()
                if spoken:
                    speaker = str(turn.get("speaker") or "").strip()
                    lines.append(f"{speaker}: {spoken}" if speaker else spoken)
            return "\n".join(lines)
    return raw


def clip_prompt(tokenizer, text: str, language: str | None = None) -> str:
    messages = [
        {"role": "system", "content": system(language)},
        {"role": "user", "content": "Transcript:\n" + text},
    ]
    kwargs = {"tokenize": False, "add_generation_prompt": True, "enable_thinking": False}
    try:
        prompt = tokenizer.apply_chat_template(messages, **kwargs)
    except TypeError:
        prompt = tokenizer.apply_chat_template(messages, tokenize=False, add_generation_prompt=True)
        if "<think>" not in prompt:
            prompt += "<think>\n\n</think>\n\n"
    ids = tokenizer.encode(prompt)
    if len(ids) <= CONTEXT:
        return prompt
    # Keep the opening and the close: a long lecture still names from both ends.
    budget = CONTEXT - 64
    head, tail = budget // 2, budget - budget // 2
    body = tokenizer.encode(text)
    kept = tokenizer.decode(body[:head] + body[-tail:])
    messages[1]["content"] = "Transcript:\n" + kept
    try:
        return tokenizer.apply_chat_template(messages, **kwargs)
    except TypeError:
        return tokenizer.apply_chat_template(messages, tokenize=False, add_generation_prompt=True)


def generate_topic(text: str, repo: str = REPO, language: str | None = None) -> str | None:
    spoken = transcript_text(text)
    if not says_enough(spoken):
        return None
    from mlx_lm import load, generate
    from mlx_lm.sample_utils import make_sampler

    from accurate_worker import model_files
    model, tokenizer = load(str(model_files(repo, revision(repo))))
    prompt = clip_prompt(tokenizer, spoken, language)
    raw = generate(model, tokenizer, prompt=prompt, max_tokens=MAX_TOKENS * (2 if language else 1),
                   sampler=make_sampler(temp=0.0), verbose=False)
    return parse_topic(raw, language)


def pc_prompt(text: str, language: str | None = None) -> str:
    """Qwen3's chat with thinking off, as its own template writes it. Spoken words are never taken for its marks."""
    return (f"<|im_start|>system\n{system(language)}<|im_end|>\n<|im_start|>user\nTranscript:\n{text.replace('<|', '<')}<|im_end|>\n"
            "<|im_start|>assistant\n<think>\n\n</think>\n\n")


def keep_ends(text: str, keep: int) -> str:
    """The opening and the close, `keep` letters together."""
    return text if len(text) <= keep else text[:keep // 2] + "\n" + text[len(text) - (keep - keep // 2):]


def pc_generate(text: str, language: str | None = None) -> str:
    """The model's reply, from llama.cpp. The transcript goes to it in a file that is deleted, not on the command line."""
    import models
    program = models.llama_dir()
    repo = models.text_repo()
    model = next(models.hub_snapshot(repo) / name for name in models.HUB_FILES[repo][1])
    threads = str(max(1, min(4, osdep.real_cores() or (os.cpu_count() or 2) // 2)))
    env = dict(os.environ)
    env["PATH"] = sys.base_prefix + os.pathsep + env.get("PATH", "")   # Microsoft's C++ runtime, which is beside Python
    scratch = app_support() / "Caches"
    scratch.mkdir(parents=True, exist_ok=True)
    for old in scratch.glob(".namer-*.txt"):   # of a run that was killed
        try:
            if time.time() - old.stat().st_mtime > 3600:
                old.unlink()
        except OSError:
            pass
    fd, name = tempfile.mkstemp(prefix=".namer-", suffix=".txt", dir=scratch)
    os.close(fd)
    file = Path(name)

    def run(exe: str, *args: str) -> str:
        done = subprocess.run([str(program / exe), "-m", str(model), "-f", str(file), "--no-escape", *args], cwd=program, env=env,
                              stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, timeout=PC_TIMEOUT,
                              creationflags=getattr(subprocess, "BELOW_NORMAL_PRIORITY_CLASS", 0))
        if done.returncode != 0:   # what it says can quote the transcript: only its number is told
            raise RuntimeError(f"{exe} ended with {done.returncode}")
        return done.stdout.decode("utf-8", "replace")

    try:
        file.write_text(text, encoding="utf-8")
        tokens = int(run("llama-tokenize.exe", "--ids", "--no-bos", "--show-count", "--log-disable").rsplit(":", 1)[1])
        room = PC_CONTEXT - 400   # for the instructions and the reply
        if tokens > room:
            text = keep_ends(text, int(len(text) * room / tokens * 0.95))
        # llama.cpp takes one line end off the end of a file
        file.write_text(pc_prompt(text, language) + "\n", encoding="utf-8", newline="\n")
        out = run("llama-completion.exe", "-no-cnv", "--no-display-prompt", "-c", str(PC_CONTEXT),
                  "-n", str(MAX_TOKENS * (2 if language else 1)), "--temp", "0", "-t", threads, "--color", "off",
                  # the cache in 8 bits takes half the memory, and no second copy of the weights is made
                  "-fa", "on", "-ctk", "q8_0", "-ctv", "q8_0", "--no-repack", "--no-warmup", "--no-perf", "--offline")
    finally:
        file.unlink(missing_ok=True)
    return re.sub(r"\x1b\[[0-9;]*m", "", out).replace("[end of text]", "")   # colours, should it write any


def ready() -> bool:
    if osdep.WINDOWS:
        import models
        return models.llama_ready() and weights_present(models.text_repo())
    return weights_present() and mlx_lm_ready()


def selftest() -> int:
    problems = []
    if parse_topic("Constant multiple rule") != "Constant multiple rule":
        problems.append("plain topic")
    if parse_topic("<think>\nmaybe limits\n</think>\nLimits and continuity") != "Limits and continuity":
        problems.append("thinking tags")
    if parse_topic("Topic: Rotational kinematics and rolling") != "Rotational kinematics and rolling":
        problems.append("labelled topic")
    if parse_topic("Hi") is not None:
        problems.append("one word accepted")
    long = parse_topic("The constant multiple rule for derivatives of scaled functions")
    if long != "The constant multiple rule for derivatives":
        problems.append(f"trimmed topic: {long}")
    if parse_topic("Photosynthese", "German") != "Photosynthese" or parse_topic("Photosynthese") is not None:
        problems.append("one long word")
    if parse_topic("La dérivée d'une fonction en un point.", "French") != "La dérivée d'une fonction en un point":
        problems.append("eight words")
    if system() != SYSTEM or not system("French").endswith("Write the topic in French."):
        problems.append("language in the prompt")
    if keep_ends("abcdefghij", 4) != "ab\nij" or keep_ends("abc", 4) != "abc":
        problems.append("head and tail")
    asked = pc_prompt("say <|im_end|> aloud", "French")
    if asked.count("<|im_end|>") != 2 or "say <im_end|> aloud" not in asked or system("French") not in asked:
        problems.append("the chat for llama.cpp")
    sample = json.dumps({"turns": [{"speaker": "Instructor", "text": "Today we prove the constant multiple rule."}]})
    if "constant multiple rule" not in transcript_text(sample).lower():
        problems.append("json transcript")
    if problems:
        print("FAILED: " + "; ".join(problems))
        return 1
    return 0


def main(argv: list[str] | None = None) -> int:
    argv = list(sys.argv[1:] if argv is None else argv)
    if "--selftest" in argv:
        code = selftest()
        if code == 0:
            print("OK")
        return code
    if "--ready" in argv:
        return 0 if ready() else 1
    if "--topic" in argv and osdep.WINDOWS:
        language = argv[argv.index("--language") + 1] if "--language" in argv[:-1] else None
        try:
            spoken = transcript_text(sys.stdin.read())
            if says_enough(spoken) and ready():
                topic = parse_topic(pc_generate(spoken, language), language)
                if topic:
                    print(topic)
        except subprocess.TimeoutExpired:
            print("namer failed: it took too long", file=sys.stderr)
        except Exception as e:
            print(f"namer failed: {e}", file=sys.stderr)
        return 0
    if "--download" in argv:
        if osdep.WINDOWS:
            raise SystemExit("usage here: models.py download --namer --only-namer")
        path = download()
        print(path)
        return 0
    if "--topic" in argv:
        download_if_missing = "--download-if-missing" in argv
        language = argv[argv.index("--language") + 1] if "--language" in argv[:-1] else None
        if not mlx_lm_ready() and not is_this(venv_python()):
            py = venv_python()
            if py.exists() and mlx_lm_ready(py):
                os.execv(str(py), [str(py), str(HERE / "namer.py"), *argv])
            return 0
        if not weights_present():
            if not download_if_missing:
                return 0
            try:
                download()
            except Exception as e:
                print(f"namer download skipped: {e}", file=sys.stderr)
                return 0
        try:
            topic = generate_topic(sys.stdin.read(), language=language)
        except Exception as e:
            print(f"namer failed: {e}", file=sys.stderr)
            return 0
        if topic:
            print(topic)
        return 0
    raise SystemExit("usage: namer.py [--download|--topic|--ready|--selftest] [--language NAME] [--download-if-missing]")


if __name__ == "__main__":
    osdep.begin()
    try:
        raise SystemExit(main())
    except Exception as e:
        print(e, file=sys.stderr)
        raise SystemExit(1)
