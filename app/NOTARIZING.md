# Notarizing Lectern

How to get from an Apple Developer membership to a release that opens on any Mac without **Privacy & Security**.
Do the steps in order. Steps 1 to 4 are done once, step 5 before the first release, and 6 to 8 are the release itself.
Checked against Apple's pages on 30 December 2026.

Without `LECTERN_SIGN_IDENTITY`, `app/build.sh` signs ad hoc, and needs none of this.

## 1. Join the Apple Developer Program

[Enroll as an individual](https://developer.apple.com/programs/enroll/), on the web or in the Apple Developer app.

- You need an Apple Account with two-factor authentication, in your legal name, and have to be of legal age. Apple
  [may ask for photo ID](https://developer.apple.com/help/account/membership/identity-verification/). On the web, pay with
  [your own credit card](https://developer.apple.com/help/account/membership/program-enrollment/), or it takes longer.
- It costs 99 USD a year, plus tax where it applies. Bought in the app, it renews until you cancel. Bought on the web, it renews
  by itself only if you turn on **Auto-renew**; otherwise you can
  [renew](https://developer.apple.com/help/account/membership/renewal/) from 30 days before it ends.
- **Your legal name becomes public.** It is in the certificate's name, next to the Team ID, and anyone who has the app can read it
  with `codesign -dvv /Applications/Lectern.app`. An individual membership can't show another name.

## 2. Make the certificate

You need a **Developer ID Application** certificate, not Developer ID Installer, Apple Distribution or Apple Development. Only the
Account Holder can make one, which for an individual is you. A team can have
[up to five](https://developer.apple.com/help/account/certificates/create-developer-id-certificates/).

With Keychain Access and the website:

1. In Keychain Access, choose **Certificate Assistant → Request a Certificate from a Certificate Authority**. Enter your email address
   and a name for the key, leave the CA address empty, and [save the request to disk](https://developer.apple.com/help/account/certificates/create-a-certificate-signing-request/).
   This puts the private key in your login keychain. It never goes to Apple.
2. In [Certificates, Identifiers & Profiles](https://developer.apple.com/account/resources/certificates/list), click **+**, choose
   **Developer ID Application** and upload the request. If it asks for an intermediary, choose **G2 Sub-CA**: the older one
   [ends on 1 February 2027](https://developer.apple.com/news/?id=w4atic4c).
3. Download the certificate and double-click it.

Xcode has a way too, **Settings → Accounts → Manage Certificates → + → Developer ID Application**. On 30 December 2026 it refused with
"This operation can only be performed by the Account Holder", although the account was an individual one, and the website worked.

Check that it is there, together with its key:

```sh
security find-identity -v -p codesigning
```

**Back it up now.** In Keychain Access, under **My Certificates**, Control-click the certificate and export it as a `.p12` with a strong
password. Keep both in a password manager, delete the exported file, and never put it in this folder. Whoever has the file and its
password can sign software in your name. Without the key, the certificate is useless and you have to make another.

## 3. Let notarytool sign in

Make an [app-specific password](https://support.apple.com/en-us/102654) at [account.apple.com](https://account.apple.com), under
**Sign-In and Security**. Then run this and answer its questions:

```sh
xcrun notarytool store-credentials lectern-notary
```

It asks for an App Store Connect key first: leave that empty to go on to the Apple Account, the app-specific password and the
[Team ID](https://developer.apple.com/account#MembershipDetailsCard). It checks them with Apple and keeps them in your keychain. Don't
add `--password`, because then the password is in your shell history.

- When you change your Apple Account password, Apple revokes every app-specific password. Make a new one and run this again.
- An [App Store Connect API key](https://developer.apple.com/help/app-store-connect/get-started/app-store-connect-api/) works too, and does
  not depend on that password. But you have to request access first, and it comes as a `.p8` file to look after. For one person on one
  Mac, the app-specific password is less to do.

## 4. Tell the scripts

In the Terminal window you release from:

```sh
export LECTERN_SIGN_IDENTITY="<the 40 characters before the certificate's name in find-identity>"
export LECTERN_NOTARY_PROFILE="lectern-notary"
```

The 40 characters name exactly one certificate. The certificate's name works as well, until you have two with the same name, as you do
after a renewal. Neither value is a secret, but the name is yours, so keep both out of this repository.

Release from the same macOS account as before. The app's bundle ID contains its name, and with another ID macOS and Sparkle take
Lectern for a different app.

## 5. Try it without releasing

```sh
app/build.sh --build-only
app/check-signature.sh app/build/Lectern.app
app/notarize.sh app/build/Lectern.app
```

The first time, macOS asks if `codesign` may use the key, and wants the password of your Mac. **Always Allow** asks once; with **Allow** it
asks again for every program in the app.

`app/notarize.sh` uploads the app to Apple, which scans it but publishes nothing. Most software takes
[less than 15 minutes](https://developer.apple.com/documentation/security/customizing-the-notarization-workflow). Then:

```sh
xcrun stapler validate app/build/Lectern.app
spctl --assess --type execute -vv app/build/Lectern.app     # has to say: source=Notarized Developer ID
```

If Apple refuses it, `app/notarize.sh` prints Apple's log, which names each file and what is wrong with it. A success can
have warnings too: `xcrun notarytool log <submission id> --keychain-profile "$LECTERN_NOTARY_PROFILE"` shows them. Apple's list of [common problems](https://developer.apple.com/documentation/security/resolving-common-notarization-issues)
explains the messages.

Then use this build for a real recording, a draft and an overnight pass. The hardened runtime can stop something that worked before, and
notarization doesn't check that.

## 6. Make the release

Follow the steps at the top of `app/release.sh`, in the same Terminal window, with one change: add `--draft` to `gh release create`. Only
people who can write to the repository see a draft, so you can test the real download before anyone gets it.

The script makes both versions, the one for Apple Silicon and the one for Intel Macs, so Apple gets four uploads: two apps and two disk
images. `--continue` skips what is finished. Each version has its own feed, `docs/appcast.xml` and `docs/appcast-intel.xml`, and both are
written at the very end. To check the Intel app by hand as in step 5, build it with `LECTERN_ARCH=x86_64 app/build.sh --build-only` and use
`app/build/intel/Lectern.app`. In step 7, an Intel Mac needs `Lectern-Intel.dmg` and `appcast-intel.xml`.

The first notarized version changes the signature, and macOS remembers most permissions by that. Its notes have to say:

- macOS asks for the microphone once more. Before your next class, press Record, click Allow, then stop the recording.
- If you record system audio, turn Lectern on again in System Settings → Privacy & Security → Screen & System Audio Recording, then quit
  and reopen Lectern. If it looks on already, turn it off and on.
- Click Allow if macOS asks about your calendar or the folder of your recordings.
- Later updates should not ask again.
- Lectern installs an update when you choose Quit. Closing the window is not enough.

From then on, keep the Sparkle key and the certificate's team as they are. If one ever has to change, change only that one in a release:
Sparkle [takes an update](https://sparkle-project.org/documentation/#rotating-signing-keys) that one of the two vouches for.

## 7. Test it

**A fresh install, before you publish.** Use a Mac, or a virtual one, that has never had Lectern: a Mac remembers the apps it has been told to allow.

1. Sign in to GitHub in Safari there, open the draft and click `Lectern.dmg`. Use a browser: a file from `curl`, `scp` or a
   shared folder may not be marked as downloaded, and then macOS checks nothing. This has to print a line:
   `xattr -p com.apple.quarantine ~/Downloads/Lectern.dmg`
2. Drag Lectern into Applications and open it. macOS has to say that it was downloaded from the Internet, with an **Open** button, and
   must not send you to **Privacy & Security**.
3. Record something, and wait for the transcript.

**The update from 0.0.21, before anyone is offered it.** Publish the files, but not as the latest release: the website's download and the
feed still have the old version then. `gh release edit "v$VERSION" --draft=false --latest=false`

On a Mac with 0.0.21, installed and used:

1. Let that one Lectern read the feed from the branch you pushed, with the branch's name in place of `<branch>`:

   ```sh
   ID="$(plutil -extract CFBundleIdentifier raw /Applications/Lectern.app/Contents/Info.plist)"
   defaults write "$ID" SUFeedURL "https://raw.githubusercontent.com/Julian-Schwabecher/lectern/<branch>/docs/appcast.xml"
   ```

   Choose **Lectern → Check for Updates…** and install it. Lectern has to come back by itself, without a message that blocks it.
   Quit it, wait a quarter of an hour so that the background jobs run from the new app, and open it again: it has to open.
   Then give it the public feed again: `defaults delete "$ID" SUFeedURL`
2. Record from the microphone, and system audio if you use it. The permissions have to come back as the release notes
   say.
3. Look at **Today** after the draft and after the night: the background jobs have to run too.

If both tests are good, `gh release edit "v$VERSION" --latest`, and push the commit to main. That puts the new version in the feed.

If one fails, don't push to main: no other Lectern gets the update. Delete that release, repair it and release a higher version.

## 8. Change the text, and close the issue

The README, the website and the guide still explain how to get past the block. The new text is ready in `tools/notarized-docs.patch`.
Apply it once the notarized release is out and tested, not before: these pages are public and have to be true.

```sh
git apply --check tools/notarized-docs.patch && git apply tools/notarized-docs.patch
python3 tools/build_docs.py && python3 tools/check_docs.py
git rm tools/notarized-docs.patch
```

The patch has only the texts that are written by hand. `tools/build_docs.py` makes the pages and the search index from them, so commit
those too.

- If a version after 0.0.21 went out without notarization, change "0.0.21 and earlier" in `docs/guide/sections/install.md` and
  `docs/GUIDE.md`.
- If the patch no longer applies, one of those texts has changed. `git apply --3way tools/notarized-docs.patch` applies the rest and marks the
  conflicts. Take the patch's side where the text is about the block, and keep the newer text everywhere else.
- Either way, nothing may be left that tells people to get past a block:
  `grep -rniE "open anyway|not notarized|ad-hoc signed|macOS (will )?blocks? it" README.md docs --include='*.md' --include='*.html' --exclude-dir=releases`.
  What stays is that 0.0.21 and earlier were not notarized, and one **Open Anyway** in the install guide, which says that it should
  not be needed.

Push it, look at the website, and close the issue: `gh issue close 17`.

## Every year

- **The certificate.** Those from G2 are [valid for one year](https://developer.apple.com/help/account/certificates/replace-developer-id-certificates),
  says Apple; the first one was for 13 months. Keychain Access shows the date.
  Make the next one before it ends, as in step 2, and change `LECTERN_SIGN_IDENTITY`. Don't revoke the old one.
- **The membership.** Renew it, and accept Apple's new agreements when it asks: notarization can stop until you do.

What happens to copies that are already out:

| | Lectern that is installed or downloaded | New versions |
|---|---|---|
| The certificate expires | [Still installs and opens](https://developer.apple.com/help/account/certificates/create-developer-id-certificates/), because it was valid when Lectern was signed | Need a new certificate |
| The membership expires | [Still installs and opens](https://developer.apple.com/help/account/certificates/create-developer-id-certificates/) | Not possible until you renew |
| The certificate is revoked | [No longer installs or opens](https://developer.apple.com/help/account/certificates/create-developer-id-certificates/) | Need a new certificate |

So revoke only if someone else has the key. Apple does that on request: product-security@apple.com.
