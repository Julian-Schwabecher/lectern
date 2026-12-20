# Peer Mac app first-run onboarding

Research date: 19 December 2026. Scope: Mac productivity apps a power user would compare with Raycast, with emphasis on global hotkeys, menu bar presence, system permissions, and a “power user but approachable” audience. Facts below are sourced. Screens that were not described in a fetched source are listed as gaps. This note is research only.

Raycast is the quality-bar reference, not a peer. Official Raycast FAQ: Raycast is a launcher opened with a keyboard shortcut; the free plan includes launcher, file search, clipboard history, snippets, window management, calculator, Notes, and Store extensions; Raycast “doesn’t require a web account with a login.” Default Mac hotkey is `⌥ Space`; replacing Spotlight means assigning `⌘ Space` after freeing that shortcut. [Raycast FAQ](https://www.raycast.com/faq)

## How do Alfred, Spotlight alternatives, CleanShot X, Bartender, Linear (Mac), Arc, Superhuman, Notion Calendar / Cron, Things, Fantastical, and similar apps onboard?

### Takeaway
Peer Mac utilities split into two first-run styles: a short permission-and-hotkey assistant (Alfred, Raycast, Paste, Bartender 7, CleanShot/Shottr) versus an account-gated setup (Linear, Arc, Dia, Notion Calendar, Superhuman). Things and LaunchBar get the user to a first action with almost no setup. Linear, Arc, Superhuman, and Things use in-product sample content; most menu-bar utilities do not.

### Cited Findings

**Raycast (quality bar, not a peer)**
- A 2022 Verge how-to says first open walks through a brief overview and prompts the user to assign a shortcut; default is Option-Space, with instructions for Command-Space. After setup, the main screen is a search bar with suggestions, and it suggests going through a walkthrough tutorial. [The Verge](https://www.theverge.com/23170431/raycast-how-to-macos-search-extensions-alfred-spotlight)
- A September 2024 walkthrough says first run onboards the user, the most important step is the launch shortcut, Replace Spotlight is offered, skipped setup can be rerun with Show Onboarding, and Accessibility is requested after the shortcut. [Medium, “Using Raycast 001”](https://medium.com/@b6pzeusbc54tvhw5jgpyw8pwz2x6gs/using-raycast-001-introduction-installation-9dd58eea8836)
- An older first-run write-up lists: Begin setup; toggle built-in extensions; Continue; choose hotkey; optional email subscribe; Launch Raycast. [mvolkmann Raycast notes](https://mvolkmann.github.io/blog/raycast/?v=1.1.1)
- Raycast’s MDM docs say first launch normally shows a welcome walkthrough. `SkipInitialSetup` opens Raycast directly, but sign-in enforcement and macOS permission prompts still appear. `ReplaceDefaultLauncher` takes over `⌘ Space` on first launch. [Raycast MDM Deployment](https://manual.raycast.com/enterprise/mdm-deployment)
- Raycast v2 launch page: during onboarding, users can import an existing Raycast v1 setup. If skipped, `Migrate from Raycast v1` or `Import Settings and Data` can rerun it. [Raycast v2](https://www.raycast.com/new)
- Raycast v2.0 changelog (25 August 2026): v2 replaces v1; users are guided through the update; if v1 data was not imported, they can do so during the update; some permissions may need to be authorized again. [Raycast changelog 2.0](https://www.raycast.com/changelog/macos/2-0)
- Official Quickstart is a post-install guide, not a first-run screen list: press the hotkey and search; Action Panel `⌘ K`; create a Quicklink; set a command hotkey; try Quick AI / AI Chat; install a Store extension; then try Clipboard History, Calculator, Emoji, Snippets, and Window Management over the next few days. [Raycast Quickstart](https://manual.raycast.com/quickstart)
- Official manual: on first launch Raycast requests permission to scan the home folder; skipping that still prompts later when Search Files is opened. Search Menu Bar Items and Switch Windows need Accessibility and Raycast prompts on first launch if missing. Screenshots need file access and Raycast prompts on first launch if missing. [Raycast manual dump, llms-full.txt](https://manual.raycast.com/llms-full.txt)
- Page Flows lists a recorded Raycast onboarding with welcome slides, newsletter opt-in, welcome guide, calendar/contact permission steps, and later Account login/signup screens. The page does not date the recording, so it should not be treated as a 2026 first-run capture. [Page Flows Raycast](https://pageflows.com/post/desktop-web/onboarding/raycast/)

**Alfred**
- Alfred 6 first launch shows a Getting Started screen covering Powerpack activation, backup/migration of existing preferences, and required permissions. Powerpack can be skipped. If no previous Alfred is found, migration is skipped with an explicit message. [Alfred Onboarding & Migration](https://www.alfredapp.com/help/getting-started/migration/)
- After onboarding, Preferences pop up so the user can launch at login, set the hotkey (default `⌥ Space`), and choose locale. [Alfred Installing](https://www.alfredapp.com/help/getting-started/install/)
- Official “first 5 minutes” guide is a web tutorial, not an in-app slideshow: set hotkey and location, launch an app, search a file, try web searches, create a custom search. [Alfred First 5 Minutes](https://www.alfredapp.com/help/getting-started/first-5-minutes/)
- Using `⌘ Space` is documented as troubleshooting, not as a first-run Replace Spotlight button. The user must free Spotlight, Input Sources, Dictation, and other apps first. [Alfred Cmd+Space](https://www.alfredapp.com/help/troubleshooting/cmd-space/)

**LaunchBar and other Spotlight alternatives**
- Official LaunchBar Getting Started has no setup wizard: press Command-Space or tap a modifier, type an abbreviation, press Return. The default index already includes applications, contacts, bookmarks, and more. [LaunchBar Getting Started](https://www.obdev.at/resources/launchbar/help/GettingStarted-2.html)
- Official LaunchBar Configuration: “Usually there’s no need at all to do any configuration in order to get started.” [LaunchBar Configuration](https://obdev.at/resources/launchbar/help/Configuration.html)
- A 2026 launcher roundup describes LaunchBar as usable after a 30-day trial with occasional pause reminders, and notes a steeper learning curve than Raycast. It does not describe first-run screens. [FileMinutes 2026 launchers](https://www.fileminutes.com/blog/best-spotlight-alternatives-for-mac-5-launchers-compared/)
- Qwerky’s December 2026 MacRumors post says first launch offers Replace Spotlight (`Cmd+Space`) or keep Spotlight and use `Shift+Cmd+Space`. [MacRumors Qwerky](https://forums.macrumors.com/threads/qwerky-a-keyboard-launcher-for-macos-in-the-spirit-of-quicksilver.2496862/)
- Lodestar’s README says first launch opens a short welcome window: pick shortcut, grant permissions, try a live tour; then `⌥ Space` or the menu-bar star. Accessibility is needed for paste/emoji/lock; Automation is requested the first time a command such as Empty Trash is used. [Lodestar GitHub](https://github.com/leoAnimesh/lodestar)

**CleanShot X**
- Official FAQ: CleanShot Cloud is not required to use the app; it is only for screenshot uploading. No standalone trial; 30-day money-back guarantee. [CleanShot FAQ](https://cleanshot.com/faq)
- CleanShot changelog 2.7 (2019): “Improved welcome screen instructions” and “Fixed bug with Screen Recording permission alert.” This confirms a welcome screen existed; it does not describe 2026 first-run screens. [CleanShot changelog](https://cleanshot.com/changelog)
- A 2022 Podfeet review says first launch asks whether CleanShot should be the default screenshot tool; if yes, it tells the user to uncheck macOS screenshot shortcuts, after which the same shortcuts work in CleanShot. [Podfeet CleanShot](https://www.podfeet.com/blog/2022/04/cleanshot-x/)
- A November 2026 hands-on test on macOS 27.2 found CleanShot has no switch that replaces macOS screenshot shortcuts. The tester had to disable macOS screenshot shortcuts, then assign Shift-Command-4/3/5 in CleanShot Settings. That test took 16 steps. [Wada Digital Lab CleanShot review](https://en.wadadigitallab.com/blog/cleanshot-x-review)
- A May 2026 design essay argues CleanShot’s well-explained Settings act as onboarding: grouping, status-aware hints, shortcut previews, and a “molly guard.” The author contrasts this with flying tooltip tours. [Unsung, CleanShot onboarding via settings](https://unsung.aresluna.org/cleanshots-onboarding-via-settings/)
- The Sweet Setup’s 2022 CleanShot piece focuses on the post-capture Quick Access Overlay (pin, annotate, copy, save, upload), not a first-run wizard. [The Sweet Setup CleanShot](https://thesweetsetup.com/take-better-screenshots-with-cleanshot-x/)

**Bartender**
- Official Bartender 7 blog (14 September 2026): Screen Recording is fully optional; without it Bartender shows app icons instead of snapshots. Four-week trial for new users. [Meet Bartender 7](https://www.macbartender.com/Bartender7/Blog/meet-bartender-7/)
- Bartender 7.1.0 release notes: first-launch option to import Bartender 6 presets and menu bar layout, including spacers and item order; Bartender reports anything that cannot be brought across. [Bartender 7 release notes](https://www.macbartender.com/Bartender7/release_notes/)
- Bartender 7.2.0 added a Settings Privacy section with the same permission explanations previously only shown in onboarding. [Bartender 7 release notes](https://www.macbartender.com/Bartender7/release_notes/)
- Bartender 7.0.4: onboarding permissions helper guidance was updated to make setup easier to finish; Layout page gained a Grant Access button when access is missing. [Bartender 7 release notes](https://www.macbartender.com/Bartender7/release_notes/)
- A November 2026 Bartender 7 review (tested 7.2.0 on macOS 27.2) says setup takes a couple of minutes: Accessibility is requested and explained; Screen Recording is optional; then the user picks On-Demand (recommended) or Live layout mode, changeable later. The review is marked as published in partnership with Bartender. [Apple Scoop Bartender 7](https://applescoop.org/story/bartender-7-review-mac-menu-bar)
- Setapp’s Bartender setup guide, last updated 19 November 2026, still tells Setapp users to enable both Screen Recording and Accessibility, then choose layout mode. That conflicts with Bartender 7’s official “Screen Recording optional” claim and may describe an older Setapp build. [Setapp Bartender setup](https://setapp.com/app-reviews/organize-mac-menu-bar-with-bartender)
- Older official Bartender 5 permission page: Screen Recording was required on first use; Accessibility was required to move items. [Bartender Permissions](https://www.macbartender.com/Bartender5/PermissionInfo/)

**Linear (Mac)**
- Official Linear docs: desktop app is recommended for OS notifications, Dock badge, fewer shortcut conflicts, and tabs. Nearly all functionality, including offline mode, is also on the web. No Mac-specific first-run wizard is documented. [Linear Download](https://linear.app/docs/get-the-app)
- A 5 November 2026 Linear onboarding teardown recorded web signup, not the Mac app: Google/email/SAML; emailed code; workspace name/URL/region; skippable profile, invites, GitHub, Slack, and newsletter screens; then a workspace seeded with four starter issues. No tour or modal covers the product. [UserOnboarding Academy Linear](https://useronboarding.academy/onboarding-teardowns/linear)
- Linear’s command menu is `⌘ K` after the workspace is open. Official Linear docs do not describe a first-launch command-menu tutorial. [Linear command menu changelog](https://linear.app/changelog/2019-12-18-new-command-menu)

**Arc and Dia**
- Popular Science (8 August 2023): Arc first launch requires a free Arc account (name, email, password). Then optional import from Chrome, Edge, Safari, Firefox, or Opera (“Do this later” available); accent color; pick frequent web apps and sign in; toggle ad blocker; receive an Arc card. [Popular Science Arc](https://www.popsci.com/diy/arc-browser-tips/)
- OS X Daily (3 March 2024): first launch has audio, a splash screen, and a setup process including mandatory Arc account signup. Import and content-blocker toggle are offered. [OS X Daily Arc](https://osxdaily.com/2024/03/03/arc-browser-web-browser-reimagined/)
- gHacks (26 July 2023): Arc cannot be used without signing in; the reviewer could not even maximize the window or open settings before creating an account. [gHacks Arc](https://www.ghacks.net/2023/07/26/arc-browser-is-now-available-for-all-mac-users-windows-version-in-the-works/)
- Dia’s official post-download page: enter email and create a password; import is optional and can be done later via Dia > Import from Another Browser; then try Chat. [Dia download thanks](https://www.diabrowser.com/download/thanks)
- A 25 October 2026 Dia 1.53.0 first-run write-up on macOS 27 lists 12 screens: work email; create Atlassian account; 6-character email code; password and name; optional import (Chrome or Safari shown; Skip Importing available); Atlassian auto-connect notice; optional Slack/Google login; theme and tab placement; pin favorites; privacy toggles; default browser/Dock/login-item choices; terms. Email was required before “Let’s go” worked. [Dia initial setup notes](https://tech.gadget-kazuki.com/p/dia-browser-initial-setup)

**Superhuman**
- The Verge (2020, updated 2024): early Superhuman required waitlist, a long workflow questionnaire, possible rejection, then a mandatory ~30-minute onboarding call before the Mac app could be used. [The Verge Superhuman](https://www.theverge.com/21299681/superhuman-email-app-review-price-gmail-iphone-mac)
- Gaurav Vohra (April 2025): Superhuman later moved to self-serve. First self-serve version required Enter to start and taught j/k navigation. Later version prioritized Inbox Zero keys e and h. Checklists, tooltips, and timed nudges had no activation impact. Full-screen panels before the main product raised completion from 30% to over 98%. “Get Me To Zero” interrupts just before the real inbox. [Gaurav Vohra / First Round](https://substack.gauravvohra.com/p/obsessing-over-onboarding-for-10)
- A March 2026 teardown says self-serve Superhuman drops the user into a synthetic practice inbox of fake emails before real mail. [Merge Superhuman/Dia teardown](https://merge.rocks/blog/we-analysed-the-onboarding-experience-of-dia-superhuman-more-heres-what-makes-users-stay)
- UserOnboarding.ai notes (collected 16 November 2026) cite First Round screens: “Welcome to Superhuman … Let's master some shortcuts” with an ONWARDS / hit enter button; a Get Started checklist including Activate Superhuman AI; and “Welcome to your Inbox — Get me to Zero!” with “Do this later.” Page Flows (~2022) shows plan choice and checkout before product use, then a 5-minute practice inbox. [UserOnboarding.ai Superhuman](https://useronboarding.ai/companies/superhuman)
- A June 2026 getting-started guide says Superhuman Mail on Mac is a native app; after signing in with Google or Microsoft, Cmd+K can book optional 1:1 onboarding. [Email Tools Superhuman guide](https://email-tools.me/posts/how-to-use-superhuman/)
- Superhuman’s official help now points new users to a 2-minute Mail Tour, videos, weekly webinars, and self-paced Academy courses. [Superhuman Learn Mail](https://help.superhuman.com/hc/en-us/articles/46005744375437-Learn-Superhuman-Mail)

**Notion Calendar / Cron**
- Original Cron setup docs: download the Mac app; create an account at cron.com; sign up with a Google account. [Cron Setting up](https://cronhq.notion.site/Setting-up-Cron-a17f5506104348608d2049b5706279b9)
- Original Cron Google sign-in docs: Cron never sees the Google password; several Google calendar/contact permissions are required; checking all boxes is only necessary on first login. [Cron Google sign-in](https://cronhq.notion.site/Google-sign-in-to-Cron-83e92f0039ac44c5a19f379e5e288833)
- Engadget (17 January 2024): Notion Calendar launched as Cron rebranded; setup required a one-time Google Calendar sign-in; Outlook and iCloud were not supported at launch. [Engadget Notion Calendar](https://www.engadget.com/notion-turns-its-cron-acquisition-into-an-integrated-calendar-app-215644220.html)
- A January 2024 Notion Calendar walkthrough: desktop app prompts “Sign in with Google”; after sign-in, a right-panel “Welcome to Notion Calendar” five-step walkthrough appears. [Notion Mastery](https://notionmastery.com/syncing-notion-calendar-event-views-with-notion-calendar/)
- Current official Notion Calendar getting-started guide lists five steps: download desktop app; enable event notifications (including menu-bar countdown); connect Google or iCloud accounts; link Notion workspace; add Notion databases. It also says sign in with a Notion account. [Notion Calendar getting started](https://www.notion.com/help/guides/getting-started-with-notion-calendar)
- Current official account help: Notion Calendar works with Google, iCloud, and Outlook. Signing up creates a Notion account if needed. After signup, integrate at least one calendar. iCloud requires an Apple app-specific password. [Create a Notion Calendar account](https://www.notion.com/help/create-a-notion-calendar-account)

**Things**
- Cultured Code (May 2017): on first open, Things asks whether to create a tutorial project; they recommend answering Yes on each device. [Meet the All-New Things](https://culturedcode.com/things/blog/2017/05/meet-the-all-new-things/)
- Official support: the first-launch tutorial project is “Meet Things Mac”; it can be recreated later via Help → Create Tutorial Project. [Things tutorial project](https://culturedcode.com/things/support/articles/2803553/)
- A May 2026 Things review: no sign-up or email is required to start; first use shows a brief feature tour and offers an introductory project with basic and optional advanced lists. [Cloudwards Things review](https://www.cloudwards.net/things-review/)
- Things Cloud is created later in Settings, not required to use the local app. [Things Cloud account](https://culturedcode.com/things/support/articles/1481195/)
- Quick Entry (`Ctrl Space`) is enabled by default and usable immediately after install. Quick Entry with Autofill is a later Settings opt-in that requires a Helper app. [Things Quick Entry](https://culturedcode.com/things/support/articles/2249437/)

**Fantastical**
- Official Mac Getting Started: first open prompts sign-up for a Flexibits Account to manage subscription and sync calendar sets, templates, notifications, weather, and more. After signup, an account key is shown. Calendar accounts are added in Settings > Accounts. [Fantastical Getting Started](https://flexibits.com/fantastical/help/getting-started)
- Official shortcut help: Mini Window default is Control-Option-Space, changeable in Settings > General. This is documented as a later setup step, not as a first-run wizard step. [Fantastical shortcut](https://flexibits.com/fantastical/help/customize-your-shortcut)
- Official FAQ: iCloud/Google/Exchange accounts must be added directly to Fantastical. On My Mac calendars need Calendars and Reminders permission, plus local Calendar sync in Settings. Contacts is needed for birthdays and invitations. Menu-bar icon can be missing unless allowed in System Settings > Menu Bar. [Fantastical FAQ](https://flexibits.com/fantastical/faq)
- A January 2024 independent note: Fantastical 3 asked for a free Flexibits account even without a subscription; the Mac app still worked without creating one, and free mode covered most features the author used. [matchbery Fantastical](https://matchbery.weebly.com/blog/fantastical)
- A 2020/2023 calendar.com guide says Fantastical asks the user to register and to grant calendar/task permissions, and that those prompts can be skipped. The page mixes Mac and iOS details. [calendar.com Fantastical](https://www.calendar.com/fantastical/)
- Shotik’s 29 June 2026 Fantastical teardown records 7 steps: sign up, account security key, email verification, unified permission priming, system permission prompts, soft paywall, post-subscription welcome. The page does not state Mac vs iOS. [Shotik Fantastical](https://shotik.app/teardowns/fantastical-calendar)

**Similar Mac utilities used as comparison**
- Shottr official KB: Screen Recording and Accessibility are both needed; Shottr asks on first launch. Screen Recording captures; Accessibility sends scroll events for scrolling capture. [Shottr scrolling capture](https://shottr.cc/kb/scrollingcapture)
- Shottr FAQ: a splash window appears at start unless Settings > Advanced > Don’t show splash is checked. [Shottr FAQ](https://shottr.cc/kb/faq)
- Paste official help: first launch has a short setup for how to open Paste, how much history to keep, and macOS/app integration. Default shortcut is Shift-Command-V. Accessibility is requested later, when the user first tries to paste into another app. Without it, Paste still works by copying back to the clipboard. [Paste on Mac](https://pasteapp.io/help/paste-on-mac); [Paste direct paste](https://pasteapp.io/help/paste-directly-to-other-applications)
- Mimestream official onboarding: 14-day trial with no credit card; add Gmail accounts; optional Personal/Work profile; Request Access for notifications; optional mailing list. [Mimestream getting started](https://mimestream.com/help/getting-started)
- Rectangle community/docs: first launch prompts Accessibility; without it windows cannot be moved. Tom’s Guide also describes a shortcut-set choice (Recommended vs Spectacle). [Rectangle GitHub](https://github.com/rxhanson/rectangle); [Tom’s Guide Rectangle](https://www.tomsguide.com/how-to/use-this-awesome-trick-to-get-window-snapping-on-your-mac)
- Keyboard Maestro wiki: first launch shows a Welcome window with a tutorial; example macros are included; Accessibility is required for many features. [Keyboard Maestro Tour](https://wiki.keyboardmaestro.com/manual/Tour); [Keyboard Maestro Accessibility](https://wiki.keyboardmaestro.com/assistance/Accessibility_Permission_Problem)
- Ice release notes: 0.2.3 improved the permissions interface for onboarding; 0.11.12 added limited mode without Screen Recording. [Ice release notes](https://jordanbaird.github.io/ice-releases/ReleaseNotes.html)
- Hidden Bar macOS 27 manual: Accessibility is required to see icon positions; without it the bar stays expanded. First launch of the direct build can offer import from the App Store version. [Hidden Bar manual](https://github.com/dwarvesf/hidden/blob/develop/docs/MANUAL.md)

### Inferences
- Raycast’s first-run quality bar is a short, skippable, rerunnable walkthrough that forces the launch hotkey and the permissions needed for core features, then drops the user into the real launcher with suggestions. Peers that match this pattern most closely are Alfred, Paste, and Bartender 7.
- CleanShot’s first-run story is less settled in 2026 sources: older reviews describe a default-screenshot-tool prompt; a 2026 test found shortcut takeover is still a manual System Settings job. Treat Podfeet’s 2022 sequence as historical unless a 2026 first-run capture is obtained.
- Linear’s Mac first-run is likely the same account/workspace flow as the web app, because Linear documents the desktop app as the same product with OS notifications. That is an inference from official docs, not a Mac-app screen capture.
- Fantastical’s Mac first-run is account-prompted, but independent 2024 reporting says the Mac app can still be used without the account. Shotik’s 7-step flow should not be assumed to be the Mac flow.

### Gaps
- No 2026 official Raycast page was found that lists every current first-run screen in order. The dedicated `/getting-started` manual URL returned 404.
- No official CleanShot getting-started page was found. First-run screen order for CleanShot 5.x is not documented in fetched official sources.
- No Mac-app-specific Linear first-launch capture was found.
- No 2025–2026 MacStories, Six Colors, or Daring Fireball piece was found that evaluates first-run onboarding quality for these apps. MacStories Things 3 (2017) praises design, not first-run screens. Six Colors (2023) discusses whether launchers are needed, not onboarding. Daring Fireball’s 2021 Raycast link praises speed and extensibility, not first-run.
- Shotik’s Fantastical teardown does not name the platform.
- Setapp’s November 2026 Bartender guide may be stale relative to Bartender 7.

## Which of these feel closest to Raycast's quality bar, and why?

### Takeaway
Among sourced peers, Alfred, Bartender 7, Paste, and Things come closest to Raycast’s first-run bar: local value first, explained permissions, a hotkey or menu-bar presence, and learning inside the real product. Superhuman matches Raycast on interactive first success, but only after an account/paywall. Arc, Dia, Linear, and Notion Calendar put identity and import ahead of the product.

### Cited Findings
- Raycast CEO Thomas Paul Mann said early onboarding required login; the first user asked why; Raycast removed login because nothing technically required it, and login is required only when technically required. [Changelog Interviews #587](https://changelog.com/podcast/587)
- Raycast’s 2021 blog: “We don’t require a login to use Raycast.” Onboarding hints the Send Feedback command. [Raycast feedback blog](https://www.raycast.com/blog/feedback)
- The Verge (2022): Raycast looks more modern than Alfred and is loaded with free features; first-time use can be overwhelming because of how many suggestions appear. The reviewer bounced off Raycast earlier because of complexity, then needed an hour or two of focused learning. [The Verge](https://www.theverge.com/23170431/raycast-how-to-macos-search-extensions-alfred-spotlight)
- Alfred’s official first-run is a Getting Started assistant plus Preferences, then a documented first-five-minutes path: hotkey, launch an app, find a file. Powerpack is skippable. [Alfred migration](https://www.alfredapp.com/help/getting-started/migration/); [Alfred first 5 minutes](https://www.alfredapp.com/help/getting-started/first-5-minutes/)
- Bartender 7 explains why Accessibility is needed, makes Screen Recording optional, and asks one product decision (On-Demand vs Live). Permission explanations later moved into Settings. [Apple Scoop Bartender 7](https://applescoop.org/story/bartender-7-review-mac-menu-bar); [Bartender 7 release notes](https://www.macbartender.com/Bartender7/release_notes/)
- Paste’s first launch configures shortcut, history length, and integration; Accessibility is deferred until the first paste into another app, and the app remains usable without it. [Paste on Mac](https://pasteapp.io/help/paste-on-mac); [Paste direct paste](https://pasteapp.io/help/paste-directly-to-other-applications)
- Things starts with no account, a brief tour, and an optional tutorial project made of real tasks. Quick Entry works immediately. [Cloudwards Things](https://www.cloudwards.net/things-review/); [Things Quick Entry](https://culturedcode.com/things/support/articles/2249437/)
- Superhuman’s self-serve flow is interactive and opinionated, but Page Flows (~2022) shows plan/checkout before the practice inbox, and 2020–2022 reviews describe waitlist plus mandatory call. [UserOnboarding.ai Superhuman](https://useronboarding.ai/companies/superhuman); [IT Pro Superhuman](https://www.itpro.com/network-internet/email-providers/367893/superhuman-review)
- Arc required an account before any use, including settings. Reviewers praised animation and import, and called the account wall annoying. [gHacks Arc](https://www.ghacks.net/2023/07/26/arc-browser-is-now-available-for-all-mac-users-windows-version-in-the-works/); [Theo Stowell Arc review](https://medium.com/@theostowell/arc-browser-review-love-browsing-the-internet-again-afa4ee182aad)
- Linear’s 2026 web onboarding is polished and skippable after signup, but signup is mandatory and integrations appear before the user’s own first issue. [UserOnboarding Academy Linear](https://useronboarding.academy/onboarding-teardowns/linear)
- CleanShot is praised for post-capture overlay and Settings quality, not for a Raycast-like guided first success. A 2026 test found shortcut takeover still takes many System Settings steps. [Unsung](https://unsung.aresluna.org/cleanshots-onboarding-via-settings/); [Wada CleanShot](https://en.wadadigitallab.com/blog/cleanshot-x-review)
- LaunchBar’s official stance is zero configuration, which is fast for experts and thin for newcomers. A 2026 roundup calls the learning curve steeper than Raycast. [LaunchBar Configuration](https://obdev.at/resources/launchbar/help/Configuration.html); [FileMinutes](https://www.fileminutes.com/blog/best-spotlight-alternatives-for-mac-5-launchers-compared/)

### Inferences
- Closest to Raycast’s quality bar on first-run mechanics: Alfred (launcher peer), Bartender 7 (permission explanation + optional scary permission), Paste (defer Accessibility until needed), Things (sample project in the real UI).
- Superhuman is the closest on teaching a new interaction model, but its account/paywall and email-specific practice inbox are a different product category.
- Arc/Dia first-run craft is high, but the mandatory account is the opposite of Raycast’s no-login Mac launcher.
- CleanShot is a strong Mac utility with a weaker documented first-run than Raycast: permission and shortcut takeover are the real onboarding, and 2026 sources disagree on how much of that is guided.
- “Feel” is inferred from documented sequences and reviewer comments. No source ranked these apps against Raycast on onboarding quality.

### Gaps
- No independent 2023–2026 review was found that explicitly scores first-run onboarding across Alfred, Raycast, CleanShot, Bartender, Linear, Arc, Superhuman, Notion Calendar, Things, and Fantastical.
- No source was found in which MacStories, The Sweet Setup, Six Colors, or Daring Fireball names a peer as matching Raycast’s onboarding quality.

## Common sequence: welcome → permissions → hotkey → import → first success?

### Takeaway
There is no single peer sequence. Launchers tend to do welcome → hotkey → permissions → first search. Menu-bar utilities tend to do permissions → one product choice → first use. Account apps tend to do sign-in → import/connect → product. Import is common for browsers, calendars, and version upgrades, and uncommon for first-time launcher installs.

### Cited Findings
- Raycast first-run sources describe welcome/setup, hotkey (including Replace Spotlight), then permissions such as Accessibility. [Medium Raycast](https://medium.com/@b6pzeusbc54tvhw5jgpyw8pwz2x6gs/using-raycast-001-introduction-installation-9dd58eea8836); [The Verge](https://www.theverge.com/23170431/raycast-how-to-macos-search-extensions-alfred-spotlight)
- Alfred 6: Powerpack (skippable) → migrate preferences if found → permissions → setup complete → Preferences for hotkey/login/locale. [Alfred migration](https://www.alfredapp.com/help/getting-started/migration/); [Alfred install](https://www.alfredapp.com/help/getting-started/install/)
- LaunchBar: no welcome/permission/hotkey wizard in official Getting Started; Command-Space is assumed. [LaunchBar Getting Started](https://www.obdev.at/resources/launchbar/help/GettingStarted-2.html)
- Bartender 7: permissions with explanation → layout mode → menu-bar use. Import of Bartender 6 layout is a first-launch option for upgraders. [Apple Scoop](https://applescoop.org/story/bartender-7-review-mac-menu-bar); [Bartender 7.1.0 notes](https://www.macbartender.com/Bartender7/release_notes/)
- CleanShot: permission first, then shortcut assignment. 2022 review described a default-tool prompt; 2026 test described manual shortcut takeover. [Podfeet](https://www.podfeet.com/blog/2022/04/cleanshot-x/); [Wada](https://en.wadadigitallab.com/blog/cleanshot-x-review)
- Arc: account → import (skippable) → color → web apps → ad blocker → Arc card → browser. [Popular Science](https://www.popsci.com/diy/arc-browser-tips/)
- Dia: account → optional import → optional app connections → appearance → privacy → default-browser choices. [Dia setup notes](https://tech.gadget-kazuki.com/p/dia-browser-initial-setup); [Dia thanks](https://www.diabrowser.com/download/thanks)
- Linear: sign-in → workspace → skippable setup screens → seeded issues → first issue. [UserOnboarding Academy](https://useronboarding.academy/onboarding-teardowns/linear)
- Notion Calendar: download → sign in → notifications → connect calendars → link Notion → add databases. [Notion getting started](https://www.notion.com/help/guides/getting-started-with-notion-calendar)
- Things: brief tour → optional tutorial project → use the app. Cloud account is later. [Cloudwards](https://www.cloudwards.net/things-review/); [Things Cloud](https://culturedcode.com/things/support/articles/1481195/)
- Paste: short first-launch setup for shortcut/history/integration; Accessibility later on first paste. [Paste on Mac](https://pasteapp.io/help/paste-on-mac)
- Mimestream: trial → add Gmail → profile → notifications → mailing list. [Mimestream](https://mimestream.com/help/getting-started)
- Raycast v2 and Bartender 7.1 and Hidden Bar all offer import/migration on first launch for existing users. [Raycast v2](https://www.raycast.com/new); [Bartender 7.1.0](https://www.macbartender.com/Bartender7/release_notes/); [Hidden Bar manual](https://github.com/dwarvesf/hidden/blob/develop/docs/MANUAL.md)

### Inferences
- The assignment’s sequence is a useful composite, not a documented industry standard. Hotkey belongs early for launchers and Things/Fantastical; it is secondary for Bartender, CleanShot, and Linear.
- “First success” for launchers is launching an app. For CleanShot/Shottr it is a first capture. For Things it is adding a to-do or completing a tutorial task. For Superhuman it is practicing Inbox Zero in a fake inbox. For Linear it is opening or creating an issue.
- Import is most justified when the user already has data (browser, calendar, previous app version). Forcing import on a brand-new user is not the launcher pattern.

### Gaps
- Fantastical Mac first-run order after the account prompt is not fully documented in official Mac help.
- CleanShot 5.x first-run order is not officially documented.
- Linear Mac first-run order is not separately documented from web.

## What do they defer until later vs force on first launch?

### Takeaway
Strong Mac utilities force only what is required for the first useful action, and defer account, cloud, advanced permissions, and power features. Account-native products force sign-in. Several apps still force a permission wall because the core feature cannot work without it.

### Cited Findings
- Raycast: core launcher works without a web account. Cloud Sync requires a signed-in Pro account. Home-folder access can be skipped and is requested later by Search Files. [Raycast FAQ](https://www.raycast.com/faq); [Raycast Cloud Sync](https://manual.raycast.com/cloud-sync); [Raycast manual](https://manual.raycast.com/llms-full.txt)
- Alfred: Powerpack is skippable on first launch. Hotkey, login item, and locale appear in Preferences after onboarding. `⌘ Space` replacement is deferred to a troubleshooting page. [Alfred migration](https://www.alfredapp.com/help/getting-started/migration/); [Alfred install](https://www.alfredapp.com/help/getting-started/install/); [Alfred Cmd+Space](https://www.alfredapp.com/help/troubleshooting/cmd-space/)
- CleanShot: Cloud account is optional. Microphone is requested when audio recording is enabled, not necessarily on first launch. [CleanShot FAQ](https://cleanshot.com/faq); [CleanShot changelog microphone freeze fix](https://cleanshot.com/changelog)
- Bartender 7: Screen Recording is optional. Full Disk Access is not required. Layout mode can be changed later. Import of Bartender 6 is offered, not required. [Meet Bartender 7](https://www.macbartender.com/Bartender7/Blog/meet-bartender-7/); [Bartender 7 notes](https://www.macbartender.com/Bartender7/release_notes/)
- Things: no account on first launch. Things Cloud, Helper/Autofill, and calendar access are later. Tutorial project is optional and recreatable. [Cloudwards](https://www.cloudwards.net/things-review/); [Things Cloud](https://culturedcode.com/things/support/articles/1481195/); [Things Quick Entry](https://culturedcode.com/things/support/articles/2249437/)
- Paste: Accessibility is deferred until first direct paste; history and browsing work without it. [Paste direct paste](https://pasteapp.io/help/paste-directly-to-other-applications)
- Fantastical: official help prompts account on first open; calendar accounts can be added later in Settings. Independent 2024 note says Mac app worked without the account. [Fantastical Getting Started](https://flexibits.com/fantastical/help/getting-started); [matchbery](https://matchbery.weebly.com/blog/fantastical)
- Notion Calendar: account and at least one calendar connection are part of getting started. Additional calendars, Notion workspaces, and databases can be added after. [Notion Calendar account](https://www.notion.com/help/create-a-notion-calendar-account)
- Arc: account is forced. Import can be deferred. [Popular Science](https://www.popsci.com/diy/arc-browser-tips/)
- Dia: account is forced. Import, Slack/Google login, and some privacy/default-browser choices can be skipped or changed. [Dia setup notes](https://tech.gadget-kazuki.com/p/dia-browser-initial-setup)
- Linear: account and workspace creation are forced. Profile, invites, GitHub, Slack, and newsletters can be skipped. [UserOnboarding Academy](https://useronboarding.academy/onboarding-teardowns/linear)
- Superhuman: payment/account and mailbox connection come before product use in Page Flows; Get Me To Zero can be deferred with “Do this later.” [UserOnboarding.ai](https://useronboarding.ai/companies/superhuman)
- Mimestream: trial and Gmail account are first-run; mailing list is optional. [Mimestream](https://mimestream.com/help/getting-started)
- Raycast Quickstart explicitly defers Clipboard History, Calculator, Emoji, Snippets, and Window Management to “the next few days.” [Raycast Quickstart](https://manual.raycast.com/quickstart)

### Inferences
- Forced first-launch items that reviewers accept are: the hotkey for a launcher, Screen Recording for a capture tool, Accessibility for a window/menu-bar tool, and calendar connection for a calendar app.
- Forced items reviewers punish are: account walls with no local value, unexplained Screen Recording, and integration screens before the user has done the core job.
- Microphone, Contacts, Calendar, Cloud, AI, and Store extensions are the usual deferrals.

### Gaps
- Whether current Fantastical Mac can skip the Flexibits account prompt is disputed between official help (“you’ll be prompted”) and a 2024 independent note (“worked just fine without”).
- Whether current Superhuman still requires checkout before the practice inbox was not confirmed by a 2026 first-run capture.

## How do they handle Accessibility / Screen Recording / Microphone / Calendar permissions?

### Takeaway
Good Mac utilities explain the permission in product language, request it when the feature needs it, and keep a recovery path in Settings. Capture and menu-bar tools still hit Screen Recording walls. Calendar apps split between macOS Calendar permission and direct account OAuth. Microphone is usually deferred until recording or dictation.

### Cited Findings
- Apple: Accessibility apps trigger an alert; the user must grant access in Privacy & Security. Apple’s warning text says Accessibility can expose contacts, calendar, and other information. [Apple Accessibility](https://support.apple.com/guide/mac-help/allow-accessibility-apps-to-access-your-mac-mh43185/mac)
- Apple: Calendar access can be full or add-only. [Apple Calendar access](https://support.apple.com/guide/mac-help/control-access-to-your-calendars-on-mac-mh43710/mac)
- Raycast troubleshooting: Accessibility is needed for hotkeys and snippet expansion (renamed Device Control and Data Access on macOS 27). Screen Recording is needed for window management. Microphone is needed for AI dictation. On macOS 26, menu-bar icon also needs System Settings → Menu Bar → Allow in the Menu Bar. [Raycast troubleshooting](https://manual.raycast.com/troubleshooting.md)
- A May 2026 Reddit comment on Raycast v2 asked why onboarding requires Accessibility rather than making it optional, calling the API too powerful if the user does not use window management. [r/raycastapp v2 thread](https://www.reddit.com/r/raycastapp/comments/1tculxb/raycast_v2_beta_is_out_now/)
- Alfred: first launch asks for permissions; General tab has Request Permissions. Full Disk Access for files/bookmarks; System & App Control (formerly Accessibility) for snippets and key events; Contacts; Automation requested by macOS when needed. Input Monitoring is a fallback if snippets fail. Golden Gate 27.3 made Full Disk Access and System & App Control more manual. [Alfred permissions](https://www.alfredapp.com/help/getting-started/permissions/)
- CleanShot: Screen Recording is required for capture. Microphone is optional and requested for voice recording. Changelog notes a freeze when asking for microphone permission, later fixed. On macOS 27.2, Auto-Scroll, Show Keystrokes, and Studio Mode asked for Device Control and Data Access. [CleanShot changelog](https://cleanshot.com/changelog); [Wada](https://en.wadadigitallab.com/blog/cleanshot-x-review); [corelock CleanShot permissions](https://corelock.net/mac-app-permissions/cleanshot-x)
- Bartender 5: Screen Recording required to read menu-bar item images; Accessibility required to move items. Purple menu-bar recording indicator cannot be hidden. [Bartender Permissions](https://www.macbartender.com/Bartender5/PermissionInfo/)
- Bartender 7: Screen Recording optional; Accessibility remains the core permission. Settings Privacy section explains each permission. [Meet Bartender 7](https://www.macbartender.com/Bartender7/Blog/meet-bartender-7/); [Bartender 7.2.0 notes](https://www.macbartender.com/Bartender7/release_notes/)
- Ice: Accessibility required; Screen Recording optional since limited mode. Developer says in-app explanation is simplified and could be clearer. Users reported Grant Permissions buttons failing on Sequoia, and that Screen Recording felt unexplained. [Ice 0.11.12](https://jordanbaird.github.io/ice-releases/ReleaseNotes.html); [Ice issue 598](https://github.com/jordanbaird/Ice/issues/598); [Ice issue 384](https://github.com/jordanbaird/Ice/issues/384)
- Shottr: Screen Recording for capture; Accessibility for scrolling. Permissions are tied to a specific app copy; launching from DMG/Downloads causes later failures. [Shottr scrolling capture](https://shottr.cc/kb/scrollingcapture); [Shottr FAQ](https://shottr.cc/kb/faq)
- Paste: Accessibility requested on first direct paste; explained as sending Command-V / Command-C only. On macOS 27.3+ the setting is System & App Protection Override, with a stronger macOS warning. [Paste direct paste](https://pasteapp.io/help/paste-directly-to-other-applications)
- Rectangle: Accessibility required to move windows; Screen Recording not needed for basic actions. [Rectangle GitHub](https://github.com/rxhanson/rectangle); [Glidrow Rectangle](https://glidrow.com/rectangle-mac-window-manager/)
- Keyboard Maestro: Accessibility required for Keyboard Maestro and Keyboard Maestro Engine; Input Monitoring can override Accessibility on modern macOS. [Keyboard Maestro Accessibility](https://wiki.keyboardmaestro.com/assistance/Accessibility_Permission_Problem)
- Things: basic Quick Entry works without a Helper. Autofill needs Things Helper because of sandboxing. A 2023 Reddit user reported repeated permission prompts with Helper/Autofill. [Things Helper](https://culturedcode.com/things/help/things-sandboxing-helper-things3/); [r/thingsapp](https://www.reddit.com/r/thingsapp/comments/14tp8u6/things_helper_w_autofill_on_mac_permissions/)
- Fantastical: local calendars need Calendars and Reminders permission; Contacts for birthdays/invitations. Cloud accounts are added with service credentials or OAuth, not only macOS Calendar permission. iCloud needs an app-specific password. [Fantastical FAQ](https://flexibits.com/fantastical/faq); [Fantastical Getting Started](https://flexibits.com/fantastical/help/getting-started)
- Notion Calendar / Cron: calendar access is via Google/iCloud/Outlook account authorization, not primarily macOS Calendar permission. Cron required checking Google permission boxes on first login. [Cron Google sign-in](https://cronhq.notion.site/Google-sign-in-to-Cron-83e92f0039ac44c5a19f379e5e288833); [Notion Calendar account](https://www.notion.com/help/create-a-notion-calendar-account)
- Sequoia added recurring Screen Recording re-prompts. Early betas were weekly and after reboot; before release this moved to about monthly, and reboot prompts were dropped. 15.1 reduced frequency for regularly used apps. TidBITS and MacRumors commenters called the “private window picker” wording cryptic. [9to5Mac Sequoia](https://9to5mac.com/2024/08/06/macos-sequoia-screen-recording-privacy-prompt/); [TidBITS](https://tidbits.com/2024/08/19/apple-reduces-excessive-sequoia-permission-requests-shifts-to-monthly/); [MacRumors 15.1](https://www.macrumors.com/2024/10/07/apple-screen-recording-popup-update/)
- Bartender was named by 9to5Mac as an app affected by Sequoia’s Screen Recording re-prompt even though it is not a screenshot tool. [9to5Mac](https://9to5mac.com/2024/08/06/macos-sequoia-screen-recording-privacy-prompt/)

### Inferences
- For a lecture-transcription Mac app, Microphone should be requested at the first recording action, with a one-sentence reason. Screen Recording should be requested only if system audio or screen capture is actually used. Accessibility should be requested only if a global hotkey or paste/control feature needs it.
- The Bartender 7 / Ice / Paste pattern is the strongest permission pattern in this set: explain why, allow a degraded mode when possible, and keep Grant Access in Settings.
- Recurring macOS Screen Recording prompts mean first-run permission success is not permanent. Recovery UI matters after day one.
- Calendar permission UX is easier when the app can use macOS Calendar, and harder when it requires service OAuth plus app-specific passwords.

### Gaps
- No fetched source documented Fantastical Mac’s exact first-launch Calendar/Reminders prompt sequence in 2025–2026.
- No fetched source documented whether current Raycast first-run requests Calendar, Contacts, Screen Recording, and Microphone all at once or only when those features are enabled.
- Exact macOS 26/27 Screen Recording re-prompt interval is not confirmed by Apple documentation in the fetched sources.

## Empty states, sample data, interactive tutorials vs slideshows?

### Takeaway
The strongest first-success patterns in this set are interactive and in-product: Superhuman’s practice inbox, Things’ tutorial project, Linear’s starter issues, Keyboard Maestro’s example macros and tutorial. Raycast uses a walkthrough plus a real search bar with suggestions. CleanShot and LaunchBar lean on using the real tool. Slideshow-only tours are not the praised pattern.

### Cited Findings
- Superhuman self-serve: practice inbox; keypress-gated steps; Inbox Zero celebration; later Get Me To Zero. Vohra: do > show > tell; tucked-away checklists were ignored. [Vohra](https://substack.gauravvohra.com/p/obsessing-over-onboarding-for-10); [Merge](https://merge.rocks/blog/we-analysed-the-onboarding-experience-of-dia-superhuman-more-heres-what-makes-users-stay)
- Things: optional tutorial project made of real tasks; Help menu can recreate it. Cloudwards: brief tour plus introductory project with basic and advanced lists. [Things tutorial](https://culturedcode.com/things/support/articles/2803553/); [Cloudwards](https://www.cloudwards.net/things-review/)
- Linear: four starter issues act as the checklist; first issue contains a welcome video and setup guides; no modal tour. Teardown criticizes that the user’s first real issue can land in Backlog and disappear from the Active tab. [UserOnboarding Academy](https://useronboarding.academy/onboarding-teardowns/linear)
- Raycast: Verge says the default screen suggests a walkthrough tutorial and shows suggestions. Quickstart tells users to practice in the real launcher over several days. [The Verge](https://www.theverge.com/23170431/raycast-how-to-macos-search-extensions-alfred-spotlight); [Raycast Quickstart](https://manual.raycast.com/quickstart)
- Alfred: first-five-minutes is a web guide; Preferences question-mark icons link to help. No sample-data project is documented. [Alfred Getting Started](https://www.alfredapp.com/help/getting-started/); [Alfred first 5 minutes](https://www.alfredapp.com/help/getting-started/first-5-minutes/)
- Keyboard Maestro: Welcome window, tutorial that highlights UI, example macros in the Macros window. [Keyboard Maestro Tour](https://wiki.keyboardmaestro.com/manual/Tour)
- CleanShot: Unsung praises Settings as a stroll-through welcome, not tooltip flyovers. Sweet Setup praises the post-capture overlay as the first useful moment. [Unsung](https://unsung.aresluna.org/cleanshots-onboarding-via-settings/); [Sweet Setup](https://thesweetsetup.com/take-better-screenshots-with-cleanshot-x/)
- LaunchBar: official first steps are three actions in the real input window. [LaunchBar Getting Started](https://www.obdev.at/resources/launchbar/help/GettingStarted-2.html)
- Dia official: first success is visiting a site and using Chat; Skills are preloaded. [Dia thanks](https://www.diabrowser.com/download/thanks)
- Arc: first-run is a setup slideshow plus import/personalization, then the real browser. Reviewers praised animation; OS X Daily compared it to booting a foreign OS. [Popular Science](https://www.popsci.com/diy/arc-browser-tips/); [OS X Daily](https://osxdaily.com/2024/03/03/arc-browser-web-browser-reimagined/)
- Notion Calendar: a five-step Welcome walkthrough in the right panel after sign-in. [Notion Mastery](https://notionmastery.com/syncing-notion-calendar-event-views-with-notion-calendar/)
- Superhuman official 2026 help also offers videos, webinars, and Academy courses after or beside in-product learning. [Superhuman Learn Mail](https://help.superhuman.com/hc/en-us/articles/46005744375437-Learn-Superhuman-Mail)

### Inferences
- Sample data works when it is the same object the user will create later (Things tasks, Linear issues, Superhuman emails, Keyboard Maestro macros).
- A launcher’s empty state can be the real search field with suggestions, which is closer to Raycast than a fake workspace.
- For a transcription app, a short sample recording or a guided first capture is closer to Superhuman/Things than a multi-slide feature tour.
- CleanShot’s model—learn by taking a screenshot and using the overlay—fits capture tools better than a long wizard.

### Gaps
- No source described Fantastical Mac sample events or an interactive first-run tutorial.
- No source described Bartender sample hidden items beyond the live menu bar itself.
- Page Flows Raycast “welcome guide / checklist” is undated and may not match current v2.

## Account walls: which apps require sign-in before value, and how does that affect first-run?

### Takeaway
Local Mac utilities that feel closest to Raycast do not require an account before first value. Browsers, issue trackers, calendars, and paid email clients do. Account walls add steps, create privacy objections, and delay the first useful action even when later onboarding is polished.

### Cited Findings
- Raycast FAQ: no web account required. Changelog interview: login was removed after first-user pushback. [Raycast FAQ](https://www.raycast.com/faq); [Changelog #587](https://changelog.com/podcast/587)
- Alfred: free app; Powerpack is a license, skippable on first launch. No account wall is documented. [Alfred Getting Started](https://www.alfredapp.com/help/getting-started/)
- LaunchBar: official Getting Started has no account step. [LaunchBar](https://www.obdev.at/resources/launchbar/help/GettingStarted-2.html)
- CleanShot: Cloud account not required. [CleanShot FAQ](https://cleanshot.com/faq)
- Things: Cloudwards says no sign-up or email is required to start. Things Cloud is optional and later. [Cloudwards](https://www.cloudwards.net/things-review/); [Things Cloud](https://culturedcode.com/things/support/articles/1481195/)
- Shottr: a 2026 review says download from shottr.cc needs no account. [Bitdoze Shottr](https://www.bitdoze.com/shottr-mac-screenshot-tool/)
- Arc: account required before use. gHacks called this a hurdle no other browser imposed. OS X Daily commenters refused to create another account. [gHacks](https://www.ghacks.net/2023/07/26/arc-browser-is-now-available-for-all-mac-users-windows-version-in-the-works/); [OS X Daily](https://osxdaily.com/2024/03/03/arc-browser-web-browser-reimagined/)
- Dia: official flow starts with email and password. October 2026 first-run notes say Let’s go stayed disabled until an email was entered. [Dia thanks](https://www.diabrowser.com/download/thanks); [Dia setup notes](https://tech.gadget-kazuki.com/p/dia-browser-initial-setup)
- Linear: no product use before sign-in and workspace creation. [UserOnboarding Academy](https://useronboarding.academy/onboarding-teardowns/linear)
- Notion Calendar: sign-in required; signup can create a Notion account. [Notion Calendar account](https://www.notion.com/help/create-a-notion-calendar-account)
- Cron: Google account required. [Cron setup](https://cronhq.notion.site/Setting-up-Cron-a17f5506104348608d2049b5706279b9)
- Superhuman: historically waitlist + payment + call; later self-serve still paid-first in Page Flows notes. 2026 guide: sign in with Google or Microsoft. [The Verge](https://www.theverge.com/21299681/superhuman-email-app-review-price-gmail-iphone-mac); [UserOnboarding.ai](https://useronboarding.ai/companies/superhuman); [Email Tools](https://email-tools.me/posts/how-to-use-superhuman/)
- Fantastical: official first-open account prompt. Independent 2024 note: Mac app worked without the account. calendar.com: registration and permissions feel like hoops, but can be skipped. [Fantastical Getting Started](https://flexibits.com/fantastical/help/getting-started); [matchbery](https://matchbery.weebly.com/blog/fantastical); [calendar.com](https://www.calendar.com/fantastical/)
- Mimestream: trial first, no credit card; Gmail account required because the product is a Gmail client. [Mimestream](https://mimestream.com/help/getting-started)
- Bartender: trial, then paid license; no account wall is described in the fetched Bartender 7 first-run sources. [Meet Bartender 7](https://www.macbartender.com/Bartender7/Blog/meet-bartender-7/)

### Inferences
- For a local lecture-transcription Mac app, an account wall before the first recording would put it with Arc/Linear/Notion Calendar, not with Raycast/Alfred/Things/CleanShot.
- If cloud sync or sharing is optional, CleanShot’s model applies: license/cloud can exist without blocking local use.
- Fantastical shows a middle path: prompt for account, but keep a free local mode. Sources disagree on whether that skip still exists on current Mac builds.

### Gaps
- Current Fantastical Mac skippability of the Flexibits account prompt was not confirmed by a 2026 first-run capture.
- Whether Superhuman currently allows any product use before payment was not confirmed by a 2026 first-run capture.
- Linear Mac first launch was not captured separately from web signup.

## What onboarding mistakes do reviewers call out (too many screens, permission walls, unexplained prompts)?

### Takeaway
Reviewers and users call out account walls, unexplained Screen Recording, Accessibility requested before the user understands why, shortcut conflicts with Spotlight or macOS screenshots, too many setup screens before first value, and first-run flows that hide the result of the first action. Permission recovery after macOS updates is a recurring failure, not just a first-launch issue.

### Cited Findings
- Arc: mandatory account before any use, including settings; OS X Daily commenters refused another account. [gHacks](https://www.ghacks.net/2023/07/26/arc-browser-is-now-available-for-all-mac-users-windows-version-in-the-works/); [OS X Daily](https://osxdaily.com/2024/03/03/arc-browser-web-browser-reimagined/)
- Dia: October 2026 first-run notes say the UI stayed English on a Japanese Mac and Let’s go was blocked until email entry. A March 2026 design teardown, describing an earlier Dia beta, said Reddit users found personalization slightly intimidating and the intro animation too fast. Those two Dia accounts describe different builds and should not be merged. [Dia setup notes](https://tech.gadget-kazuki.com/p/dia-browser-initial-setup); [Merge Dia](https://merge.rocks/blog/we-analysed-the-onboarding-experience-of-dia-superhuman-more-heres-what-makes-users-stay)
- Raycast: Verge said first use can be overwhelming because of suggestion density. Reddit v2 user objected to required Accessibility. [The Verge](https://www.theverge.com/23170431/raycast-how-to-macos-search-extensions-alfred-spotlight); [r/raycastapp](https://www.reddit.com/r/raycastapp/comments/1tculxb/raycast_v2_beta_is_out_now/)
- Ice: users said Screen Recording felt unexplained and like a show-stopper; Grant Permissions buttons failed on Sequoia; settings text overstated the need for Screen Recording. [Ice issue 598](https://github.com/jordanbaird/Ice/issues/598); [Ice issue 384](https://github.com/jordanbaird/Ice/issues/384)
- Bartender: older versions required Screen Recording, which made people uneasy; Bartender 7 made it optional. Setapp’s still-current guide still lists Screen Recording as required, which can confuse users. [Meet Bartender 7](https://www.macbartender.com/Bartender7/Blog/meet-bartender-7/); [Setapp Bartender](https://setapp.com/app-reviews/organize-mac-menu-bar-with-bartender)
- CleanShot: 2026 test found no in-app switch to take over Shift-Command-4; takeover took 16 System Settings/app steps. Changelog records Screen Recording alert bugs and a microphone-permission freeze. [Wada](https://en.wadadigitallab.com/blog/cleanshot-x-review); [CleanShot changelog](https://cleanshot.com/changelog)
- Shottr: launching from DMG/Downloads binds permissions and login items to the wrong copy; macOS may keep asking for Screen Recording. [Shottr FAQ](https://shottr.cc/kb/faq)
- Fantastical: calendar.com said registration and permission prompts feel intrusive before use. A 2014 Mac review said setup was time-consuming because every calendar/reminder account needed permission. [calendar.com](https://www.calendar.com/fantastical/); [Yahoo Fantastical Mac review](https://www.yahoo.com/news/fantastical-mac-review-215341711.html)
- Linear: GitHub/Slack screens appear before any of the user’s own work; first created issue can vanish from the default Active view. [UserOnboarding Academy](https://useronboarding.academy/onboarding-teardowns/linear)
- Superhuman: early mandatory questionnaire could reject users; mandatory call delayed access. Vohra said tucked-away checklists were ignored and even obscured core functionality. [The Verge](https://www.theverge.com/21299681/superhuman-email-app-review-price-gmail-iphone-mac); [Vohra](https://substack.gauravvohra.com/p/obsessing-over-onboarding-for-10)
- Sequoia Screen Recording prompts: weekly then monthly re-prompts; wording about “private window picker” called cryptic by MacRumors commenters and TidBITS. [9to5Mac](https://9to5mac.com/2024/08/06/macos-sequoia-screen-recording-privacy-prompt/); [TidBITS](https://tidbits.com/2024/08/19/apple-reduces-excessive-sequoia-permission-requests-shifts-to-monthly/); [MacRumors](https://www.macrumors.com/2024/10/07/apple-screen-recording-popup-update/)
- Alfred: permissions can appear granted after a macOS upgrade or Time Machine restore and still fail; official recovery is `tccutil reset`. [Alfred permissions](https://www.alfredapp.com/help/getting-started/permissions/)
- Things Helper: Reddit user reported repeated permission prompts after granting access. [r/thingsapp](https://www.reddit.com/r/thingsapp/comments/14tp8u6/things_helper_w_autofill_on_mac_permissions/)
- Keyboard Maestro: users could not see Keyboard Maestro Engine in Accessibility, so the prompt kept returning. [Keyboard Maestro forum](https://forum.keyboardmaestro.com/t/sierra-10-13-3-setup-accessibility-but-km-does-not-see-that-i-have-done-so/9321)
- Unsung: tooltip tours “flying spastically around the screen” are contrasted unfavorably with CleanShot’s Settings. [Unsung](https://unsung.aresluna.org/cleanshots-onboarding-via-settings/)

### Inferences
- The mistakes most relevant to a lecture-transcription Mac app are: asking for Microphone/Screen Recording/Accessibility before explaining the recording job; requiring an account before the first transcript; colliding with a system hotkey; and leaving the user in System Settings with no in-app recovery.
- Too many screens is a real complaint for Arc/Dia/Linear-style setup, but Mac utilities more often fail on unexplained permissions than on slide count.
- A first success that disappears (Linear’s Backlog issue) is an onboarding bug even if the wizard itself is short.

### Gaps
- No 2023–2026 MacStories, Sweet Setup, Six Colors, or Daring Fireball article was found that catalogs onboarding mistakes across this peer set.
- Product Hunt first-run screen descriptions for these apps were not found in useful detail; Raycast’s 2020 Product Hunt page is a launch listing, not a first-run walkthrough.
- Reddit first impressions were sparse for CleanShot, Bartender, Fantastical, and Things first-run screens.

## Source notes for the report writer

- Prefer official help for sequence claims. Use reviews for friction, praise, and mistakes.
- Date-stamp older sources: Arc 2023–2024, Superhuman waitlist 2020–2022, CleanShot default-tool prompt 2022, Things tutorial 2017, Fantastical Mac setup complaint 2014.
- Treat sponsored or partner pages cautiously: Apple Scoop Bartender 7 review is a partnership piece.
- Treat undated UI libraries cautiously: Page Flows Raycast and Superhuman recordings.
- Treat platform-ambiguous teardowns cautiously: Shotik Fantastical; Linear web vs Mac.
- macOS permission names changed: Accessibility → Device Control and Data Access on macOS 27.0–27.2 → System & App Protection Override from 27.3, according to Alfred, Raycast, and Paste docs. Screen Recording is also called Screen & System Audio Recording on newer macOS.
