# Mac permission onboarding

Research date: 19 December 2026. Scope: first-run UX for a keyboard-first Mac recorder/transcriber that needs system permissions. Current OS on the research Mac: macOS 27.2.1 (build 26B131). macOS 27.3 Golden Gate shipped 14 December 2026 and is covered from Apple notes and independent reports; 27.3 was not installed on the research Mac. Deep links below were opened on 27.2.1 and the resulting System Settings window title was recorded. This is research only.

## Apple Human Interface Guidelines for onboarding, privacy, and requesting permissions

### Takeaway
Apple wants onboarding that is fast, optional, and interactive, with permission requests delayed until the feature needs them unless the app cannot function without that access. Purpose strings must be specific, and any pre-alert screen must use a single Continue/Next button that opens the system alert.

### Cited Findings
- Onboarding can help people get a quick start. Ideally people understand the app by experiencing it; if onboarding is necessary, it should be fast, fun, and optional. When available, onboarding occurs after launching is complete and is not part of the launch experience. — [Apple HIG: Onboarding](https://developer.apple.com/design/human-interface-guidelines/onboarding)
- Teach through interactivity: people grasp and retain information better when they perform the task. Prefer context-specific tips over a single onboarding flow; TipKit is the cited developer path. Prerequisite onboarding should be brief and should not require memorizing a lot of information. — [Apple HIG: Onboarding](https://developer.apple.com/design/human-interface-guidelines/onboarding)
- If a separate tutorial is offered, consider making it optional. If people skip it on first launch, do not present it again on later launches, but keep it easy to find later (help, account, or settings). — [Apple HIG: Onboarding](https://developer.apple.com/design/human-interface-guidelines/onboarding)
- Keep onboarding focused on the app. People do not need to learn how to use the system or the device. Postpone nonessential setup and customization; provide reasonable defaults so most people can start immediately. — [Apple HIG: Onboarding](https://developer.apple.com/design/human-interface-guidelines/onboarding)
- If the app needs private data or resources before it can function, consider integrating the permission request into onboarding so the app can explain why and the benefit. Otherwise, request permission when people first use the specific function. Avoid licensing walls in onboarding. Do not let large downloads block first use. — [Apple HIG: Onboarding](https://developer.apple.com/design/human-interface-guidelines/onboarding)
- HIG Onboarding lists no additional macOS-specific considerations. Change log: 10 June 2024 clarified onboarding approaches and splash screens. — [Apple HIG: Onboarding](https://developer.apple.com/design/human-interface-guidelines/onboarding)
- Privacy is paramount: request only data the app actually needs; asking for more than a feature needs, or asking before the person shows interest, can make it hard to trust the app. Be transparent about collection and use. Process data on device where possible. — [Apple HIG: Privacy](https://developer.apple.com/design/human-interface-guidelines/privacy)
- Permission is required for personal data, user-generated content including calendar and audio/video, device capabilities including microphone, and related protected resources. The system shows a standard alert; the app supplies the purpose string; people can later change the choice in Settings > Privacy. — [Apple HIG: Privacy](https://developer.apple.com/design/human-interface-guidelines/privacy)
- Request permission only when the app clearly needs the data or resource. Ideally wait until people use the feature. Avoid requesting at launch unless the resource is required for the app to function; people are less bothered when the need is obvious (navigation needing location is Apple’s example). — [Apple HIG: Privacy](https://developer.apple.com/design/human-interface-guidelines/privacy)
- Purpose strings should be a brief, complete sentence, sentence case, active voice, ending with a period. Apple’s good example: “The app records during the night to detect snoring sounds.” Bad examples: “Microphone access is needed for a better experience.” and “Turn on microphone access.” — [Apple HIG: Privacy](https://developer.apple.com/design/human-interface-guidelines/privacy)
- App Review 5.1.1(ii) requires purpose strings that clearly and completely describe use of the data. Name the specific feature or outcome; give a concrete example; do not restate the resource name or promise a vague benefit. — [Apple App Review: purpose strings](https://developer.apple.com/help/app-review/guideline-reference/5-1-1-purpose-strings/)
- Pre-alert screens, windows, or views: if extra detail is essential, a custom screen may appear before the system alert for camera, microphone, location, contacts, calendar, and tracking. Include only one button, titled like “Continue” or “Next”, that opens the system alert. Do not use “Allow”. Do not add close/cancel unless needed for legal consent. Do not imitate the system alert, show an image of it, annotate it, or offer incentives. — [Apple HIG: Privacy](https://developer.apple.com/design/human-interface-guidelines/privacy)
- The dedicated HIG URL `https://developer.apple.com/design/human-interface-guidelines/requesting-permission` returned 404 on 19 December 2026. Requesting-permission guidance now lives on the Privacy page. — fetch of that URL; [Apple HIG: Privacy](https://developer.apple.com/design/human-interface-guidelines/privacy)
- Settings HIG: aim for defaults that work for most people; minimize settings; Command-Comma opens app settings on Mac; do not duplicate systemwide settings; put rarely changed options in the app settings window; restore the last pane. — [Apple HIG: Settings](https://developer.apple.com/design/human-interface-guidelines/settings)
- Offering help: relate help to the current task and make it easy to dismiss. Tips should be one or two sentences, actionable, and shown only to people who might benefit. On Mac, tooltips should describe only the indicated control, start with a verb, stay around 60–75 characters, and use sentence case. — [Apple HIG: Offering help](https://developer.apple.com/design/human-interface-guidelines/offering-help)
- TipKit is for contextual tips about unused features, not for guiding people through the whole app or for promotion. — [Apple TipKit](https://developer.apple.com/documentation/tipkit)
- macOS platform notes on Privacy: sign with Developer ID for distribution outside the store; sandboxing is required for Mac App Store apps; do not assume a single signed-in user because of fast user switching. — [Apple HIG: Privacy](https://developer.apple.com/design/human-interface-guidelines/privacy)

### Inferences
- For a recorder whose core job is capture, microphone (and Screen & System Audio Recording if system audio is captured) can be justified in first-run because the app cannot do its job without them. Calendar, notifications, login items, and optional hotkeys should wait until the related feature is used.
- A Mac utility distributed outside the App Store is not bound by App Review, but Apple’s pre-alert rules are still the clearest public standard for not manipulating the system dialog.
- First-run should not teach System Settings. After a denial, a short recovery card plus a deep link is enough; the rest belongs in Settings or a later help screen.

### Gaps
- Apple HIG does not publish a macOS-specific first-run permission script, sample copy for TCC panes that have no purpose string, or a recommended order for multi-permission utilities.
- The Privacy HIG change log still shows 21 June 2023 as the last listed update, so it does not document macOS 15–27 TCC UI changes.

## TCC permissions for a recorder/transcriber: timing and UX on current macOS

### Takeaway
Ask for each permission at the moment the related feature is used, except for capture permissions the app cannot function without. Microphone and Calendar can show a system prompt; Screen Recording, Accessibility/Device Control, Input Monitoring, and Full Disk Access send people to System Settings and often need a relaunch. On macOS 27 the Accessibility list was renamed, and 27.3 split it again.

### Cited Findings

#### Microphone
- On macOS 10.14+, the user must grant microphone access per app. Include `NSMicrophoneUsageDescription`; missing it terminates the app. Check `AVCaptureDevice.authorizationStatus(for:)` and call `requestAccess(for: .audio)` only when status is `.notDetermined`. After deny, the system does not prompt again; the user changes the choice in System Settings. — [Apple: Requesting Authorization for Media Capture on macOS](https://developer.apple.com/documentation/bundleresources/requesting-authorization-for-media-capture-on-macos)
- `requestAccess(for:completionHandler:)` is available on macOS 10.14+. Until permission is granted, the system vends silent audio samples. Call it at a time appropriate for the app; if recording is not the main focus, wait until the user invokes the feature. — [Apple: AVCaptureDevice.requestAccess](https://developer.apple.com/documentation/avfoundation/avcapturedevice/requestaccess(for:completionhandler:))
- Apple Support: System Settings → Privacy & Security → Microphone; Control Center shows a recording indicator when the mic is in use or was used recently. — [Apple Support: Control access to the microphone](https://support.apple.com/guide/mac-help/control-access-to-the-microphone-on-mac-mchla1b1e1fe/mac)
- If recording fails, Apple’s recovery steps are: quit the app, enable Microphone, reopen the app. — [Apple Support: If you can’t record audio](https://support.apple.com/en-us/102071)
- On macOS 27.2.1, Privacy & Security strings include `MICROPHONE_QUIT_ALLOW_TITLE`: “%@” will not have access to your microphone until it is quit. — local `SecurityPrivacyExtension` Localizable.loctable
- Hardened-runtime / sandbox apps also need the audio-input entitlement; independent writeups report that a missing entitlement can block the prompt. — [Figment: Mac microphone entitlement](https://figment.so/blog/mac-microphone-entitlement-test-script)

#### Screen & System Audio Recording
- Apple Support currently titles the pane **Screen & System Audio Recording**. People can allow screen and audio, or just audio. To add an app, click below the list. — [Apple Support: Control access to screen and system audio recording](https://support.apple.com/guide/mac-help/control-access-screen-system-audio-recording-mchld6aa7d23/mac); [Apple Support: Change Privacy & Security settings](https://support.apple.com/guide/mac-help/change-privacy-security-settings-on-mac-mchl211c911f/mac)
- On the research Mac (27.2.1), the pane shows two lists: **Screen & System Audio Recording** (“Allow the applications below to record the content of your screen and audio, even while using other applications.”) and **System Audio Recording Only** (“Allow the applications below to access and record your system audio.”). — local screenshot after opening `Privacy_ScreenCapture` / `Privacy_AudioCapture`
- ScreenCaptureKit is the current capture framework (macOS 12.3+). Apple says request screen recording permission before capturing, and add `NSScreenCaptureUsageDescription`. Apple also recommends `SCContentSharingPicker` rather than a custom picker. — [Apple: ScreenCaptureKit](https://developer.apple.com/documentation/screencapturekit)
- Apple’s ScreenCaptureKit sample: the first run prompts for Screen Recording; after grant, restart the app to enable capture. — [Apple: Capturing screen content in macOS](https://developer.apple.com/documentation/screencapturekit/capturing-screen-content-in-macos)
- `CGPreflightScreenCaptureAccess()` and `CGRequestScreenCaptureAccess()` exist on macOS 10.15+. Apple’s public pages currently show little discussion text beyond the signatures. — [CGPreflightScreenCaptureAccess](https://developer.apple.com/documentation/coregraphics/cgpreflightscreencaptureaccess()); [CGRequestScreenCaptureAccess](https://developer.apple.com/documentation/coregraphics/cgrequestscreencaptureaccess())
- WWDC19: starting in Catalina, screen recording requires user consent; the first failing capture call shows a dialog that sends the user to the privacy pane. Window names are withheld until Screen Recording is approved. — [WWDC19 session 701](https://developer.apple.com/videos/play/wwdc2019/701/)
- Independent reports: `CGRequestScreenCaptureAccess` prompts once per session; after deny, later requests in the same session do not re-prompt. — [Stack Overflow: trigger screen recording prompt](https://stackoverflow.com/questions/57957198/how-to-trigger-screen-recording-permission-system-modal-dialog-on-macos-catalina)
- Conflict: one independent scaffold says `NSScreenCaptureUsageDescription` does nothing and the OS fills the dialog from the display name. Apple’s current ScreenCaptureKit page still tells developers to add that key. — [macos-app-scaffold screen-recording README](https://github.com/xueshiqiao/macos-app-scaffold/blob/main/skills/macos-app-scaffold-new/templates/screen-recording/README.md); [Apple: ScreenCaptureKit](https://developer.apple.com/documentation/screencapturekit)
- Sequoia first planned weekly re-prompts and a prompt after every reboot; beta 6 changed this to monthly and dropped the reboot prompt. The beta 6 dialog offered “Allow For One Month”. — [9to5Mac, 14 Aug 2024](https://9to5mac.com/2024/08/14/macos-sequoia-screen-recording-prompt-monthly/)
- Sequoia 15.1 reduced dialog frequency for regularly used apps that already accepted the risk; Apple’s note specifically mentioned deprecated content-capture technologies. — [9to5Mac, 7 Oct 2024](https://9to5mac.com/2024/10/07/macos-sequoia-screen-recording-popups/)
- Independent 2026 writeups say macOS 26 removed the “Allow For One Month” button; the alert now offers Allow and Open System Settings, while periodic reconfirm still happens about monthly. Apple has not published the interval. — [hop.tools, updated 15 Sep 2026](https://hop.tools/blog/the-screen-recording-permission-that-keeps-coming-back/)
- Persistent Content Capture (`com.apple.developer.persistent-content-capture`, macOS 14.4+) is a restricted entitlement for VNC apps and requires an Apple request form. It is not a general recorder entitlement. — [Apple: Persistent Content Capture](https://developer.apple.com/documentation/bundleresources/entitlements/com.apple.developer.persistent-content-capture)
- Apple’s 15.0 beta notes told developers using deprecated capture APIs to migrate to ScreenCaptureKit and `SCContentSharingPicker`. — [Pixel Envy quoting Apple beta notes](https://pxlnv.com/blog/macos-should-permit-risks/)

#### Calendar
- From macOS 14, EventKit split calendar access into write-only and full access. Request only the level needed. If the app must read existing events, request full access with `requestFullAccessToEvents()` and `NSCalendarsFullAccessUsageDescription`. — [Apple TN3152](https://developer.apple.com/documentation/technotes/tn3152-migrating-to-the-latest-calendar-access-levels)
- If the app links against the macOS 14 SDK or later, deprecated `requestAccess(to:)` does not prompt and throws. Apps that still run on macOS 13 keep `NSCalendarsUsageDescription` and `requestAccess(to: .event)`. — [Apple TN3152](https://developer.apple.com/documentation/technotes/tn3152-migrating-to-the-latest-calendar-access-levels); [Apple: Accessing Calendar using EventKit](https://developer.apple.com/documentation/eventkit/accessing-calendar-using-eventkit-and-eventkitui)
- On 27.2.1, Calendars rows can show Full Access vs add-only, plus an Options button. Local strings say calendar access will not apply until the app is quit. — local screenshot of Calendars pane; Localizable.loctable `CALENDARS_QUIT_ALLOW_TITLE`
- Sandboxed apps also need the calendar entitlement. — [Stack Overflow: calendar access on macOS](https://stackoverflow.com/questions/58274726/cant-request-calendar-event-access-via-ekeventstore-in-swift-app-for-macos)

#### Notifications
- Call `UNUserNotificationCenter.requestAuthorization` before scheduling notifications. The system prompts once and stores the answer. Ask in context; Apple’s example is after the person schedules a first task, not on first launch. — [Apple: Asking permission to use notifications](https://developer.apple.com/documentation/usernotifications/asking-permission-to-use-notifications)
- Provisional authorization can deliver quiet trial notifications without a first-launch prompt; people later Keep or Turn Off. — [Apple: Asking permission to use notifications](https://developer.apple.com/documentation/usernotifications/asking-permission-to-use-notifications)
- Always re-check `notificationSettings()`; people can change alert style, sound, or Focus later. — [Apple: requestAuthorization](https://developer.apple.com/documentation/usernotifications/unusernotificationcenter/requestauthorization(options:completionhandler:))

#### Accessibility / Device Control / System & App Protection Override
- `AXIsProcessTrustedWithOptions` returns whether the process is a trusted accessibility client. `kAXTrustedCheckOptionPrompt` can inform the user; prompting is asynchronous and does not change the return value. — [Apple: AXIsProcessTrustedWithOptions](https://developer.apple.com/documentation/applicationservices/1459186-axisprocesstrustedwithoptions)
- `NSEvent.addGlobalMonitorForEvents`: key-related events may be monitored only if accessibility is enabled or the app is trusted via `AXIsProcessTrusted()`. The monitor can observe, not consume, events. — [Apple: addGlobalMonitorForEvents](https://developer.apple.com/documentation/appkit/nsevent/addglobalmonitorforevents(matching:handler:))
- Apple Support’s current Privacy & Security table still lists **Accessibility** (“Allow apps to run scripts and system commands to control your Mac”) and, separately, **System & App Protection Override**. — [Apple Support: Change Privacy & Security settings](https://support.apple.com/guide/mac-help/change-privacy-security-settings-on-mac-mchl211c911f/mac)
- On the research Mac running 27.2.1, `Privacy_Accessibility` opens a window titled **Device Control and Data Access**. The summary text says apps with this access can view and send email, edit contacts and photos, monitor the keyboard, track websites, record the screen, control any app on the Mac, and more. — local window title and screenshot; Localizable.loctable `ACCESSIBILITY` / `ACCESSIBILITY_SUMMARY`
- Raycast’s current troubleshooting page says Accessibility is needed for hotkeys and snippet expansion, and that the pane was renamed Device Control and Data Access on macOS 27. — [Raycast Troubleshooting](https://manual.raycast.com/troubleshooting)
- Apple, 16 November 2026: macOS 27.3 splits Device Control and Data Access into (1) System & App Protection Override and (2) Accessibility. Users can grant only specific apps or folders; they can require the app to ask every time; a transparency indicator appears when an app is controlling another app. Previously granted permissions remain. Developers should change onboarding and handle partial folder/app access. Assistive apps and backup apps that need the old Full Disk Access experience can request entitlements. — [Apple Developer News](https://developer.apple.com/news/?id=oqng0zjk); [macOS 27.3 release notes](https://developer.apple.com/documentation/macos-release-notes/macos-27_3-release-notes)
- Apple Support, starting in macOS 27.3: some apps get Allow/Don’t Allow (backup apps for Full Disk Access; screen readers and voice control for Accessibility). Other apps are asked to Choose Folder or Choose Apps. For System & App Protection Override, each chosen app can be Ask First or At Any Time. Bypass System Protections requires confirming each listed capability, then password. — [Apple Support 149699](https://support.apple.com/en-us/149699)
- Independent 27.3 reports: ordinary utilities move to System & App Protection Override; the restored Accessibility list is for assistive tools with a designation; granting full override can require confirming several red warnings. — [TidBITS, 8 Dec 2026](https://tidbits.com/2026/12/08/macos-27-3-makes-app-permissions-scarier-and-more-confusing/); [Chirpy, Dec 2026](https://chirpy.pro/where-is-accessibility-in-mac-settings)
- A 27.3 developer report says Accessibility request no longer shows a dialog, so the app must open System Settings; Screen Recording prompt still appeared in that tester’s 27.3 build. — [Neru issue 2225](https://github.com/y3owk1n/neru/issues/2225)
- Sandboxed apps generally cannot use Accessibility APIs; independent writeups say the Accessibility prompt does not appear while App Sandbox is on. — [Alan W. Smith, Nov 2024](https://www.alanwsmith.com/en/2p/5a/aw/ok/)

#### Input Monitoring
- Catalina requires consent to monitor keyboard events in the background. Apple described `IOHIDCheckAccess` / `IOHIDRequestAccess` with `kIOHIDRequestTypeListenEvent`. — [WWDC19 session 701](https://developer.apple.com/videos/play/wwdc2019/701/)
- `CGRequestListenEventAccess()` is available on macOS 10.15+. Apple’s public page currently has almost no discussion text. — [Apple: CGRequestListenEventAccess](https://developer.apple.com/documentation/coregraphics/cgrequestlisteneventaccess())
- Apple Support: Input Monitoring lets apps monitor mouse/trackpad input and see what you type; add an app with +. — [Apple Support: Change Privacy & Security settings](https://support.apple.com/guide/mac-help/change-privacy-security-settings-on-mac-mchl211c911f/mac)
- On 27.2.1, `Privacy_ListenEvent` opens a window titled **Input Monitoring**. — local verification

#### Full Disk Access
- Apple Support: Full Disk Access lets apps access all files, including Mail, Messages, Safari, Home, Time Machine backups, and some administrative settings. Add an app with +. — [Apple Support: Change Privacy & Security settings](https://support.apple.com/guide/mac-help/change-privacy-security-settings-on-mac-mchl211c911f/mac)
- There is no public API that prompts for Full Disk Access. On Catalina, a denied access to a protected file could add the app unchecked to the list. — [WWDC19 701 as cited by Stack Overflow](https://stackoverflow.com/questions/57974020/is-there-any-api-to-get-full-disk-access-info-for-an-application-in-macos)
- On 27.2.1, `Privacy_AllFiles` opens **Full Disk Access**, with +/− controls. Local strings say the app will not have full disk access until it is quit. — local screenshot; Localizable.loctable
- macOS 27.3: users can limit Full Disk Access to specific protected folders; those limited grants appear under Files & Folders. Apple’s 27.3 notes say the `Privacy_AllFiles` deep link is no longer supported. — [Apple Support 149699](https://support.apple.com/en-us/149699); [macOS 27.3 release notes](https://developer.apple.com/documentation/macos-release-notes/macos-27_3-release-notes)

#### Speech Recognition
- `SFSpeechRecognizer.requestAuthorization` requires `NSSpeechRecognitionUsageDescription` or the app crashes. Ask at first use of the feature, not before. Apple’s Speech Recognition pane text says speech recognition sends recorded voice to Apple. — [Apple: requestAuthorization](https://developer.apple.com/documentation/speech/sfspeechrecognizer/requestauthorization(_:)); [Apple: Asking Permission to Use Speech Recognition](https://developer.apple.com/documentation/speech/asking-permission-to-use-speech-recognition); local Localizable.loctable
- Apple: that permission process applies to `SFSpeechRecognizer`. `SpeechAnalyzer` transcriber modules do not send the user’s voice audio to Apple’s servers. `SpeechAnalyzer` is macOS 26+. — [Apple: Asking Permission to Use Speech Recognition](https://developer.apple.com/documentation/speech/asking-permission-to-use-speech-recognition); [Apple: SpeechAnalyzer](https://developer.apple.com/documentation/speech/speechanalyzer)
- Independent 2026 writeups say SpeechAnalyzer/SpeechTranscriber needs no Speech Recognition authorization; live capture still needs Microphone. — [Blake Crosley comparison](https://blakecrosley.com/blog/speech-framework-vs-sfspeechrecognizer); [Adea platforms and permissions](https://adea.dev/docs/reference/voice/platforms/)

#### Login Items
- Covered in the login-items section below. Login Items is not a TCC privacy prompt; it is a General settings approval.

### Inferences
- A lecture/meeting recorder should treat Microphone as the first-value permission, requested when the user starts the first recording or during onboarding only if recording is impossible without it.
- System-audio capture belongs on Screen & System Audio Recording (or System Audio Recording Only if the OS offers that narrower list). Copy should say the screen is not saved if that is true.
- Calendar should be requested only when the user turns on class/meeting reminders, and only at the access level needed. Full access is required to read existing events.
- Notifications should wait until the first reminder is scheduled, or use provisional delivery.
- Accessibility / Device Control / System & App Protection Override should be avoided unless the app posts events, expands snippets, or controls other apps. A global record hotkey can often be done without it.
- Full Disk Access is the wrong default for a recorder that writes to a user-chosen folder or iCloud Drive. Prefer a save panel / user-selected folder.
- If transcription is on-device with SpeechAnalyzer or a local model, do not request Speech Recognition. If `SFSpeechRecognizer` is used, request it when transcription starts and say whether audio leaves the Mac.
- Pane names in recovery copy must be version-aware: Accessibility (≤26), Device Control and Data Access (27.0–27.2), System & App Protection Override (27.3+ for most utilities).

### Gaps
- Apple has not published the current screen-recording reconfirm interval, or whether ScreenCaptureKit apps on macOS 26–27 still see the monthly prompt.
- Apple’s `CGRequestScreenCaptureAccess` and `CGRequestListenEventAccess` pages currently lack the behavioral discussion developers need (once-per-session, relaunch).
- Whether `NSScreenCaptureUsageDescription` is shown in the current macOS dialog was not verified on this Mac.
- 27.3 grant UI was not exercised locally.
- No Apple document was found that states SpeechAnalyzer never writes a Speech Recognition TCC row.

## Pre-permission screens (priming): evidence they help, and when they annoy

### Takeaway
A short in-context explanation before a system prompt can raise confidence and grant rates, especially when the system alert itself is thin. Priming annoys when it adds a click before an obvious request, hides decline, imitates the system alert, or dumps too much text.

### Cited Findings
- Apple allows a custom pre-alert only when extra detail is essential, and then requires a single Continue/Next button that opens the system alert. Manipulative designs are App Review rejects. — [Apple HIG: Privacy](https://developer.apple.com/design/human-interface-guidelines/privacy)
- Meta/TTC Labs survey (n=1,810; US, Brazil, Japan; Facebook iOS users): a context screen before camera/microphone/location prompts raised confidence, perceived information amount, trust, and transparency. 73% preferred the version with a context screen. Top reasons: clearer/easier to understand (60%) and better informed to make a meaningful choice (55%). The authors also say context screens add time and effort and may frustrate people eager to use a feature; they may not always be useful. This was a hypothetical survey, not live grant telemetry. — [TTC Labs: Boosting privacy confidence with context screens](https://www.ttclabs.net/research/boosting-privacy-confidence-with-context-screens)
- USENIX Security 2021, 473 participants, Android mockups: in-context requests raised grant likelihood (odds ratio 1.48). Rationales made grants 173% more likely (odds ratio 2.73). Upfront without rationale: 74% grant; in context with rationale: 92%. Rationales helped informed-decision ratings more when shown upfront. The authors say there is no one-size-fits-all strategy. — [Elbitar et al., USENIX Security 2021](https://www.usenix.org/system/files/sec21-elbitar.pdf)
- CHI 2025 web-permission study: any rationale boosted grants; overlays before or alongside a prompt +41%, fullscreen rationales +33%. Dialogs and text rationales were associated with more annoyance, especially when shown before and after the prompt. — [CHI 2025: Permission Rationales in the Web Ecosystem](https://dl.acm.org/doi/10.1145/3706598.3713547)
- An ATT experiment found a priming page before the tracking prompt had no significant effect; opt-in was 2.3% lower with priming. Tracking is a special case and should not be generalized to microphone. — [“Ask App Not to Track” technical report](https://ebac2018.sites.pomona.edu/docs/ETAA21-ATT-techreport.pdf)
- Permission-priming pattern writeup: ask when the feature is used; explain the benefit in one sentence; prepare people for the system dialog; keep decline easy. Priming that imitates the system dialog or hides decline trades short-term grants for distrust. — [UI Patterns: Permission Priming](https://ui-patterns.com/patterns/PermissionPriming)

### Inferences
- For Microphone, a one-sentence explainer is useful if the system string cannot say “audio stays on this Mac.” Keep it to the benefit, where the audio goes, and Continue.
- For Screen Recording, priming is more valuable because the system path leaves the app, may require a toggle, and often requires relaunch. Tell people those three facts before sending them to Settings.
- Do not prime Calendar, Notifications, or Login Items on first launch. Those are optional and Apple’s in-context rule applies.
- Apple’s “no Not Now on a pre-alert” rule conflicts with desktop-utility practice, where Skip is expected. For a Mac app outside the App Store, a visible Skip that does not consume the system prompt is kinder; the system prompt itself still has Deny.
- Stacking several priming screens before first value is the failure mode. One screen per permission, only when that permission is next.

### Gaps
- No high-quality study was found that measures priming specifically for macOS TCC dialogs, Screen Recording relaunch, or 27.3 multi-step consent.
- TTC Labs measured preference and confidence, not actual grant rates.

## System Settings privacy deep links that still work

### Takeaway
On macOS 27.2.1, both the Ventura+ `com.apple.settings.PrivacySecurity.extension` URLs and the legacy `com.apple.preference.security?Privacy_*` URLs opened the matching privacy panes. Use the current pane name in copy, not the old URL fragment. On macOS 27.3, Apple says the Full Disk Access deep link `Privacy_AllFiles` is no longer supported.

### Cited Findings
- Ventura replaced System Preferences with System Settings and a new extension bundle-id scheme; many legacy `com.apple.preference.*` URLs still opened. — [bvanpeski SystemPreferences Ventura list](https://github.com/bvanpeski/SystemPreferences/blob/main/macos_preferencepanes-Ventura.md)
- Community lists for Tahoe/Ventura document `x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?Privacy_Microphone` and the legacy `com.apple.preference.security?Privacy_Microphone` form. One Tahoe list maps Screen & System Audio Recording to `Privacy_AudioCapture`; older lists map Screen Recording to `Privacy_ScreenCapture`. — [ssbozy/macos-settings-urls](https://github.com/ssbozy/macos-settings-urls); [bvanpeski Ventura list](https://github.com/bvanpeski/SystemPreferences/blob/main/macos_preferencepanes-Ventura.md)
- On this Mac, `SecurityPrivacyExtension.appex` bundle id is `com.apple.settings.PrivacySecurity.extension`, with `allowsXAppleSystemPreferencesURLScheme` true and legacy id `com.apple.preference.security`. Binary strings include `Privacy_Microphone`, `Privacy_ScreenCapture`, `Privacy_AudioCapture`, `Privacy_Calendars`, `Privacy_Accessibility`, `Privacy_ListenEvent`, and others. `TCCServiceList.plist` maps `Privacy_AllFiles` to Full Disk Access and `Privacy_ListenEvent` to Input Monitoring. Search terms still include `Privacy_ScreenCapture` (“Allow applications to record your screen”) and `Privacy_AudioCapture` (“Allow applications to record your system audio”). — local inspection of `/System/Library/ExtensionKit/Extensions/SecurityPrivacyExtension.appex`
- Local open tests on macOS 27.2.1, window titles:

| URL | Window title observed |
| --- | --- |
| `x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension` | Privacy & Security |
| `x-apple.systempreferences:com.apple.preference.security` (fresh launch) | Privacy & Security |
| `...?Privacy_Microphone` (legacy and new prefix) | Microphone |
| `...?Privacy_ScreenCapture` (legacy and new prefix) | Screen & System Audio Recording |
| `...?Privacy_AudioCapture` (legacy and new prefix) | Screen & System Audio Recording |
| `...?Privacy_Calendars` (legacy and new prefix) | Calendars |
| `...?Privacy_Accessibility` (legacy and new prefix) | Device Control and Data Access |
| `...?Privacy_AllFiles` (legacy and new prefix) | Full Disk Access |
| `...?Privacy_ListenEvent` (legacy and new prefix) | Input Monitoring |
| `...?Privacy_SpeechRecognition` (legacy and new prefix) | Speech Recognition |
| `x-apple.systempreferences:com.apple.Notifications-Settings.extension` | Notifications |
| `x-apple.systempreferences:com.apple.preference.notifications` | Notifications |
| `x-apple.systempreferences:com.apple.Notifications-Settings.extension?id=com.apple.Safari` | Notifications |
| `x-apple.systempreferences:com.apple.LoginItems-Settings.extension` | Login Items |
| `x-apple.systempreferences:com.apple.preference.users?LoginItems` | Login Items |
| `x-apple.systempreferences:com.apple.Keyboard-Settings.extension` | Keyboard |
| `x-apple.systempreferences:com.apple.Keyboard-Settings.extension?Shortcuts` | Keyboard, and a Modifier Keys sheet opened |
| `x-apple.systempreferences:com.apple.Spotlight-Settings.extension` | Spotlight |

- `NSWorkspace.urlForApplication(toOpen:)` returned System Settings for all of the privacy, notifications, login-item, keyboard, and Spotlight URLs tested, including fragments. Handler registration is not proof that a fragment selects the right subpane. — local Swift check
- If System Settings is already open, a later URL can fail to change panes or can restore the previous pane. `privacy_root_legacy` returned Privacy & Security only after quitting Settings first. — local verification
- Apple macOS 27.3 release notes, System Settings deprecations: “The x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles deep link is no longer supported in macOS 27.3.” — [macOS 27.3 release notes](https://developer.apple.com/documentation/macos-release-notes/macos-27_3-release-notes)
- TidBITS independently reported that `Privacy_AllFiles` opened only the top of Privacy & Security on 27.3. — [TidBITS, 8 Dec 2026](https://tidbits.com/2026/12/08/macos-27-3-makes-app-permissions-scarier-and-more-confusing/)
- A 27.0.1 developer report said `Privacy_Accessibility` still opened the renamed Device Control and Data Access pane. That matches the 27.2.1 local result. — [Walking people through macOS 27.3’s new Accessibility permission](https://deallocatedobjects.com/posts/walking-people-through-macos-27-3s-new-accessibility-permission)
- `SMAppService.openSystemSettingsLoginItems()` is Apple’s supported way to open Login Items. — [Apple: SMAppService](https://developer.apple.com/documentation/servicemanagement/smappservice)
- Login Items, Notifications, and Keyboard extensions on this Mac declare `allowsXAppleSystemPreferencesURLScheme`. Notifications and Keyboard still list legacy ids `com.apple.preference.notifications` and `com.apple.preference.keyboard`. — local Info.plist inspection

### Inferences
- For 27.2.1 recovery buttons, either prefix works for Microphone, Calendars, Screen & System Audio Recording, Input Monitoring, Speech Recognition, Device Control and Data Access, and Full Disk Access.
- `Privacy_ScreenCapture` and `Privacy_AudioCapture` both landed on the combined Screen & System Audio Recording window on 27.2.1. Copy should still name that pane. Do not tell users to look for “Screen Recording”.
- Recovery copy must use the visible pane title for the running OS, because `Privacy_Accessibility` no longer opens a pane titled Accessibility on macOS 27.
- On 27.3, do not rely on `Privacy_AllFiles`. Open Privacy & Security and tell the user to choose Full Disk Access, or Files & Folders if they granted only specific folders.
- Keyboard `?Shortcuts` is not a verified Spotlight-shortcut deep link on 27.2.1; it opened Modifier Keys. Send people to Keyboard → Keyboard Shortcuts in prose, or to Spotlight settings, which did open a Spotlight window.
- Always handle “Settings already open” by opening the URL again after a short delay, and keep an in-app path written out in words if the deep link fails.

### Gaps
- 27.3 deep links were not opened on this Mac. Unknown whether `Privacy_Accessibility` on 27.3 opens System & App Protection Override, the new Accessibility list, or the Privacy root.
- Whether `Notifications-Settings.extension?id=` selects the named app was not confirmed visually; only the Notifications window title was recorded.
- No Apple developer document publishes the privacy URL scheme. Verification is OS inspection plus community lists.

## Denied states, in-app recovery, and relaunch

### Takeaway
After a denial, do not re-fire a prompt that macOS will ignore. Show what is blocked, open the exact pane, and re-check when the app becomes active. Screen Recording, and often Microphone, Calendar, Full Disk Access, and Input Monitoring, do not take effect until the app quits.

### Cited Findings
- Microphone: after deny, `requestAccess` does not show the alert again; the user changes the setting in System Settings. Apple’s support steps tell people to quit, enable the toggle, and reopen. — [Apple: Requesting Authorization for Media Capture on macOS](https://developer.apple.com/documentation/bundleresources/requesting-authorization-for-media-capture-on-macos); [Apple Support 102071](https://support.apple.com/en-us/102071)
- ScreenCaptureKit sample: restart after granting Screen Recording. — [Apple: Capturing screen content in macOS](https://developer.apple.com/documentation/screencapturekit/capturing-screen-content-in-macos)
- Local 27.2.1 strings say quit is required after allowing or revoking Microphone, Calendars, Screen Recording, System Audio, Full Disk Access, Input Monitoring, and Speech Recognition. — SecurityPrivacyExtension Localizable.loctable
- Independent ScreenCaptureKit notes: preflight can become true in the same process while `SCShareableContent` still fails until relaunch. A practical UI distinguishes not granted, granted pending relaunch, and granted at process start. — [macos-app-scaffold ScreenRecordingPermission](https://github.com/xueshiqiao/macos-app-scaffold/blob/main/skills/macos-app-scaffold-new/templates/screen-recording/README.md)
- Accessibility has no public change notification. Re-check `AXIsProcessTrusted()` on `NSApplication.didBecomeActiveNotification` and, while an explainer is visible, on a timer. — [Walking people through macOS 27.3’s new Accessibility permission](https://deallocatedobjects.com/posts/walking-people-through-macos-27-3s-new-accessibility-permission)
- Re-signing can leave a stale Accessibility row that looks on while `AXIsProcessTrusted()` is false. `tccutil reset Accessibility <bundle-id>` is the documented developer reset; the TCC service name remains Accessibility. — [same writeup](https://deallocatedobjects.com/posts/walking-people-through-macos-27-3s-new-accessibility-permission); [Apple: Resetting access to protected resources](https://developer.apple.com/documentation/xcode/resetting-access-to-protected-resources-in-macos)
- Screen Recording request may not reappear in the same session after Deny; relaunch can allow another request. — [Stack Overflow](https://stackoverflow.com/questions/57957198/how-to-trigger-screen-recording-permission-system-modal-dialog-on-macos-catalina)
- Full Disk Access has no status API. Detect by reading the paths the feature actually needs. — [@zukhruf/tcc notes](https://www.npmjs.com/package/@zukhruf/tcc); [Stack Overflow FDA](https://stackoverflow.com/questions/57974020/is-there-any-api-to-get-full-disk-access-info-for-an-application-in-macos)
- Raycast recovery copy: if a feature stops after a system update, check Accessibility / Device Control and Data Access, Screen Recording, Microphone, and on Tahoe the Menu Bar allow list. If a row looks off, toggle it off and on. — [Raycast Troubleshooting](https://manual.raycast.com/troubleshooting)
- 27.3: users may grant only some folders or apps. Apple tells developers to handle partial access. — [Apple Developer News](https://developer.apple.com/news/?id=oqng0zjk)
- 27.3 reports: drag-to-list stopped working in a beta; users add the app with +. Cap said Screen Recording grant broke in 27.3 beta 2; a later comment said it was fixed in beta 3. — [Cap issue 4410](https://github.com/CapSoftware/Cap/issues/4410)

### Inferences
- Denied-state UI should have three actions: Open System Settings, I already allowed it / Recheck, and Continue without this feature when the feature is optional.
- After Screen Recording grant, show a Relaunch button that actually quits and reopens. Do not poll ScreenCaptureKit and pretend capture works.
- Keep the rest of the app usable. A denied microphone should still allow importing an audio file if that path exists.
- If the user skipped a permission, ask again only when they invoke the feature, not on every launch.
- After an app update that changes the code signature, expect TCC rows to go stale and offer a reset/re-add path rather than a silent failure.

### Gaps
- Apple does not document a public API for “granted but relaunch required.”
- Whether Microphone always requires relaunch on 27.2.1 was not tested live; Apple Support and local quit strings say it can.
- 27.3 Screen Recording prompt behavior is reported inconsistently across beta 2 vs later builds.

## Login items / launch at login

### Takeaway
On macOS 13+, register the app itself with `SMAppService.mainApp`. Read `status` from the system, and if it is `requiresApproval`, explain why and call `openSystemSettingsLoginItems()`. Do not silently enable launch at login.

### Cited Findings
- `SMAppService` (macOS 13+) registers LoginItems, LaunchAgents, and LaunchDaemons that live in the app bundle. `register()` / `unregister()` replace `SMLoginItemSetEnabled`. `mainApp` is the main application as a login item. `openSystemSettingsLoginItems()` opens the Login Items panel. — [Apple: SMAppService](https://developer.apple.com/documentation/servicemanagement/smappservice)
- For `mainApp`, the application launches on subsequent logins. `register()` throws `kSMErrorAlreadyRegistered` if already registered, and `kSMErrorLaunchDeniedByUser` if the user has not approved it. — [Apple: SMAppService.register()](https://developer.apple.com/documentation/servicemanagement/smappservice/register())
- Status values: `notRegistered`, `enabled`, `requiresApproval` (registered, user must act in System Settings), `notFound`. — [Apple: SMAppService.Status](https://developer.apple.com/documentation/servicemanagement/smappservice/status-swift.enum)
- Apple: tell users the purpose of helper executables. If the app cannot operate without them, check status at launch and offer `openSystemSettingsLoginItems()`. Users can disable the item with the Login Items switch. — [Apple: Updating helper executables](https://developer.apple.com/documentation/servicemanagement/updating-helper-executables-from-earlier-versions-of-macos)
- Apple Support: Login Items & Extensions is under System Settings → General. Users can add/remove Open at Login items and allow background activity. — [Apple Support: Open items automatically](https://support.apple.com/guide/mac-help/open-items-automatically-when-you-log-in-mh15189/mac); [Apple Support: Login Items & Extensions](https://support.apple.com/guide/mac-help/change-login-items-extensions-settings-mtusr003/mac)
- Independent SDK check: `SMLoginItemSetEnabled` is marked deprecated from macOS 13 with “Please use SMAppService instead.” For a menu-bar utility that only needs to start at login, `mainApp` needs no helper. SMAppService APIs must be code signed to test usefully. — [Ideaxecution: SMLoginItemSetEnabled to SMAppService](https://www.ideaxecution.com/smloginitemsetenabled-to-smappservice-mac-login-item/)
- Raycast Settings: Open at Login is a General toggle; Raycast recommends keeping it on so the app is ready. — [Raycast Settings](https://manual.raycast.com/settings)
- On 27.2.1, both `LoginItems-Settings.extension` and legacy `preference.users?LoginItems` opened a window titled Login Items. — local verification

### Inferences
- Explain launch at login as “so the record shortcut works after you log in,” not as a vague convenience.
- Default it off, or ask after first value. A keyboard utility is more useful if it is already running, but enabling it without explanation looks like persistence malware.
- Bind the in-app toggle to `SMAppService.mainApp.status`, not a UserDefaults flag. If the user turns it off in System Settings, the app should show off.
- If status is `requiresApproval`, the recovery button should open Login Items, not Privacy & Security.
- Helper LoginItems / LaunchAgents need a one-line purpose in onboarding if they exist; Apple asks for that.

### Gaps
- Apple’s `SMAppService` pages do not describe the user-facing approval alert that produces `requiresApproval`.
- Whether registering `mainApp` on first launch shows a system notification was not tested here.

## Hotkey setup UX

### Takeaway
Show the shortcut in the UI, let the user try it before finishing setup, and detect Spotlight / input-source / Siri conflicts in prose. A simple global chord can use `RegisterEventHotKey` without Accessibility; listening to all keys or posting events cannot.

### Cited Findings
- Apple HIG Keyboards: Command-Space shows Spotlight; Option-Command-Space shows Spotlight results; Control-Space toggles input sources. Do not repurpose standard shortcuts. Prefer Command as the main modifier; avoid Control as a custom modifier. List modifiers as Control, Option, Shift, Command. Support Full Keyboard Access. — [Apple HIG: Keyboards](https://developer.apple.com/design/human-interface-guidelines/keyboards)
- Raycast default Mac hotkey is Option-Space. Raycast recommends replacing Spotlight with Command-Space, and documents conflicts with Spotlight, Input Sources, and “Ask Siri” hold-Command-Space or hold-Option-Space. — [Raycast Settings](https://manual.raycast.com/settings)
- Raycast hotkey recorder: visual keys, conflict warning against other Raycast commands, auto-save. Troubleshooting: if a shortcut does not fire, check assignment, other apps, and Accessibility / Device Control and Data Access. — [Raycast Command Aliases & Hotkeys](https://manual.raycast.com/command-aliases-and-hotkeys); [Raycast Troubleshooting](https://manual.raycast.com/troubleshooting)
- Raycast Quickstart gets people to first value by pressing the hotkey and searching, then later setting a command hotkey from the Action Panel. — [Raycast Quickstart](https://manual.raycast.com/quickstart)
- `RegisterEventHotKey` registers one chord and does not require Accessibility. Independent 2026 tests registered hotkeys with Accessibility, Input Monitoring, and post-event access all false. Carbon will not report conflicts with system shortcuts; two non-exclusive registrations of the same chord can both succeed. — [IdeaExecution hotkey writeup, 16 Dec 2026](https://www.ideaxecution.com/cgeventtap-to-registereventhotkey-mac-global-hotkey-no-permission/); [NoSleepLab hotkey notes](https://nosleeplab.com/notes/global-hotkey-registereventhotkey-vs-nsevent-monitor)
- Apple DTS, as quoted by AeroSpace: of the keyboard-monitoring APIs, RegisterEventHotKey is the one the engineer likes most, but it is tied to Carbon so he cannot honestly recommend it. Global NSEvent monitors need Accessibility for key events; listen-only CGEventTap needs Input Monitoring. — [AeroSpace issue 1012 quoting Apple Forums](https://github.com/nikitabobko/AeroSpace/issues/1012)
- `RegisterEventHotKey` cannot express modifier-only shortcuts such as double-tap Control; those need an event tap and a privacy grant. — [Creative Works of Knowledge: hotkeys](https://www.creativeworksofknowledge.com/en/cwk-quests/swift-quest/macos-citizen/hotkeys-and-accessibility/)
- On 27.2.1, Keyboard settings URL `?Shortcuts` opened Modifier Keys, not the Keyboard Shortcuts list. Spotlight settings URL opened Spotlight. — local verification

### Inferences
- Default the record shortcut to a chord that does not steal Command-Space. Offer Command-Space only as an explicit Replace Spotlight choice, with a button that opens Spotlight or Keyboard settings and a checklist of Spotlight, Input Sources, and Siri.
- During onboarding, show the shortcut as keycaps, focus a recorder field, and ask the user to press it once. Success should start a 2-second test recording or flash the menu-bar state so the hotkey is proven.
- Check `com.apple.symbolichotkeys` for system conflicts; do not trust `RegisterEventHotKey` return status alone.
- If the product only needs start/stop recording, do not request Accessibility just to hear one chord. If it needs snippet expansion or to control other apps, request the current control permission with a narrow explanation.
- After 27.3, any feature that still needs Accessibility-class control will face a longer, scarier grant. That is another reason to keep the hotkey on RegisterEventHotKey.

### Gaps
- No Apple HIG page covers global-hotkey onboarding for utilities.
- Live conflict detection against other third-party apps is not provided by a public API.
- Whether Raycast’s first-run currently asks the user to press the hotkey was not re-captured in this note; see the sibling Raycast onboarding notes.

## Time-to-first-value, progressive disclosure, skippable setup, checklists vs wizards

### Takeaway
For a utility, get the user to one successful recording quickly. Use a short optional wizard only for prerequisites, then a small checklist or contextual tips for everything else. Forced tours and long setup lists delay value and get skipped.

### Cited Findings
- Apple: onboarding should be fast and optional; teach by doing; postpone nonessential setup; provide defaults; do not block on downloads. — [Apple HIG: Onboarding](https://developer.apple.com/design/human-interface-guidelines/onboarding)
- NN/g: skip onboarding whenever possible. Onboarding raises interaction cost, strains memory, and may not improve performance. Useful cases are when the product needs information to start, is highly tailored, or uses a novel workflow. Instructional onboarding should be brief and optional. Deck-of-cards tours make simple apps feel harder. Interactive walkthroughs work when the workflow is unfamiliar. — [NN/g: Mobile-App Onboarding](https://www.nngroup.com/articles/mobile-app-onboarding/)
- NN/g: launch tutorials are push revelations; people want to start using the product (paradox of the active user). Prefer pull revelations in context, easy to dismiss and recall. — [NN/g: Onboarding Tutorials vs. Contextual Help](https://www.nngroup.com/articles/onboarding-tutorials/)
- NN/g mobile-tutorial study: people who skipped tutorials rated the subsequent task easier than people who read them (SEQ 5.49 vs 4.92, p=0.047). — [NN/g: Mobile Tutorials](https://www.nngroup.com/articles/mobile-tutorials/)
- Intercom checklists: keep 3–7 tasks; start task titles with verbs; set realistic times; do not overwhelm. — [Intercom: Checklist best practices](https://www.intercom.com/help/en/articles/6899972-checklist-best-practices)
- Appcues: define the activation goal first; keep checklists short (editor suggests 6 or fewer); mark complete from real events, not from clicking through a tour; let people relaunch a skipped flow from the checklist. — [Appcues: Checklist best practices](https://docs.appcues.com/checklists/checklist-best-practices)
- Raycast Quickstart is a post-install path to first value: press the hotkey, search, use Action Panel, then try more features over the next few days. — [Raycast Quickstart](https://manual.raycast.com/quickstart)
- Apple HIG Offering help: tips for simple features; if a feature needs more than three actions, it is probably too complicated for a tip. — [Apple HIG: Offering help](https://developer.apple.com/design/human-interface-guidelines/offering-help)

### Inferences
- First value for this class of app is: press shortcut or click Record, speak, stop, see a transcript or a saved file. Everything else is secondary.
- A wizard is justified only for the few steps without which recording fails: destination folder if none exists, Microphone, and Screen & System Audio if system audio is on by default. Calendar, notifications, login item, model quality, and icon belong later.
- Make Skip visible on every nonessential step. After skip, leave a compact checklist (3–5 items) that checks off from real events: first recording saved, hotkey used, calendar connected.
- Do not use a deck-of-cards feature tour. Raycast-quality means the first screen already looks like the product, with one obvious Record action.
- Progressive disclosure: show local-only processing in one sentence on the record screen; put retention, model, and cloud options in Settings.
- Downloads of speech models should start in the background after first launch, with recording still possible if a smaller default model is bundled. Apple HIG says large downloads should not hinder onboarding.

### Gaps
- NN/g, Intercom, and Appcues evidence is mostly mobile or web SaaS. No NN/g study of Mac menu-bar utility onboarding was found.
- No public Raycast metric for first-run completion or time-to-first-hotkey was found.

## Accessibility of onboarding: VoiceOver, Reduce Motion, keyboard-only

### Takeaway
Every onboarding control needs a concise VoiceOver label, a keyboard path, and a Reduce Motion alternative. Permission status must be text, not color alone. Do not auto-advance screens on a timer.

### Cited Findings
- Accessible UI is intuitive, perceivable, and adaptable. Support larger text; meet WCAG AA contrast (4.5:1 for text up to 17 pt); do not convey information by color alone. macOS default text 13 pt, minimum 10 pt; default control size 28×28 pt, minimum 20×20 pt. — [Apple HIG: Accessibility](https://developer.apple.com/design/human-interface-guidelines/accessibility)
- VoiceOver users must be able to complete common tasks with VoiceOver alone. Labels should be concise and make sense out of context; avoid “Click here.” — [Apple: VoiceOver evaluation criteria](https://developer.apple.com/help/app-store-connect/manage-app-accessibility/voiceover-evaluation-criteria/); [Apple HIG: VoiceOver](https://developer.apple.com/design/human-interface-guidelines/voiceover)
- VoiceOver HIG: unique titles/headings; group related elements; announce content changes; hide decorative images. — [Apple HIG: VoiceOver](https://developer.apple.com/design/human-interface-guidelines/voiceover)
- Reduce Motion: when the setting is on, reduce automatic and repetitive animation, zooming, scaling, and peripheral motion; replace axis transitions with fades; avoid animating blur. Do not remove motion that conveys meaning; replace it. — [Apple HIG: Accessibility](https://developer.apple.com/design/human-interface-guidelines/accessibility); [Apple: Reduced Motion evaluation criteria](https://developer.apple.com/help/app-store-connect/manage-app-accessibility/reduced-motion-evaluation-criteria/)
- Keyboard: let people use the keyboard alone; support Full Keyboard Access; do not override system shortcuts. — [Apple HIG: Accessibility](https://developer.apple.com/design/human-interface-guidelines/accessibility); [Apple HIG: Keyboards](https://developer.apple.com/design/human-interface-guidelines/keyboards)
- Cognitive: minimize time-boxed UI; prefer explicit dismiss. Do not autoplay audio/video without controls. — [Apple HIG: Accessibility](https://developer.apple.com/design/human-interface-guidelines/accessibility)
- Motion HIG: make motion optional. — [Apple HIG: Motion](https://developer.apple.com/design/human-interface-guidelines/motion)

### Inferences
- Onboarding should be fully operable with Tab, Shift-Tab, Space, Return, and Escape. Default button is Continue; Escape skips optional steps.
- Permission rows should expose name, status (“Allowed”, “Needs relaunch”, “Denied”), and the action button to VoiceOver.
- Hotkey recorder must work without a mouse: focus the field, press the chord, hear the recorded shortcut spoken as words (“Option Space”), and hear conflicts.
- If onboarding uses a looping demo video or sliding cards, honor Reduce Motion with a still frame and text.
- After returning from System Settings, move VoiceOver focus to the updated permission row and announce the new status.
- Do not rely on the orange/green mic indicator alone.

### Gaps
- No Apple document specifically audits Mac utility onboarding with VoiceOver.
- Full Keyboard Access behavior of custom hotkey recorders was not tested here.

## Privacy copy: explaining local-only processing without a wall of legal text

### Takeaway
Say what is recorded, where it is processed, and what never leaves the Mac, in one or two active sentences. Put the same facts in the purpose string. Link to a longer policy; do not paste the policy into onboarding.

### Cited Findings
- Apple: be transparent about how data is collected and used; process on device where possible. Purpose strings should be specific, active, and short. — [Apple HIG: Privacy](https://developer.apple.com/design/human-interface-guidelines/privacy)
- App Review: name the feature, give a concrete example, avoid marketing copy and full feature lists. — [Apple App Review: purpose strings](https://developer.apple.com/help/app-review/guideline-reference/5-1-1-purpose-strings/)
- Apple HIG Onboarding: avoid licensing details in the onboarding flow. — [Apple HIG: Onboarding](https://developer.apple.com/design/human-interface-guidelines/onboarding)
- Apple Speech Recognition copy on the system pane itself says speech recognition sends recorded voice to Apple. If the product does not use that path, say so, because users may assume transcription always uploads. — local Localizable.loctable `SPEECH_RECOGNITION_SUMMARY`; [Apple: Asking Permission to Use Speech Recognition](https://developer.apple.com/documentation/speech/asking-permission-to-use-speech-recognition)
- Screen recording consent is broad: Apple’s Sequoia prompt text warned that the app can record screen and system audio, including personal or sensitive information. — [9to5Mac, 14 Aug 2024](https://9to5mac.com/2024/08/14/macos-sequoia-screen-recording-prompt-monthly/)
- TTC Labs: people want enough context to feel informed, but too much information can overload and backfire. — [TTC Labs](https://www.ttclabs.net/research/boosting-privacy-confidence-with-context-screens)
- CHI 2025: reassurance language appears in real rationales (“no personal data is collected”), but dialog-style rationales were associated with annoyance. — [CHI 2025](https://dl.acm.org/doi/10.1145/3706598.3713547)
- 27.3 system copy is already alarmist for Full Disk Access and System & App Protection Override. Apple Support tells users those grants can expose all data, hidden photos, browsing, and keystrokes. — [Apple Support 149699](https://support.apple.com/en-us/149699)

### Inferences
- A usable privacy line for a local recorder: “Lectern records this Mac’s microphone to make a transcript on this Mac. Audio is not uploaded.” Adjust nouns to the real data path.
- If system audio is captured: “macOS will ask for Screen & System Audio Recording because that is how apps hear other apps. The screen is not saved.”
- If calendar is used: “Calendar is read only to remind you before class. Events are not changed or sent anywhere.”
- Purpose strings should match the onboarding sentence so the system alert does not contradict the app.
- Do not claim “nothing leaves this Mac” if transcripts sync through iCloud Drive, if a cloud model is optional, or if crash reports include audio. Name the actual destination: “Saved in iCloud Drive/Meetings” is clearer than “local-only” if iCloud is the default folder.
- One “Privacy” link is enough. No cookie-style consent wall.
- After 27.3, if the app truly needs a broad grant, tell the user which folders or apps to choose so they can avoid Bypass System Protections.

### Gaps
- No Apple sample copy exists for “on-device transcription” purpose strings.
- User comprehension of “local-only” vs iCloud Drive storage was not measured.

## Practical first-run sequence for a Raycast-quality Mac recorder

### Takeaway
Open on the product, prove one recording, and treat permissions as just-in-time gates with recovery. Keep optional setup skippable and version-aware.

### Cited Findings
- Apple allows permission requests in onboarding only when the app cannot function without them; otherwise wait for first use. — [Apple HIG: Onboarding](https://developer.apple.com/design/human-interface-guidelines/onboarding); [Apple HIG: Privacy](https://developer.apple.com/design/human-interface-guidelines/privacy)
- Raycast’s public path to value is the hotkey plus search, with more features over the following days. — [Raycast Quickstart](https://manual.raycast.com/quickstart)
- NN/g and Apple both prefer contextual tips over a long first-run tutorial. — [NN/g: Onboarding Tutorials vs. Contextual Help](https://www.nngroup.com/articles/onboarding-tutorials/); [Apple HIG: Onboarding](https://developer.apple.com/design/human-interface-guidelines/onboarding)

### Inferences
- Suggested sequence: (1) one-screen welcome with Record and the default shortcut; (2) Microphone at first Record, with a one-line local-processing explanation; (3) system audio only if that mode is chosen; (4) show the transcript; (5) optional checklist for hotkey try-out, launch at login, calendar reminders, notifications.
- Denied recovery always names the current pane, offers a verified deep link, and explains relaunch when the OS requires it.
- On macOS 27.0–27.2, say Device Control and Data Access. On 27.3+, say System & App Protection Override unless the app is an assistive tool.
- Re-verify deep links on each major macOS release; 27.3 already broke the Full Disk Access URL.

### Gaps
- This note did not A/B test a first-run prototype.
- Sibling notes cover Raycast’s own first-run screens and Lectern’s current first-run inventory; those were not re-researched here.
