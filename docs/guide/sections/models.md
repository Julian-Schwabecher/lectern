# Models

Which models Lectern uses for the draft and the accurate pass, and how to change them.

Lectern picks a draft model and an accurate model for this Mac's memory, macOS, and whether a GPU host is named. You can keep that pair, or choose another row in **Settings → Models**. Cloud clients are optional, and they send audio off the Mac. Each class can have its own language; see [Languages](#languages).

An Intel Mac has one speech model, Parakeet v2, and no accurate pass of its own. The models and sizes on this page are for Apple Silicon; [Lectern on an Intel Mac](intel.html) has the others.

## Recommended pair

The default is Cohere Transcribe 2.0 Nano for the draft and Cohere Transcribe 2.0 for the accurate pass. Parakeet and Qwen3-ASR stay in the marketplace. Lectern needs macOS 14 or later, which is also what the Nano draft needs.

Open **Settings → Models** (⌘,). The page shows this Mac's chip, memory, and macOS, then the pair recommended for those specs:

- **8 GB** uses Nano for the draft and Cohere 2.0 in 8 bits overnight. It is the same model, stored in less space, and it was as accurate as the full-size one on 26 public recordings ([Accuracy](accuracy.html#in-8-bits)).
- **16 GB** and **24 GB** use Nano for the draft and Cohere 2.0 overnight.
- With a GPU host, Lectern recommends Cohere 2.0, which needs about 8 GB of GPU memory. It does not check the GPU: for one with 4 GB, choose Cohere Nano yourself.

**Use recommended** applies that pair. A Mac that was set up before the 8-bit build was added keeps the model it has until you do that, or choose another in **Set up…**.

The choice is saved to `~/Library/Application Support/Lectern/models.json`. The next pipeline run reads it. The app downloads that model. Transcripts already finished stay as they are.

`MODEL_FAST` and `MODEL_ACCURATE` override the file for one run (`110m`, `qwen06`, `off`, and the other menu ids). With no file, `ASR_MODEL` and `ACCURATE_MODEL` still apply, which is how an existing install behaves until the window is used.

## Draft and accurate marketplaces

The draft marketplace is the fast pass, minutes after a recording. Nano is the default. Parakeet v2 is for clean English. Ultra, v3, and Redux are for lectures in a European language that [Cohere does not know](#languages). 110M or Redux is for a Mac that is short on memory or disk.

The accurate marketplace is the overnight pass, including **Off**. Off keeps the draft as the transcript, and the watchdog does not call a draft late. Each row says whether the model fits this machine. **Use** picks that model for its task. After **Not now** at the first launch no accurate model is in use yet, and picking a draft model also picks the accurate model recommended for this Mac.

The window tags an accurate model **tight** when less than 6 GB would be left after it loads, and **too big** under 4 GB. The tag uses this Mac's memory. Draft models all sit under 1 GB on the Neural Engine, so the tag is about the accurate pass.

| Draft | Memory | What it is |
|---|---|---|
| 14 languages, Cohere Nano | ~0.6 GB | Cohere Transcribe 2.0 Nano. Word timestamps. macOS 14+. Default |
| English, Parakeet v2 | ~0.8 GB | English only. Highest English recall of these. LibriSpeech test-clean ~2.0% (Core ML int8, not this pipeline's lectures) |
| English, 110M | ~0.3 GB | English only. Test-clean ~3.0%, 102× realtime, peak 0.3 GB (FluidAudio, M2) |
| 25 languages, Ultra | ~0.8 GB | 25 European languages. LibriSpeech 2.13% / 3.81%, FLEURS mean 11.7% vs v3's 14.8% (FluidAudio, full sets) |
| 25 languages, v3 | ~0.8 GB | The previous multilingual draft. LibriSpeech 2.27% / 4.12% |
| 25 languages, Redux | 220 MB download | Same languages as v3, macOS 15+. Test-clean 2.71% and slower (84× vs 129×). For a small disk |

| Accurate pass | On this Mac | On a GPU host | What it is |
|---|---|---|---|
| Off | — | — | The draft stands. The watchdog does not call a draft late |
| Light, Cohere Nano | ~1.9 GB | Nano bf16, ~4 GB | Same 14 languages as 2.0, smaller and less exact. 12.5% of the words wrong on 17 real lectures, [measured roughly](accuracy.html#on-real-lectures) |
| Standard, Cohere 2.0 | ~5 GB | 2.0 bf16, ~8 GB | Default on a 16 GB Mac and on a GPU host. 9.2% of the words wrong on 17 real lectures, [measured roughly](accuracy.html#on-real-lectures) |
| Compact, Cohere 2.0 8-bit | up to ~4 GB | 2.0 bf16, ~8 GB | Default on an 8 GB Mac. As accurate as 2.0 on 26 public recordings, [with human transcripts](accuracy.html#in-8-bits) |
| Smallest, 0.6B 4-bit | ~0.5 GB | 0.6B bf16, ~4 GB | Clean-English sample 2.37% vs 2.33% for 8-bit 0.6B. Not scored here |
| Light, 0.6B | ~1 GB | 0.6B bf16, ~4 GB | Same sample 2.33%, against 1.94% for 1.7B. Fits an 8 GB Mac |
| Compact, 1.7B 4-bit | ~2.5 GB | 1.7B bf16, ~8 GB | Faster than 8-bit. Not the build measured on TED and AMI |
| Standard, 1.7B 8-bit | ~3.3 GB | 1.7B bf16, ~8 GB | Measured here: TED-LIUM 2.06%, AMI distant mic 19.86%. 1.7B got 18.3% of the words wrong on 17 real lectures, [measured roughly](accuracy.html#on-real-lectures) |
| Full, 1.7B | ~5 GB | 1.7B bf16, ~8 GB | Same weights as the host. TED 2.04% there, against 2.06% for 8-bit |

The memory of the Nano and 2.0 rows is the most the whole pass took on an M3 Mac, on lectures of up to 51 minutes for Nano and 87 for 2.0. The 8-bit build took 3.7 GB on a recording of two hours on an M1 Max, and 4.1 GB on one of 45 minutes on a virtual Mac with 7 GB, where nothing was moved to disk. The figures for Qwen3-ASR come from short clips, and a whole lecture takes more: the 0.6B 4-bit build took 2.8 GB.

The languages in these rows are what each model knows. Which one it is asked for is up to the class: see [Languages](#languages).

Sources for the rows that are not this pipeline's own table: FluidAudio's Parakeet Ultra and Redux notes and the 110M model card; mlx-qwen3-asr's 100-clip LibriSpeech sample (September 2026); an M5 MLX memory benchmark for the 1.7B peaks (4-bit 2.5 GB, 8-bit 3.3 GB, bf16 4.8 GB). Published GPU scores and Lectern's own measurements are on [Accuracy](accuracy.html). A published GPU score is not a Lectern Mac-pipeline run unless the source says so.

On a GPU host the accurate pass is full precision. A Nano job downloads `CohereLabs/cohere-transcribe-2.0-nano` on the host the first time. See [How transcription works](pipeline.html).

Speaker labels are chosen in **Advanced settings…**: pyannote community-1 by default, or NVIDIA Nemotron 3. That choice sits apart from the speech-model marketplace.

## Languages

Each class has a language, and it is English until you choose another one under **Settings → Dictionary**. The menu there offers only the languages that the draft model and the accurate model you chose both know. Both passes and the live draft are then told that language, on this Mac and on a GPU host. So is a cloud client. The `language` in its entry in `cloud-clients.json` counts only for classes in English.

What the models know:

- **Cohere Transcribe 2.0 and Nano**, the default pair: 14 languages: Arabic, Chinese, Dutch, English, French, German, Greek, Italian, Japanese, Korean, Polish, Portuguese, Spanish, and Vietnamese.
- **Parakeet Ultra, v3, and Redux:** 25 European languages: Bulgarian, Croatian, Czech, Danish, Dutch, English, Estonian, Finnish, French, German, Greek, Hungarian, Italian, Latvian, Lithuanian, Maltese, Polish, Portuguese, Romanian, Russian, Slovak, Slovenian, Spanish, Swedish, and Ukrainian. They are not told which one it is; they find out by themselves.
- **Qwen3-ASR:** Arabic, Chinese, Czech, Danish, Dutch, English, Finnish, French, German, Greek, Hungarian, Italian, Japanese, Korean, Polish, Portuguese, Romanian, Russian, Spanish, Swedish, and Vietnamese. The model card lists more; these are the ones Lectern offers.
- **Parakeet v2 and 110M:** English only.

**When a model does not know the language.** If the draft model does not, a recording of that class waits in the Inbox, and **Activity** says why. It is never transcribed as English. If only the accurate model does not, the draft is the finished transcript. The Dictionary page warns about both. For Russian, Swedish, and the other languages that Cohere does not know, use Parakeet Ultra for the draft and a Qwen3-ASR model for the accurate pass, or turn that pass off.

**What is left out.** These steps are made for English, so a lecture in another language does not get them:

- Keeping only the questions of students. Everything that was said stays in the transcript.
- Spoken maths as formulas. It stays in words.
- Slide markers, from a deck you attached or from the course's PDFs.
- Words from the class's word list as a hint for Parakeet. Corrections after a colon still work.
- The offer to add a word you corrected to the word list.
- The words-a-minute part of the quality rating.
- Finding the class by the meaning of what was said. The other ways to sort a lecture still work.

The short topic in the file name is written in the lecture's language by the same small model. In a small try it was good in most languages and clumsy in Arabic, Greek, and Russian. Study notes, if you turned them on, are asked for in that language too; that has not been tried.

**A recording without a class.** Lectern has to know the language before it hears the words. It takes the class that your timetable has at that time. Without one, it takes the language that all your classes share, or else English. If the words then show that the recording belongs to a class in another language, it is transcribed again in that one.

**Changing the language later.** New recordings use the new language, and a draft that still waits for the accurate pass is made again. Finished transcripts stay as they are. To do those again too, type this in the [window for scripts](settings.html#running-a-script-by-hand). The old files move to `Replaced/language/`, and a recording that is gone keeps its transcript:

```sh
./transcribe_meetings.py --in-language "Calculus" --dry-run
./transcribe_meetings.py --in-language "Calculus"
```

How well it works is on [Accuracy](accuracy.html#other-languages). No lecture in another language has been measured, only sentences read aloud.

## Lecture naming

**Lecture naming** is Qwen3-0.6B. That is a text model. Qwen3-ASR is a speech model on the accurate marketplace. On a new Mac with an accurate pass, Lectern downloads it before the accurate model. **Download** fetches the 4-bit MLX build (`mlx-community/Qwen3-0.6B-4bit`, about 335 MB) and mlx-lm if needed. The first lecture that needs a name may also download it, but only on a Mac that has the tools of the accurate pass. With **Draft only**, or when a GPU machine does the accurate pass, those don't come, and lectures get no topic until you click **Download**.

After a transcript exists, the model reads the lecture on this Mac, with thinking off, and writes a 2–6 word topic. That topic is appended only when the current name is generic. Nothing leaves the Mac. If the model is missing or fails, the lecture is transcribed all the same, without a topic.

**Naming scheme** on the same page picks Current, a strict default, or a custom name. **Settings → Recording → Naming scheme** opens the editor for the same choice. See [Transcripts](transcripts.html).

## Lectern Cloud

**Settings → Models → Lectern Cloud** makes your drafts on a rented graphics card instead of on this Mac. It is being tested by a few people and is hidden for everyone else. It needs an account number, and compute time can't be bought yet.

Type the number and click **Connect**. Lectern looks it up and saves it only if the server knows it. The card then shows the days and the hours of recordings that are left. If the account has time and no cloud client makes your drafts, Lectern Cloud makes them from then on. The switch **Make drafts with Lectern Cloud** turns that off and on.

- **Save the number somewhere.** It is the whole account: there is no name, email address or password, and a lost number can't be recovered. **Copy number** copies it.
- **When the time runs out**, new recordings wait in the Inbox until the account has time again or you turn off the switch.
- It makes only the draft. Its model is Cohere Transcribe 2.0, which is also the default for the accurate pass.
- It knows 14 languages: Arabic, Chinese, Dutch, English, French, German, Greek, Italian, Japanese, Korean, Polish, Portuguese, Spanish, and Vietnamese. A recording of a class in another language waits in the Inbox.
- What is sent, and how long it is kept, is on [Privacy](privacy.html#lectern-cloud).

## Cloud clients

**Settings → Models → Cloud clients** can add a transcription API: OpenAI, Groq, Deepgram, AssemblyAI, or a custom OpenAI-compatible `/audio/transcriptions` server.

Setup is two steps. First pick the provider. Lectern fills in that service's usual address and model, and says that audio for an assigned pass will leave this Mac. Then a known provider asks only for the API key. Custom asks for a name, the base URL, the model, and the key. Lectern checks the key without sending a lecture. A working key marks the client **Ready**. A refused key is not saved, and the dialog says the server refused it.

The list is `~/Library/Application Support/Lectern/cloud-clients.json`. The keys sit beside it in `cloud-keys.json` (mode 0600).

The draft and the accurate pass each stay **On this Mac** until you assign a client. An assigned draft sends the recording to that client, a long one in pieces of up to ten minutes, and still labels speakers here. It goes there after **Stop**: the words that appear while you record come from the draft model on this Mac. An assigned accurate pass sends the recording in pieces of up to 30 seconds whenever a draft is waiting, the same way a GPU host does. [How transcription works](pipeline.html) says what happens when the service is busy or refuses. Picking a local model for that pass puts it back on this Mac.

Words from the class's word list go along with each request, so that the service can spell them.

For OpenAI, Lectern uses `gpt-transcribe`. That model doesn't say when each word was spoken. So for a draft, Lectern takes the times from this Mac's own draft: the one made while you record or, when there is none, one it makes then. The text is OpenAI's. Where OpenAI leaves out a long stretch that this Mac heard, Lectern sends that piece once more, in two halves. What is still missing then stays as this Mac heard it.

Lectern used `whisper-1` for OpenAI before. OpenAI shuts it down on February 26, 2027, so a client saved with it is moved to `gpt-transcribe` when the new version of Lectern starts. Clients on other servers keep their model, also when it is called `whisper-1`.

The audio leaves the Mac for the assigned pass. Check your school's rules before turning a client on. See [Privacy](privacy.html).

## Downloading and removing models

Lectern downloads the models the current choice needs in the background, after the first launch's two questions and after a later change on this page. With a cloud client on the accurate pass it keeps the accurate model here too, so this Mac can take that pass over. You can record meanwhile. Without its draft model a recording waits in the Inbox, and without the accurate model the draft stays until that model is here. A download that stops goes on where it stopped. No Hugging Face token is needed.

The models take storage. The download is about 5.4 GB on a 16 GB Mac and about 3.7 GB on an 8 GB Mac, and the Python tools in it take at least half a GB more once they are unpacked. Your recordings come on top, about 43 MB an hour, kept in `Meetings/Processed/` until you delete them. To free storage, remove model downloads the current choice does not need, or recordings you no longer want to play. Keep the recording of a lecture that is still a draft: the accurate pass needs it.

**The same models on every Mac.** Each version of Lectern names the exact version of every model it downloads, so two Macs with the same Lectern get the same files. A newer version of a model comes only with an update of Lectern. A model that is already here is never downloaded again for that: whichever version it is, it stays in use, also without the internet. To get the version your Lectern names, choose another model, remove this one, and choose it again. If Hugging Face no longer has that version, Lectern says so, and the recording waits in the Inbox, or its draft stays, until an update. A model you name yourself with `ACCURATE_MODEL` or `NAMER_MODEL` comes in its newest version, unless it is one of Lectern's own.

Download sizes differ from the memory figures in the accurate-pass table. Cohere Transcribe 2.0 downloads 4.3 GB. Nano downloads 0.5 GB for the draft and another 0.9 GB for the accurate pass.

**On this Mac** lists what is already downloaded: the draft, the accurate pass, speaker labels, lecture naming, and leftovers from older models. Each row shows the size and whether the current choice still needs it. The naming model says **Not complete** when its download was cut off. **Download** under **Lecture naming** then fetches it again. **Remove** deletes one unused download. **Remove unused** deletes every download the current choice does not need. Models in use stay, except lecture naming, which can be removed. A removed model downloads again the next time it is needed.

Draft and speaker-label files live in `~/Library/Application Support/FluidAudio/Models/`. Accurate-pass and lecture-naming weights live in the Hugging Face cache (`~/.cache/huggingface/hub/`).
