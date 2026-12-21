#!/usr/bin/env python3
"""Cloud transcription clients the pipeline can send audio to.

Lectern writes the list to
~/Library/Application Support/Lectern/cloud-clients.json
and the API keys beside it in cloud-keys.json (mode 0600). The next run
reads both. CLOUD_CLIENTS overrides the clients file; the keys file sits
next to it.

A client is one named connection: OpenAI, Groq, Deepgram, AssemblyAI, or
any OpenAI-compatible /audio/transcriptions endpoint. Assigning a client
to the draft or the accurate pass is optional. Unassigned, both passes
stay on this Mac. Speaker labels always stay on this Mac.

The HTTP calls use only the standard library, so the Python that
launchd already runs can reach a client without the accurate-pass venv.
"""

from __future__ import annotations

import json
import os
import subprocess
import tempfile
import time
import uuid
import wave
from pathlib import Path
from urllib.error import HTTPError, URLError
from urllib.request import Request, urlopen

from runtime import ffmpeg_bin

HERE = Path(__file__).resolve().parent
KINDS = ("openai", "deepgram", "assemblyai")
CHUNK_S = 600.0          # stay under the 25 MB Whisper upload limit
CHUNK_OVERLAP_S = 1.0
HTTP_TIMEOUT = 300
POLL_S = 2.0
POLL_LIMIT_S = 900.0

PRESETS = {
    "openai": {
        "name": "OpenAI",
        "kind": "openai",
        "base_url": "https://api.openai.com/v1",
        "model": "whisper-1",
    },
    "groq": {
        "name": "Groq",
        "kind": "openai",
        "base_url": "https://api.groq.com/openai/v1",
        "model": "whisper-large-v3",
    },
    "deepgram": {
        "name": "Deepgram",
        "kind": "deepgram",
        "base_url": "https://api.deepgram.com/v1",
        "model": "nova-3",
    },
    "assemblyai": {
        "name": "AssemblyAI",
        "kind": "assemblyai",
        "base_url": "https://api.assemblyai.com",
        "model": "best",
    },
    "custom": {
        "name": "Custom",
        "kind": "openai",
        "base_url": "",
        "model": "whisper-1",
    },
}


def app_support() -> Path:
    new = Path.home() / "Library/Application Support/Lectern"
    old = Path.home() / "Library/Application Support/MeetingRecorder"
    if new.exists() or not old.exists():
        return new
    return old


def clients_path() -> Path:
    if os.environ.get("CLOUD_CLIENTS"):
        return Path(os.environ["CLOUD_CLIENTS"])
    return app_support() / "cloud-clients.json"


def keys_path() -> Path:
    return clients_path().with_name("cloud-keys.json")


def empty_store() -> dict:
    return {"draft": None, "accurate": None, "clients": []}


def load_store() -> dict:
    path = clients_path()
    try:
        data = json.loads(path.read_text())
    except (OSError, ValueError):
        return empty_store()
    if not isinstance(data, dict):
        return empty_store()
    clients = [c for c in data.get("clients") or [] if isinstance(c, dict) and c.get("id")]
    ids = {c["id"] for c in clients}
    draft = data.get("draft") if data.get("draft") in ids else None
    accurate = data.get("accurate") if data.get("accurate") in ids else None
    return {"draft": draft, "accurate": accurate, "clients": clients}


def save_store(store: dict) -> None:
    path = clients_path()
    path.parent.mkdir(parents=True, exist_ok=True)
    tmp = path.with_suffix(path.suffix + ".tmp")
    tmp.write_text(json.dumps(store, indent=2) + "\n")
    tmp.replace(path)


def load_keys() -> dict[str, str]:
    try:
        data = json.loads(keys_path().read_text())
    except (OSError, ValueError):
        return {}
    if not isinstance(data, dict):
        return {}
    return {str(k): str(v) for k, v in data.items() if v}


def save_keys(keys: dict[str, str]) -> None:
    path = keys_path()
    path.parent.mkdir(parents=True, exist_ok=True)
    tmp = path.with_suffix(path.suffix + ".tmp")
    tmp.write_text(json.dumps(keys, indent=2) + "\n")
    os.chmod(tmp, 0o600)
    tmp.replace(path)
    os.chmod(path, 0o600)


def client_by_id(store: dict, client_id: str | None) -> dict | None:
    if not client_id:
        return None
    return next((c for c in store["clients"] if c.get("id") == client_id), None)


def active(role: str) -> dict | None:
    """The client assigned to 'draft' or 'accurate', if it has a key."""
    store = load_store()
    client = client_by_id(store, store.get(role))
    if not client:
        return None
    key = load_keys().get(client["id"], "").strip()
    if not key:
        return None
    out = dict(client)
    out["api_key"] = key
    return out


def client_label(client: dict | None) -> str:
    if not client:
        return ""
    name = (client.get("name") or "").strip() or client.get("id") or "cloud"
    model = (client.get("model") or "").strip()
    return f"{name} ({model})" if model else name


# ---------------------------------------------------------------- HTTP


def _headers(extra: dict[str, str] | None = None) -> dict[str, str]:
    h = {"User-Agent": "Lectern"}
    if extra:
        h.update(extra)
    return h


def _read_error(err: HTTPError) -> str:
    try:
        body = err.read().decode("utf-8", "replace").strip()
    except Exception:
        body = ""
    return (body or err.reason or str(err))[:300]


def http_json(url: str, *, method: str = "GET", headers: dict[str, str] | None = None,
              data: bytes | None = None, timeout: float = HTTP_TIMEOUT):
    req = Request(url, data=data, headers=_headers(headers), method=method)
    try:
        with urlopen(req, timeout=timeout) as resp:
            raw = resp.read()
    except HTTPError as e:
        raise RuntimeError(f"{method} {url.split('?')[0]} failed ({e.code}): {_read_error(e)}") from e
    except URLError as e:
        raise RuntimeError(f"{method} {url.split('?')[0]} failed: {e.reason}") from e
    if not raw:
        return {}
    try:
        return json.loads(raw.decode())
    except ValueError as e:
        raise RuntimeError(f"{method} {url.split('?')[0]} returned non-JSON") from e


def http_bytes(url: str, *, method: str = "POST", headers: dict[str, str] | None = None,
               data: bytes | None = None, timeout: float = HTTP_TIMEOUT) -> bytes:
    req = Request(url, data=data, headers=_headers(headers), method=method)
    try:
        with urlopen(req, timeout=timeout) as resp:
            return resp.read()
    except HTTPError as e:
        raise RuntimeError(f"{method} {url.split('?')[0]} failed ({e.code}): {_read_error(e)}") from e
    except URLError as e:
        raise RuntimeError(f"{method} {url.split('?')[0]} failed: {e.reason}") from e


def multipart(fields: list[tuple[str, str]], files: list[tuple[str, str, bytes, str]]) -> tuple[bytes, str]:
    boundary = uuid.uuid4().hex
    body = bytearray()
    for name, value in fields:
        body += f"--{boundary}\r\nContent-Disposition: form-data; name=\"{name}\"\r\n\r\n{value}\r\n".encode()
    for name, filename, content, ctype in files:
        body += (
            f"--{boundary}\r\nContent-Disposition: form-data; name=\"{name}\"; "
            f"filename=\"{filename}\"\r\nContent-Type: {ctype}\r\n\r\n"
        ).encode()
        body += content
        body += b"\r\n"
    body += f"--{boundary}--\r\n".encode()
    return bytes(body), f"multipart/form-data; boundary={boundary}"


# ---------------------------------------------------------------- audio helpers


def wav_duration(path: Path) -> float:
    try:
        with wave.open(str(path), "rb") as w:
            rate = w.getframerate() or 1
            return w.getnframes() / float(rate)
    except (wave.Error, OSError):
        size = path.stat().st_size if path.exists() else 0
        return max(0.0, (size - 44) / 32000.0)


def extract_wav(src: Path, dest: Path, start: float, end: float) -> None:
    """Slice a WAV the pipeline already converted and loudness-normalized."""
    subprocess.run(
        [ffmpeg_bin(), "-nostdin", "-y", "-i", str(src), "-ss", f"{start:.3f}", "-to", f"{end:.3f}",
         "-ac", "1", "-ar", "16000", "-c:a", "pcm_s16le", str(dest)],
        check=True, capture_output=True,
    )


def spread_words(text: str, start: float, end: float) -> list[tuple[str, float, float]]:
    tokens = [t for t in (text or "").split() if t]
    if not tokens:
        return []
    dur = max(end - start, 0.01)
    step = dur / len(tokens)
    return [(tok, start + i * step, start + (i + 1) * step) for i, tok in enumerate(tokens)]


def words_from_openai(payload: dict, duration: float) -> list[tuple[str, float, float]]:
    words = []
    for item in payload.get("words") or []:
        text = (item.get("word") or item.get("text") or "").strip()
        if not text:
            continue
        words.append((text, float(item.get("start") or 0), float(item.get("end") or 0)))
    if words:
        return words
    for seg in payload.get("segments") or []:
        text = (seg.get("text") or "").strip()
        if not text:
            continue
        words.extend(spread_words(text, float(seg.get("start") or 0), float(seg.get("end") or 0)))
    if words:
        return words
    return spread_words(payload.get("text") or "", 0.0, duration)


def words_from_deepgram(payload: dict, duration: float) -> list[tuple[str, float, float]]:
    channels = ((payload.get("results") or {}).get("channels") or [{}])
    alt = ((channels[0].get("alternatives") or [{}])[0]) if channels else {}
    words = []
    for item in alt.get("words") or []:
        text = (item.get("punctuated_word") or item.get("word") or "").strip()
        if not text:
            continue
        words.append((text, float(item.get("start") or 0), float(item.get("end") or 0)))
    if words:
        return words
    return spread_words(alt.get("transcript") or "", 0.0, duration)


def words_from_assemblyai(payload: dict, duration: float) -> list[tuple[str, float, float]]:
    words = []
    for item in payload.get("words") or []:
        text = (item.get("text") or "").strip()
        if not text:
            continue
        words.append((text, float(item.get("start") or 0) / 1000.0, float(item.get("end") or 0) / 1000.0))
    if words:
        return words
    return spread_words(payload.get("text") or "", 0.0, duration)


def offset_words(words: list[tuple[str, float, float]], offset: float) -> list[tuple[str, float, float]]:
    return [(t, s + offset, e + offset) for t, s, e in words]


def merge_chunk_words(chunks: list[tuple[float, float, list[tuple[str, float, float]]]]) -> list[tuple[str, float, float]]:
    """Keep each chunk's words, dropping the overlap already covered by the previous chunk."""
    out: list[tuple[str, float, float]] = []
    covered = -1.0
    for start, _end, words in chunks:
        for text, s, e in words:
            if s + 0.02 < covered:
                continue
            out.append((text, s, e))
            covered = max(covered, e)
        covered = max(covered, start)
    return out


# ---------------------------------------------------------------- providers


def _openai_url(client: dict) -> str:
    base = (client.get("base_url") or PRESETS["openai"]["base_url"]).rstrip("/")
    if base.endswith("/audio/transcriptions"):
        return base
    return base + "/audio/transcriptions"


def transcribe_openai(wav: Path, client: dict, prompt: str | None = None) -> list[tuple[str, float, float]]:
    audio = wav.read_bytes()
    language = (client.get("language") or "en").strip() or "en"
    model = (client.get("model") or "whisper-1").strip() or "whisper-1"
    fields = [("model", model), ("language", language), ("response_format", "verbose_json"),
              ("timestamp_granularities[]", "word"), ("timestamp_granularities[]", "segment")]
    if prompt:
        fields.append(("prompt", prompt[:800]))
    body, ctype = multipart(fields, [("file", wav.name, audio, "audio/wav")])
    headers = {"Authorization": f"Bearer {client['api_key']}", "Content-Type": ctype}
    try:
        payload = http_json(_openai_url(client), method="POST", headers=headers, data=body)
    except RuntimeError as first:
        # Some compatible servers reject timestamp_granularities.
        fields = [("model", model), ("language", language), ("response_format", "verbose_json")]
        if prompt:
            fields.append(("prompt", prompt[:800]))
        body, ctype = multipart(fields, [("file", wav.name, audio, "audio/wav")])
        headers["Content-Type"] = ctype
        try:
            payload = http_json(_openai_url(client), method="POST", headers=headers, data=body)
        except RuntimeError:
            raise first
    if isinstance(payload, str):
        payload = {"text": payload}
    return words_from_openai(payload if isinstance(payload, dict) else {"text": str(payload)}, wav_duration(wav))


def transcribe_deepgram(wav: Path, client: dict, prompt: str | None = None) -> list[tuple[str, float, float]]:
    base = (client.get("base_url") or PRESETS["deepgram"]["base_url"]).rstrip("/")
    model = (client.get("model") or "nova-3").strip() or "nova-3"
    language = (client.get("language") or "en").strip() or "en"
    query = f"model={model}&language={language}&punctuate=true&smart_format=true"
    if prompt:
        query += "&keywords=" + ",".join(prompt.split()[:20])
    url = f"{base}/listen?{query}"
    headers = {"Authorization": f"Token {client['api_key']}", "Content-Type": "audio/wav"}
    payload = http_json(url, method="POST", headers=headers, data=wav.read_bytes())
    return words_from_deepgram(payload, wav_duration(wav))


def transcribe_assemblyai(wav: Path, client: dict, prompt: str | None = None) -> list[tuple[str, float, float]]:
    base = (client.get("base_url") or PRESETS["assemblyai"]["base_url"]).rstrip("/")
    key = client["api_key"]
    upload = json.loads(http_bytes(f"{base}/v2/upload", headers={"authorization": key,
                                                                "content-type": "application/octet-stream"},
                                   data=wav.read_bytes()).decode() or "{}")
    audio_url = upload.get("upload_url")
    if not audio_url:
        raise RuntimeError("AssemblyAI upload returned no upload_url")
    body = {"audio_url": audio_url, "language_code": (client.get("language") or "en")}
    model = (client.get("model") or "best").strip()
    if model:
        body["speech_model"] = model
        body["model"] = model
    if prompt:
        body["word_boost"] = prompt.split()[:50]
    created = http_json(f"{base}/v2/transcript", method="POST",
                        headers={"authorization": key, "content-type": "application/json"},
                        data=json.dumps(body).encode())
    job = created.get("id")
    if not job:
        raise RuntimeError("AssemblyAI returned no transcript id")
    deadline = time.time() + POLL_LIMIT_S
    while time.time() < deadline:
        payload = http_json(f"{base}/v2/transcript/{job}", headers={"authorization": key})
        status = payload.get("status")
        if status == "completed":
            return words_from_assemblyai(payload, wav_duration(wav))
        if status == "error":
            raise RuntimeError(f"AssemblyAI failed: {payload.get('error') or 'unknown error'}")
        time.sleep(POLL_S)
    raise RuntimeError("AssemblyAI transcript timed out")


def transcribe_wav(wav: Path, client: dict, prompt: str | None = None) -> list[tuple[str, float, float]]:
    kind = client.get("kind") or "openai"
    if kind == "deepgram":
        return transcribe_deepgram(wav, client, prompt)
    if kind == "assemblyai":
        return transcribe_assemblyai(wav, client, prompt)
    return transcribe_openai(wav, client, prompt)


def transcribe_words(wav: Path, client: dict, prompt: str | None = None) -> list[tuple[str, float, float]]:
    """Word timestamps for a whole recording, chunked when the file is long."""
    duration = wav_duration(wav)
    if duration <= CHUNK_S + 1:
        return transcribe_wav(wav, client, prompt)
    chunks = []
    start = 0.0
    with tempfile.TemporaryDirectory(prefix="lectern-cloud-") as tmp:
        tmp = Path(tmp)
        n = 0
        while start < duration:
            end = min(duration, start + CHUNK_S)
            piece = tmp / f"chunk-{n}.wav"
            extract_wav(wav, piece, start, end)
            words = offset_words(transcribe_wav(piece, client, prompt), start)
            chunks.append((start, end, words))
            if end >= duration:
                break
            start = end - CHUNK_OVERLAP_S
            n += 1
    return merge_chunk_words(chunks)


def transcribe_text(wav: Path, client: dict, prompt: str | None = None) -> str:
    return " ".join(t for t, _s, _e in transcribe_words(wav, client, prompt)).strip()


def check_url(client: dict) -> str:
    base = (client.get("base_url") or "").rstrip("/")
    kind = client.get("kind") or "openai"
    if kind == "deepgram":
        return base + "/projects"
    if kind == "assemblyai":
        return base + "/v2/transcript?limit=1"
    return base + "/models"


def check_key(client: dict, key: str) -> dict:
    """Ask the provider whether the key works, without sending lecture audio."""
    trimmed = (key or "").strip()
    if not trimmed:
        return {"status": "refused", "detail": "No API key was entered."}
    kind = client.get("kind") or "openai"
    if kind == "deepgram":
        headers = {"Authorization": f"Token {trimmed}"}
    elif kind == "assemblyai":
        headers = {"Authorization": trimmed}
    else:
        headers = {"Authorization": f"Bearer {trimmed}"}
    url = check_url(client)
    req = Request(url, headers=_headers(headers), method="GET")
    try:
        with urlopen(req, timeout=20) as resp:
            status = resp.status
    except HTTPError as e:
        if e.code in (401, 403):
            return {"status": "refused", "detail": f"The server refused the key ({e.code}). {_read_error(e)}"}
        if e.code == 404 and not any((client.get("base_url") or "").startswith(p["base_url"])
                                     for p in PRESETS.values() if p.get("base_url")):
            return {"status": "unchecked",
                    "detail": "The server has no key-check page. The client was saved, but Lectern could not confirm the key."}
        return {"status": "unchecked", "detail": f"The key check returned {e.code}."}
    except URLError as e:
        return {"status": "unchecked", "detail": str(e.reason)}
    if 200 <= status < 300:
        return {"status": "ok", "detail": "The key worked."}
    return {"status": "unchecked", "detail": f"The key check returned {status}."}


# ---------------------------------------------------------------- self-test


def _write_silence(path: Path, seconds: float = 1.0) -> None:
    frames = int(16000 * seconds)
    with wave.open(str(path), "wb") as w:
        w.setnchannels(1)
        w.setsampwidth(2)
        w.setframerate(16000)
        w.writeframes(b"\x00\x00" * frames)


def selftest() -> int:
    """Parsers, store round-trip, and a mock OpenAI-compatible server. Prints OK or what failed."""
    from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
    import threading

    problems: list[str] = []

    def check(name: str, got, want) -> None:
        if got != want:
            problems.append(f"{name}: want {want!r}, got {got!r}")

    check("openai words",
          words_from_openai({"words": [{"word": "Hello", "start": 0.1, "end": 0.4},
                                       {"word": "there", "start": 0.4, "end": 0.8}]}, 1.0),
          [("Hello", 0.1, 0.4), ("there", 0.4, 0.8)])
    check("openai segments fallback",
          [w[0] for w in words_from_openai({"segments": [{"text": "Hello there", "start": 0, "end": 1}]}, 1.0)],
          ["Hello", "there"])
    check("deepgram words",
          words_from_deepgram({"results": {"channels": [{"alternatives": [{"words": [
              {"word": "hello", "punctuated_word": "Hello", "start": 0.0, "end": 0.3}]}]}]}}, 1.0),
          [("Hello", 0.0, 0.3)])
    check("assemblyai ms",
          words_from_assemblyai({"words": [{"text": "Hello", "start": 100, "end": 400}]}, 1.0),
          [("Hello", 0.1, 0.4)])
    merged = merge_chunk_words([
        (0.0, 2.0, [("one", 0.0, 0.4), ("two", 1.6, 1.9)]),
        (1.0, 3.0, [("two", 1.6, 1.9), ("three", 2.1, 2.5)]),
    ])
    check("chunk overlap drops the repeated word", [w[0] for w in merged], ["one", "two", "three"])

    class Handler(BaseHTTPRequestHandler):
        def log_message(self, *_args) -> None:
            return

        def do_POST(self) -> None:  # noqa: N802
            length = int(self.headers.get("Content-Length") or 0)
            body = self.rfile.read(length)
            if self.path.startswith("/v1/audio/transcriptions"):
                if b"whisper-1" not in body or b"RIFF" not in body:
                    self.send_response(400)
                    self.end_headers()
                    return
                payload = json.dumps({"text": "Cloud lecture", "words": [
                    {"word": "Cloud", "start": 0.0, "end": 0.4},
                    {"word": "lecture", "start": 0.4, "end": 0.9},
                ]}).encode()
            elif self.path.startswith("/v1/listen"):
                payload = json.dumps({"results": {"channels": [{"alternatives": [{
                    "transcript": "Deep gram",
                    "words": [{"punctuated_word": "Deep", "start": 0.0, "end": 0.2},
                              {"punctuated_word": "gram", "start": 0.2, "end": 0.5}],
                }]}]}}).encode()
            elif self.path == "/v2/upload":
                payload = json.dumps({"upload_url": f"http://127.0.0.1:{self.server.server_port}/audio"}).encode()
            elif self.path == "/v2/transcript":
                payload = json.dumps({"id": "job-1", "status": "queued"}).encode()
            else:
                self.send_response(404)
                self.end_headers()
                return
            self.send_response(200)
            self.send_header("Content-Type", "application/json")
            self.send_header("Content-Length", str(len(payload)))
            self.end_headers()
            self.wfile.write(payload)

        def do_GET(self) -> None:  # noqa: N802
            auth = self.headers.get("Authorization") or ""
            if self.path.startswith("/v1/models") or self.path.startswith("/v1/projects") or self.path.startswith("/v2/transcript?"):
                good = auth in ("Bearer k-oa", "Token k-dg", "k-aa", "Bearer good-key")
                if not good:
                    payload = b'{"error":"invalid api key"}'
                    self.send_response(401)
                    self.send_header("Content-Type", "application/json")
                    self.send_header("Content-Length", str(len(payload)))
                    self.end_headers()
                    self.wfile.write(payload)
                    return
                payload = b'{"data":[]}'
                self.send_response(200)
                self.send_header("Content-Type", "application/json")
                self.send_header("Content-Length", str(len(payload)))
                self.end_headers()
                self.wfile.write(payload)
                return
            if self.path == "/v2/transcript/job-1":
                payload = json.dumps({"status": "completed", "text": "Assembled",
                                      "words": [{"text": "Assembled", "start": 0, "end": 500}]}).encode()
                self.send_response(200)
                self.send_header("Content-Type", "application/json")
                self.send_header("Content-Length", str(len(payload)))
                self.end_headers()
                self.wfile.write(payload)
                return
            self.send_response(404)
            self.end_headers()

    server = ThreadingHTTPServer(("127.0.0.1", 0), Handler)
    thread = threading.Thread(target=server.serve_forever, daemon=True)
    thread.start()
    root = f"http://127.0.0.1:{server.server_port}"
    saved = {k: os.environ.get(k) for k in ("CLOUD_CLIENTS",)}
    try:
        with tempfile.TemporaryDirectory(prefix="lectern-cloud-test-") as tmp:
            tmp = Path(tmp)
            os.environ["CLOUD_CLIENTS"] = str(tmp / "cloud-clients.json")
            wav = tmp / "clip.wav"
            _write_silence(wav, 1.0)
            store = {
                "draft": "oa",
                "accurate": "dg",
                "clients": [
                    {"id": "oa", "name": "Local OpenAI", "kind": "openai",
                     "base_url": root + "/v1", "model": "whisper-1", "language": "en"},
                    {"id": "dg", "name": "Local Deepgram", "kind": "deepgram",
                     "base_url": root + "/v1", "model": "nova-3", "language": "en"},
                    {"id": "aa", "name": "Local Assembly", "kind": "assemblyai",
                     "base_url": root, "model": "best", "language": "en"},
                ],
            }
            save_store(store)
            save_keys({"oa": "k-oa", "dg": "k-dg", "aa": "k-aa"})
            loaded = load_store()
            check("store keeps the draft client", loaded["draft"], "oa")
            check("keys stay out of the clients file", "k-oa" in clients_path().read_text(), False)
            draft = active("draft")
            check("draft client is the assigned one", draft["name"] if draft else None, "Local OpenAI")
            words = transcribe_words(wav, draft)
            check("openai mock returns timed words", words, [("Cloud", 0.0, 0.4), ("lecture", 0.4, 0.9)])
            accurate = active("accurate")
            check("deepgram mock text", transcribe_text(wav, accurate), "Deep gram")
            assembly = dict(loaded["clients"][2])
            assembly["api_key"] = "k-aa"
            check("assemblyai mock text", transcribe_text(wav, assembly), "Assembled")
            check("missing key is inactive", active("accurate")["id"], "dg")
            check("good openai key", check_key(draft, "k-oa")["status"], "ok")
            check("bad openai key", check_key(draft, "wrong")["status"], "refused")
            check("good deepgram key", check_key(accurate, "k-dg")["status"], "ok")
            check("good assemblyai key", check_key(assembly, "k-aa")["status"], "ok")
            save_keys({"oa": "k-oa"})
            check("no key means the pass stays local", active("accurate"), None)
    finally:
        server.shutdown()
        for k, v in saved.items():
            if v is None:
                os.environ.pop(k, None)
            else:
                os.environ[k] = v

    if problems:
        print("FAILED: " + "; ".join(problems))
        return 1
    print("OK")
    return 0


if __name__ == "__main__":
    import sys
    raise SystemExit(selftest() if "--selftest" in sys.argv else 0)
