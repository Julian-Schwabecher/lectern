# Notarizing Lectern

How to get from an Apple Developer membership to a release that opens on any Mac without **Privacy & Security**.
Do the steps in order. Steps 1 to 4 are done once, step 5 before the first release, and 6 to 8 are the release itself.
[The link to your iPhone and iPad](#the-link-to-your-iphone-and-ipad) needs a few steps more, once, before the first release that has it.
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

A third one, `LECTERN_PROVISIONING_PROFILE`, is for [the link to your iPhone and iPad](#the-link-to-your-iphone-and-ipad). Without it, everything
else works.

The app's bundle ID is `com.julian.lectern`, in `app/Info.plist`. Don't change it again: macOS keeps the settings and permissions by it, and
Apple's profiles name it. Up to 0.0.21 it was `com.julian.meeting-recorder`; `app/bundle_id.swift` takes over those settings.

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

If both tests are good, `gh release edit "v$VERSION" --latest`, and push the commit to `main` and to `website` (`git push origin HEAD:main HEAD:website`). The push to `website` puts the new version in the feed.

If one fails, don't push to `website` or `main`: no other Lectern gets the update. Delete that release, repair it and release a higher version.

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

## The link to your iPhone and iPad

Lectern can take recordings from your iPhone and iPad through iCloud, but only in a build that Apple lets use your iCloud container. A
certificate is not enough for that: the app needs a **provisioning profile** too, and without one macOS
[ends it at launch](https://developer.apple.com/documentation/technotes/tn3125-inside-code-signing-provisioning-profiles#Entitlements-on-macOS)
if it asks for iCloud. So without a profile the scripts leave iCloud out: that build works as before and says in Settings that it has no link.

Do this once, after step 5 and before the first release that has the link. Building, signing and opening Lectern create no App ID,
container or profile. You do, here.

| | | Can it be undone? |
|---|---|---|
| A | Register the App ID | Yes |
| B | **Create the container** | **No, never** |
| C | Assign the container to the App ID | Yes |
| D | Put the schema into Development | Yes, until E |
| | Try it in Development | Yes |
| E | **Deploy the schema to Production** | **No**, you can only add to it |
| F | Make the Developer ID profile | Yes, until a release has it |

### A. Register the App ID

It can be [deleted again](https://developer.apple.com/help/account/identifiers/delete-an-app-id/). It has to be the bundle ID of the
Lectern you release, exactly. After a build:

```sh
plutil -extract CFBundleIdentifier raw app/build/Lectern.app/Contents/Info.plist
```

It is `com.julian.lectern`, in `app/Info.plist`.

1. In [Identifiers](https://developer.apple.com/account/resources/identifiers/list), click **+** and choose
   [**App IDs**, then **App**](https://developer.apple.com/help/account/identifiers/register-an-app-id/).
2. Choose **Explicit** and enter the bundle ID.
3. Under **Capabilities**, turn on **iCloud**, with CloudKit. Nothing else: Lectern uses no push notifications.

If the site doesn't accept the ID, stop here, before step B. With another bundle ID, macOS and Sparkle take Lectern for a different app.

### B. Create the container

**A container can [never be deleted or renamed](https://developer.apple.com/documentation/cloudkit/enabling-cloudkit-in-your-app#Create-your-container).**
Its name is in one place, `app/Info.plist`. Look at it now and be sure that you want to keep it:

```sh
plutil -extract LecternCloudContainer raw app/Info.plist
```

The container may be in the list already, if it was made for your iPhone or iPad first. Then go on with C. Otherwise, in
[Identifiers](https://developer.apple.com/account/resources/identifiers/list/cloudContainer), click **+**, choose
[**iCloud Containers**](https://developer.apple.com/help/account/identifiers/create-an-icloud-container/), and copy the name from the
Terminal. A typing mistake stays there for good. If the name is taken, change it in `app/Info.plist`, and
wherever else it is set, before you register another.

### C. Assign it to the App ID

Open the App ID, click **Edit** (or **Configure**) next to **iCloud**, choose this container and save. Whatever sends the recordings needs the same
container. [Profiles made before a change like this become invalid](https://developer.apple.com/help/account/identifiers/enable-app-capabilities/),
so make them afterwards.

### D. Put the schema into Development

A container has two separate environments. In **Development** the record types can still be changed. **Production** is what a released app uses, and
[it makes no record types by itself](https://developer.apple.com/documentation/cloudkit/ckcontainer#Testing-Your-Code-Using-the-Development-Container).
A Developer ID build only uses Production, so it can't create them. They are in `app/cloudkit-schema.ckdb`, and
[`cktool`](https://developer.apple.com/icloud/ck-tool/), which comes with the full Xcode, brings them to Development:

```sh
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
CONTAINER="$(plutil -extract LecternCloudContainer raw app/Info.plist)"
xcrun cktool save-token --type management      # opens the CloudKit Console, where you make the token
xcrun cktool import-schema --validate --team-id "<your Team ID>" --container-id "$CONTAINER" --environment development --file app/cloudkit-schema.ckdb
```

Or make the four types by hand in the [CloudKit Console](https://icloud.developer.apple.com), with
[exactly these names and types](https://developer.apple.com/documentation/cloudkit/inspecting-and-editing-an-icloud-container-s-schema).
Those that say `ENCRYPTED` have to be the encrypted types, like **Encrypted String**: Apple
[can't convert a field](https://developer.apple.com/documentation/cloudkit/encrypting-user-data) later, and the app that sends the recordings has to
write the same ones encrypted.
Until step E, **Reset Environment** in the Console takes it all back, along with every record in Development.

### Try it in Development

You can skip this: E and F are enough for a build that works. But a mistake in the schema can only be put right before E, so do the first real
test here. It needs a build signed for development, because a Developer ID profile is only for Production.

1. Make an **Apple Development** certificate (Xcode: **Settings → Accounts → Manage Certificates → +**), and
   [register this Mac](https://developer.apple.com/help/account/devices/register-a-single-device/) with its **Provisioning UDID** from System Information.
2. In [Profiles](https://developer.apple.com/account/resources/profiles/list), click **+** and make a
   [**macOS App Development**](https://developer.apple.com/help/account/provisioning-profiles/create-a-development-provisioning-profile/) profile
   for the App ID, with that certificate and this Mac. On a Mac that is not in the profile, the app doesn't open.
3. Build with it, in a Terminal window of its own, so that these settings don't reach a release:

   ```sh
   export LECTERN_SIGN_IDENTITY="<the 40 characters of the Apple Development certificate>"
   export LECTERN_PROVISIONING_PROFILE="$HOME/Downloads/<the development profile>.provisionprofile"
   export LECTERN_CLOUD_ENVIRONMENT=Development
   app/build.sh --build-only
   ```

4. Quit the Lectern you use and open `app/build/Lectern.app`. It is the same app to macOS: it has the same settings and the same recordings,
   and macOS may ask for the microphone again. Turn on the link and send a recording from your iPhone or iPad. That side has to use
   Development too: what is in Production and what is in Development never see each other.
5. Look at the record types in the Console. Development adds a field by itself when an app saves one that is not in the schema. If there is one
   more than in `app/cloudkit-schema.ckdb`, or one that is encrypted there and not in the Console, find out why before you go on.
6. Turn the link off in this build before you quit it, and open your own Lectern again.

### E. Deploy the schema to Production

In the [CloudKit Console](https://icloud.developer.apple.com), choose the container and then
[**Deploy Schema Changes**](https://developer.apple.com/documentation/cloudkit/deploying-an-icloud-container-s-schema). It copies the types, not
the records. **After this, no type or field can be removed, renamed or given another type.** New ones can be added, in Development first, and have
to be deployed before a release that uses them.

`Timetable` came later than the other three. If they are in Production already, import the schema into Development again and deploy it before
a release that sends class times. Without it, saving a timetable fails there. Recordings still work, and Settings says that the class times could
not be sent.

### F. Make the Developer ID profile

In [Profiles](https://developer.apple.com/account/resources/profiles/list), click **+**, choose **Developer ID** under **Distribution**, then
the App ID and the Developer ID Application certificate from step 2. Download it, and keep it outside this repository: it holds your name
and your Team ID. It is not a secret, because every copy of Lectern has it inside.

```sh
export LECTERN_PROVISIONING_PROFILE="$HOME/<folder>/<the Developer ID profile>.provisionprofile"
app/build.sh --check-signing      # builds nothing, and says what is wrong with the profile
app/build.sh --build-only
app/check-signature.sh app/build/Lectern.app
```

The last line has to say that Lectern can link to the iPhone and iPad. Set this variable, with the two from step 4, in every Terminal window you release
from. `app/release.sh` warns you when it is missing, but goes on: that release has no link.

Then open this build and send a recording from your iPhone or iPad, with both sides in Production, before you publish. Notarization doesn't check whether the profile
fits, and Lectern would not open at all if it didn't.

## Every year

- **The certificate.** Those from G2 are [valid for one year](https://developer.apple.com/help/account/certificates/replace-developer-id-certificates),
  says Apple; the first one was for 13 months. Keychain Access shows the date.
  Make the next one before it ends, as in step 2, and change `LECTERN_SIGN_IDENTITY`. Don't revoke the old one.
- **The provisioning profile**, if you have one. It lasts [18 years](https://developer.apple.com/help/account/certificates/create-developer-id-certificates/),
  so it doesn't end with the certificate, but it only fits the certificates it holds. After you make a new certificate,
  [edit the profile](https://developer.apple.com/help/account/provisioning-profiles/edit-download-or-delete-profiles/), choose the new one, download it again,
  and change `LECTERN_PROVISIONING_PROFILE`. `app/sign.sh` stops if you forget.
- **The membership.** Renew it, and accept Apple's new agreements when it asks: notarization can stop until you do.

What happens to copies that are already out:

| | Lectern that is installed or downloaded | New versions |
|---|---|---|
| The certificate expires | [Still installs and opens](https://developer.apple.com/help/account/certificates/create-developer-id-certificates/), because it was valid when Lectern was signed | Need a new certificate |
| The membership expires | [Still installs and opens](https://developer.apple.com/help/account/certificates/create-developer-id-certificates/) | Not possible until you renew |
| The provisioning profile expires, after 18 years | [No longer opens](https://developer.apple.com/help/account/certificates/create-developer-id-certificates/), if it was signed with one | Need a new profile |
| The certificate is revoked | [No longer installs or opens](https://developer.apple.com/help/account/certificates/create-developer-id-certificates/) | Need a new certificate |

So revoke only if someone else has the key. Apple does that on request: product-security@apple.com.
