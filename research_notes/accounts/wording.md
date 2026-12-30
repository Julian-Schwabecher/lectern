# Sentences that accounts would make untrue

Only needed if accounts are built (see [decision.md](decision.md)). Nothing here is published. It goes out in the same release as the feature, not before. Line numbers are those of commit 42c5538.

| Where | Now | Then |
|---|---|---|
| `README.md:38` | It is free and open source, with no account, no subscription and no limit on minutes. | It is free and open source, with no subscription and no limit on minutes. You don't need an account. |
| `README.md:116` | By default, Lectern itself goes online only to download models and tools and to check for updates. | Stays true. Add: An account is optional. Without one, Lectern contacts no server of ours. |
| `README.md`, table under Privacy | (no row) | **Lectern account** · Your email address, and your transcripts, titles, classes, marks, word lists and chosen settings, encrypted on your Mac so that we can't read them. Never the audio · Settings → Account |
| `docs/index.html:1174` | Lectern has no server and no accounts. | You don't need an account. If you make one, your lectures are encrypted on your Mac before they reach our server, and we can't read them. |
| `docs/index.html:1179–1210`, the privacy switches | (no switch) | **Sync with a Lectern account** · Transcripts, titles, classes and marks go to our server, encrypted so that only you can read them. The audio stays on your Mac. |
| `docs/index.html:1314` | The optional extras use accounts of your own: … | Stays true for Claude and transcription services. Add what an account costs, once that is decided. |
| `docs/guide/sections/privacy.md:5` | Lectern has no server of its own for those files. There is no subscription and no Lectern account. | Without a Lectern account, none of those files goes to a server of ours. The account is optional, and there is no subscription. |
| `docs/guide/sections/privacy.md`, table of features that send data | (no row) | The README's row, and a section of its own: what is stored, what the server can see, the recovery key, export, deletion, backups for about a week, who runs it and how to reach them. |
| `app/Info.plist:28` and `:30`, the calendar question | Nothing is changed or sent anywhere. | Lectern doesn't change your calendar. (The class, room and time of a calendar event end up in the transcript, and that would sync.) |

`docs/GUIDE.md`, `docs/guide/*.html` and `docs/guide/search.js` repeat the guide's sentences and change with it.

**Still true, checked:** "everything runs on this Mac" (the transcription does), "nothing leaves the Mac" about naming (`models.md`, `window.swift`), sorting (`classes.md`, `settings.md`) and Claude (`more_settings.swift`): each is about that one step.

**To add with the feature:** a privacy policy and terms of use on the website, linked from the sign-up window.
