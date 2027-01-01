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

import contextlib
import difflib
import json
import os
import re
import socket
import subprocess
import tempfile
import time
import uuid
import wave
from http.client import HTTPException
from pathlib import Path
from urllib.error import HTTPError
from urllib.parse import quote, urlsplit
from urllib.request import HTTPRedirectHandler, Request, build_opener

import sys
sys.dont_write_bytecode = True  # a compiled copy beside it would break the Mac app's signature
import languages
import osdep
from runtime import ffmpeg_bin

HERE = Path(__file__).resolve().parent
KINDS = ("openai", "deepgram", "assemblyai")
CHUNK_S = 600.0          # stay under the 25 MB Whisper upload limit
CHUNK_OVERLAP_S = 1.0
WHOLE = "lectern-cloud"  # the model of a server that takes a whole recording at once, as AAC
WHOLE_LANGUAGES = frozenset("ar de el en es fr it ja ko nl pl pt vi zh".split())  # and all its model knows
WHOLE_S = 5 * 3600.0     # and no longer one than this
HTTP_TIMEOUT = 300
POLL_S = 2.0
POLL_LIMIT_S = 900.0
BUSY_WAITS = (2, 8, 20, 35)  # s between tries while a service is overloaded or can't be reached;
                             # together more than the minute most limits count in
LONGEST_WAIT_S = 60.0        # one wait, when the service asks for more

PRESETS = {
    "openai": {
        "name": "OpenAI",
        "kind": "openai",
        "base_url": "https://api.openai.com/v1",
        "model": "gpt-transcribe",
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
    if osdep.WINDOWS:
        return osdep.app_support()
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
    osdep.replace(tmp, path)


def load_keys() -> dict[str, str]:
    try:
        data = json.loads(keys_path().read_text())
    except (OSError, ValueError):
        return {}
    if not isinstance(data, dict):
        return {}
    return {str(k): osdep.unprotect(str(v)) for k, v in data.items() if v}


def save_keys(keys: dict[str, str]) -> None:
    path = keys_path()
    path.parent.mkdir(parents=True, exist_ok=True)
    tmp = path.with_suffix(path.suffix + ".tmp")
    tmp.write_text(json.dumps({k: osdep.protect(v) for k, v in keys.items()}, indent=2) + "\n")
    os.chmod(tmp, 0o600)
    osdep.replace(tmp, path)
    os.chmod(path, 0o600)


def client_by_id(store: dict, client_id: str | None) -> dict | None:
    if not client_id:
        return None
    return next((c for c in store["clients"] if c.get("id") == client_id), None)


def clean_key(key: str | None) -> str:
    """An API key without what was pasted along with it: spaces, line breaks, invisible characters.
    A header can't hold them, and the error for that quotes the header, which would be in the log."""
    return "".join(c for c in key or "" if "!" <= c <= "~")


def active(role: str) -> dict | None:
    """The client assigned to 'draft' or 'accurate', if it has a key."""
    store = load_store()
    client = client_by_id(store, store.get(role))
    if not client:
        return None
    key = clean_key(load_keys().get(client["id"]))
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


def has_times(client: dict) -> bool:
    """Whether the client's model says when each word was said. OpenAI's models after whisper-1 give the text alone, and
    refuse to be asked for more. That goes by the name, on every server: gpt-transcribe, openai/gpt-4o-transcribe."""
    return (client.get("kind") or "openai") != "openai" or not re.match(
        r"(?:.*/)?gpt-.*transcribe", (client.get("model") or "").strip(), re.IGNORECASE)


def takes_whole(client: dict) -> bool:
    """Whether the client's server wants a recording in one piece. Every piece can cost it a start of its GPU."""
    return (client.get("kind") or "openai") == "openai" and (client.get("model") or "").strip().lower() == WHOLE


def knows(client: dict, language: str) -> bool:
    """Whether the client can be asked for this language. Only Lectern Cloud's are known here; the others get every one."""
    return not takes_whole(client) or language in WHOLE_LANGUAGES


# ---------------------------------------------------------------- HTTP


def _headers(extra: dict[str, str] | None = None) -> dict[str, str]:
    h = {"User-Agent": "Lectern"}
    if extra:
        h.update(extra)
    return h


class SameServer(HTTPRedirectHandler):
    """Doesn't follow a redirect to another server: the API key would go there as well."""

    def redirect_request(self, req, fp, code, msg, headers, newurl):
        if urlsplit(newurl)[:2] != urlsplit(req.full_url)[:2]:
            return None
        return super().redirect_request(req, fp, code, msg, headers, newurl)


urlopen = build_opener(SameServer).open


def _read_error(err: HTTPError) -> str:
    try:
        body = err.read().decode("utf-8", "replace").strip()
    except Exception:
        body = ""
    return body or err.reason or str(err)


class Unavailable(RuntimeError):
    """The service takes no request of ours now, whatever is in it: too many of them (429, also
    after BUSY_WAITS), a wrong key, no credit, no rights, an unknown model or address."""


class NoReply(Unavailable):
    """No connection or an overloaded server, also after BUSY_WAITS, or a time-out. That can be
    this one request's fault, so the next may still work."""


def http_bytes(url: str, *, method: str = "POST", headers: dict[str, str] | None = None,
               data: bytes | None = None, timeout: float = HTTP_TIMEOUT) -> bytes:
    what = f"{method} {url.split('?')[0]} failed"
    for pause in (*BUSY_WAITS, None):
        # A new Request for every try. On its way through a proxy urllib rewrites the one it gets,
        # and the third try with the same one would send the key and the sound unencrypted.
        req = Request(url, data=data, headers=_headers(headers), method=method)
        began, asked = time.monotonic(), 0.0
        try:
            with urlopen(req, timeout=timeout) as resp:
                return resp.read()
        except HTTPError as e:
            said = _read_error(e)
            broke = e.code == 400 and re.search("blocked_api_access|account balance", said)  # Groq, AssemblyAI
            kind = (Unavailable if broke or e.code in (401, 402, 403, 404, 429)
                    else NoReply if e.code in (502, 503, 504, *range(520, 531)) else RuntimeError)
            error, again = kind(f"{what} ({e.code}): {said[:300]}"), e.code == 429 or kind is NoReply
            try:  # most services say how long to wait
                asked = float(e.headers.get("Retry-After"))
            except (TypeError, ValueError):
                pass
        except (OSError, HTTPException) as e:
            reason = getattr(e, "reason", e)
            error, again = NoReply(f"{what}: {reason}"), not isinstance(reason, (TimeoutError, socket.timeout))
        if (pause is None or not again or asked > len(BUSY_WAITS) * LONGEST_WAIT_S
                or time.monotonic() - began > LONGEST_WAIT_S):
            raise error
        time.sleep(max(pause, min(asked, LONGEST_WAIT_S)))
    raise AssertionError("not reached")


def http_json(url: str, *, method: str = "GET", headers: dict[str, str] | None = None,
              data: bytes | None = None, timeout: float = HTTP_TIMEOUT):
    raw = http_bytes(url, method=method, headers=headers, data=data, timeout=timeout)
    if not raw:
        return {}
    try:
        return json.loads(raw.decode())
    except ValueError as e:
        raise RuntimeError(f"{method} {url.split('?')[0]} returned non-JSON") from e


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
    subprocess.run(
        # The times come before the file: behind it, ffmpeg reads all that lies before them, for every piece of a long lecture.
        [ffmpeg_bin(), "-nostdin", "-y", "-ss", f"{start:.3f}", "-to", f"{end:.3f}", "-i", str(src),
         "-ac", "1", "-ar", "16000", "-c:a", "pcm_s16le", str(dest)],
        check=True, capture_output=True,
    )


def as_aac(wav: Path) -> bytes:
    """The recording as an .m4a, about a fifth of the size. The same recording always gives the same bytes: by those the
    server knows one it already has."""
    with tempfile.TemporaryDirectory(prefix="lectern-cloud-") as tmp:
        out = Path(tmp) / "recording.m4a"
        subprocess.run([ffmpeg_bin(), "-nostdin", "-y", "-i", str(wav), "-ac", "1", "-ar", "16000", "-c:a", "aac",
                        "-b:a", "48k", "-map_metadata", "-1", "-fflags", "+bitexact", str(out)], check=True, capture_output=True)
        return out.read_bytes()


def spread_words(text: str, start: float, end: float) -> list[tuple[str, float, float]]:
    tokens = [t for t in languages.split(text or "") if t]
    if not tokens:
        return []
    dur = max(end - start, 0.01)
    step = dur / len(tokens)
    return [(tok, start + i * step, start + (i + 1) * step) for i, tok in enumerate(tokens)]


def punctuated(words: list[tuple[str, float, float]], text: str) -> list[tuple[str, float, float]]:
    """OpenAI's list of timed words leaves the punctuation out and its text has it, so each word is
    written as in the text. Without a full stop nothing downstream can tell where a sentence ends."""
    def plain(token: str) -> str:
        return re.sub(r"\W", "", token).lower()

    written, out = languages.split(text), list(words)
    match = difflib.SequenceMatcher(None, [plain(w[0]) for w in words], [plain(t) for t in written], autojunk=False)
    for i, j, n in match.get_matching_blocks():
        for k in range(n):
            out[i + k] = (written[j + k], *words[i + k][1:])
    return out


def words_from_openai(payload: dict, duration: float) -> list[tuple[str, float, float]]:
    words = []
    for item in payload.get("words") or []:
        text = (item.get("word") or item.get("text") or "").strip()
        if not text:
            continue
        words.append((text, float(item.get("start") or 0), float(item.get("end") or 0)))
    if words and languages.no_spaces():   # parts of words, which only the text puts together
        return [w[:3] for w in languages.on_times(str(payload.get("text") or ""), words)]
    if words:
        return punctuated(words, str(payload.get("text") or ""))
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
    """Keep each chunk's words, dropping the overlap already covered by the previous chunk. A word
    can be said to end long after its chunk does, which covers nothing of the next one."""
    out: list[tuple[str, float, float]] = []
    covered = -1.0
    for start, end, words in chunks:
        for text, s, e in words:
            if s + 0.02 < covered:
                continue
            out.append((text, s, e))
            covered = max(covered, min(e, end))
        covered = max(covered, start)
    return out


# ---------------------------------------------------------------- providers


def language_for(client: dict) -> str:
    """The language a client is asked for: that of the lecture's class, or in an English one what the client itself says."""
    if languages.now != languages.ENGLISH:
        return languages.now
    return (client.get("language") or "en").strip() or "en"


def who(client: dict) -> list:
    """The client, as far as its answers depend on it."""
    return [*(client.get(k) for k in ("kind", "base_url", "model")),
            client.get("language") if languages.now == languages.ENGLISH else languages.now]


def _openai_url(client: dict) -> str:
    base = (client.get("base_url") or PRESETS["openai"]["base_url"]).rstrip("/")
    if base.endswith("/audio/transcriptions"):
        return base
    return base + "/audio/transcriptions"


def transcribe_openai(wav: Path, client: dict, prompt: str | None = None,
                      timed: bool = True) -> list[tuple[str, float, float]]:
    whole = takes_whole(client)
    sound = ("recording.m4a", as_aac(wav), "audio/mp4") if whole else (wav.name, wav.read_bytes(), "audio/wav")
    language = language_for(client)
    model = (client.get("model") or "whisper-1").strip() or "whisper-1"
    lists = not has_times(client) and not model.lower().rpartition("/")[2].startswith("gpt-4o")

    def ask(form: str, *units: str) -> list[tuple[str, float, float]]:
        if lists:  # gpt-transcribe refuses "language", and any request with one odd keyword
            fields = [("model", model), ("response_format", form), ("languages[]", language)]
            terms: list[str] = []
            for term in (prompt or "").split(", "):
                if term.strip() and not re.search(r"[<>\r\n]", term) and len(", ".join([*terms, term])) <= 800:
                    terms.append(term)
            fields += [("keywords[]", term) for term in terms]
        else:
            fields = [("model", model), ("language", language), ("response_format", form),
                      *(("timestamp_granularities[]", unit) for unit in units)]
            if prompt:
                fields.append(("prompt", prompt[:800]))
        body, ctype = multipart(fields, [("file", *sound)])
        headers = {"Authorization": f"Bearer {client['api_key']}", "Content-Type": ctype}
        payload = http_json(_openai_url(client), method="POST", headers=headers, data=body)
        if isinstance(payload, str):
            payload = {"text": payload}
        if not isinstance(payload, dict) or not payload.keys() & {"text", "words", "segments"}:
            raise RuntimeError(f"POST {_openai_url(client)} returned no transcript: {str(payload)[:200]}")
        return words_from_openai(payload, wav_duration(wav))

    if not has_times(client):
        return ask("json")
    # "json" is the form every model has, but it comes without times. Some compatible servers
    # reject timestamp_granularities.
    tries = (("verbose_json", "word", "segment") if timed else ("json",)), ("verbose_json",)
    errors = []
    for form in tries:
        try:
            return ask(*form)
        except Unavailable:
            raise
        except RuntimeError as e:
            errors.append(e)
    raise errors[0]


def transcribe_deepgram(wav: Path, client: dict, prompt: str | None = None) -> list[tuple[str, float, float]]:
    base = (client.get("base_url") or PRESETS["deepgram"]["base_url"]).rstrip("/")
    model = (client.get("model") or "nova-3").strip() or "nova-3"
    language = language_for(client)
    query = f"model={quote(model)}&language={quote(language)}&punctuate=true&smart_format=true"
    # Nova-3 and Flux take "keyterm", one for every term. The models before them take "keywords",
    # which are single words.
    terms = [term for term in (prompt or "").split(", ") if term.strip()]
    if model.startswith(("nova-3", "flux")):
        while len(", ".join(terms).encode()) > 1000:  # with over 500 tokens it refuses the request
            terms.pop()
        query += "".join(f"&keyterm={quote(term, safe='')}" for term in terms)
    else:
        query += "".join(f"&keywords={quote(term, safe='')}" for term in terms if " " not in term)
    url = f"{base}/listen?{query}"
    headers = {"Authorization": f"Token {client['api_key']}", "Content-Type": "audio/wav"}
    payload = http_json(url, method="POST", headers=headers, data=wav.read_bytes())
    if not isinstance(payload, dict) or "results" not in payload:
        raise RuntimeError(f"POST {base}/listen returned no transcript: {str(payload)[:200]}")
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
    body = {"audio_url": audio_url, "language_code": language_for(client)}
    model = (client.get("model") or "best").strip()
    if model:
        body["speech_model"] = model
        body["model"] = model
    terms = [term for term in (prompt or "").split(", ") if 0 < len(term.split()) <= 6]  # it takes no longer ones
    if terms:
        body["word_boost"] = terms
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
    raise NoReply("AssemblyAI transcript timed out")


def transcribe_wav(wav: Path, client: dict, prompt: str | None = None) -> list[tuple[str, float, float]]:
    kind = client.get("kind") or "openai"
    if kind == "deepgram":
        return transcribe_deepgram(wav, client, prompt)
    if kind == "assemblyai":
        return transcribe_assemblyai(wav, client, prompt)
    return transcribe_openai(wav, client, prompt)


def read_kept(kept: Path | None) -> dict:
    """What a run that broke off has left in `kept`."""
    with contextlib.suppress(OSError, ValueError):
        before = json.loads(kept.read_text()) if kept else {}
        if isinstance(before, dict):
            return before
    return {}


def write_kept(kept: Path | None, data: dict) -> None:
    if kept:
        with contextlib.suppress(OSError):   # a full disk: then they are asked for again
            kept.parent.mkdir(parents=True, exist_ok=True)
            part = kept.with_suffix(".tmp")
            part.write_text(json.dumps(data))
            part.replace(kept)


def asked_for(client: dict, prompt: str | None) -> str:
    """What an answer depends on besides the sound. With another model or other words the old answers are void."""
    return json.dumps([*who(client), prompt])


def transcribe_words(wav: Path, client: dict, prompt: str | None = None, kept: Path | None = None) -> list[tuple[str, float, float]]:
    """Word timestamps for a whole recording, chunked when the file is long. `kept` is a file for the chunks that are
    done, so that a run after one that broke off goes on from there."""
    duration, most = wav_duration(wav), WHOLE_S if takes_whole(client) else CHUNK_S
    if duration <= most + 1:
        return transcribe_wav(wav, client, prompt)
    asked = asked_for(client, prompt)
    before = read_kept(kept)
    done: dict = before["done"] if before.get("asked") == asked else {}
    chunks = []
    start = 0.0
    with tempfile.TemporaryDirectory(prefix="lectern-cloud-") as tmp:
        tmp = Path(tmp)
        n = 0
        while start < duration:
            end = min(duration, start + most)
            words = done.get(str(n))
            if words is None:
                piece = tmp / f"chunk-{n}.wav"
                extract_wav(wav, piece, start, end)
                words = done[str(n)] = offset_words(transcribe_wav(piece, client, prompt), start)
                write_kept(kept, {"asked": asked, "done": done})
            chunks.append((start, end, words))
            if end >= duration:
                break
            start = end - CHUNK_OVERLAP_S
            n += 1
    return merge_chunk_words(chunks)


def transcribe_text(wav: Path, client: dict, prompt: str | None = None) -> str:
    """What is said in a short clip. Nobody asks for times here, so any model will do."""
    if (client.get("kind") or "openai") == "openai":
        words = transcribe_openai(wav, client, prompt, timed=False)
    else:
        words = transcribe_words(wav, client, prompt)
    return languages.join(t for t, _s, _e in words).strip()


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
    trimmed = clean_key(key)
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
    try:
        with urlopen(Request(url, headers=_headers(headers), method="GET"), timeout=20) as resp:
            status = resp.status
    except HTTPError as e:
        if e.code == 401:  # with 403 the key may still transcribe, and only not list what there is
            return {"status": "refused", "detail": f"The server refused the key ({e.code}). {_read_error(e)[:300]}"}
        if e.code == 404 and not any((client.get("base_url") or "").startswith(p["base_url"])
                                     for p in PRESETS.values() if p.get("base_url")):
            return {"status": "unchecked",
                    "detail": "The server has no key-check page. The client was saved, but Lectern could not confirm the key."}
        return {"status": "unchecked", "detail": f"The key check returned {e.code}."}
    except (OSError, HTTPException, ValueError) as e:  # ValueError: not an address
        return {"status": "unchecked", "detail": str(getattr(e, "reason", e))}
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
    from urllib.parse import parse_qs, urlparse
    import threading
    global urlopen

    problems: list[str] = []

    def check(name: str, got, want) -> None:
        if got != want:
            problems.append(f"{name}: want {want!r}, got {got!r}")

    check("openai words",
          words_from_openai({"words": [{"word": "Hello", "start": 0.1, "end": 0.4},
                                       {"word": "there", "start": 0.4, "end": 0.8}]}, 1.0),
          [("Hello", 0.1, 0.4), ("there", 0.4, 0.8)])
    check("openai's word list has no punctuation, its text has",
          words_from_openai({"text": "Hello. Is x2 there?", "words": [
              {"word": w, "start": i, "end": i + 1} for i, w in enumerate(("Hello", "is", "x", "two", "there"))]}, 5.0),
          [("Hello.", 0, 1), ("Is", 1, 2), ("x", 2, 3), ("two", 3, 4), ("there?", 4, 5)])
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
    late = merge_chunk_words([(0.0, 600.0, [("one", 598.0, 629.5)]), (599.0, 1199.0, [("two", 600.5, 601.0)])])
    check("a word that ends long after its chunk costs none of the next", [w[0] for w in late], ["one", "two"])

    trouble: list[tuple] = []  # answers for the next requests: a status, Retry-After and maybe a text
    asked: list[str] = []
    elsewhere: list[str] = []  # keys that came to the other server, which has another name here
    said: bytes | None = None  # in place of the transcript
    timeless = False           # the service has no answers with times
    forms: list[bytes] = []
    sent: list[tuple[str, str]] = []  # the fields of the last form, without the sound
    boosted: list[str] = []    # the terms of the last AssemblyAI job
    hang = threading.Event()

    class Handler(BaseHTTPRequestHandler):
        def log_message(self, *_args) -> None:
            return

        def do_POST(self) -> None:  # noqa: N802
            length = int(self.headers.get("Content-Length") or 0)
            body = self.rfile.read(length)
            asked.append(self.path)
            sent[:] = [(name.decode(), value.decode()) for name, value in re.findall(rb'name="([^"]+)"\r\n\r\n(.*?)\r\n--', body, re.S)]
            if trouble:
                status, wait, *body = trouble.pop(0)
                self.send_response(status)
                if wait is not None:
                    self.send_header("Location" if status in range(301, 309) else "Retry-After", wait)
                self.end_headers()
                self.wfile.write(b"".join(body))
                return
            if self.path == "/slow":
                hang.wait(5)
                return
            forms.extend(re.findall(rb'name="(?:response_format|timestamp_granularities\[\])"\s+(\w+)', body))
            if timeless and b"verbose_json" in body:
                self.send_response(400)
                self.end_headers()
                return
            if said is not None:
                payload = said
            elif self.path.startswith("/v1/audio/transcriptions"):
                if not (b"ftypM4A" in body if WHOLE.encode() in body.lower()
                        else re.search(rb"whisper-1|gpt-\S*transcribe", body) and b"RIFF" in body):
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
                boosted[:] = json.loads(body).get("word_boost", [])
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
            if self.headers.get("Host", "").startswith("localhost"):
                elsewhere.append(auth)
            if trouble:
                status, where = trouble.pop(0)
                self.send_response(status)
                if where:
                    self.send_header("Location", where)
                self.end_headers()
                return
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
    pauses: list[float] = []
    real_sleep, time.sleep = time.sleep, pauses.append
    real_open = urlopen

    def outcome(ask) -> tuple:
        """What a call ended with, after how many requests and which waits."""
        asked.clear(), pauses.clear(), forms.clear()
        try:
            end = ask()
        except Exception as e:
            end = type(e).__name__
        return end, len(asked), list(pauses)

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
            save_keys({"oa": " k-\n\u200boa ", "dg": "k-dg", "aa": "k-aa"})  # pasted with a line break and more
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
            waits = list(BUSY_WAITS)
            clients = (draft, accurate, assembly)
            for status in (429, 503):
                trouble[:] = [(status, None)] * len(waits)
                check(f"after {status} it is asked again", outcome(lambda: transcribe_text(wav, accurate)),
                      ("Deep gram", len(waits) + 1, waits))
                for client in clients:
                    trouble[:] = [(status, None)] * 99
                    check(f"{client['kind']} answers {status} for good", outcome(lambda: transcribe_text(wav, client)),
                          ("Unavailable" if status == 429 else "NoReply", len(waits) + 1, waits))
            for wait, want in (("1", waits), ("30", [30, 30, 30, 35]), ("100", [60] * 4), ("999", []), ("nan", waits), ("soon", waits)):
                trouble[:] = [(429, wait)] * 99
                check(f"Retry-After {wait}", outcome(lambda: transcribe_text(wav, accurate)), ("Unavailable", len(want) + 1, want))
            for status, kind, tries in ((401, "Unavailable", 1), (402, "Unavailable", 1), (403, "Unavailable", 1),
                                        (404, "Unavailable", 1), (400, "RuntimeError", 2), (500, "RuntimeError", 2)):
                trouble[:] = [(status, None)] * 99
                check(f"openai answers {status}", outcome(lambda: transcribe_text(wav, draft)), (kind, tries, []))
            for spent in (b'{"error": {"message": "' + b"Spend limit. " * 40 + b'", "code": "blocked_api_access"}}',
                          b'{"error": "Your current account balance is negative."}'):
                trouble[:] = [(400, None, spent)] * 99
                check(f"no credit left, as {spent[-30:]}", outcome(lambda: transcribe_text(wav, accurate)), ("Unavailable", 1, []))
            other = root.replace("127.0.0.1", "localhost") + "/v1/models"
            for status in (301, 302, 303, 307, 308):
                trouble[:] = [(status, other)]
                outcome(lambda: transcribe_text(wav, accurate))
                trouble[:] = [(status, other)]
                check(f"a key check sent elsewhere with {status}", check_key(draft, "k-oa")["status"], "unchecked")
            check("no key goes to another server", elsewhere, [])
            trouble[:] = [(302, root + "/v1/projects")]
            check("the same server may send it on", check_key(draft, "k-oa")["status"], "ok")
            trouble[:] = [(403, None)]
            check("a key that may not list the models", check_key(draft, "k-oa")["status"], "unchecked")
            trouble.clear()
            check("a time-out is not tried again", outcome(lambda: http_bytes(root + "/slow", data=b"", timeout=0.2)), ("NoReply", 1, []))
            off = {**draft, "base_url": "http://127.0.0.1:1/v1"}
            check("no connection", outcome(lambda: transcribe_text(wav, off)), ("NoReply", 0, waits))
            check("no connection for the key check", check_key(off, "k")["status"], "unchecked")
            check("no address for the key check", check_key({**draft, "base_url": "my server"}, "k")["status"], "unchecked")
            for said in (b"[1]", b"null", b"{}", b"", b'{"error": "no such voice"}', b"<html>Sign in</html>"):
                for client in (draft, accurate):
                    check(f"{client['kind']} answers {said}", outcome(lambda: transcribe_text(wav, client))[0], "RuntimeError")
            said = b'{"text": ""}'
            check("nobody spoke", outcome(lambda: transcribe_text(wav, draft))[0], "")
            said = None
            lecture = tmp / "lecture.wav"
            _write_silence(lecture, CHUNK_S + 60)
            check("a long recording goes in pieces", outcome(lambda: transcribe_words(lecture, draft))[1:], (2, []))
            cloud = {**draft, "model": " Lectern-Cloud"}
            check("and in one to a server that takes it whole", outcome(lambda: transcribe_words(lecture, cloud)),
                  ([("Cloud", 0.0, 0.4), ("lecture", 0.4, 0.9)], 1, []))
            check("which gets the same bytes when it is asked again", as_aac(lecture) == as_aac(lecture), True)
            check("only that model on that kind of server", [takes_whole({**draft, "model": m, "kind": k}) for m, k in (
                (WHOLE, None), (WHOLE, "deepgram"), ("whisper-1", "openai"), (None, "openai"))], [True, False, False, False])
            check("its languages, and those of any other server", [knows(c, language) for c, language in (
                (cloud, "ja"), (cloud, "sv"), (draft, "sv"))], [True, False, True])
            check("a clip's text is asked for in the form every model has",
                  outcome(lambda: transcribe_text(wav, draft)) + (forms[:],), ("Cloud lecture", 1, [], [b"json"]))
            outcome(lambda: transcribe_words(wav, draft))
            check("the draft is asked for with times", forms, [b"verbose_json", b"word", b"segment"])
            timeless = True
            check("a model without times has the text", outcome(lambda: transcribe_text(wav, draft))[0], "Cloud lecture")
            check("and no draft", outcome(lambda: transcribe_words(wav, draft))[:2], ("RuntimeError", 2))
            timeless = False
            for kind, model, want in (("openai", "gpt-transcribe", False), ("openai", "gpt-4o-mini-transcribe", False), (None, " GPT-Transcribe-2026", False),
                                      ("openai", "openai/gpt-4o-transcribe", False), ("openai", "whisper-1", True), ("openai", None, True),
                                      ("openai", "my-transcribe", True), ("openai", "gpt-audio", True), ("deepgram", "gpt-transcribe", True)):
                check(f"{kind} {model} has times", has_times({"kind": kind, "model": model}), want)
            check("the model of a new OpenAI client, and of one's own server", [PRESETS[p]["model"] for p in ("openai", "custom")], ["gpt-transcribe", "whisper-1"])
            terms = "Poincaré map, a<b, , R&D, two\nlines"
            whisper = [("model", "whisper-1"), ("language", "en"), ("response_format", "json"), ("prompt", terms)]
            for model, want in (("gpt-transcribe", [("model", "gpt-transcribe"), ("response_format", "json"), ("languages[]", "en"),
                                                    ("keywords[]", "Poincaré map"), ("keywords[]", "R&D")]),
                                ("gpt-4o-transcribe", [("model", "gpt-4o-transcribe"), *whisper[1:]]), ("whisper-1", whisper)):
                client = {**draft, "model": model}
                check(f"a text by {model}", outcome(lambda: transcribe_text(wav, client, terms)) + (sent[:],), ("Cloud lecture", 1, [], want))
                if model != "whisper-1":
                    outcome(lambda: transcribe_words(wav, client, terms))
                    check(f"{model} is never asked for times", sent, want)
                    trouble[:] = [(400, None)] * 99
                    check(f"{model} refuses", outcome(lambda: transcribe_words(wav, client, terms))[:2], ("RuntimeError", 1))
                    trouble.clear()
            outcome(lambda: transcribe_text(wav, {**draft, "model": "gpt-transcribe"}, ", ".join(["x" * 900, *["y" * 98] * 20])))
            check("no more keywords than 800 characters", [value for name, value in sent if name == "keywords[]"], ["y" * 98] * 8)
            for model, name, want in (("nova-3", "keyterm", ["Poincaré map", "R&D"]), ("nova-2-general", "keywords", ["R&D"])):
                outcome(lambda: transcribe_text(wav, {**accurate, "model": model}, "Poincaré map, R&D"))
                got = parse_qs(urlparse(asked[0]).query)
                check(f"the class's terms for {model}", (got["model"], got.get(name)), ([model], want))
            long = [f"Schwarzschild radius of a rotating black hole {i:02}" for i in range(40)]
            outcome(lambda: transcribe_text(wav, {**accurate, "model": "nova-3"}, ", ".join(long)))
            check("no more terms than nova-3 takes", parse_qs(urlparse(asked[0]).query)["keyterm"], long[:20])
            outcome(lambda: transcribe_text(wav, {**accurate, "model": "nova-3"}, "R&D, , Euler"))
            check("a line of the word list without a term", asked[0].count("keyterm="), 2)
            outcome(lambda: transcribe_text(wav, assembly, f"Poincaré map, , {long[0]}, R&D"))
            check("no longer terms than assemblyai takes", boosted, ["Poincaré map", "R&D"])

            def proxy(req: Request, timeout: float):
                """What urllib does to a request on its way through a proxy, and a service that is busy."""
                asked.append(f"{req.type}://{req.host} {'again' if req.has_proxy() else 'new'}")
                req.set_proxy("proxy.test:3128", "http")
                raise HTTPError(req.full_url, 429, "busy", {}, None)

            urlopen = proxy
            outcome(lambda: http_bytes("https://service.test/v1/listen", data=b"sound"))
            urlopen = real_open
            check("every try is encrypted", set(asked), {"https://service.test new"})
            check("missing key is inactive", active("accurate")["id"], "dg")
            check("good openai key", check_key(draft, "k-\r\noa")["status"], "ok")
            check("bad openai key", check_key(draft, "wrong")["status"], "refused")
            check("good deepgram key", check_key(accurate, "k-dg")["status"], "ok")
            check("good assemblyai key", check_key(assembly, "k-aa")["status"], "ok")
            save_keys({"oa": "k-oa"})
            check("no key means the pass stays local", active("accurate"), None)
    finally:
        time.sleep, urlopen = real_sleep, real_open
        hang.set()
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
