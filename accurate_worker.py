#!/usr/bin/env python3
"""Accurate-pass worker: transcribe a recording turn by turn.

Called by transcribe_meetings.py, on this Mac or over SSH on a machine with an NVIDIA GPU:
  accurate_worker.py <audio.wav|.flac> <segments.json> <out.json>

ACCURATE_BACKEND picks how the model runs:
  mlx   (default) mlx-audio on Apple silicon, in vendor/venv
  cuda  transformers on an NVIDIA GPU (Cohere Transcribe 2.0, or qwen-asr for Qwen3-ASR)

segments.json: {"segments": [[start, end, speaker, draft_text or null], ...], "hotwords": [...]}
out.json:      {"model": ..., "turns": [{"speaker", "start", "end", "text", "kept_draft",
                               "words"?}, ...]}
             words, when the accurate model timed them, are {text, start, end} on the
             recording's clock.

The segments are the fast draft's turns (plus any speech the diarizer found that the draft
missed, with no draft text). Each is sent to the model in pieces of at most PIECE seconds,
cut at a pause. The draft's text for the same stretch is the check: when the model loops
("wait wait wait ...") or returns far fewer or far more words than the draft, the turn is
redone in shorter pieces, and if that fails too it keeps the draft's text. Before
2026-10-21 the pass transcribed only what the diarizer called speech, which on some
lectures was 6-45% of the audio, and Qwen3-ASR's loops went straight into the transcript.

Top-level imports stay light: transcribe_meetings.py imports words() and longest_run().
"""

import json
import os
import re
import sys

BACKEND = os.environ.get("ACCURATE_BACKEND", "mlx")
# The menu's model choice (models.py) sets ACCURATE_MODEL before this process starts.
# Unset, the default is Cohere Transcribe 2.0.
MODEL = os.environ.get("ACCURATE_MODEL") or "CohereLabs/cohere-transcribe-2.0"
COHERE = "cohere-transcribe-2" in MODEL.lower()
SR = 16000
PIECE = 30.0        # longest stretch sent to the model at once (s)
RETRY_PIECE = 15.0  # piece length when a turn is redone
MIN_LEN = 0.3       # drop fragments shorter than this (s)
LOOP = 8            # a word or phrase repeated this many times in a row is a decoding loop
PENALTY = 1.15      # repetition penalty for redoing a piece that looped
BATCH = int(os.environ.get("ACCURATE_BATCH", "16"))  # pieces per GPU batch (cuda)


def words(text):
    return re.findall(r"[a-z0-9']+", (text or "").lower())


def longest_run(ws):
    """Most times any phrase of 1-4 words repeats back to back ("wait wait wait ...")."""
    best = 1
    for n in range(1, 5):
        i = 0
        while i + 2 * n <= len(ws):
            k = 1
            while ws[i + k * n:i + (k + 1) * n] == ws[i:i + n]:
                k += 1
            best = max(best, k)
            i += (k - 1) * n if k > 1 else 1
    return best


def pieces(audio, start, end, limit):
    """Split [start, end] into pieces of at most `limit` s, each cut at the quietest 50 ms
    in its last 40%, so words are rarely cut in half."""
    out, frame = [], int(0.05 * SR)
    while end - start > limit:
        seg = audio[int((start + 0.6 * limit) * SR):int((start + limit) * SR)]
        n = len(seg) // frame
        energy = (seg[:n * frame].reshape(n, frame) ** 2).mean(axis=1)
        cut = start + 0.6 * limit + (int(energy.argmin()) + 0.5) * frame / SR
        out.append((start, cut))
        start = cut
    out.append((start, end))
    return out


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


def shift_words(words, offset):
    if not words:
        return words
    return [{"text": w["text"], "start": w["start"] + offset, "end": w["end"] + offset}
            for w in words]


class MLXModel:
    def __init__(self):
        from mlx_audio.stt.utils import load_model
        self.model = load_model(MODEL)

    def transcribe(self, clips, hotwords, penalty=None):
        return [((self.model.generate(c, language="English", hotwords=hotwords,
                                      repetition_penalty=penalty).text or "").strip(), None)
                for c in clips]


class CUDAModel:
    def __init__(self):
        import torch
        from qwen_asr import Qwen3ASRModel
        self.asr = Qwen3ASRModel.from_pretrained(MODEL, dtype=torch.bfloat16, device_map="cuda:0",
                                                 max_inference_batch_size=BATCH, max_new_tokens=512)

    def transcribe(self, clips, hotwords, penalty=None):
        # The same prompt mlx-audio builds: the hotwords, comma-joined, as the system prompt.
        self.asr.model.generation_config.repetition_penalty = penalty or 1.0
        out = self.asr.transcribe(audio=[(c, SR) for c in clips], language="English",
                                  context=", ".join(hotwords or []))
        return [((r.text or "").strip(), None) for r in out]


class CohereMLXModel:
    def __init__(self):
        from mlx_audio.stt.utils import load_model
        self.model = load_model(MODEL)

    def transcribe(self, clips, hotwords, penalty=None):
        out = []
        for clip in clips:
            words = None
            try:
                result = self.model.generate(clip, language="en", transcript_mode="verbatim",
                                             sample_rate=SR, word_timestamps=True)
                words = mlx_words(result)
            except Exception:
                result = self.model.generate(clip, language="en", transcript_mode="verbatim",
                                             sample_rate=SR)
            out.append(((getattr(result, "text", None) or "").strip(), words))
        return out


class CohereCUDAModel:
    def __init__(self):
        import torch
        from transformers import AutoModelForSpeechSeq2Seq, AutoProcessor
        self.torch = torch
        self.processor = AutoProcessor.from_pretrained(MODEL)
        self.model = AutoModelForSpeechSeq2Seq.from_pretrained(
            MODEL, dtype=torch.bfloat16, device_map="cuda:0")

    def transcribe(self, clips, hotwords, penalty=None):
        out = []
        for clip in clips:
            inputs = self.processor.apply_transcription_request(
                clip, language="en", transcript_mode="verbatim")
            inputs = inputs.to(self.model.device, dtype=self.model.dtype)
            words = None
            try:
                outputs = self.model.generate(**inputs, return_alignment_logits=True)
                decoded = self.processor.decode(
                    outputs.sequences, skip_special_tokens=True,
                    audio_chunk_index=getattr(inputs, "audio_chunk_index", None))
                text = decoded[0] if isinstance(decoded, (list, tuple)) else decoded
                text = (text or "").strip()
                mask = inputs["attention_mask"] if hasattr(inputs, "__contains__") and "attention_mask" in inputs \
                    else getattr(inputs, "attention_mask", None)
                aligned = self.processor.align_word_timestamps(
                    [text], outputs.alignment_logits, mask, language="en",
                    audio_chunk_index=getattr(inputs, "audio_chunk_index", None))
                words = cuda_words(aligned)
            except Exception:
                outputs = self.model.generate(**inputs)
                decoded = self.processor.decode(
                    outputs, skip_special_tokens=True,
                    audio_chunk_index=getattr(inputs, "audio_chunk_index", None))
                text = decoded[0] if isinstance(decoded, (list, tuple)) else decoded
                text = (text or "").strip()
            out.append((text, words))
        return out


def load_accurate_model():
    if COHERE:
        return CohereCUDAModel() if BACKEND == "cuda" else CohereMLXModel()
    return CUDAModel() if BACKEND == "cuda" else MLXModel()


def piece_texts(model, audio, spans, hotwords, draft_runs):
    """Text for each (start, end) span. A piece that looped or echoed the hotword list is
    redone with a repetition penalty and no hotwords; None where that fails as well."""
    def bad(text, draft_run):
        run = longest_run(words(text))
        return (run >= LOOP and run > 2 * draft_run) or leaked_hotwords(text, hotwords)
    results = model.transcribe([clip(audio, s, e) for s, e in spans], hotwords)
    redo = [i for i, (t, _) in enumerate(results) if bad(t, draft_runs[i])]
    if redo:
        again = model.transcribe([clip(audio, *spans[i]) for i in redo], None, PENALTY)
        for i, item in zip(redo, again):
            results[i] = (None, None) if bad(item[0], draft_runs[i]) else item
    return results


def plausible(text, draft):
    """The draft's word count is the gauge of how much was said: the draft rarely drops or
    invents whole sentences. Speech the draft has no words for passes."""
    if draft is None:
        return True
    dw, n = len(words(draft)), len(words(text))
    if dw >= 12 and not 0.5 * dw <= n <= 1.8 * dw + 10:
        return False
    return not (dw and n == 0)


def transcribe_turns(model, audio, segments, hotwords):
    """Accurate text for each segment, or None where it keeps the draft's: first in pieces of
    PIECE s, then the turns that failed again in pieces of RETRY_PIECE s.
    Each item is (text, words). words are on the recording's clock when every piece timed them."""
    texts, timed, todo = [None] * len(segments), [None] * len(segments), list(range(len(segments)))
    for limit in (PIECE, RETRY_PIECE):
        if not todo:
            break
        spans, owner = [], []
        for i in todo:
            for p in pieces(audio, segments[i][0], segments[i][1], limit):
                spans.append(p)
                owner.append(i)
        runs = [longest_run(words(segments[i][3])) for i in owner]
        parts = {i: [] for i in todo}
        word_parts = {i: [] for i in todo}
        missing = {i: False for i in todo}
        for (start, _), i, item in zip(spans, owner, piece_texts(model, audio, spans, hotwords, runs)):
            t, ws = item
            parts[i].append(t)
            if t is None or not ws:
                missing[i] = True
            else:
                word_parts[i].extend(shift_words(ws, start))
        failed = []
        for i in todo:
            text = None if None in parts[i] else " ".join(t for t in parts[i] if t)
            if text is not None and plausible(text, segments[i][3]):
                texts[i] = text
                timed[i] = None if missing[i] else word_parts[i]
            else:
                failed.append(i)
        todo = failed
        print(f"{len(spans)} pieces of up to {limit:.0f} s; {len(todo)} turns still failing",
              file=sys.stderr, flush=True)
    for i in todo:  # speech the draft missed and the model can't read either: leave it out
        if segments[i][3] is None:
            texts[i] = ""
    return list(zip(texts, timed))


def main():
    import soundfile as sf
    wav_path, seg_path, out_path = sys.argv[1:4]
    spec = json.load(open(seg_path))
    audio, sr = sf.read(wav_path, dtype="float32")
    assert sr == SR, f"expected {SR} Hz audio, got {sr}"

    model = load_accurate_model()
    hotwords = spec.get("hotwords") or None
    segments = [s for s in sorted(spec["segments"], key=lambda s: s[0]) if s[1] - s[0] >= MIN_LEN]
    turns = []
    for (start, end, spk, draft), (text, timed) in zip(
            segments, transcribe_turns(model, audio, segments, hotwords)):
        kept = text is None
        text = draft if kept else text
        if text:
            turn = {"speaker": spk, "start": start, "end": end, "text": text, "kept_draft": kept}
            if timed and not kept:
                turn["words"] = timed
            turns.append(turn)

    json.dump({"model": MODEL, "turns": turns}, open(out_path, "w"))


if __name__ == "__main__":
    main()
