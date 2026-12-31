#!/usr/bin/env python3
"""Accurate-pass worker: transcribe a whole recording with the accurate model.

Called by transcribe_meetings.py, on this Mac or over SSH on a machine with an NVIDIA GPU:
  accurate_worker.py <audio.wav|.flac> <segments.json> <out.json>

ACCURATE_BACKEND picks how the model runs:
  mlx   (default) mlx-audio on Apple silicon, in vendor/venv
  cuda  transformers on an NVIDIA GPU (Cohere Transcribe 2.0, or qwen-asr for Qwen3-ASR)

segments.json: {"segments": [[start, end, speaker, draft_text or null], ...], "hotwords": [...],
                "language"?: "fr"}   English without it
out.json:      {"model": ..., "turns": [{"speaker", "start", "end", "text", "kept_draft",
                               "words"?}, ...]}
             words, when the accurate model timed them, are {text, start, end} on the
             recording's clock.

The segments are the fast draft's sentences (plus any speech the diarizer found that the
draft missed, with no draft text). They say who spoke when, and what to expect. The model
itself reads the recording from start to end in pieces of at most PIECE seconds, cut at a
pause. The draft's text for the same stretch is the check: when the model loops ("wait wait
wait ..."), returns nothing where the draft has words or less than half of 12 or more, or
returns more than anyone can say in that time, the piece is redone in shorter pieces, then
sentence by sentence, and a sentence that still fails keeps the draft's text. Each word goes to
the segment it falls in, or the nearest.

Two earlier versions of this pass lost accuracy by choosing what the model hears:
- Before 2026-10-21 it transcribed only what the diarizer called speech, which on some
  lectures was 6-45% of the audio.
- From 2026-12-19 to 2026-12-21 it sent every draft sentence as its own clip, half of them
  under 3 seconds, and evened the loudness out first. The model got 15.2% of the words wrong on
  17 lectures, more than the draft did (13.5%). Reading the whole recording it gets 9.2% wrong,
  and 9.8% with the loudness evened out.

Top-level imports stay light: transcribe_meetings.py imports from this file.
"""

import json
import os
import re
import sys

sys.dont_write_bytecode = True  # a compiled copy beside it would break the Mac app's signature
import languages

BACKEND = os.environ.get("ACCURATE_BACKEND", "mlx")
# The menu's model choice (models.py) sets ACCURATE_MODEL before this process starts.
# Unset, the default is Cohere Transcribe 2.0.
MODEL = os.environ.get("ACCURATE_MODEL") or "CohereLabs/cohere-transcribe-2.0"
REVISION = os.environ.get("ACCURATE_REVISION")   # its commit on Hugging Face. None for a model of someone's own
COHERE = "cohere-transcribe-2" in MODEL.lower()
SR = 16000
FRAME = SR // 20    # how loud the recording is, is measured every 50 ms
PIECE = 30.0        # longest stretch sent to the model at once (s)
RETRY_PIECE = 15.0  # piece length when a stretch is redone
LAST_PIECE = 7.5    # and the last time, when the draft's sentences have no times
MIN_LEN = 0.3       # don't send the model a clip shorter than this (s)
LOOP = 8            # a word or phrase repeated this many times in a row is a decoding loop
PHRASE = 12         # longest phrase looked at for that (words)
NEAR = 2.0          # speech nobody else heard counts as the nearest speaker's up to this far (s)
PENALTY = 1.15      # repetition penalty for redoing a piece that looped
RATE = 5.0          # words a second nobody keeps up over a whole piece; the fastest half minute
                    # in 17 lectures had 4.4
QUIET = -40.0       # a recording with a mean level under this (dBFS) is raised
RAISED = -26.0      # to this, by at most 30 dB
BATCH = int(os.environ.get("ACCURATE_BATCH", "16"))  # pieces per GPU batch (cuda)
MLX_BATCH = int(os.environ.get("ACCURATE_BATCH", "8"))  # pieces Cohere writes down at once on a Mac; 1: one by one
CPU_BATCH = int(os.environ.get("ACCURATE_BATCH", "4"))  # and on a processor: 8 were no faster, and took 250 MB more
WHOLE = 35.0        # mlx-audio cuts a longer clip itself (s)


SENTENCE_END = re.compile(r"""[.?!]["')\]]*$""")


def ends(word):
    """Whether a sentence ends with this word."""
    return bool(SENTENCE_END.search(word)) if languages.now == languages.ENGLISH else languages.ends_sentence(word)


def words(text):
    if languages.now != languages.ENGLISH:
        return languages.plain_words(text)
    return re.findall(r"[a-z0-9']+", (text or "").lower())


def phrase():
    """The longest phrase looked at for a loop, in words of this language."""
    return int(languages.per_word(PHRASE))


def longest_run(ws):
    """Most times any phrase of up to PHRASE words repeats back to back ("wait wait wait ...")."""
    best = 1
    for n in range(1, phrase() + 1):
        i = 0
        while i + 2 * n <= len(ws):
            k = 1
            while ws[i + k * n:i + (k + 1) * n] == ws[i:i + n]:
                k += 1
            best = max(best, k)
            i += (k - 1) * n if k > 1 else 1
    return best


def pieces(loudness, start, end, limit):
    """Split [start, end] into pieces of at most `limit` s, each cut at the quietest 50 ms
    in its last 40%, so words are rarely cut in half. None is shorter than a second.
    loudness(a, b) gives how loud every 50 ms between two moments is."""
    out = []
    while end - start > limit:
        first = start + 0.6 * limit
        level = list(loudness(first, min(start + limit, end - 1))) or [0]
        cut = first + (level.index(min(level)) + 0.5) * FRAME / SR
        out.append((start, cut))
        start = cut
    out.append((start, end))
    return out


def array_loudness(audio):
    """loudness() of a recording in a numpy array."""
    def loudness(a, b):
        part = audio[int(a * SR):int(b * SR)]
        return (part[:len(part) // FRAME * FRAME].reshape(-1, FRAME) ** 2).mean(axis=1)
    return loudness


def wav_loudness(wav):
    """The same for a 16 kHz mono WAV and a Python without numpy (the cloud path)."""
    import wave
    from array import array

    def loudness(a, b):
        with wave.open(str(wav), "rb") as w:
            w.setpos(min(int(a * SR), w.getnframes()))
            part = array("h", w.readframes(int(b * SR) - int(a * SR)))
        return [sum(x * x for x in part[i:i + FRAME:4]) for i in range(0, len(part) - FRAME + 1, FRAME)]
    return loudness


def leaked_hotwords(text, hotwords):
    """True if the model echoed the hotword list instead of transcribing.

    Qwen3-ASR folds hotwords into its prompt; on short or noisy clips it
    sometimes outputs that list ("Praxis, Toulmin, steelmanning, ...").
    """
    if not hotwords or not text:
        return False
    low = text.lower()
    hits = [h for h in hotwords if h.lower() in low]
    covered = sum(len(h) for h in hits)
    return len(hits) >= 4 and covered > 0.4 * len(text)


def loud_enough(audio):
    """A very quiet recording (a far seat, a low microphone) brought up by one constant gain, any
    other as it is. The model takes whatever is under a fixed level for silence."""
    import math
    import numpy as np
    level = 10 * math.log10(float(np.dot(audio, audio)) / max(1, len(audio)) + 1e-12)
    return audio * np.float32(10 ** (min(RAISED - level, 30) / 20)) if level < QUIET else audio


def clip(audio, start, end):
    import numpy as np
    c = audio[int(start * SR):int(end * SR)]
    return np.pad(c, (0, SR - len(c))) if len(c) < SR else c  # the model wants >= 1 s


def mlx_words(result):
    """Clip-relative word times from an mlx-audio Cohere result, or None."""
    words = []
    for seg in getattr(result, "segments", None) or []:
        for w in seg.get("words") or []:
            text = (w.get("text") or w.get("word") or "").strip()
            if text and w.get("start") is not None and w.get("end") is not None:
                words.append({"text": text, "start": float(w["start"]), "end": float(w["end"])})
    return words or None


def cuda_words(aligned):
    """Clip-relative word times from transformers align_word_timestamps, or None."""
    if not aligned:
        return None
    chunks = aligned[0].get("chunks") if isinstance(aligned[0], dict) else None
    words = []
    for c in chunks or []:
        text = (c.get("text") or "").strip()
        ts = c.get("timestamp")
        if text and ts and ts[0] is not None and ts[1] is not None:
            words.append({"text": text, "start": float(ts[0]), "end": float(ts[1])})
    return words or None


def whole_snapshot(folder, revision=None):
    """A model in huggingface_hub's cache with all of its weights, or None: this commit of it, else the one in use so far, else
    the newest. A file still arriving is *.incomplete in blobs/ and has no name in snapshots/."""
    try:
        used = (folder / "refs/main").read_text().strip()
    except OSError:
        used = ""

    def whole(snap):
        if not (snap / "config.json").exists():
            return False
        index = snap / "model.safetensors.index.json"
        if not index.exists():
            return any(p.exists() for p in snap.glob("model*.safetensors"))   # not a small side file
        try:
            names = set(json.loads(index.read_text())["weight_map"].values())
        except (OSError, ValueError, KeyError, AttributeError):
            return False
        return bool(names) and all((snap / name).exists() for name in names)
    found = [snap for snap in (folder / "snapshots").glob("*") if whole(snap)]
    return max(found, key=lambda snap: (snap.name == revision, snap.name == used, snap.stat().st_mtime), default=None)


def model_files(repo, revision):
    """What to load a model from. The model libraries ask Hugging Face for its newest state each time they are given its name, so
    they get a folder: the commit this Lectern uses, fetched if it isn't here. A copy of another commit that is here
    already stays in use, so that nobody downloads gigabytes again. A model without a commit goes by its name."""
    if not revision:
        return repo
    from pathlib import Path
    from huggingface_hub import snapshot_download
    from huggingface_hub.constants import HF_HUB_CACHE
    found = whole_snapshot(Path(HF_HUB_CACHE) / ("models--" + repo.replace("/", "--")), revision)
    if found and found.name != revision:
        return found
    try:
        return Path(snapshot_download(repo, revision=revision))   # also adds a small file that a stopped download left out
    except Exception as e:
        if found:   # no network
            return found
        if type(e).__name__ in ("RevisionNotFoundError", "RepositoryNotFoundError"):
            raise RuntimeError(f"Hugging Face no longer has the version of {repo} that this Lectern uses ({revision}). "
                               "An update of Lectern can bring another one.") from e
        raise


def load_mlx():
    """The model, with a limit on the memory MLX keeps for reuse. Its own limit is nearly all a
    16 GB Mac has, and pieces of ever new lengths fill it: a 40-minute lecture took 12.6 GB,
    now 5.2 (Nano 1.7), with the same text and no slower."""
    import mlx.core as mx
    from mlx_audio.stt.utils import load_model
    mx.set_cache_limit(256 << 20)
    return load_model(model_files(MODEL, REVISION))


class MLXModel:
    def __init__(self):
        self.model = load_mlx()

    def transcribe(self, clips, hotwords, penalty=None):
        return [((self.model.generate(c, language=languages.name(languages.now), hotwords=hotwords, max_tokens=512,
                                      repetition_penalty=penalty).text or "").strip(), None)
                for c in clips]


class CUDAModel:
    def __init__(self):
        import torch
        from qwen_asr import Qwen3ASRModel
        self.asr = Qwen3ASRModel.from_pretrained(str(model_files(MODEL, REVISION)), dtype=torch.bfloat16, device_map="cuda:0",
                                                 max_inference_batch_size=BATCH, max_new_tokens=512)

    def transcribe(self, clips, hotwords, penalty=None):
        # The same prompt mlx-audio builds: the hotwords, comma-joined, as the system prompt.
        self.asr.model.generation_config.repetition_penalty = penalty or 1.0
        out = self.asr.transcribe(audio=[(c, SR) for c in clips], language=languages.name(languages.now),
                                  context=", ".join(hotwords or []))
        return [((r.text or "").strip(), None) for r in out]


class CohereMLXModel:
    """Every clip is heard on its own, and up to MLX_BATCH of them are written down together. For each token
    the decoder reads all its weights from memory, which takes longer than the arithmetic, and one
    reading does for all the clips."""

    def __init__(self):
        self.model = load_mlx()
        self.aligner = None

    def transcribe(self, clips, hotwords, penalty=None):
        if penalty:  # this port has no such option, and the same call would loop again
            return [(None, None)] * len(clips)
        out = [None] * len(clips)
        # Clips of like length end at about the same token.
        order = sorted((i for i, c in enumerate(clips) if len(c) <= WHOLE * SR), key=lambda i: len(clips[i]))
        for first in range(0, len(order), max(1, MLX_BATCH)):
            some = order[first:first + MLX_BATCH]
            if len(some) < 2:
                continue
            try:
                for i, result in zip(some, self.together([clips[i] for i in some])):
                    out[i] = result
            except Exception as e:  # another mlx-audio, or too little memory
                print(f"{len(some)} clips one by one: {type(e).__name__}: {e}", file=sys.stderr, flush=True)
        return [result or self.alone(c) for result, c in zip(out, clips)]

    def alone(self, clip):
        words = None
        try:
            result = self.model.generate(clip, language=languages.now, transcript_mode="verbatim",
                                         sample_rate=SR, word_timestamps=True)
            words = mlx_words(result)
        except Exception:
            result = self.model.generate(clip, language=languages.now, transcript_mode="verbatim",
                                         sample_rate=SR)
        return (getattr(result, "text", None) or "").strip(), words

    def together(self, clips):
        """What alone() gives for each clip: the steps of mlx-audio's generate(), with one decoder for all."""
        import mlx.core as mx
        model, heard = self.model, []
        kind = model.model["encoder"].subsampler.layers[0].weight.dtype
        for clip in clips:
            features, lengths = model._frontend([clip])
            features = features.astype(kind)
            encoded, valid, states = model.encode(features, lengths, timestamps=True)
            memory = model.model["decoder"].proj(encoded)
            mx.eval(memory, valid, states)
            heard.append((memory, valid, states, features, int(lengths[0].item())))
        longest = max(memory.shape[1] for memory, *_ in heard)
        memory = mx.concatenate([mx.pad(m, ((0, 0), (0, longest - m.shape[1]), (0, 0))) for m, *_ in heard])
        valid = mx.concatenate([mx.pad(v, ((0, 0), (0, longest - v.shape[1]))) for _, v, *_ in heard])
        tokens = self.write(memory, valid)
        return [self.timed(clip, t, *h[2:]) for clip, t, h in zip(clips, tokens, heard)]

    def write(self, memory, valid):
        """The tokens of each clip, always the likeliest next one."""
        import mlx.core as mx
        model = self.model
        prompt = model.prompt_tokens(languages.now, "verbatim")
        budget = min(1024, model.config.decoder_config.get("max_position_embeddings", 4096) - len(prompt))
        tokens = [[] for _ in range(memory.shape[0])]
        rows = list(range(len(tokens)))  # the clip in each row, None once it has ended
        cache, ids = model.make_cache(), mx.array([prompt] * len(rows))
        for _ in range(budget):
            ids = mx.argmax(model.decode(ids, memory, valid, cache)[:, -1], axis=-1)[:, None]
            for row, token in enumerate(ids[:, 0].tolist()):
                if token == model.config.eos_token_id:
                    rows[row] = None
                elif rows[row] is not None:
                    tokens[rows[row]].append(token)
            going = [row for row, clip in enumerate(rows) if clip is not None]
            if not going:
                break
            if 2 * len(going) <= len(rows):  # go on with those that have not ended
                keep, rows = mx.array(going), [rows[row] for row in going]
                ids, memory, valid = ids[keep], memory[keep], valid[keep]
                for layer in cache:
                    layer["self"].keys, layer["self"].values = layer["self"].keys[keep], layer["self"].values[keep]
                    layer["cross"] = tuple(x[keep] for x in layer["cross"])
        return tokens

    def timed(self, clip, tokens, states, features, length):
        """(text, words) of a clip, the words as mlx-audio times them."""
        from mlx_audio.stt.models.cohere_asr_v2 import alignment as al
        model, c = self.model, self.model.config
        text = model._tokenizer.decode(tokens, skip_special_tokens=True).strip()
        try:
            if self.aligner is None:
                front = model._frontend.config
                self.aligner = al.ReferenceAligner(
                    model._tokenizer, window=c.word_boundary_window_frames, penalty=c.word_boundary_penalty,
                    min_duration=c.word_boundary_min_duration_frames, subsampling_factor=c.encoder_config["subsampling_factor"],
                    alignment_tokenizer=model._alignment_tokenizer, hop_duration=front.hop_length / front.sample_rate)
            ctc, boundary = model._alignment_logits(states, features, length)
            timed, _, _ = self.aligner.align_across(None, languages.now, [{
                "ctc": ctc, "boundary": boundary, "length": length, "offset": 0.0, "text": text,
                "silence_spans": al._detect_quiet_spans(clip, SR),
                "edge_silence_spans": al._detect_quiet_spans(clip, SR, min_duration=al.QUIET_EDGE_MIN_DURATION),
                "frame_rms": al._frame_rms(clip, SR)}])
        except Exception:
            return text, None
        return text, [{"text": w.strip(), "start": round(float(a), 2), "end": round(float(b), 2)} for w, a, b in timed if w.strip()] or None


class CohereCUDAModel:
    def __init__(self):
        import torch
        from transformers import AutoModelForSpeechSeq2Seq, AutoProcessor
        self.torch = torch
        where = os.environ.get("ACCURATE_FOLDER") or str(model_files(MODEL, REVISION))   # its files, where they were not fetched by huggingface_hub
        self.processor = AutoProcessor.from_pretrained(where)
        self.model = AutoModelForSpeechSeq2Seq.from_pretrained(
            where, dtype=torch.bfloat16, device_map="cuda:0")

    def transcribe(self, clips, hotwords, penalty=None):
        out, options = [], {"repetition_penalty": penalty} if penalty else {}
        for clip in clips:
            inputs = self.processor.apply_transcription_request(
                clip, language=languages.now, transcript_mode="verbatim")
            inputs = inputs.to(self.model.device, dtype=self.model.dtype)
            words = None
            try:
                outputs = self.model.generate(**inputs, return_alignment_logits=True, **options)
                decoded = self.processor.decode(
                    outputs.sequences, skip_special_tokens=True,
                    audio_chunk_index=getattr(inputs, "audio_chunk_index", None))
                text = decoded[0] if isinstance(decoded, (list, tuple)) else decoded
                text = (text or "").strip()
                mask = inputs["attention_mask"] if hasattr(inputs, "__contains__") and "attention_mask" in inputs \
                    else getattr(inputs, "attention_mask", None)
                aligned = self.processor.align_word_timestamps(
                    [text], outputs.alignment_logits, mask, language=languages.now,
                    audio_chunk_index=getattr(inputs, "audio_chunk_index", None))
                words = cuda_words(aligned)
            except Exception:
                outputs = self.model.generate(**inputs, **options)
                decoded = self.processor.decode(
                    outputs, skip_special_tokens=True,
                    audio_chunk_index=getattr(inputs, "audio_chunk_index", None))
                text = decoded[0] if isinstance(decoded, (list, tuple)) else decoded
                text = (text or "").strip()
            out.append((text, words))
        return out


class CohereCPUModel:
    """A PC without an NVIDIA card: transcribe.cpp reads the model's .gguf file on the processor."""

    def __init__(self):
        from pathlib import Path
        import intel_engine
        self.engine = intel_engine.Gguf(intel_engine.gguf(Path(os.environ["ACCURATE_FOLDER"])), int(os.environ.get("ONNX_THREADS") or 4))

    def transcribe(self, clips, hotwords, penalty=None):
        if penalty:  # it has no such option, and the same call would loop again
            return [(None, None)] * len(clips)
        out = []
        for first in range(0, len(clips), max(1, CPU_BATCH)):
            some = clips[first:first + max(1, CPU_BATCH)]
            try:
                heard = self.engine.read_together(some, languages.now)
            except Exception as e:  # too little memory, say
                print(f"{len(some)} clips one by one: {type(e).__name__}: {e}", file=sys.stderr, flush=True)
                heard = [self.engine.read(clip, languages.now) for clip in some]
            out += [(text, [{"text": w, "start": a, "end": b} for w, a, b, _ in words] or None) if whole else (None, None)
                    for text, words, whole in heard]
        return out


def load_accurate_model():
    if BACKEND == "cpu":
        return CohereCPUModel()
    if COHERE:
        return CohereCUDAModel() if BACKEND == "cuda" else CohereMLXModel()
    return CUDAModel() if BACKEND == "cuda" else MLXModel()


def piece_texts(read, spans, hotwords, draft_runs):
    """(text, words) for each (start, end) span. A piece that looped or echoed the hotword list
    is redone with a repetition penalty and no hotwords; None where that fails as well."""
    def bad(text, draft_run):
        run = longest_run(words(text))
        return (run >= LOOP and run > 2 * draft_run) or leaked_hotwords(text, hotwords)
    results = read(spans, hotwords, None)
    redo = [i for i, (t, _) in enumerate(results) if bad(t, draft_runs[i])]
    if redo:
        again = read([spans[i] for i in redo], None, PENALTY)
        for i, item in zip(redo, again):
            results[i] = (None, None) if bad(item[0], draft_runs[i]) else item
    return results


def said(text):
    """How many words a text has, with every decoding loop in it counted once."""
    ws, n, i = words(text), 0, 0
    while i < len(ws):
        n += 1
        for size in range(1, phrase() + 1):
            k = 1
            while ws[i + k * size:i + (k + 1) * size] == ws[i:i + size]:
                k += 1
            if k >= LOOP:
                n += size - 1
                i += k * size - 1
                break
        i += 1
    return n


def plausible(text, draft, seconds):
    """Whether a stretch's text can be right, going by the draft's word count for it. Fewer than
    half the draft's words means the model skipped speech. Many more is fine as long as someone
    could say them in that time: the draft skips speech too, and then the longer text is right."""
    n, dw = len(words(text)), said(draft)
    if n > max(1.8 * dw + languages.per_word(10), languages.per_word(RATE) * seconds):
        return False
    return not (dw and n == 0) and not (dw >= languages.per_word(12) and n < 0.5 * dw)


def inside(segments, start, end):
    """The draft's segments in [start, end], cut to it: [[start, end, speaker, text or None]].
    Where the edge falls inside a sentence, its words count as evenly spread over it."""
    rows = []
    for s, e, speaker, text in segments:
        if e <= start or s >= end:
            continue
        a, b = max(s, start), min(e, end)
        if text is not None and (a > s or b < e):
            said = languages.split(text)
            step = (e - s) / max(len(said), 1)
            text = languages.join(w for i, w in enumerate(said) if a <= s + (i + 0.5) * step < b)
        rows.append([a, b, speaker, text])
    return rows


def with_unheard(segments, length):
    """The segments, plus two without text wherever neither the draft nor the diarizer heard
    anyone for more than 2 * NEAR s. In a lecture (one voice has 60% of the talk) both are the
    lecturer's, not the student's who asked something just before. Else each is the nearest
    speaker's."""
    talk = {}
    for s, e, speaker, _ in segments:
        talk[speaker] = talk.get(speaker, 0.0) + e - s
    lecturer = next((x for x in talk if talk[x] >= 0.6 * sum(talk.values())), None)
    out, reach, last = [], -NEAR, segments[0][2] if segments else "Speaker 1"
    for segment in segments + [[length + NEAR, length + NEAR, None, None]]:
        if segment[0] - reach > 2 * NEAR:
            middle = (reach + segment[0]) / 2
            out += [[reach + NEAR, middle, lecturer or last, None],
                    [middle, segment[0] - NEAR, lecturer or segment[2] or last, None]]
        out.append(segment)
        if segment[1] > reach:
            _, reach, last, _ = segment
    return out[:-1]


def fill_times(tokens, start, end, longest=None):
    """Give every word without a time (None) an even share of the room between its neighbours,
    or `longest` s each, from the start of the room on."""
    i = 0
    while i < len(tokens):
        if tokens[i][1] is not None:
            i += 1
            continue
        n = i
        while n < len(tokens) and tokens[n][1] is None:
            n += 1
        a = tokens[i - 1][2] if i else start
        b = max(a, tokens[n][1] if n < len(tokens) else end)
        if longest:
            b = min(b, a + longest * (n - i))
        for k in range(i, n):
            tokens[k][1:3] = a + (b - a) * (k - i) / (n - i), a + (b - a) * (k - i + 1) / (n - i)
        i = n
    return tokens


def timed_tokens(text, timed, start, end):
    """[[word, start, end, guessed]] for every word of a piece's text, from the model's times. Its list
    can write a word without the comma, or have words the text lacks: that costs only those words' times."""
    if languages.no_spaces() and timed:
        return [[w, start + a, start + b, guessed] for w, a, b, guessed in
                languages.on_times(text, [(w["text"], w["start"], w["end"]) for w in timed])]
    return laid_over(text, [[w["text"], start + w["start"], start + w["end"]] for w in timed], start, end)


def laid_over(text, timed, start, end, longest=None):
    """The same from another text's words, [word, start, end, ...] in order: a word both texts
    have gets the time it has there. With `longest`, that text can have holes nobody could read,
    and the "so" after a hole may be the "so" the hole begins with. So one to three words in a
    row are left out when nobody could have said what stands between them and their neighbours."""
    import difflib
    out = [[w, None, None, True] for w in languages.split(text)]
    def key(word):  # in English words() knows only a to z
        return " ".join(words(word)) or word
    match = difflib.SequenceMatcher(None, [key(t[0]) for t in timed], [key(t[0]) for t in out], autojunk=False)
    runs = []  # [first word there, first word here, how many], cut at every hole of 2 s
    for i, j, n in match.get_matching_blocks():
        for k in range(n):
            if not k or longest and timed[i + k][1] - timed[i + k - 1][2] > 2:
                runs.append([i + k, j + k, 0])
            runs[-1][2] += 1
    k = 1
    while longest and k < len(runs):
        (i, j, n), (i2, j2, n2) = runs[k - 1:k + 1]
        if min(n, n2) < 4 and j2 - j - n > languages.per_word(2) + languages.per_word(RATE) * max(0, timed[i2][1] - timed[i + n - 1][2]):
            del runs[k if n2 < n else k - 1]
            k = max(1, k - 1)
        else:
            k += 1
    for i, j, n in runs:
        for k in range(n):
            out[j + k][1:] = [*timed[i + k][1:3], False]
    return fill_times(out, start, end, longest)


def matched_tokens(text, rows, start, end):
    """The same for a model that times nothing: a word sits where the draft heard that word."""
    draft = [(w, s + (e - s) * i / len(said), s + (e - s) * (i + 1) / len(said))
             for s, e, _, t in rows for said in [languages.split(t or "")] for i, w in enumerate(said)]
    return laid_over(text, sorted(draft, key=lambda w: w[1]), start, end)


def placed(segments, heard, apart=False):
    """The segments, with every one of more than PIECE s cut into rows of a sentence or 10 s. A
    draft made before 2026-12-18 has no word times and turns of many minutes, and which of its
    words belong to a piece would be a guess. So they go where the model read the same words
    (`heard`, in order). Words it did not read follow the one before them, half a second each;
    with `apart` they never share a row with words it did."""
    out = []
    for start, end, speaker, text in segments:
        if end - start <= PIECE or not text:
            out.append([start, end, speaker, text])
            continue
        near = [[h[0], max(h[1], start), min(h[2], end)] for h in heard if h[2] > start and h[1] < end]
        tokens = laid_over(text, near, start, end, 0.5)
        row = []
        for token, following in zip(tokens, tokens[1:] + [None]):
            row.append(token)
            long = token[2] - row[0][1]
            if (not following or following[1] - token[2] >= 2.0 or long >= 10 or apart and token[3] != following[3]
                    or long >= 1 and ends(token[0])):
                out.append([row[0][1], token[2], speaker, languages.join(t[0] for t in row)])
                row = []
    return sorted(out, key=lambda s: s[0])


def hand_out(tokens, rows, timed, sentences=True):
    """Turns from a piece's words. Each word goes to the draft segment it falls in, or the
    nearest one. With the model's own times a turn runs until the speaker changes; without,
    it covers one segment, so the draft's word times can be laid over the new text. Some models
    write no full stops: then nobody knows the `sentences`."""
    def owner(token):
        mid = (token[1] + token[2]) / 2
        return min(range(len(rows)), key=lambda r: max(rows[r][0] - mid, mid - rows[r][1], 0))
    owners = [owner(t) for t in tokens]
    # A sentence has one speaker. A word or two at its edge that fell across a change of
    # speaker (the two models' clocks differ by a tenth of a second) go with the rest.
    first = 0
    for i, token in enumerate(tokens if sentences else []):
        if not ends(token[0]) and i + 1 < len(tokens):
            continue
        talk = {}
        for (_, a, b, _), o in zip(tokens[first:i + 1], owners[first:i + 1]):
            count, seconds = talk.get(rows[o][2], (0, 0.0))
            talk[rows[o][2]] = count + 1, seconds + b - a
        most = max(talk, key=talk.get)
        for edge in (range(first, i + 1), range(i, first - 1, -1)):
            stray = []
            for k in edge:
                if rows[owners[k]][2] == most:
                    if len(stray) <= languages.per_word(2):
                        for x in stray:
                            owners[x] = owners[k]
                    break
                stray.append(k)
        first = i + 1
    turns, last = [], None
    for (word, a, b, guessed), o in zip(tokens, owners):
        key = rows[o][2] if timed else o
        if not turns or key != last:
            turns.append({"speaker": rows[o][2], "start": a if timed else rows[o][0],
                          "end": b if timed else rows[o][1], "text": word, "kept_draft": False,
                          "words": []})
        else:
            turns[-1]["text"] = languages.glue(turns[-1]["text"], word)
            turns[-1]["end"] = max(turns[-1]["end"], b) if timed else rows[o][1]
        turns[-1]["words"].append({"text": word, "start": a, "end": b,
                                   **({"guessed": True} if guessed else {})})
        last = key
    if not timed:
        for t in turns:
            del t["words"]
    return turns


def read_recording(read, loudness, length, segments, hotwords, everything=False):
    """The whole recording as turns {speaker, start, end, text, kept_draft, words?}: first in
    pieces of PIECE s, the ones that failed again in pieces of RETRY_PIECE s, then sentence by
    sentence (LAST_PIECE s, when the draft doesn't say where a sentence is). Stretches where
    neither the draft nor the diarizer heard anyone are skipped, because many models make up
    words in silence. With `everything` they are read too.

    read(spans, hotwords, penalty) gives (text, words or None) for each (start, end);
    loudness(a, b) says where to cut."""
    if everything:
        segments = with_unheard(segments, length)
    draft, heard = segments, []

    def expected(start, end):
        """The draft there. Where it had no words within a long turn, the turn's speaker without any."""
        return inside(draft, start, end) or [[*r[:3], None] for r in inside(segments, start, end)]
    turns, todo = [], [(0.0, length, segments)]
    untimed = any(r[3] and r[1] - r[0] > PIECE for r in segments)
    for limit in (PIECE, RETRY_PIECE, LAST_PIECE if untimed else None):
        if limit:
            parts = [(s, e, expected(s, e)) for a, b, _ in todo for s, e in pieces(loudness, a, b, limit)]
        else:
            parts = [(r[0], r[1], [r]) for *_, rows in todo for r in rows]
        # A sentence too short to be read on its own is left to the draft.
        todo = [p for p in parts if not limit and p[1] - p[0] < MIN_LEN]
        parts = [p for p in parts if p[2] and p not in todo]
        if not parts:
            break
        runs = [longest_run(words(" ".join(r[3] or "" for r in rows))) for *_, rows in parts]
        texts = piece_texts(read, [(s, e) for s, e, _ in parts], hotwords, runs)
        found = [timed_tokens(text or "", timed or [], s, e) for (s, e, _), (text, timed) in zip(parts, texts)]
        if limit:
            draft = placed(segments, sorted(heard + sum(found, []), key=lambda t: t[1]))
            parts = [(s, e, expected(s, e)) for s, e, _ in parts]
        stops = any(ends(t[0]) for t in heard + sum(found, []))
        for (start, end, rows), (text, timed), tokens in zip(parts, texts, found):
            if text is None or not plausible(text, " ".join(r[3] or "" for r in rows), end - start):
                todo.append((start, end, rows))
            elif text:
                heard += tokens
                turns += hand_out(tokens if timed else matched_tokens(text, rows, start, end), rows, bool(timed), stops)
        print(f"{len(parts)} pieces of up to {limit:.0f} s; {len(todo)} failed" if limit else
              f"{len(parts)} sentences; {len(todo)} left to the draft", file=sys.stderr, flush=True)
        if not todo:
            break
    if untimed and todo:
        # For a stretch that failed stands what the draft has between the last word that was read
        # before it and the first one after it.
        heard.sort(key=lambda t: t[1])
        draft, holes = placed(segments, heard, apart=True), []
        for s, e, _ in todo:
            hole = (max([t[2] for t in heard if t[1] + t[2] < 2 * s], default=0.0),
                    min([t[1] for t in heard if t[1] + t[2] > 2 * e], default=length))
            if hole not in holes:
                holes.append(hole)
        todo = [(*hole, expected(*hole)) for hole in holes]
    # Was the recording cut off after its draft was made? Then what was said after that stays. One
    # sentence that only ends a little after it is no sign of that: such times are not exact.
    if any(row[0] >= length for row in draft):
        todo.append((length, float("inf"), inside(draft, length, float("inf"))))
    for *_, rows in todo:  # speech the draft missed and the model can't read either is left out
        turns += [{"speaker": speaker, "start": s, "end": e, "text": text, "kept_draft": True}
                  for s, e, speaker, text in rows if text]
    return sorted(turns, key=lambda t: t["start"])


def transcribe_recording(model, audio, segments, hotwords):
    def read(spans, hot, penalty):
        return model.transcribe([clip(audio, s, e) for s, e in spans], hot, penalty)
    # Cohere writes nothing where nobody speaks. In the noisiest of 17 lectures the draft and the
    # diarizer missed nine minutes of speech, and three of four words it read there were right.
    return read_recording(read, array_loudness(audio), len(audio) / SR, segments, hotwords, everything=COHERE)


def selftest():
    """The path from the recording to turns, with made-up readers instead of a speech model."""
    import tempfile
    import wave
    global COHERE, clip, array_loudness
    problems = []

    def check(name, got, want):
        if got != want:
            problems.append(f"{name}: want {want!r}, got {got!r}")

    lecture = [[0.0, 4.0, "Speaker 1", "We take the limit here."],
               [4.2, 6.0, "Speaker 2", "Why is that?"],
               [6.1, 9.0, "Speaker 1", "Because it converges."],
               [40.0, 43.0, "Speaker 2", None],  # the diarizer heard someone, the draft wrote nothing
               [95.0, 97.0, "Speaker 1", "See you Monday."]]

    def spoken(start, end):
        """What was really said in a stretch, with times a little off the draft's."""
        said = [("We", .1, .4), ("take", .5, .9), ("the", 1, 1.2), ("limit", 1.3, 2), ("here.", 3, 4.3),
                ("Why", 4.35, 4.6), ("is", 4.7, 4.9), ("that?", 5, 6.3), ("Because", 6.4, 6.9), ("it", 7, 7.2),
                ("converges.", 7.3, 8.8), ("Even", 40.2, 40.6), ("for", 40.7, 41), ("x?", 41, 42),
                ("See", 95.1, 95.4), ("you", 95.4, 95.6), ("Monday.", 95.7, 96.6)]
        return [{"text": w, "start": a - start, "end": b - start} for w, a, b in said if start <= (a + b) / 2 < end]

    heard = []

    def timed(spans, hotwords, penalty):
        heard.extend(spans)
        return [(" ".join(w["text"] for w in spoken(*p)), spoken(*p)) for p in spans]

    def hush(segments):
        """How loud a made-up recording is: silent wherever none of the segments is."""
        return lambda a, b: [any(s < a + (i + .5) * .05 < e for s, e, *_ in segments) for i in range(int((b - a) / .05))]

    def lines(turns):
        return [(t["speaker"], t["text"]) for t in turns]

    want = [("Speaker 1", "We take the limit here."), ("Speaker 2", "Why is that?"),
            ("Speaker 1", "Because it converges."), ("Speaker 2", "Even for x?"), ("Speaker 1", "See you Monday.")]
    turns = read_recording(timed, hush(lecture), 100.0, lecture, None)
    check("each word goes to the speaker who said it, and speech the draft missed is kept", lines(turns), want)
    check("the model hears long stretches, not sentences", all(e - s > 9 for s, e in heard), True)
    check("nobody spoke between 43 s and 95 s, so part of it is skipped", sum(e - s for s, e in heard) < 95, True)
    check("the model's own word times are kept", turns[0]["words"][0], {"text": "We", "start": .1, "end": .4})
    deaf = [r for r in lecture if r[0] != 40.0]
    check("speech nobody else heard is left out", "Even for x?" in [t["text"] for t in read_recording(timed, hush(deaf), 100.0, deaf, None)], False)
    student = [[0.0, 4.0, "Speaker 1", "We take the limit here."], [4.2, 9.0, "Speaker 2", "Why is that? Because it converges."],
               [93.5, 94.0, "Speaker 2", "Okay."], [95.0, 99.9, "Speaker 1", "See you Monday."]]
    unheard = ("Speaker 1", "Even for x?")
    check("or goes to the lecturer, for a model that makes nothing up",
          lines(read_recording(timed, hush(student), 100.0, student, None, everything=True))[1:],
          [("Speaker 2", "Why is that? Because it converges."), unheard, ("Speaker 1", "See you Monday.")])
    check("also in a recording nobody was heard in", lines(read_recording(timed, hush([]), 30.0, [], None, everything=True)),
          [("Speaker 1", "We take the limit here. Why is that? Because it converges.")])
    a, b = [3.0, 5.0, "A", "x"], [8.9, 9.5, "B", "y"]
    check("unheard means 2 s from anyone, and a lecturer said it", with_unheard([a, b, [14.0, 18.0, "A", None]], 19.0),
          [[0.0, .5, "A", None], [.5, 1.0, "A", None], a, b, [11.5, 11.75, "A", None], [11.75, 12.0, "A", None], [14.0, 18.0, "A", None]])
    check("in a meeting it was the nearest speaker", with_unheard([a, b, [14.0, 16.0, "C", None]], 19.0)[4:],
          [[11.5, 11.75, "B", None], [11.75, 12.0, "C", None], [14.0, 16.0, "C", None], [18.0, 18.5, "C", None], [18.5, 19.0, "C", None]])
    check("a turn lasts as long as its words", (turns[1]["start"], turns[1]["end"]), (4.35, 6.3))
    for length, end in ((8.0, ["Because it", "[converges.]", "[See you Monday.]"]), (42.0, ["Even for x?", "[See you Monday.]"])):
        turns = read_recording(timed, hush(lecture), length, lecture, None)
        check(f"what the draft has after {length} s, where the recording was cut off, stays",
              [f"[{t['text']}]" if t["kept_draft"] else t["text"] for t in turns][-len(end):], end)
    turns = read_recording(timed, hush(lecture), 96.3, lecture, None)
    check("a last sentence that is said to end after the recording does not stand there twice", lines(turns)[-2:],
          [("Speaker 2", "Even for x?"), ("Speaker 1", "See you Monday.")])

    # A model without word times: the draft's words say where the new ones belong.
    texts = {True: "We take a limit here. Why is it that? Because it converges.", False: "See you Monday."}
    plain = lambda spans, hotwords, penalty: [(texts[s < 9] if s < 9 or e > 90 else "", None) for s, e in spans]  # noqa: E731
    turns = read_recording(plain, hush(lecture), 100.0, lecture, None)
    check("text without times still finds its speaker", lines(turns),
          [("Speaker 1", "We take a limit here."), ("Speaker 2", "Why is it that?"),
           ("Speaker 1", "Because it converges."), ("Speaker 1", "See you Monday.")])
    check("and leaves the times to the draft", [t for t in turns if "words" in t], [])

    # A loop in one sentence: only that sentence keeps the draft's text.
    def looping(spans, hotwords, penalty):
        return [(" ".join(["wait"] * 30), None) if s < 5.0 < e else (t, w)
                for (s, e), (t, w) in zip(spans, timed(spans, None, None))]
    turns = read_recording(looping, hush(lecture), 100.0, lecture, None)
    check("a loop costs one sentence", [(t["text"], t["kept_draft"]) for t in turns][:3],
          [("We take the limit here.", False), ("Why is that?", True), ("Because it converges.", False)])
    def hasty(spans, hotwords, penalty):  # and leaves out the word before it
        return [(t.replace(" here.", ""), [x for x in w or [] if x["text"] != "here."]) for t, w in looping(spans, None, None)]
    turns = read_recording(hasty, hush(lecture), 100.0, lecture, None)
    check("and its neighbours keep the model's", [(t["text"], t["kept_draft"]) for t in turns][:3],
          [("We take the limit", False), ("Why is that?", True), ("Because it converges.", False)])
    turns = read_recording(lambda spans, h, p: [(None, None)] * len(spans), hush(lecture), 100.0, lecture, None)
    check("a model that reads nothing leaves the whole draft", [t["text"] for t in turns if t["kept_draft"]],
          [r[3] for r in lecture if r[3]])
    asked, brief = [], [[0.0, 4.0, "Speaker 1", "Does that hold for all x?"], [4.1, 4.3, "Speaker 2", "Yes."]]

    def nothing(spans, hotwords, penalty):
        asked.extend(spans)
        return [(None, None)] * len(spans)
    turns = read_recording(nothing, hush(brief), 5.0, brief, None)
    check("also a word too short to be read on its own", [(t["speaker"], t["text"], t["kept_draft"]) for t in turns],
          [("Speaker 1", "Does that hold for all x?", True), ("Speaker 2", "Yes.", True)])
    check("which the model is not asked about", (4.1, 4.3) in asked or (0.0, 4.0) not in asked, False)
    turns = read_recording(nothing, hush(brief[1:]), 5.0, brief[1:], None)
    check("nor written twice", [t["text"] for t in turns], ["Yes."])

    # A draft without word times: one turn of minutes, slow at first, then a minute of silence,
    # then fast. Spread evenly over the turn its words say nothing about one piece, so they are
    # put where the model read them.
    talk = [(f"w{i}" + "." * (i % 9 == 8), t, t + .3) for i, t in enumerate([2 + i for i in range(30)] + [95 + i * .3 for i in range(180)])]
    old = [[2.0, 149.0, "Speaker 1", " ".join(w for w, *_ in talk)]]
    fails = None  # (from, to, what the model makes of it)

    def reads(spans, hotwords, penalty):
        out = []
        for s, e in spans:
            here = [{"text": w, "start": a - s, "end": b - s} for w, a, b in talk if s <= (a + b) / 2 < e]
            bad = fails and min(e, fails[1]) - max(s, fails[0]) > .5 * (e - s)
            out.append((fails[2], None) if bad else (" ".join(w["text"] for w in here), here))
        return out
    loud = hush([w[1:] for w in talk])
    for name, reader in (("", reads), (", also by a model without word times", lambda *a: [(t, None) for t, _ in reads(*a)])):
        turns = read_recording(reader, loud, 150.0, old, None)
        check("an old draft fails nothing the model read" + name, (" ".join(t["text"] for t in turns), any(t["kept_draft"] for t in turns)), (old[0][3], False))
        for fails in ((104.0, 122.0, ""), (104.0, 122.0, "wait " * 30), (8.0, 24.0, "wait " * 30)):
            turns = read_recording(reader, loud, 150.0, old, None)
            got, kept = [w for t in turns for w in t["text"].split()], [t for t in turns if t["kept_draft"]]
            missed = [w for w, a, b in talk if w not in got]
            check(f"where the model {'loops' if fails[2] else 'writes nothing'} at {fails[0]:.0f} s the old draft's words stay" + name,
                  (missed, len(got) - len(set(got)), all(fails[0] - 6 < t["start"] and t["end"] < fails[1] + 6 for t in kept), kept != []), ([], 0, True, True))
        fails = None

        def choosy(spans, *_):
            return [(None, None) if e - s > 8 and s < 26 and e > 8 else r for (s, e), r in zip(spans, reader(spans, None, None))]
        turns = read_recording(choosy, loud, 150.0, old, None)
        check("the last round reads all of a piece that failed" + name, (" ".join(t["text"] for t in turns), any(t["kept_draft"] for t in turns)), (old[0][3], False))
    skipped = [[2.0, 149.0, "Speaker 1", " ".join(w for w, start, _ in talk if not 97 < start < 140)]]
    turns = read_recording(reads, loud, 150.0, skipped, None)
    check("speech an old draft left out of a turn is kept, as that speaker's",
          (" ".join(t["text"] for t in turns), {t["speaker"] for t in turns}), (old[0][3], {"Speaker 1"}))
    check("a turn of minutes becomes sentences", placed(old, [list(w) for w in talk])[:4],
          [[2, 10.3, "Speaker 1", "w0 w1 w2 w3 w4 w5 w6 w7 w8."], [11, 19.3, "Speaker 1", "w9 w10 w11 w12 w13 w14 w15 w16 w17."],
           [20, 28.3, "Speaker 1", "w18 w19 w20 w21 w22 w23 w24 w25 w26."], [29, 31.3, "Speaker 1", "w27 w28 w29"]])
    check("a word the model did not read follows the one before it", placed([[0.0, 60.0, "A", "so um here"]], [["so", 1, 1.2], ["here", 50, 51]]),
          [[1, 1.7, "A", "so um"], [50, 51, "A", "here"]])
    check("in a row of its own, if asked", placed([[0.0, 60.0, "A", "so um. er we"]], [["so", 1, 1.2], ["we", 2.2, 2.4]], apart=True),
          [[1, 1.2, "A", "so"], [1.2, 2.2, "A", "um. er"], [2.2, 2.4, "A", "we"]])
    # The stretch the model cannot read begins with "so", and the first word it reads after it is
    # "so" as well. The draft misheard that one, or it is the model that did.
    fails = (104.0, 122.0, "wait " * 30)
    read = " ".join(t["text"] for t in read_recording(reads, loud, 150.0, old, None) if not t["kept_draft"]).split()
    first, *_, last = [i for i, (w, *_) in enumerate(talk) if w not in read]
    for who, draft_has, model_has in (("draft", "er", "so"), ("model", None, "so")):
        spoken_so = [["so" if i in (first, last + 1) else w, a, b] for i, (w, a, b) in enumerate(talk)]
        before, talk = talk, spoken_so
        draft_so = [draft_has or before[i][0] if i == last + 1 else w for i, (w, *_) in enumerate(spoken_so)]
        turns = read_recording(reads, loud, 150.0, [[2.0, 149.0, "Speaker 1", " ".join(draft_so)]], None)
        got = [w for t in turns for w in t["text"].split()]
        check(f"a slip of the {who} after a stretch nobody could read costs none of its words", [w for w, *_ in spoken_so if w not in got], [])
        talk = before
    fails = None

    # A model without word times. Sentences of an old draft can overlap: the text keeps its order.
    both = [[0.0, 9.0, "Speaker 1", "We take the limit of the sum here."], [3.0, 4.0, "Speaker 2", "Yes."], [3.5, 8.0, "Speaker 3", "No, why not?"]]
    in_order = "We take Yes. the limit No, why not? of the sum here."
    turns = read_recording(lambda spans, *_: [(in_order, None)] * len(spans), hush(both), 9.0, both, None)
    check("overlapping sentences are not shuffled", " ".join(t["text"] for t in turns), in_order)
    seam = [[0.0, 3.8, "Speaker 1", "we take the limit"], [4.0, 3.8, "Speaker 1", "of this um"], [4.0, 6.1, "Speaker 1", "of um"]]
    turns = read_recording(lambda spans, *_: [("we take the limit of this", None)] * len(spans), hush(seam), 7.0, seam, None)
    check("nor where a seam stands twice in it", " ".join(t["text"] for t in turns), "we take the limit of this")
    # One that writes no full stops does not hand a student's last word to the lecturer.
    asks = [[0.0, 5.0, "Speaker 1", "We take the limit here."], [5.2, 6.0, "Speaker 2", "At zero?"]]
    for text, who in (("We take the limit here at zero.", ["Speaker 1"]), ("we take the limit here at zero", ["Speaker 1", "Speaker 2"])):
        turns = read_recording(lambda spans, *_: [(text, None)] * len(spans), hush(asks), 6.0, asks, None)
        check(f"who says {text!r}", ([t["speaker"] for t in turns], " ".join(t["text"] for t in turns)), (who, text))

    # The retries: shorter pieces, then a repetition penalty and no hotwords.
    asked = []

    def short_only(spans, hotwords, penalty):
        asked.append(max(e - s for s, e in spans))
        return [(None, None) if e - s > RETRY_PIECE else (t, w)
                for (s, e), (t, w) in zip(spans, timed(spans, None, None))]
    check("a piece that fails is read again in shorter ones",
          lines(read_recording(short_only, hush(lecture), 100.0, lecture, None)), want)
    check("before it is read sentence by sentence", (len(asked), asked[1] > 9), (2, True))

    def lazy(spans, hotwords, penalty):
        return [("", None) if e - s > RETRY_PIECE else r for (s, e), r in zip(spans, timed(spans, None, None))]
    check("no words where the draft has some is a failure too", lines(read_recording(lazy, hush(lecture), 100.0, lecture, None)),
          [line for line in want if line[1] != "Even for x?"])
    terms = ["Riemann", "Toulmin", "steelman", "warrant", "backing"]
    for name, bad in (("loops", "wait " * 30), ("reads out the hotwords", ", ".join(terms))):
        asked.clear()

        def once(spans, hotwords, penalty):
            asked.append((hotwords, penalty))
            return timed(spans, None, None) if penalty else [(bad, None)] * len(spans)
        check(f"a model that {name} is asked again",
              (lines(read_recording(once, hush(lecture), 100.0, lecture, terms)), asked), (want, [(terms, None), (None, PENALTY)]))

    # What this Mac and a GPU host run: the model gets each piece's own audio.
    class Model:
        def transcribe(self, clips, hotwords, penalty=None):
            return timed(clips, hotwords, penalty)
    real = COHERE, clip, array_loudness
    try:
        clip, array_loudness = lambda audio, s, e: (s, e), lambda audio: hush(student)
        for COHERE in (True, False):
            turns = transcribe_recording(Model(), range(100 * SR), student, None)
            check("Cohere also reads where nobody was heard" if COHERE else
                  "another model skips where nobody was heard", (unheard in lines(turns), len(turns)), (COHERE, 3 + COHERE))
    finally:
        COHERE, clip, array_loudness = real
    try:
        import numpy as np
        hum = np.ones(40 * SR, dtype="float32")
        hum[25 * SR:26 * SR] = 0  # the only pause
        parts = pieces(array_loudness(hum), 0.0, 40.0, PIECE)
        check("a piece ends at the quietest moment", [25 < end < 26 for _, end in parts], [True, False])
        check("no piece is a sliver of audio", min(e - s for s, e in pieces(array_loudness(np.arange(30.1 * SR, 0, -1)), 0.0, 30.1, PIECE)) > .9, True)
        check("and the next one starts there", (parts[0][0], parts[0][1] - parts[1][0], parts[1][1]), (0.0, 0.0, 40.0))
        count = np.arange(40 * SR)
        check("a clip is its own stretch of the audio", (clip(count, 10, 12)[0], len(clip(count, 10, 12))), (10 * SR, 2 * SR))
        check("a short clip is filled up to a second", (clip(count, 1.0, 1.5)[0], len(clip(count, 1.0, 1.5))), (SR, SR))
        check("only a very quiet recording is raised, all of it by the same gain",
              [[round(float(x), 4) for x in loud_enough(np.array([a, -a], dtype="float32"))] for a in (.02, .005, .001, 0)],
              [[.02, -.02], [.0501, -.0501], [.0316, -.0316], [0, 0]])
    except ImportError:
        pass  # numpy comes with the model

    # What counts as a believable text for a stretch.
    talk = " ".join(f"w{i}" for i in range(90))
    check("a longer text is right where the draft skipped speech", plausible(talk, "w1 w2 w3 w4 w5 w6 w7 w8 w9 w10 w11 w12 w13", 30), True)
    check("nobody says 200 words in 30 seconds", plausible(" ".join(f"w{i}" for i in range(200)), None, 30), False)
    check("a third of the draft's words is too few", plausible(" ".join(talk.split()[:30]), talk, 30), False)
    check("silence where the draft heard a word is too few", plausible("", "Yes.", 2), False)
    check("a draft that looped does not outvote the model", plausible("so we wait", "so we " + "wait " * 60, 20), True)
    check("a loop counts once", [said("so we " + "wait " * 60), said("no no no"), said("on and " * 9 + "off")], [3, 3, 3])
    check("a long phrase loops too", [f(x) for x in ["and that is what we have here " * 20] for f in (said, lambda x: longest_run(words(x)))], [7, 20])

    # A word or two on the wrong side of a change of speaker follow their sentence.
    rows = [[0.0, 2.0, "A", "x"], [2.0, 4.0, "B", "y"]]
    tokens = [["So", 0, .4, False], ["that", .5, .9, False], ["is", 1, 1.5, False], ["all.", 1.9, 2.4, False], ["Thanks.", 2.6, 3, False]]
    check("a sentence is not split by one late word", lines(hand_out(tokens, rows, True)), [("A", "So that is all."), ("B", "Thanks.")])
    tokens = [["So", .5, .7, False], ["we", 1, 1.2, False], ["stop", 1.4, 1.8, False], ["why", 2.1, 2.3, False], ["does", 2.4, 2.6, False],
              ["that", 2.7, 2.9, False], ["hold?", 3, 3.5, False]]
    check("three words are more than a late word", lines(hand_out(tokens, rows, True)), [("A", "So we stop"), ("B", "why does that hold?")])
    check("one word each: the longer one decides", lines(hand_out([["It's", 1.7, 1.9, False], ["bounded.", 2.1, 2.6, False]], rows, True)),
          [("B", "It's bounded.")])
    check("words without a time share the room between their neighbours",
          timed_tokens("a b c d", [{"text": "a", "start": 0, "end": 1}, {"text": "d", "start": 3, "end": 4}], 10, 20),
          [["a", 10, 11, False], ["b", 11.0, 12.0, True], ["c", 12.0, 13.0, True], ["d", 13, 14, False]])
    heard = [{"text": w, "start": i, "end": i + 1} for i, w in enumerate(["so", *"uvwxyz", "it", "is", "five"])]
    check("words the text lacks, commas and capitals cost no other word its time",
          timed_tokens("So, it is Five.", heard, 10, 20),
          [["So,", 10, 11, False], ["it", 17, 18, False], ["is", 18, 19, False], ["Five.", 19, 20, False]])
    check("and are marked as guessed", hand_out([["a", 1, 2, False], ["b", 2, 3, True]], rows, True)[0]["words"],
          [{"text": "a", "start": 1, "end": 2}, {"text": "b", "start": 2, "end": 3, "guessed": True}])

    with tempfile.TemporaryDirectory() as folder:
        with wave.open(f"{folder}/hum.wav", "wb") as w:
            w.setparams((1, 2, SR, 0, "NONE", ""))
            w.writeframes(b"\x10\x27" * 25 * SR + bytes(2 * SR) + b"\x10\x27" * 14 * SR)  # a second of silence at 25 s
        parts = pieces(wav_loudness(f"{folder}/hum.wav"), 0.0, 40.0, PIECE)
        check("the same cuts from a WAV", ([25 < end < 26 for _, end in parts], parts[0][1] == parts[1][0]), ([True, False], True))
        check("also where the recording is shorter than it says", pieces(wav_loudness(f"{folder}/hum.wav"), 40.0, 90.0, PIECE)[-1][1], 90.0)

    talk, t = [], 0.0
    for i in range(300):
        talk.append([t, t + 1 + i % 7, "A", "word " * 5])
        t += 1 + i % 7 + (0.1, 0.4, 2.5)[i % 3]
    spans = pieces(hush(talk), 0.0, t, PIECE)
    check("pieces are at most 30 s", max(e - s for s, e in spans) <= PIECE + 1e-6, True)
    check("pieces cover everything once", (spans[0][0], round(spans[-1][1], 6), all(a[1] == b[0] for a, b in zip(spans, spans[1:]))),
          (0.0, round(t, 6), True))
    check("no piece starts inside a sentence", any(s < cut_at < e for s, e, *_ in talk for cut_at, _ in spans[1:]), False)
    check("a sentence cut by a piece's edge keeps its share of the words",
          inside([[0.0, 10.0, "A", "a b c d e f g h i j"]], 5.0, 20.0), [[5.0, 10.0, "A", "f g h i j"]])

    # Another language: the same path by its own rules. The worker once knew only a to z, and then all of this was silence.
    for language, draft, heard_as, want in (
            ("ru", "Возьмём предел здесь. А почему?", ["Возьмём", "предел", "здесь.", "Почему", "так?"], [("A", "Возьмём предел здесь."), ("B", "Почему так?")]),
            ("ja", "ここで極限を取ります。なぜですか？", ["ここ", "で", "極限", "を", "取り", "ます", "。", "なぜ", "です", "か", "？"],
             [("A", "ここで極限を取ります。"), ("B", "なぜですか？")])):
        with languages.spoken(language):
            half = draft.index("А" if language == "ru" else "な")
            rows = [[0.0, 5.0, "A", draft[:half].strip()], [5.0, 9.0, "B", draft[half:]]]
            n = next(i for i, p in enumerate(heard_as) if p[0] in "Пな")
            spots = [(i * 5 / n, (i + 1) * 5 / n) if i < n else (5 + (i - n), 5.9 + (i - n)) for i in range(len(heard_as))]
            said_it = [{"text": p, "start": a, "end": b} for p, (a, b) in zip(heard_as, spots)]
            whole = languages.join(heard_as)
            turns = read_recording(lambda spans, *_: [(whole, said_it)] * len(spans), hush(rows), 9.0, rows, None)
            check(f"{language}: each word goes to its speaker, and is no failure", ([(t["speaker"], t["text"]) for t in turns], any(t["kept_draft"] for t in turns)), (want, False))
            check(f"{language}: with times in order", all(a["start"] <= b["start"] for t in turns for a, b in zip(t["words"], t["words"][1:])), True)
            turns = read_recording(lambda spans, *_: [(whole, None)] * len(spans), hush(rows), 9.0, rows, None)
            check(f"{language}: also without times", [(t["speaker"], t["text"]) for t in turns], want)
            loop = languages.join([heard_as[0]] * 40)
            turns = read_recording(lambda spans, *_: [(loop, None)] * len(spans), hush(rows), 9.0, rows, None)
            check(f"{language}: a loop keeps the draft", [t["text"] for t in turns if t["kept_draft"]], [r[3] for r in rows])
            check(f"{language}: silence where the draft heard a word", plausible("", rows[0][3], 5), False)

    print("FAILED: " + "; ".join(problems) if problems else "OK")
    return 1 if problems else 0


def sound_of(wav_path):
    """A 16 kHz mono WAV of 16 bits as numbers from -1 to 1. Lectern's own Python has no soundfile."""
    import wave
    import numpy as np
    with wave.open(wav_path, "rb") as w:
        assert (w.getframerate(), w.getnchannels(), w.getsampwidth()) == (SR, 1, 2), f"expected {SR} Hz mono audio of 16 bits, got {w.getparams()}"
        return np.frombuffer(w.readframes(w.getnframes()), dtype="<i2").astype("float32") / 32768


def main():
    wav_path, seg_path, out_path = sys.argv[1:4]
    spec = json.load(open(seg_path))
    if BACKEND == "cpu":
        audio = sound_of(wav_path)
    else:
        import soundfile as sf
        audio, sr = sf.read(wav_path, dtype="float32")
        assert sr == SR, f"expected {SR} Hz audio, got {sr}"
    audio = loud_enough(audio)

    model = load_accurate_model()
    hotwords = spec.get("hotwords") or None
    segments = sorted(spec["segments"], key=lambda s: s[0])
    with languages.spoken(spec.get("language")):
        turns = transcribe_recording(model, audio, segments, hotwords)
    json.dump({"model": MODEL, "turns": turns}, open(out_path, "w"))


if __name__ == "__main__":
    if "--selftest" in sys.argv:
        raise SystemExit(selftest())
    main()
