# Should Lectern have accounts?

Decision for issue #27. Prices and rules were read on 2026-12-30.

**Decided on 2026-12-30:** accounts will be built, although this page recommends to wait. The server is Supabase, self-hosted on a machine of the maintainer's own, so the hosting prices below are for comparison. It is not open to the public yet. The rest is as described here, and [protocol.md](protocol.md) says how the app and the server talk.

## Recommendation

**Not now.** Build #26 first: lectures between two Macs through the person's own iCloud. Look at accounts again when Lectern runs on something that isn't a Mac, or when people ask for something iCloud can't do.

- Lectern runs only on Macs. #26 would bring lectures and settings to a second Mac without a server, a password or a bill.
- A folder in Dropbox, Google Drive or Syncthing already works for people who don't use iCloud.
- Sharing with classmates is possible without accounts too: iCloud lets one person share with up to 100 others who have an Apple Account [1].
- The hosting is cheap. The cost is being responsible for strangers' data for as long as the service exists.

If accounts are wanted anyway, the rest of this page is the version to build.

## What an account does that iCloud can't

| | iCloud (#26) | Account |
|---|---|---|
| Two Macs with the same Apple Account | yes | yes |
| Two Macs with different Apple Accounts, or iCloud turned off | no | yes |
| A school's managed Apple Account | depends on the school; not tested | yes |
| Windows, Android, web | only through a web page and an Apple Account | possible, once Lectern exists there |
| Who stores it, and who pays | Apple, from the person's own iCloud space [2] | us |

**In the first version:** create an account, sign in and out, get back in, export, delete everything. It syncs transcripts, titles, classes, marks, word lists and a few chosen settings between two Macs.

**Left out:** audio, slide files, Canvas files, course folder paths, model choices, sharing, a web page. API keys and the sign-ins for Canvas, Google and cloud clients are never synced.

## Sign-in

**A six-digit code by email, no password.** There is no password to steal, reuse or reset, and getting back in is the same step as signing in.

- **Sign in with Apple** isn't available to Mac apps distributed outside the App Store [3].
- **Passkeys** need a domain and a signed app [4]. They can be added later.
- The app has to be signed with a Developer ID first. With today's ad-hoc signature macOS can't recognise an update as the same app [5], so it would probably ask for permission to the stored key after each update. #26 needs the signature too.

## What the server can read

**Encrypt everything on the Mac, with a key the server never gets.** It uses Apple's CryptoKit, so the app needs no new dependency.

| The server sees | It can't read |
|---|---|
| Email address, IP address, when a Mac syncs, how many records there are, their size and when they change | Transcripts, titles, class names, marks, word lists, settings |

- The key is made at sign-up and kept in the Mac's Keychain. The person also gets it as a **recovery key** to save.
- A second Mac needs the email code and the recovery key. Any Mac that is signed in can show the key again.
- **Email lost:** the account can't be opened on a new Mac. The lectures stay on the Macs that have them.
- **Recovery key lost, one Mac still signed in:** nothing is lost.
- **Recovery key and every Mac lost:** the copy on the server can't be read by anyone, us included. The person can only delete it and start again. Sign-up has to say this plainly.
- Each lecture gets its own key, locked with the person's key. Sharing can then hand over one lecture without the rest.

## Run, fork or write

| Option | For | Against |
|---|---|---|
| **Supabase**, hosted (recommended) | Has email codes, separation between people in the database, daily backups, EU and Canadian regions and a data processing agreement. We write tables, rules and a delete function | $25 a month from the first real user, because free projects pause after a quiet week. Running it locally without Docker is still an alpha |
| **Etebase**, run as is | Made for encrypted sync, maintained, runs on Python and SQLite | We run the server. No Swift client, no recovery key. Its hosted service takes no new developers. The client library would be a new dependency with unclear licensing |
| **PocketBase**, run as is | One small program, easy to test | We run, patch and back it up. Its makers don't yet recommend it for critical use |
| **Cloudflare**, own server code | Cheapest | We would write the sign-in ourselves, where a mistake exposes everyone |
| **Fork Ente, Joplin or Standard Notes** | Mature apps | Built around photos or notes, no Swift client that fits. Joplin Server's licence is for personal use only; Ente's is AGPL |
| **SimplySync** | Encrypted sync with Swift source, MIT | First release this month, one author, syncs database rows instead of documents |

No existing service does the whole job. The encryption and the merging on the Mac are ours to write in every case. Supabase leaves the least security code to us.

## Cost per month

Assumes 200 lectures a year per person at 0.2 MB each, compressed and encrypted, after one year. A made-up 50-minute lecture came to 0.10 MB and a 110-minute one to 0.23 MB.

| People | Stored | Supabase | Email (Resend) | Total | For comparison: Cloudflare |
|---|---|---|---|---|---|
| 100 | 4 GB | $25 | $0 | **$25** | $0–5 |
| 1,000 | 40 GB | $29 | $0 | **$29** | about $6 |
| 10,000 | 400 GB | $74, plus a larger machine if it needs one | up to $20 | **$75–95 or more** | about $12, plus email |

A domain comes on top. Supabase is $25 with 8 GB of database, then $0.125 per GB [6]. The lectures go in the database and not in its file storage, because its backups leave the files out [7]. Resend is free up to 3,000 emails a month and 100 a day, then $20 [8]. The amounts grow each year, because lectures stay.

## Nothing is lost

- Each change says which version it is based on. The server refuses it if there is a newer one, so no Mac overwrites what it hasn't seen.
- **Edits on both Macs:** title, class and marks are merged one by one. If both changed the same one, or the text, both versions are kept. The accurate transcript replaces a draft.
- **Offline or cut off halfway:** each lecture is saved whole or not at all, and the next sync goes on from there.
- **Deleting:** a missing file never counts as deleted, because an unplugged disk looks the same. Deleting everywhere is a command of its own. On the other Mac the lecture goes to the Trash, and an edit wins over a deletion.
- **Another account:** nothing from this Mac is uploaded to it until the person agrees.
- **Signing out or deleting the account:** the lectures stay on the Mac.
- **A folder that two Macs already share:** a lecture's `id` tells that it is the same one, so it isn't added twice.

## Export and deletion

**Export** writes a folder with everything the server has, decrypted on the Mac, in Lectern's usual files. **Delete account** removes the account and all its records at once. They leave the server's backups after about a week.

## What the person running this takes on

This is not legal advice.

- **Privacy law.** GDPR reaches free services offered to people in the EU [9]. It requires a privacy policy, records, a contract with the host, answers to requests within a month and, for someone outside the EU, probably a representative there. Encrypted data should be treated as personal data, and email addresses certainly are.
- **Breaches.** Report to the authority within 72 hours unless a risk is unlikely [10]. Encrypted lectures lower the harm. A leaked list of email addresses still counts.
- **Other people's words.** Transcripts hold what lecturers and students said. The terms must require permission to record. EU rules for hosting services may require a contact and a way to report illegal content.
- **Abuse.** Limits on sign-ups, emails and storage per person. We can't look inside what is stored.
- **Downtime.** Lectern works on without the server. Someone still has to notice, fix it and answer email, also during exams.
- **Ending it.** Warn people, give them time to export, then delete everything.

**Ask a lawyer before going online:** personal liability or a legal entity, the EU and UK representatives, which hosting rules apply, and California's age-signal law of 2027.

## Sources

1. [CKShare](https://developer.apple.com/documentation/cloudkit/ckshare)
2. [Private CloudKit database](https://developer.apple.com/documentation/cloudkit/ckcontainer/privateclouddatabase)
3. [Capabilities on macOS](https://developer.apple.com/help/account/reference/supported-capabilities-macos)
4. [Passkeys](https://developer.apple.com/documentation/authenticationservices/connecting-to-a-service-with-passkeys)
5. [Code signing requirements, TN3127](https://developer.apple.com/documentation/technotes/tn3127-inside-code-signing-requirements)
6. [Supabase pricing](https://supabase.com/pricing), [pausing](https://supabase.com/docs/guides/platform/free-project-pausing), [regions](https://supabase.com/docs/guides/platform/regions), [local runtimes](https://supabase.com/docs/guides/local-development/docker-and-native-runtimes), [data processing agreement](https://supabase.com/legal/dpa)
7. [Supabase backups](https://supabase.com/docs/guides/platform/backups)
8. [Resend pricing](https://resend.com/pricing)
9. [GDPR Art. 3](https://gdpr-info.eu/art-3-gdpr/), [Art. 12](https://gdpr-info.eu/art-12-gdpr/), [Art. 27](https://gdpr-info.eu/art-27-gdpr/), [Art. 28](https://gdpr-info.eu/art-28-gdpr/), [Art. 30](https://gdpr-info.eu/art-30-gdpr/)
10. [GDPR Art. 33](https://gdpr-info.eu/art-33-gdpr/), [Art. 34](https://gdpr-info.eu/art-34-gdpr/)

Compared services: [Etebase server](https://github.com/etesync/server), [Etebase sign-up](https://devs.etebase.com/accounts/signup/), [PocketBase](https://pocketbase.io/docs/), [Cloudflare Workers](https://developers.cloudflare.com/workers/platform/pricing/), [R2](https://developers.cloudflare.com/r2/pricing/), [Ente](https://github.com/ente/ente), [Joplin Server licence](https://github.com/laurent22/joplin/blob/dev/packages/server/LICENSE.md), [Standard Notes](https://github.com/standardnotes/server), [SimplySync](https://github.com/simplysync/simplysync), [EU Digital Services Act](https://eur-lex.europa.eu/eli/reg/2022/2065/oj).
