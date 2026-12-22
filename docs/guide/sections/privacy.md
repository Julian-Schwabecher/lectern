# Privacy

See what stays on the Mac, and which optional extras send data elsewhere.

By default, audio and transcripts never leave your Mac. Recording, transcription, speaker labels, lecture naming, and sorting all run on it. Lectern's folder lives in your own iCloud Drive, or in another folder you chose in Set up…. Lectern has no server of its own for those files. There is no subscription and no Lectern account.

## Default: everything stays on this Mac

With the defaults, a lecture stays on this Mac from the microphone to the transcript:

- Recording writes the audio into Lectern's folder on this Mac.
- The live draft, the fast draft, and the overnight accurate pass all run here. See [How transcription works](pipeline.html).
- Speaker labels run here, including when a cloud client writes the words.
- Lecture naming uses Qwen3-0.6B on this Mac. Nothing leaves the Mac for that topic line.
- Sorting uses the timetable and the class word lists. Unsure files stay unsorted.
- Canvas documents, once downloaded, stay in `Meetings/Canvas/` on this Mac.
- A PDF or PowerPoint deck you attach to a recording stays on this Mac. Lectern uses it as extra context for that lecture.

**Settings → Models** downloads the weights the current choice needs. That download is the model files, and it needs no Hugging Face token. A released Lectern also checks `https://julian-schwabecher.github.io/lectern/appcast.xml` about once an hour for a newer GitHub release. Those checks fetch an update feed. They do not send recordings.

Lectern reads the calendars already in the macOS Calendar app, after it asks for access once. If `~/.config/google-calendar-mcp/` holds a Google Calendar MCP sign-in, Lectern reads your primary Google Calendar through Google's API instead. That is a calendar read, used for names and reminders.

## Optional features that send data

Each of these is off until you turn it on.

| Choice in the app | What leaves the Mac |
|---|---|
| More settings… → An always-on machine → Another machine | Audio goes over SSH to your own GPU machine for the accurate pass |
| Settings → Models → Cloud clients | Audio for the assigned pass goes to that transcription API. Speaker labels still run on this Mac |
| More settings… → Claude → Sort recordings with Claude Haiku | About 1,000 words of an unsorted transcript go to Claude Haiku, through the Claude Code CLI, and only when the folder and file name do not already name a class |
| More settings… → Claude → Write study notes | The transcript's text goes to Claude to write study notes. The audio stays here |
| Settings → Integrations → Canvas | The access token goes to your school's Canvas. Lectern reads your classes and their documents, then keeps the files and word lists on this Mac |

A GPU machine is a computer you name. The audio travels over SSH. A VPN such as Tailscale keeps it off the open internet. See [How transcription works](pipeline.html).

A cloud client is a transcription API: OpenAI, Groq, Deepgram, AssemblyAI, or a custom OpenAI-compatible server. The draft and the accurate pass each stay **On this Mac** until you assign a client. The draft of a long recording is sent in ten-minute pieces, the accurate pass in pieces of up to 30 seconds. What the client has read of a lecture is kept on this Mac, in `~/Library/Caches/meeting-transcriber-cloud/`, until that lecture is done. See [Models](models.html).

Haiku sorting runs on the claude.ai login that Claude Code uses. Any `ANTHROPIC_API_KEY` in the environment is removed for the call, so it cannot bill per token. If Claude cannot be reached, the rules decide instead, and nothing leaves the Mac.

Study notes send only the transcript's text. A 50-minute lecture takes about 25 seconds. Unticking **Write study notes** turns them off. Commands you run in Terminal follow the same two boxes ([Settings](settings.html)).

Canvas keeps the access token in `~/Library/Application Support/Lectern/canvas-token.json`, readable only by you, and only after Canvas accepts it. Disconnect forgets the token. Word lists already written stay.

## Recording permission

> **Record responsibly.** Many schools require the instructor's permission to record a class, and some courses forbid uploading course material to AI services. Check your school's and your instructors' rules before recording, and before turning on Claude sorting or study notes, or before assigning a cloud client.

Lectern never starts a recording on its own. The record reminder is a quiet banner that asks; **Record** starts only if you choose it. The first microphone recording asks for microphone permission. **Record system audio** asks for Screen & System Audio Recording. Lectern saves only that app's audio.

Check the same rules before you drop a lecture into a cloud client, or before you turn on Haiku sorting or study notes. Those extras send class audio or class text off the Mac.
