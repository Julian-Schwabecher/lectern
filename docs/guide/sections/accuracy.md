# Accuracy

How Lectern measures transcription quality, and the scores already recorded.

A lecture transcript is useful when the words match what was said, including names, formulas, and student questions. This page explains word error rate, the published model scores, and Lectern's own measurements from the `bench/` tools. Change the model or the pass only when a score on the same clips actually improves.

## What word error rate means

Word error rate (WER) is the share of words a transcript gets wrong: substitutions, deletions, and insertions, divided by the words in the human transcript. Lower is better. 2% WER is about two wrong words in a hundred.

Before scoring, the usual English normalizer lowercases the text, drops punctuation, and removes fillers such as “um” ([Srivastav et al., 2026](https://arxiv.org/abs/2510.06961); [Mack et al., 2026](https://arxiv.org/abs/2612.19230)). Lectern's own scorer, `bench/score.py`, uses Whisper's English normalizer, as on the Open ASR Leaderboard. Markers are not words: `[inaudible]` in a corrected clip, and `[unclear]` where the pipeline kept the draft, are dropped before scoring.

WER does not say whether a name was the one that mattered, or whether a formula survived. It is still the number these public sets and Lectern's bench share.

## Published model scores

The default accurate pass is [Cohere Transcribe 2.0](https://huggingface.co/CohereLabs/cohere-transcribe-2.0) on a 16 GB Mac or a GPU host, and [Cohere Transcribe 2.0 Nano](https://huggingface.co/CohereLabs/cohere-transcribe-2.0-nano) on an 8 GB Mac. Both are Apache 2.0. Published scores:

| Set | Recording the score assumes | Cohere 2.0 | Nano |
|---|---|---|---|
| TED-LIUM 3 | Long-form TED talks: one prepared speaker, close microphone, lecture-like content ([Hernandez et al., 2018](https://doi.org/10.1007/978-3-319-99579-3_21); [Mack et al., 2026, Table 14](https://arxiv.org/abs/2612.19230)) | 1.88% WER | 2.00% WER |
| AMI | Spontaneous meetings on each speaker's headset microphone, cut into short clips ([Carletta et al., 2006](https://doi.org/10.1007/11677482_3); [Gandhi et al., 2022](https://arxiv.org/abs/2210.13352); [Open ASR Leaderboard](https://huggingface.co/spaces/hf-audio/open_asr_leaderboard)) | 6.52% WER | 7.70% WER |
| Far-field ASR | Hidden-test far-field speech, scored independently of the model authors ([Saini et al., 2026](https://arxiv.org/abs/2609.38897); [model card](https://huggingface.co/CohereLabs/cohere-transcribe-2.0)) | 8.13% WER | 12.95% WER |

TED-LIUM is the closest of these to a lecture in content, and the easiest in recording: a presenter on a stage microphone. AMI on the leaderboard is meeting speech from headset mics. A laptop across the room is a harder recording. Far-field is the nearer match to a MacBook in a hall. A real lecture can still be harder than all three: room noise, a distant built-in mic, and overlapping student questions.

These are the models' published GPU scores. They are not a run of Lectern's Mac pipeline unless the source says so. Lectern's own measurements are in the next section.

The [Models](models.html) page of this guide also lists scores from other sources, with the same kind of caveat. Parakeet v2 is listed at LibriSpeech test-clean about 2.0% (Core ML int8, not this pipeline's lectures). Parakeet 110M is listed at test-clean about 3.0%. Those LibriSpeech numbers describe clean read English. They are not a Lectern lecture run.

## Lectern's own measurements

Lectern scored Qwen3-ASR 1.7B, one of the accurate models still on the [Models](models.html) page, on two public sets with human transcripts. Results on 2026-10-21, with no hotwords:

| Set | Mac (MLX 8-bit) | GPU host (CUDA bf16) |
|---|---|---|
| TED-LIUM long-form | 2.06% | 2.04% |
| AMI single distant mic | 19.86% | 19.48% |

The TED set is the 11 TED-LIUM 3 test talks, kept whole (148 minutes, lecture-like). The AMI set is 250 random meeting clips from a single distant microphone (20 minutes, like a laptop at the back of a hall). That AMI condition is harder than the headset clips in the published Cohere table above. Those two AMI numbers measure different recording conditions.

Both backends are the same Qwen model. The GPU host's gain is speed, and the two scores stay close. On the lectures themselves the two disagree on 10% (clear) to 57% (very noisy) of the words: those recordings are much harder than these sets.

Other models on the same sets (RTX 3090, 2026-10-22):

| Model | TED | AMI distant mic | Notes |
|---|---|---|---|
| Qwen3-ASR 1.7B | 2.04% | 19.48% | GPU host, bf16 |
| IBM Granite Speech 5.0 2B | 3.17% | 14.13% | AMI is in its training data, so that number flatters it; on TED it drops small words ("the", "and") |
| IBM Granite Speech 4.1 2B | 3.23% | 14.42% | The same pattern |
| NVIDIA Canary-Qwen 2.5B | 2.45% | 22.01% | |
| Microsoft VibeVoice-ASR | 1.97% (whole talk) | 42.68% | Invents words on short clips |
| Mistral Voxtral Small 24B, 4-bit | 2.95% | 25.12% | Bigger is not better |

A three-model majority vote never beat the best single model on either set, so the pipeline does not vote. Granite 5.0 is the only candidate left from that comparison, and only the corrected lecture clips can say whether it helps on real lectures.

Lectern has no Mac-pipeline WER yet for the default Cohere models. The published Cohere GPU scores above stay labelled as published GPU scores.

Qwen3-ASR 1.7B 8-bit is the build measured on this pipeline: TED-LIUM 2.06%, AMI distant mic 19.86% on the Mac. The 4-bit 1.7B build is faster and is not the build measured on TED and AMI. The 0.6B rows on the [Models](models.html) page cite a 100-clip clean-English sample, and they say they were not scored on these lectures.

In a test on a design-course excerpt, Qwen3-ASR fixed errors like "design conditions" → "design decisions", "vector research" → "secondary research", and "getting more fake news" → "that they were fake news". The Granite and Cohere MLX versions available in September 2026 produced empty or garbled output. That excerpt is an illustration of the accurate pass, not a WER.

## Scoring a model on your clips

The tools are in `bench/`. Scoring runs in the bench venv on the GPU host (`~/meeting-asr/bench-venv`: `datasets`, `soundfile`, `jiwer`, `whisper-normalizer`).

- **Public sets with human transcripts.** `bench/prep_sets.py ted_long ami_sdm` saves the 11 TED-LIUM 3 test talks whole, and 250 random AMI meeting clips from a single distant microphone.
- **Your own lectures.** Six 3-minute reference clips live in `iCloud Drive/Meetings/Reference/`, from clear to very noisy audio. Each `.md` holds the current transcript of its clip. Fix it by ear and set `status: done`. `bench/reference.py` then writes `Reference/audio16k/refs.jsonl`, plus what the pipeline and the draft said over the same turns.
- **Run and score.** `bench/run.py <mlx|cuda> <worker dir> <set dir> <out.jsonl>` transcribes a set with the worker's model class. `bench/score.py <set dir> <hyp.jsonl>...` prints each system's WER, and how the second and later systems differ from the first (95% paired bootstrap).

Score a change on the same clips, with the same normalizer. A published GPU number and a Lectern Mac-pipeline number answer different questions. Keep the recording condition with the score: a close stage microphone, a headset, a distant laptop mic, and a noisy hall are different tests. The pipeline WAV is loudness-normalized before the models hear it; a bench run that reads `Reference/audio16k/` as stored is scoring the unnormalized clips.
