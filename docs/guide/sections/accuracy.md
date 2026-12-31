# Accuracy

How Lectern measures transcription quality, and the scores already recorded.

A lecture transcript is useful when the words match what was said, including names, formulas, and student questions. This page explains word error rate, the published model scores, and Lectern's own measurements from the `bench/` tools. Change the model or the pass only when a score on the same clips actually improves.

## What word error rate means

Word error rate (WER) is the share of words a transcript gets wrong: substitutions, deletions, and insertions, divided by the words in the human transcript. Lower is better. 2% WER is about two wrong words in a hundred.

Before scoring, the usual English normalizer lowercases the text, drops punctuation, and removes fillers such as “um” ([Srivastav et al., 2026](https://arxiv.org/abs/2510.06961); [Mack et al., 2026](https://arxiv.org/abs/2612.19230)). Lectern's own scorer, `bench/score.py`, uses Whisper's English normalizer, as on the Open ASR Leaderboard. Markers are not words: `[inaudible]` in a corrected clip, and `[unclear]` where the pipeline kept the draft, are dropped before scoring.

WER does not say whether a name was the one that mattered, or whether a formula survived. It is still the number these public sets and Lectern's bench share.

## Published model scores

The default accurate pass is [Cohere Transcribe 2.0](https://huggingface.co/CohereLabs/cohere-transcribe-2.0) on a 16 GB Mac or a GPU host, and [the same model in 8 bits](https://huggingface.co/mlx-community/cohere-transcribe-2.0-8bit) on an 8 GB Mac. The draft is [Cohere Transcribe 2.0 Nano](https://huggingface.co/CohereLabs/cohere-transcribe-2.0-nano). All are Apache 2.0. Published scores:

| Set | Recording the score assumes | Cohere 2.0 | Nano |
|---|---|---|---|
| TED-LIUM 3 | Long-form TED talks: one prepared speaker, close microphone, lecture-like content ([Hernandez et al., 2018](https://doi.org/10.1007/978-3-319-99579-3_21); [Mack et al., 2026, Table 14](https://arxiv.org/abs/2612.19230)) | 1.88% WER | 2.00% WER |
| AMI | Spontaneous meetings on each speaker's headset microphone, cut into short clips ([Carletta et al., 2006](https://doi.org/10.1007/11677482_3); [Gandhi et al., 2022](https://arxiv.org/abs/2210.13352); [Open ASR Leaderboard](https://huggingface.co/spaces/hf-audio/open_asr_leaderboard)) | 6.52% WER | 7.70% WER |
| Far-field ASR | Hidden-test speech in simulated rooms with echo and noise, averaged with a clean close-microphone test; scored independently of the model authors ([Saini et al., 2026](https://arxiv.org/abs/2609.38897); [model card](https://huggingface.co/CohereLabs/cohere-transcribe-2.0)) | 8.13% WER | 12.95% WER |

TED-LIUM is the closest of these to a lecture in content, and the easiest in recording: a presenter on a stage microphone. AMI on the leaderboard is meeting speech from headset mics. A laptop across the room is a harder recording. Far-field is the nearer match to a MacBook in a hall, but its rooms are simulated and its sentences are read aloud. A real lecture can still be harder than all three: room noise, a distant built-in mic, and overlapping student questions.

These are the models' published GPU scores. They are not a run of Lectern's Mac pipeline unless the source says so. Lectern's own measurements are in the next section.

The [Models](models.html) page of this guide also lists scores from other sources, with the same kind of caveat. Parakeet v2 is listed at LibriSpeech test-clean about 2.0% (Core ML int8, not this pipeline's lectures). Parakeet 110M is listed at test-clean about 3.0%. Those LibriSpeech numbers describe clean read English. They are not a Lectern lecture run.

## Lectern's own measurements

### On real lectures

17 lectures from three university courses, 11.4 hours, recorded from a student's seat. Nearly all of it is from two of the courses: the third is one recording of four minutes. The university recorded the same lectures through the room's own microphone. Five speech models from different makers transcribed those room recordings, and a word counts as said when most of them wrote it. That vote is the reference here. So these numbers say how far a transcript is from what most of the models heard, not from what a person heard. The limits:

- **Nobody has checked the vote by ear.** Where most of the models misheard the same word, the vote is wrong too.
- **One of the five models is Cohere 2.0,** on the other microphone, and Cohere 2.0 is also the accurate pass. Leaving it out of the vote changes little for the pass: it then gains 5.7 points instead of 6.0. No such check is recorded for the comparison with other makers' models below. Which the other four models were is not recorded here.
- **Two courses are few voices.** The intervals say how much the result varies from lecture to lecture, not from lecturer to lecturer.
- **The new settings were chosen on eight of these lectures.** The other nine are given on their own below.
- **Nobody else can repeat it.** The recordings are not public.
- It leaves out what was only heard near the laptop, such as a neighbor's question. Such words count as errors, except where the laptop clearly heard speech that the room's microphone did not. Those 80 of 1,883 stretches of about 20 seconds are not scored. Leaving them out lowers every number, so the results with them are in the second table.

So read the differences between two versions of Lectern, not the levels, and expect other numbers in another course, hall, or seat.

| | 0.0.18 | 0.0.19 | Difference in points (95% interval) | Better on |
|---|---|---|---|---|
| Fast draft, Cohere Nano | 13.5% | 12.3% | −1.2 (−2.0 to −0.6) | 16 of 17 |
| Accurate pass, Cohere 2.0 | 15.2% | 9.2% | −6.0 (−8.5 to −4.4) | 17 of 17 |
| Accurate pass, Cohere Nano (then the model for 8 GB Macs) | 18.8% | 12.5% | −6.4 (−7.5 to −5.2) | 17 of 17 |

The same with the 80 stretches counted:

| | 0.0.18 | 0.0.19 |
|---|---|---|
| Fast draft, Cohere Nano | 17.3% | 15.9% |
| Accurate pass, Cohere 2.0 | 18.8% | 13.3% |

The drafts were made on a Mac. The accurate pass was scored on a GPU machine. Four of the lectures were also run on a Mac with Cohere 2.0, which got 5.0% of the words wrong where the GPU machine got 5.1%.

The accurate pass with Cohere 2.0 now makes 40% fewer errors than in 0.0.18 (36% to 46%). That share is about the same in both courses and without the noisiest lecture. In 0.0.18 it was worse than the draft it replaced, by 1.7 points (0.6 to 2.8), on 13 of the 17. With Nano it was worse by 5.3 points (3.9 to 6.8), on 15. Now Cohere 2.0 makes 25% fewer errors than the draft (17% to 30%), and Nano about as many (+0.2 points, −0.6 to +0.9).

Most of the draft's gain is from one course: 2.6 points on its seven lectures (1.8 to 3.4). On the nine of the other course it is 0.6, which is not sure (−0.04 to 1.3). A recording made in the app is drafted while it runs. All 17 lectures replayed that way got the same draft as after Stop, word for word. In 0.0.18 the live draft had 13.7% of the words wrong, so there the gain is 1.4 points (0.4 to 2.6), on 15 of the 17.

On the nine lectures that were not used to choose the settings, the accurate pass gains 5.3 points (3.9 to 6.7). The draft gains 0.7 there and is better on eight, but that is not sure (−0.03 to 1.7).

The levels depend on how a lecture was recorded:

| Recorded with | Lectures | Draft (0.0.18) | Accurate pass, Cohere 2.0 (0.0.18) |
|---|---|---|---|
| Lectern on a MacBook | 3 (1.7 h) | 7.4% (7.5%) | 5.8% (11.4%) |
| Voice Memos on an iPad | 5 (3.5 h) | 7.3% (8.8%) | 6.6% (9.9%) |
| Otter, exported as small MP3 files (24 kbit/s) | 9 (6.3 h) | 16.2% (17.7%) | 11.5% (18.9%) |

The rooms, seats, and weeks differ too, so this is not the device alone.

Two changes explain nearly all of it, and neither cleans the sound. The accurate pass now reads the whole recording in pieces of up to 30 seconds, where it used to get each draft sentence as a clip of its own. The draft's 35-second windows are now joined by the time of each word. They used to be joined by their text, which wrote words twice where two windows meet and lost what was said between two copies of a phrase. [How transcription works](pipeline.html) describes both.

Other models on the same 17 lectures, in pieces of up to 30 seconds cut at pauses. **This is not a ranking of speech models.** It was made to choose a default for Lectern, and it leans towards Cohere: Cohere 2.0 has a vote in the reference, and the way the sound is cut was chosen with Cohere's models. Every model got the same pieces, although some makers recommend another way for long recordings, such as [Whisper's](https://huggingface.co/openai/whisper-large-v3) own long-form decoding. And more than half of the hours are small MP3 files.

| Model | WER |
|---|---|
| Cohere Transcribe 2.0 | 9.2% |
| Cohere Transcribe 2.0 Nano | 12.6% |
| NVIDIA Parakeet v3 | 18.0% |
| Qwen3-ASR 1.7B | 18.3% |
| Whisper large-v3 | 23.7% |
| IBM Granite Speech 5.0 2B | 24.0% |

On clean talks Cohere, Qwen3-ASR, and Granite are within 1.3 points of each other (see below). On these lectures the choice of model made a larger difference than anything done to the sound.

A public test of models at a distance, the [far-field leaderboard](https://huggingface.co/spaces/treble-technologies/ffasr) ([Saini et al., 2026](https://arxiv.org/abs/2609.38897)), also has Cohere 2.0 and Nano ahead of these four, but the order of the four differs from the one here.

On 18 public university lectures with captions written by people (14 hours, most with a microphone close to the lecturer), the draft went from 7.8% to 7.4% and the accurate pass from 7.7% to 7.3%. Good recordings leave less to gain. (Both ran on the GPU machine. The captions' sentences stood in for the draft's, and 0.0.18's pass ran without its loudness step.)

### In 8 bits

A Mac with little memory runs Cohere 2.0 in 8 bits: the same model, with its numbers stored in less space. It was compared with the full-size build and with Nano against human transcripts, on 26 recordings of up to 15 minutes, 6.5 hours together: parts of 11 lectures from MIT OpenCourseWare, six of these again in two simulated halls each, and three meetings from the AMI corpus. All three models went through Lectern's accurate pass on a Mac, without a draft to check them against.

| | Words wrong |
|---|---|
| Cohere 2.0 | 10.4% |
| Cohere 2.0 in 8 bits | 10.4% |
| Cohere 2.0 Nano | 12.9% |

The difference between the first two is 0.00 points (95% interval −0.05 to +0.06). The build in that comparison was made with the same settings as the published one that Lectern downloads. The published one wrote the same words on the 15-minute recording it was checked on. How it does on a real Mac of that size with other apps open has not been measured.

### What was tried on the sound

Each row is the same lectures with the sound changed before the model heard it, in points of WER against the sound as recorded (95% interval). Plus means more errors. Both models are Cohere's: no other maker's model was tried on filtered sound.

| What was done to the sound | Draft model | Accurate model | Lectures |
|---|---|---|---|
| Loudness evened out (ffmpeg `loudnorm`, as in 0.0.18) | +0.1 (−0.4 to +0.6) | +0.6 (+0.2 to +1.1) | 17 |
| Loudness evened out slowly (`dynaudnorm`) | −0.4 (−0.7 to 0.0) | +0.6 (−0.05 to +1.5) | 17 |
| One gain for the whole recording | −0.1 (−0.3 to +0.1) | +0.1 (−0.02 to +0.3) | 17 |
| Echo removed (WPE) | −0.1 (−0.4 to +0.2) | +0.1 (−0.1 to +0.2) | 17 |
| Apple voice isolation, one quarter mixed in | +0.4 (−0.2 to +1.1) | +0.4 (−0.04 to +1.3) | 8 |
| Apple voice isolation | +20 (+10 to +30) | +21 (+9 to +35) | 8 |
| Noise removed by DeepFilterNet3, half mixed in | +0.3 (+0.04 to +0.6) | +0.4 (+0.2 to +0.7) | 8 |
| Noise removed by DeepFilterNet3 | +51 (+29 to +68) | +56 (+34 to +72) | 8 |
| Noise removed by RNNoise | +13 (+9 to +17) | not run | 17 |
| Noise removed by a Wiener filter | +2.5 (+0.9 to +4.3) | not run | 8 |
| Late echo removed | +3.5 (+0.7 to +7.9) | not run | 8 |

No filter that cleans the sound made these transcripts better, and at full strength they made them worse.

**Don't quote the sizes for the strong filters yet, least of all the +51 and +56 for DeepFilterNet3.** The script and the settings of these runs are not in the repository, so a fault in the setup can't be ruled out. DeepFilterNet3 expects sound at 48 kHz and by default removes noise without a limit, and sound that comes out too quiet counts as silence for the Cohere models. Any of these could make a loss larger. In [one developer's test](https://github.com/cag0x/R-TP0/pull/57) on distant meeting microphones, with a small Whisper model, DeepFilterNet cost about 25 points and RNNoise 8. Nor is it recorded here how many of the errors are missing words.

That filters can hurt is well known. The usual explanation is that they [distort the speech](https://arxiv.org/abs/2201.06685) in ways the models have not learned, while they have learned from noisy recordings. It is no rule: a filter can help when other people are talking and only one speaker counts ([a test on calls and meetings](https://arxiv.org/abs/2610.35272)), or with an older or smaller model. Evening the loudness out slowly helped the draft model on half of the lectures and hurt it on the other half. With `loudnorm` the draft model left out fewer words and wrote more wrong and extra ones, so nothing was gained. The accurate model's loss is not sure on the nine lectures alone (+0.4, −0.1 to +0.9). Two published studies with other models and filters also found that removing noise makes recognition worse for large models trained on noisy speech ([Chondhekar et al., 2025](https://arxiv.org/abs/2512.17562); [de Oliveira et al., 2026](https://arxiv.org/abs/2605.12107)). Two older, smaller models in the second study gained from it. On 128 public recordings, 112 from distant microphones (40 of the meetings twice, on two devices) and 16 from simulated rooms, evening out the loudness made no difference that could be measured for the accurate model either (−0.1, −0.2 to +0.1).

The exception is a recording that is very quiet as a whole. The model takes everything below a fixed level for silence. So on a Mac and on a GPU machine the accurate pass raises a recording whose average level is under −40 dBFS, by one gain from start to end, and leaves any other as it is. A cloud client gets the sound as it was recorded. On 66 such public recordings with human transcripts that took the error rate from 18.0% to 17.6% (−0.4, −0.6 to −0.2; better on 42, worse on 14). On 15 minutes each of 12 lectures, played through a simulated hall with everything against it at once (echo, noise, loud neighbors, a very low level, strong compression), it went from 22.8% to 19.2%, and in the worst such hall from 79% to 65%. On the 17 lectures turned down to −50 dBFS it made no sure difference (−0.2, −1.2 to +0.3). The draft model gained nothing sure on those 66 (−0.1, −0.3 to +0.1), and 0.7 points (0.3 to 1.2) on the lectures turned down. The accurate pass, when it is on, replaces the draft's text anyway, so the draft goes without.

### Where the errors come from

Clean public lectures were played through a simulated lecture hall, so that one thing could change at a time. These are the draft model's errors:

- **Distance.** With the laptop 2 m from the lecturer it got 6.9% of the words wrong, at 4 m 7.5%, at 7 m 9.3%, at 10 m 10.6%. The clean recording gives 6.4%. In this simulation, moving from 10 m to 4 m saves 3.1 points. No filter above saved as much.
- **What happens next to the laptop.** In a hall made to match the 17 real lectures, noises at the desk cost 4.7 points: typing, coughs, rustling, and above all whispering, which costs 2.5 of them. The echo costs 2.1, the ventilation 1.2, and the lecturer turning away 0.7.
- **Compression.** Lectern's AAC at 96 kbit/s, the Standard setting, costs nothing (0.0, −0.1 to +0.1). At 32 kbit/s, which Lectern does not offer, it would cost 0.7.

### What was tried on the decoding

- Shorter and longer pieces, cutting with a voice detector, a repetition penalty, and a ban on repeated phrases did not help.
- Searching four beams instead of one took 0.2 points off the draft model's errors (0.04 to 0.4). The 0.1 it took off the accurate model's is not sure (−0.02 to 0.25). The engines on the Mac have no such search.
- Hearing each window twice, as recorded and with the echo removed, and keeping the version the model is surer of gave the draft 0.3 points for twice the work. A vote between four passes gave it 0.8 points for four times the work on these lectures. A vote between three gave 0.4 here and nothing on the public ones. None of this is in Lectern: the accurate pass gives more for the same battery.
- A vote between different models never beat the best one alone.
- [Oruk Fourier 2B v2](https://huggingface.co/oruk/oruk-fourier-2b-v2), Cohere 2.0 retrained by another company on meetings and calls, made 0.5 points fewer errors on the 17 lectures (0.04 to 1.3; better on 12), about half a point fewer on two of three sets of public meetings (one of them is in its training data), and no fewer on the public lectures. It skips less speech and gets a few more words wrong. Converted, it runs in the same Mac engine at the same speed. Lectern does not offer it, because the gain is small and uneven.

### On public sets

Lectern scored Qwen3-ASR 1.7B, one of the accurate models still on the [Models](models.html) page, on two public sets with human transcripts. Results on 2026-10-21, with no hotwords:

| Set | Mac (MLX 8-bit) | GPU host (CUDA bf16) |
|---|---|---|
| TED-LIUM long-form | 2.06% | 2.04% |
| AMI single distant mic | 19.86% | 19.48% |

The TED set is the 11 TED-LIUM 3 test talks, kept whole (148 minutes, lecture-like). The AMI set is 250 random meeting clips from a single distant microphone (20 minutes). That AMI condition is harder than the headset clips in the published Cohere table above. Those two AMI numbers measure different recording conditions. Another benchmark [stopped using this AMI set](https://artificialanalysis.ai/articles/aa-wer-v2) in 2026, because its human transcripts have too many errors. So use it to compare models, not as a level.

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

A three-model majority vote never beat the best single model on either set, so the pipeline does not vote.

The default models on longer public recordings, with the pieces the pipeline uses (RTX 3090, 2026-12-21):

| Set | Cohere 2.0 | Nano |
|---|---|---|
| TED-LIUM, 10 whole talks | 1.9% | 2.1% |
| LibriCSS, read speech from loudspeakers in a meeting room, the 20 sessions without overlap (3.4 h) | 1.5% | 2.0% |
| AMI, 12 whole meetings from one distant microphone (4.8 h) | 19.2% | 20.1% |
| NOTSOFAR, 40 meetings from one device on the table (4.2 h) | 25.5% | 26.4% |

In the two meeting sets people often talk at the same time, and every word of every speaker counts.

Of the Qwen3-ASR builds, 1.7B 8-bit is the one measured on the Mac: TED-LIUM 2.06%, AMI distant mic 19.86%. The 4-bit 1.7B build is faster and is not the build measured on TED and AMI. The 0.6B rows on the [Models](models.html) page cite a 100-clip clean-English sample, and they say they were not scored on these lectures.

The Granite and Cohere versions for the Mac that were available in September 2026 produced empty or garbled output. The Cohere 2.0 version Lectern uses now does not.

## Other languages

A class can have [another language than English](models.html#languages). No lecture in another language has been measured yet. What follows are sentences from [FLEURS](https://huggingface.co/datasets/google/fleurs) (Conneau et al., CC BY 4.0), read aloud by volunteers and joined into one recording of about 10 minutes for each language. The scores are percent of the words wrong, after removing capitals and punctuation, or of the characters in the languages with a star. An empty cell was not measured.

| Language | Nano, draft | Cohere 2.0, accurate pass | Parakeet Ultra, draft | Qwen3-ASR 1.7B, accurate pass |
|---|---|---|---|---|
| Arabic | 12.6% | 11.5% |  | 17.5% |
| Chinese * | 6.1% | 4.2% |  | 4.9% |
| Dutch | 5.8% | 3.9% |  |  |
| English | 4.6% | 3.4% | 5.0% | 3.7% |
| French | 3.9% | 2.4% | 5.2% | 3.9% |
| German | 2.7% | 2.4% | 3.4% |  |
| Greek | 7.5% | 4.3% | 33.5% |  |
| Italian | 2.3% | 1.9% |  |  |
| Japanese * | 3.4% | 1.8% |  | 5.7% |
| Korean | 11.8% | 10.8% |  | 13.0% |
| Polish | 6.6% | 3.7% |  |  |
| Portuguese | 5.2% | 2.2% |  |  |
| Russian | unknown to it | unknown to it | 5.9% | 5.7% |
| Spanish | 3.2% | 2.2% |  |  |
| Swedish | unknown to it | unknown to it | 14.5% | 20.9% |
| Vietnamese | 5.0% | 3.8% |  | 5.4% |

The drafts are Lectern's whole draft on an M-series Mac. The accurate passes ran on a GPU at full precision, from segments that were cut at the sentences. A Mac's own accurate pass uses the same weights for Cohere 2.0: in French and Japanese, the two that were tried there, it got the same scores. The 8-bit build for 8 GB Macs has not been measured in other languages. For Qwen3-ASR a Mac uses smaller builds.

Ten minutes is little: a difference of a point or two between two models means nothing, and languages cannot be compared with each other this way. A lecture hall is harder than a person reading into a microphone, in any language. For Greek, choose Cohere: Parakeet Ultra leaves off the "ς" at the end of words, which makes a third of them wrong.

## What is still missing

These would make the measurements on real lectures hold up better. None of them is recorded here yet:

- a sample of the 17 lectures transcribed by a person who does not see any model's text
- each model scored against a vote without its own maker's model
- the filters run again with their settings written down, and one more maker's model on the filtered sound
- lecturers who agree to have their recording published, so that others can repeat the test

## Scoring a model on your clips

The tools are in `bench/`. Scoring runs in the bench venv on the GPU host (`~/meeting-asr/bench-venv`: `datasets`, `soundfile`, `jiwer`, `whisper-normalizer`).

- **Public sets with human transcripts.** `bench/prep_sets.py ted_long ami_sdm` saves the 11 TED-LIUM 3 test talks whole, and 250 random AMI meeting clips from a single distant microphone.
- **Your own lectures.** Six 3-minute reference clips live in `iCloud Drive/Meetings/Reference/`, from clear to very noisy audio. Each `.md` holds the current transcript of its clip. Fix it by ear and set `status: done`. Someone who corrects a model's text overlooks some of its mistakes, so this favors the model that wrote it. To compare models, type the clip from the sound alone. `bench/reference.py` then writes `Reference/audio16k/refs.jsonl`, plus what the pipeline and the draft said there.
- **Run and score.** `bench/run.py <mlx|cuda> <worker dir> <set dir> <out.jsonl>` transcribes a set with the worker's model class. `bench/score.py <set dir> <hyp.jsonl>...` prints each system's WER, split into wrong, missing, and extra words, and how the second and later systems differ from the first (95% paired bootstrap). It scores only the items that every system has, and says which ones it left out. Give each line of `refs.jsonl` a `group`, such as the lecture or the lecturer, and the interval treats the items of a group as one. Without it, clips of one lecture count as independent and the interval comes out too narrow ([Liu and Peng, 2019](https://arxiv.org/abs/1912.09508)).

Score a change on the same clips, with the same normalizer. A published GPU number and a Lectern Mac-pipeline number answer different questions. Keep the recording condition with the score: a close stage microphone, a headset, a distant laptop mic, and a noisy hall are different tests.
