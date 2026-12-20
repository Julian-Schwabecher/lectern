# Raycast first-run onboarding and setup (macOS)

Research date: 19 December 2026. Current Mac app at time of research: Raycast v2.18 (changelog dated 18 December 2026). This note reconstructs first-run from official docs, changelog, and dated walkthroughs. The app was not launched locally, so no screen is described from a live install.

Source quality key used below:
- **Primary / official:** Raycast Manual, FAQ, changelog, MDM docs, official product pages.
- **First-hand but unofficial:** dated user/reviewer walkthroughs that name screens or quote copy.
- **Older:** pre-2026 walkthroughs; treated as historical unless a later source confirms the same behavior.
- **Unreliable / unused as fact:** generic SEO setup pages, and Page Flows, which labels the recording “desktop web” and does not date it.

---

## What is the exact first-run sequence? Welcome, account/login, hotkey, permissions (Accessibility, Screen Recording, Calendar, Microphone, Full Disk Access, etc.), Spotlight replacement, extensions/store, import from Alfred, appearance, Pro upsell?

### Takeaway
As of late 2026, a new Mac user is taken through a dedicated welcome walkthrough on first launch, but Raycast does not publish a screen-by-screen script of that walkthrough. The current flow is known to include a Core Features clip tour, a Pro upsell that can be skipped, optional sign-in, a Team step for work emails, v1 import when v1 is present, home-folder access for File Search, and macOS permission prompts. A complete named sequence is only available for the **pre-v2** flow documented in February 2026.

### Cited Findings
- Official MDM docs call first launch a **“welcome walkthrough.”** The managed key `SkipInitialSetup` makes “The first launch open Raycast directly instead of the welcome walkthrough.” Sign-in enforcement and macOS permission prompts still appear when needed. — [MDM Deployment | Raycast Manual](https://manual.raycast.com/enterprise/mdm-deployment)
- The same MDM page says choosing **Replace Spotlight during setup** takes over ⌘ Space and turns off Spotlight’s shortcut. `ReplaceDefaultLauncher` does the same on first launch. — [MDM Deployment | Raycast Manual](https://manual.raycast.com/enterprise/mdm-deployment)
- On first launch, Raycast requests permission to scan the home folder. The user can grant individual folders instead. If this is skipped during setup, Search Files prompts later. — [File Search | Raycast Manual](https://manual.raycast.com/file-search)
- Screenshots: “Raycast prompts on first launch if permissions are missing.” Access is Full Disk Access, or at minimum Desktop, Documents, and Downloads. — [Raycast Manual llms-full.txt, Screenshots permissions](https://manual.raycast.com/llms-full.txt)
- Search Menu Bar Items and Switch Windows: “Raycast prompts on first launch if permissions are missing.” Both need Accessibility. — [Navigation | Raycast Manual](https://manual.raycast.com/navigation)
- Window Management: “The first time you use a command, Raycast prompts you to enable it if the permission is missing.” Permission named is Accessibility. — [Window Management | Raycast Manual](https://manual.raycast.com/window-management)
- Calendar events and Contacts: “Raycast prompts for access the first time you use these features.” — [Search Bar | Raycast Manual](https://manual.raycast.com/search-bar)
- Default Mac hotkey is ⌥ Space. Replacing Spotlight means assigning ⌘ Space. Official Settings docs describe this as a Settings action, not as a required first-run step. — [Settings | Raycast Manual](https://manual.raycast.com/settings); [Raycast FAQ](https://www.raycast.com/faq)
- FAQ: “Raycast is a pure Mac citizen which doesn’t require a web account with a login.” Free plan includes launcher, file search, clipboard history, snippets, window management, calculator, Notes, and Store extensions. — [Raycast FAQ](https://www.raycast.com/faq)
- v2.0 changelog, 25 August 2026: signing in gives a 7-day Pro trial; no credit card required. Dictation and AI Chat moved to Pro at 2.0. — [Raycast v2.0 changelog](https://www.raycast.com/changelog/macos/2-0)
- If v1 is installed, first launch of v2 prompts an automatic transfer. Migration also carries over Raycast Account sign-in. Users can dismiss onboarding and run **Migrate from Raycast v1** later. — [Raycast Manual llms-full.txt, Migrate from Raycast v1](https://manual.raycast.com/llms-full.txt); [The next generation of Raycast is here](https://www.raycast.com/new)
- v2.17, 15 December 2026: “Onboarding: Added an option to skip importing from Raycast v1 during setup.” Also: “Onboarding: Fixed the welcome window not fitting on smaller displays.” — [Raycast v2.17 changelog](https://www.raycast.com/changelog/macos/2-17)
- v2.15, 3 December 2026: “Onboarding: New users with a work email now see a Team step that shows what Raycast offers teams and lets them create an organization.” — [Raycast v2.15 changelog](https://www.raycast.com/changelog/macos/2-15)
- First-hand v2 review, published 6 September 2026 and updated 16 December 2026: onboarding includes a **Core Features** screen that plays short clips of app launcher, file search, calculator, emoji, clipboard history, schedule, notes, snippets, quicklinks, and window management. Quoted copy: “Raycast is a powerful free launcher packed with loads of extras out of the box.” During onboarding Raycast shows what Pro adds: Dictation, Cloud Sync, AI, Translator, and Custom Window Management. Sign-in starts a 7-day Pro trial; the Pro step can be skipped with **Maybe Later**. — [Raycast for Mac: A Keyboard-First Launcher for Shortcut Lovers (PiggyPik)](https://piggypik.com/raycast-for-mac/)
- First-hand **v1** walkthrough dated 7 February 2026, before the May 2026 v2 onboarding rewrite, named these screens in order: (1) “Your Mac. But Better.” (2) “Out of the box” listing App Launcher, Clipboard History, Calculator, Window Management, Screenshot Search (3) “Ask anything” for Raycast AI (4) “Install your first extensions” (5) “Raycast Pro” with **Maybe later** (6) “Keep your muscle memory” for ⌥ + Space (7) “Unlock the full potential” requesting Calendar, Files, Accessibility (8) “Stay in touch” newsletter / Slack / X / YouTube, skippable (9) “Ready for take-off!” ending on ⌥ + Space. — [A useful tool called Raycast (miyaRY777, 7 Feb 2026)](https://note.com/miyary777/n/n16d1f6771ccb?hl=en)
- Older first-run, 24 June 2022: first open walks through a brief overview and prompts assignment of a keyboard shortcut; default Option-Space; instructions offered for Command-Space. After setup, the main screen suggests the walkthrough tutorial. — [The Verge, How to use Raycast (22 Jun 2022, last published 9 Dec 2023)](https://www.theverge.com/23170431/raycast-how-to-macos-search-extensions-alfred-spotlight)
- Older first-run, 12 April 2023: welcome screen titled “Welcome to Raycast” with a **Skip setup** control. — [Replace Mac's Built-In Spotlight With Raycast (12 Apr 2023)](https://israynotarray.com/en/misc/2023/04/12/raycast-replace-mac-spotlight/)
- Older first-run, 4 September 2024: onboarding’s most important part is setting the shortcut; a **Replace Spotlight** control is described; if skipped, **Show Onboarding** can replay it; Accessibility follows. — [Using Raycast 001 (Medium, 4 Sep 2024)](https://medium.com/@b6pzeusbc54tvhw5jgpyw8pwz2x6gs/using-raycast-001-introduction-installation-9dd58eea8836)
- Alfred import is documented as a later Snippets action, not as a first-run onboarding step. Direct Alfred snippet import was added in v2.14 on 27 November 2026. — [Snippets | Raycast Manual](https://manual.raycast.com/snippets); [Raycast v2.14 changelog](https://www.raycast.com/changelog/macos/2-14)
- Appearance / themes are documented under Settings → General → Appearance, with system light/dark by default. No official source found that appearance is an onboarding step. — [Settings | Raycast Manual](https://manual.raycast.com/settings)
- Microphone is documented for Dictation setup, not as a general first-launch launcher permission. Dictation “prompts during setup if permissions are missing” for Microphone and Accessibility. — [Raycast Manual llms-full.txt, Dictation permissions](https://manual.raycast.com/llms-full.txt)
- Screen Recording is documented for Screen Awareness / AI window capture, and the Troubleshooting page also says Screen Recording is “needed for window management.” Window Management’s own page names only Accessibility. — [Troubleshooting | Raycast Manual](https://manual.raycast.com/troubleshooting); [Window Management | Raycast Manual](https://manual.raycast.com/window-management); [Raycast Manual llms-full.txt, Screen Awareness](https://manual.raycast.com/llms-full.txt)

### Inferences
- Current v2 first-run is a **welcome window / welcome walkthrough**, distinct from the later in-product launcher. Changelog language (“welcome window,” “during setup”) supports this.
- For a brand-new user with no v1 install, v1 import is irrelevant. For a v1 user, import is part of setup unless skipped (skip added 15 December 2026).
- The February 2026 nine-screen sequence is the most complete named first-run script found, but it describes **v1**, not current v2. It should not be copied forward as the 2026 v2 sequence without a current first-hand source.
- Account/login is not required to finish setup and start using the free launcher. Sign-in is the path into the Pro trial.
- Alfred import, appearance, Store browsing, and Microphone/Screen Recording are not established as required first-run screens for a default launcher install.

### Gaps
- No official, current, screen-by-screen list of v2 onboarding was found. Raycast does not document welcome-screen titles, button labels, or order for v2.18.
- Unconfirmed for current v2: whether the February 2026 v1 titles (“Your Mac. But Better.”, “Keep your muscle memory,” “Unlock the full potential,” “Stay in touch,” “Ready for take-off!”) still exist.
- Unconfirmed for current v2: whether first-run still offers a dedicated Replace Spotlight control, or only the default ⌥ Space hotkey with later Settings instructions.
- Unconfirmed: whether sign-in appears as its own onboarding screen for every new user, or only when starting the Pro trial.
- Unconfirmed: whether Calendar, Contacts, Accessibility, Full Disk Access, Screen Recording, and Microphone are all requested inside the welcome walkthrough, or only some of them, with the rest deferred to first use.
- Page Flows lists Welcome slides, Newsletter opt-in, Welcome guide, Store, Calendar, Contacts, Grant permissions, and Log in, but labels the recording “desktop web” and gives no capture date. Not used as a current Mac sequence. — [Page Flows Raycast onboarding](https://pageflows.com/post/desktop-web/onboarding/raycast/)
- No source confirmed an appearance/theme picker during onboarding.

---

## Which steps are required vs skippable? What can be deferred until the feature is first used?

### Takeaway
The free launcher can be used without an account. The welcome walkthrough itself can be skipped in managed deployments, and older consumer builds offered Skip setup. Several permissions are explicitly deferred until first use of the related feature. Accessibility is the permission that most affects core keyboard behavior: official troubleshooting says that without it, no Raycast hotkey can register.

### Cited Findings
- FAQ: Raycast does not require a web account with a login. — [Raycast FAQ](https://www.raycast.com/faq)
- CEO Thomas Paul Mann, interview published 17 April 2024: early onboarding required login; after user pushback Raycast removed required login. “We only require login when it’s technically required.” — [Changelog Interviews #587](https://changelog.com/podcast/587)
- PiggyPik, updated 16 December 2026: Pro onboarding can be skipped with **Maybe Later**; free features remain usable. — [PiggyPik Raycast review](https://piggypik.com/raycast-for-mac/)
- February 2026 v1 walkthrough: AI screen described as skippable (“continue is fine”); Pro skippable with Maybe later; newsletter skippable. Permission screen is presented as needed to “reach its full potential,” not as a documented hard gate. — [miyaRY777, 7 Feb 2026](https://note.com/miyary777/n/n16d1f6771ccb?hl=en)
- April 2023 walkthrough: **Skip setup** jumps straight into the main UI. — [israynotarray, 12 Apr 2023](https://israynotarray.com/en/misc/2023/04/12/raycast-replace-mac-spotlight/)
- MDM: `SkipInitialSetup` skips the welcome walkthrough, but sign-in enforcement and macOS permission prompts still appear when needed. — [MDM Deployment](https://manual.raycast.com/enterprise/mdm-deployment)
- File Search home-folder access can be skipped during setup; Search Files prompts later. Limited folder access shows a one-time warning that indexing will be limited. — [File Search](https://manual.raycast.com/file-search)
- Calendar and Contacts are requested the first time those features are used. — [Search Bar](https://manual.raycast.com/search-bar)
- Window Management permission is requested the first time a command is used. — [Window Management](https://manual.raycast.com/window-management)
- Quicklinks Auto Fill needs Automation and “Raycast prompts the first time you create a Quicklink if the permission is missing.” — [Raycast Manual llms-full.txt](https://manual.raycast.com/llms-full.txt)
- Quick Fix: “Raycast prompts the first time you run the command if the permission is missing.” — [Raycast Manual llms-full.txt](https://manual.raycast.com/llms-full.txt)
- v2 import from v1 can be dismissed; migration can be run later. Skip-import during setup was added in v2.17. — [raycast.com/new](https://www.raycast.com/new); [v2.17 changelog](https://www.raycast.com/changelog/macos/2-17)
- Troubleshooting: without Accessibility, “no Raycast hotkey can register.” Accessibility is also needed for snippet expansion. — [Troubleshooting](https://manual.raycast.com/troubleshooting)
- A Reddit user on 14 May 2026 asked why v2 onboarding requires Accessibility and why it is not optional, because they do not use window management. This is a user report that Accessibility appeared required in v2 beta onboarding, not an official statement. — [r/raycastapp, Raycast v2 (Beta) is out now](https://www.reddit.com/r/raycastapp/comments/1tculxb/raycast_v2_beta_is_out_now/)
- Official Windows docs: Win key can be set “during onboarding.” Fresh Windows installs default to the Windows key. — [Replace the Start Menu with Raycast](https://manual.raycast.com/replace-start-menu); [Settings](https://manual.raycast.com/settings)

### Inferences
- Required for a usable Mac launcher after install: the app must be able to open. Official troubleshooting treats Accessibility as required for global hotkeys. That makes Accessibility closer to a functional requirement than Calendar, Contacts, or Microphone.
- Skippable or deferrable, based on official docs: account sign-in, Pro trial, File Search folder grant (deferred to Search Files), Calendar, Contacts, Window Management Accessibility until first window command, Quicklink Automation, Quick Fix Accessibility, v1 migration.
- Whether a consumer user can skip the entire v2 welcome walkthrough the way the 2023 build allowed Skip setup is not documented in current official pages. MDM skip is documented; consumer skip is not.

### Gaps
- No official current page states which v2 onboarding screens have Skip / Maybe Later / Continue, except the reviewer-reported Pro **Maybe Later** button.
- No official statement that Accessibility can be declined during onboarding and still leave ⌥ Space working. Troubleshooting implies hotkeys fail without it.
- No official current source confirms a consumer Skip setup button in v2.
- Unconfirmed whether Open at Login is offered during onboarding or only later in Settings. Official Settings recommends keeping it enabled. — [Settings](https://manual.raycast.com/settings)

---

## How does Raycast teach the core interaction (hotkey, command palette, aliases, snippets) during onboarding vs later in-product?

### Takeaway
Raycast’s official getting-started teaching is mostly **after** onboarding: Quickstart, Root Search, Action Panel, aliases/hotkeys, and a multi-day “everyday essentials” list. Onboarding itself, where reviewers describe it, teaches by showing built-in features and by ending on the launcher hotkey. Aliases, snippets, and per-command hotkeys are taught later, in product and in docs/videos, not as a sourced first-run lesson.

### Cited Findings
- Official Quickstart, last updated 10 September 2026, is a post-install practice list: Search Your System, Use the Action Panel (⌘ K), Create a Quicklink, Set a Hotkey via Action Panel → Configure Command → Set Hotkey, Chat with Raycast AI, Install an Extension (suggests GIPHY), then over the next few days try Clipboard History, Calculator, Emoji, Snippets, Window Management. — [Quickstart | Raycast Manual](https://manual.raycast.com/quickstart)
- Quickstart tip for first command hotkeys: combine ⌥ / Alt with the first letter of the app. — [Quickstart](https://manual.raycast.com/quickstart)
- Search Bar docs: the search field is focused by default; placeholder text tells the user what can be searched; Favorites appear when the search bar is empty; upcoming calendar events appear at the top when empty if calendar permission is granted; recently used files appear when empty. — [Search Bar](https://manual.raycast.com/search-bar)
- MacStories, Best Mac App of 2022: Raycast “reminds you in its status bar that typing ⌘K will display the actions,” which helps people starting out. Aliases and global hotkeys are described as scaling with experience. This is a 2022 product observation. — [MacStories Selects 2022](https://www.macstories.net/stories/macstories-selects-2022-recognizing-the-best-apps-of-the-year/)
- v1.26.0, 30 November 2021: new Walkthrough command with onboarding tasks covering Action Panel, Calculator, Calendar, Window Management, and global hotkeys. — [Raycast v1.26.0 changelog](https://www.raycast.com/changelog/1-26-0)
- Verge, 2022: after setup, the default screen suggests going through the walkthrough tutorial. — [The Verge](https://www.theverge.com/23170431/raycast-how-to-macos-search-extensions-alfred-spotlight)
- February 2026 v1 onboarding taught built-ins as a list (“Out of the box”), AI as optional, extensions as an install step, and the hotkey as “Keep your muscle memory,” ending on “Ready for take-off!” with ⌥ + Space. Aliases and snippets were not named as onboarding lessons in that walkthrough. — [miyaRY777](https://note.com/miyary777/n/n16d1f6771ccb?hl=en)
- PiggyPik, December 2026: v2 Core Features clips show launcher, file search, calculator, emoji, clipboard, schedule, notes, snippets, quicklinks, and window management. Reviewer conclusion: clips help, but getting the most out of Raycast still means setting up hotkeys. — [PiggyPik](https://piggypik.com/raycast-for-mac/)
- Official hotkey teaching after onboarding: aliases and hotkeys can be assigned from the Action Panel in Root Search. v2.14 added Suggested Hotkeys in Settings → Shortcuts. v2.15 recommends specific combinations such as ⌃⌥← / ⌃⌥→ for Left/Right Half. — [Settings](https://manual.raycast.com/settings); [v2.14 changelog](https://www.raycast.com/changelog/macos/2-14); [v2.15 changelog](https://www.raycast.com/changelog/macos/2-15)
- Official Raycast YouTube hotkey guide, 15 January 2026, teaches setting a hotkey after install: search the command, ⌘K, Configure Command, record the hotkey. Recommends clipboard, window management, emoji picker, and per-app ⌥ + letter hotkeys. — [What Hotkey Should I Use? Raycast Hotkeys Guide Part 2](https://www.youtube.com/watch?v=N4eiUgRYoL4)
- Snippets empty state: when the snippet library is empty, Search Snippets offers **Import Snippets...**. — [Snippets](https://manual.raycast.com/snippets)
- Quickstart says users can ask `@manual` in AI Chat or Quick AI for help. — [Quickstart](https://manual.raycast.com/quickstart)
- Windows official getting-started video: first open shows onboarding; after that, Alt Space or the customized hotkey opens Root Search. The video’s default in that recording was Alt Space, which is older than the current Windows-key default. — [Getting Started With Raycast For Windows](https://www.youtube.com/watch?v=AN1M88sC024)

### Inferences
- Raycast’s teaching model is **setup first, fluency later**. Onboarding appears to establish the hotkey and show what exists. The command-palette habits (⌘K, aliases, snippets, per-command hotkeys) are taught in the empty/home launcher, Quickstart, Walkthrough-style tasks in older versions, and later Settings suggestions.
- Snippets are shown in the v2 Core Features clips according to one reviewer, but snippet creation and keyword expansion are documented as later practice, not as a sourced onboarding exercise.
- The current official Quickstart does not mention the welcome walkthrough at all. Official “getting started” and in-app first-run are separate surfaces.

### Gaps
- No current official source describes an interactive in-onboarding lesson where the user presses the hotkey, types a query, or creates a snippet before finishing setup.
- Current v2 Manual search of the full manual text found no “Walkthrough” or “Show Onboarding” command. Whether those v1 teaching commands still exist in v2.18 is unconfirmed.
- No source confirmed that aliases are explained during current onboarding.

---

## How does Raycast handle macOS permission prompts: pre-permission screens, deep links to System Settings, retry/relaunch, denied states?

### Takeaway
Raycast uses a mix of first-launch prompts and just-in-time prompts, with feature-specific explanation of why access is needed. Denied or missing permissions produce in-app recovery: Grant Permission buttons, Open System Settings, Settings paths, toggle-off-and-on, and in some cases relaunch. Official docs do not publish a single pre-permission design spec, but changelog and feature pages show Raycast opening System Settings for denied permissions and resuming setup after a grant-triggered restart.

### Cited Findings
- File Search pre-permission / limited grant: first launch requests home-folder scan; user may grant individual folders; limited grant shows a one-time warning that results will be limited. Skip during setup leads to a later Search Files prompt. — [File Search](https://manual.raycast.com/file-search)
- February 2026 v1 walkthrough describes a dedicated permission screen titled “Unlock the full potential,” listing Calendar, Files, and Accessibility, with reasons: file search, window management, snippets and automation. This is a reviewer description of a pre-permission screen, not official copy. — [miyaRY777](https://note.com/miyary777/n/n16d1f6771ccb?hl=en)
- Search Menu Bar Items, Switch Windows, Screenshots: prompt on first launch if missing, and docs give the System Settings path. — [Navigation](https://manual.raycast.com/navigation); [llms-full.txt Screenshots](https://manual.raycast.com/llms-full.txt)
- Calendar/Contacts: prompt on first use, with System Settings path. — [Search Bar](https://manual.raycast.com/search-bar)
- Window Management: prompt on first use of a command. If commands do nothing, docs say enable Accessibility, or toggle off and on, then restart Raycast. — [Window Management](https://manual.raycast.com/window-management)
- Screen Awareness setup: grant Screen Recording and Accessibility from the setup view or System Settings. “Granting a permission restarts Raycast, and setup picks up where you left off.” Denied/missing Accessibility shows **No Accessibility Permission** / **No Accessibility Access** with a **Grant Permission** button. Missing Screen Recording is a separate denied state; screenshot is optional for content capture. — [llms-full.txt Screen Awareness](https://manual.raycast.com/llms-full.txt)
- Notifications: if the user dismissed or denied the prompt, Settings offers a button to show the prompt or open System Settings. Permission is per Mac. — [llms-full.txt AI notifications](https://manual.raycast.com/llms-full.txt)
- v0.60 public beta, 19 May 2026: “Permissions: Fixed an issue where Raycast would not open System Settings when requesting access for a denied permission.” Also “Improved handling of Calendar and Contacts permissions.” — [Raycast v0.60 changelog](https://www.raycast.com/changelog/macos/0-60)
- Troubleshooting, current Manual: if a permission toggle looks off, toggle it off and on. Accessibility renamed **Device Control and Data Access** on macOS 27. On macOS 26 Tahoe, menu bar icon also requires System Settings → Menu Bar → Allow in the Menu Bar. — [Troubleshooting](https://manual.raycast.com/troubleshooting)
- v2.18, 18 December 2026: Screen Awareness permission prompts now use the macOS 27 name Device Control and Data Access. — [macOS changelog](https://www.raycast.com/changelog)
- v2.14, 27 November 2026: “Raycast now asks for and walks you through the new app protection permission in macOS 27.3.” — [v2.14 changelog](https://www.raycast.com/changelog/macos/2-14)
- v2.15, 3 December 2026: snippets failed after macOS refused keyboard access at launch; Raycast now retries and offers **Relaunch Raycast** in Settings → About. — [v2.15 changelog](https://www.raycast.com/changelog/macos/2-15)
- v2.17, 15 December 2026: fixed snippets not expanding right after Accessibility was granted. — [v2.17 changelog](https://www.raycast.com/changelog/macos/2-17)
- v2 migration docs: some permissions may need to be re-authorized because they are inherited from v1. — [New in Raycast v2](https://manual.raycast.com/new-in-v2.md); [v2.0 changelog](https://www.raycast.com/changelog/macos/2-0)
- Dictation: prompts during setup if Microphone and Accessibility are missing. — [llms-full.txt Dictation](https://manual.raycast.com/llms-full.txt)
- v2.17 Dictation: **Get Started with Dictation** now sets up permissions and hotkey and lets the user try a first dictation on one screen. This is feature onboarding after install, not the main launcher walkthrough. — [v2.17 changelog](https://www.raycast.com/changelog/macos/2-17)
- Content Search depends on Spotlight indexing. If folders are excluded, Raycast shows a warning with an **Open Spotlight Settings** shortcut. — [File Search](https://manual.raycast.com/file-search)
- Apple Human Interface Guidelines privacy page was requested and returned no usable content in this research pass, so Apple’s pre-permission guidance is not quoted here.

### Inferences
- Raycast’s permission pattern is: explain the feature, trigger the OS prompt or send the user to System Settings, then recover in-app if denied. Restart/relaunch is used when macOS requires it after Accessibility or Screen Recording changes.
- Just-in-time prompting is the documented default for Calendar, Contacts, Window Management, Quicklinks Automation, and Quick Fix. First-launch prompting is documented for File Search, Screenshots, Search Menu Bar Items, and Switch Windows.
- Because Accessibility is required for hotkeys according to Troubleshooting, a first-run Accessibility prompt is functionally tied to the core interaction, even when Window Management docs describe a first-use prompt.

### Gaps
- No official screenshot or copy of the current v2 pre-permission screen was found.
- Unconfirmed whether current v2 onboarding uses one combined permissions screen or sequential OS prompts.
- Unconfirmed exact button labels on the current launcher permission screens (Allow, Open System Settings, Skip, Later).
- Official docs conflict on Window Management: feature page says Accessibility; Troubleshooting says Screen Recording is needed for window management. Both are current Manual pages.
- No source described a dedicated “permission denied, continue anyway” onboarding state for the main walkthrough.

---

## How does Raycast onboarding feel visually and in copy: window chrome, illustration, animation, progress, keyboard-first, tone of voice?

### Takeaway
Reviewers describe current v2 onboarding as a welcome window that shows short feature clips rather than a wall of text, in a Liquid Glass Mac look. Copy that was actually quoted is short and benefit-led. Older onboarding used named marketing screens, Continue buttons, and a finish line that restates the hotkey. Official sources confirm a welcome window that can fail to fit smaller displays, but they do not document illustration style, progress indicators, or keyboard navigation of the walkthrough.

### Cited Findings
- PiggyPik, v2, updated 16 December 2026: onboarding “shows, not tells”; Core Features plays short clips one after another; quoted line: “Raycast is a powerful free launcher packed with loads of extras out of the box.” Reviewer says the redesigned app looks like part of macOS / Liquid Glass. Pro screen is a separate onboarding screen. — [PiggyPik](https://piggypik.com/raycast-for-mac/)
- Official v2 product language: “Raycast has been redesigned for Liquid Glass to fit right at home on your Mac.” — [New in Raycast v2](https://manual.raycast.com/new-in-v2)
- v2.17: welcome window did not fit on smaller displays; this was fixed. That confirms onboarding uses a distinct welcome window. — [v2.17 changelog](https://www.raycast.com/changelog/macos/2-17)
- February 2026 v1 walkthrough titles and reviewer paraphrases: “Your Mac. But Better.”; “Out of the box”; “Ask anything”; “Install your first extensions”; “Raycast Pro”; “Keep your muscle memory”; “Unlock the full potential”; “Stay in touch”; “Ready for take-off!” Reviewer repeatedly describes advancing with Continue, and skipping Pro with Maybe later. Finish state is restating ⌥ + Space. — [miyaRY777](https://note.com/miyary777/n/n16d1f6771ccb?hl=en)
- April 2023: welcome screen “Welcome to Raycast” with Skip setup; reviewer says look-and-feel is close to Spotlight. — [israynotarray](https://israynotarray.com/en/misc/2023/04/12/raycast-replace-mac-spotlight/)
- May 2025 first install report: user heard a startup sound on first download similar to the macOS startup sound; a commenter said running **Show Onboarding** would replay it. This is anecdotal. — [r/raycastapp, startup sound](https://www.reddit.com/r/raycastapp/comments/1kjoijx/how_to_hear_the_raycast_startup_sound_again/)
- Official brand/product copy on the homepage: “Fast. Think in milliseconds.” “Ergonomic. Keyboard First.” “Personal. Your tools, your way.” This is marketing, not onboarding UI copy. — [raycast.com](https://www.raycast.com)
- Official Quickstart tone is instructional and low-pressure: “Practice these basics for a few days.” — [Quickstart](https://manual.raycast.com/quickstart)
- Official Replace Start Menu page tone: “a big part of the fun of Raycast is discovering everything it can do, one small time-saver at a time.” — [Replace the Start Menu](https://manual.raycast.com/replace-start-menu)
- MacStories 2022: design praised as the smartest of its category; status bar ⌘K hint called “a small thing, but a big help when you’re starting out.” — [MacStories Selects 2022](https://www.macstories.net/stories/macstories-selects-2022-recognizing-the-best-apps-of-the-year/)

### Inferences
- Visual pattern across versions: a dedicated welcome surface, not the compact launcher, used for first-run storytelling. v2 shifted that surface toward motion clips of real features.
- Copy pattern: short titles, one idea per screen, Continue to advance, a soft skip on paid/upsell and newsletter, and a closing reminder of the hotkey. This is well sourced for February 2026 v1 and only partly sourced for v2.
- Keyboard-first is a product principle and a post-onboarding interaction model. No source showed that the welcome walkthrough itself is fully keyboard-driven.

### Gaps
- No official current screenshots or motion specs for the welcome window chrome, progress dots, back button, or animation timing.
- No current source confirmed whether v2 onboarding still uses illustration, sound, or the older named screens.
- No source documented whether Return/Escape work as Continue/Skip in the welcome window.
- Window-size bug in v2.17 implies the welcome window has a designed size, but the size is not published.

---

## What happens after onboarding: empty states, checklists, walkthroughs, command suggestions, 'getting started' commands?

### Takeaway
After setup, the first successful use is opening Root Search with the hotkey and typing. The empty launcher is not blank: Favorites, recent files, and calendar events can appear. Official getting started is the Quickstart practice list plus later feature empty states such as Import Snippets. Older versions put a Walkthrough checklist in Root Search; current v2 docs do not mention that command.

### Cited Findings
- Quickstart’s first action after install is: press the Raycast hotkey, start typing, open something used often. — [Quickstart](https://manual.raycast.com/quickstart)
- Empty Root Search can show Favorites, recently used files, and today’s calendar events if calendar permission is granted. Compact Mode can collapse to the search bar until typing starts. Since v2.16 (11 December 2026), Widgets can sit above results. — [Search Bar](https://manual.raycast.com/search-bar); [macOS changelog](https://www.raycast.com/changelog)
- Verge 2022: after setup, main screen is a search bar with suggestions; it suggested the walkthrough tutorial. Reviewer found first use overwhelming because of fallback suggestions under app results. — [The Verge](https://www.theverge.com/23170431/raycast-how-to-macos-search-extensions-alfred-spotlight)
- v1.26.0 Walkthrough: tasks with progress tracking. — [v1.26.0 changelog](https://www.raycast.com/changelog/1-26-0)
- March 2025 Reddit: Walkthrough occupied Root Search until tasks were completed or dismissed via ⌘K → Dismiss Walkthrough, or by disabling the Walkthrough command. User complained they had to click through tasks on each new computer. — [How to remove walkthrough?](https://www.reddit.com/r/raycastapp/comments/1ji98cd/how_to_remove_walkthrough/)
- January 2024 Reddit: typing `walk` restored a dismissed Pro walkthrough, according to a reply. — [I accidentally dismissed the Pro walkthrough](https://www.reddit.com/r/raycastapp/comments/193hm2o/i_accidentally_dismissed_the_pro_walkthrough_any/)
- 2022 V2EX thread: welcome/walkthrough item sat on the first Root Search row until completed or dismissed. — [V2EX walkthrough thread, 5 Apr 2022](https://www.v2ex.com/t/845048)
- Snippets empty library offers Import Snippets, including Alfred and macOS Text Replacements when those sources are found. — [Snippets](https://manual.raycast.com/snippets)
- Official Quickstart step 6: browse Store in Raycast; suggested first extension is GIPHY. — [Quickstart](https://manual.raycast.com/quickstart)
- v2.14 Suggested Hotkeys in Settings → Shortcuts recommends hotkeys for frequently used commands. — [v2.14 changelog](https://www.raycast.com/changelog/macos/2-14)
- February 2026 v1 walkthrough ends with “You are ready to use Raycast” and the first suggested action is ⌥ + Space, type an app or file name. — [miyaRY777](https://note.com/miyary777/n/n16d1f6771ccb?hl=en)
- Official Quickstart lists everyday essentials to try over the next few days rather than a single checklist UI. — [Quickstart](https://manual.raycast.com/quickstart)

### Inferences
- First successful use, as Raycast itself defines it, is hotkey → Root Search → type → Return. Everything else is progressive.
- Older Raycast used an in-launcher checklist (Walkthrough) that some users experienced as clutter. Current official v2 docs emphasize Quickstart, empty-state imports, and Settings hotkey suggestions instead. That may mean the checklist was retired or simply undocumented; the sources do not prove retirement.
- Command suggestions in empty/search states (fallbacks, recents, calendar, widgets) are the ongoing “what can I do?” surface after onboarding.

### Gaps
- No current v2 source confirmed a getting-started command, checklist, or first-run Root Search banner after the welcome window closes.
- Current Manual full-text search found no Walkthrough or Show Onboarding command. Status of those commands in v2.18 is unknown.
- No source described a dedicated empty-state illustration for a brand-new Root Search with no favorites.

---

## Has Raycast changed onboarding over time (v1 vs later versions, Raycast 2 / Windows)? Note dates.

### Takeaway
Yes. Onboarding has been rewritten several times: a 2021 in-product Walkthrough, a later first-run welcome/setup flow in v1, a new Windows onboarding in June 2025, a brand-new Mac onboarding and migration flow with the v2 beta in May 2026, and incremental v2.15–v2.17 changes in December 2026. Windows first-run is documented separately and now defaults to the Windows key.

### Cited Findings
- 30 November 2021, v1.26.0: “New Onboarding Experience” via Walkthrough tasks. Same release launched the Extension Store. — [v1.26.0 changelog](https://www.raycast.com/changelog/1-26-0)
- 24 June 2022: Verge describes a brief first-open overview that assigns the hotkey, then a main screen that suggests the walkthrough. — [The Verge](https://www.theverge.com/23170431/raycast-how-to-macos-search-extensions-alfred-spotlight)
- 12 April 2023: welcome screen with Skip setup. — [israynotarray](https://israynotarray.com/en/misc/2023/04/12/raycast-replace-mac-spotlight/)
- 4 September 2024: first-run onboarding sets the shortcut, offers Replace Spotlight, and can be replayed with Show Onboarding. — [Medium, Using Raycast 001](https://medium.com/@b6pzeusbc54tvhw5jgpyw8pwz2x6gs/using-raycast-001-introduction-installation-9dd58eea8836)
- 17 April 2024 interview: required login was removed from early onboarding after user feedback. — [Changelog Interviews #587](https://changelog.com/podcast/587)
- 21 May 2025, v1.99.0: “Onboarding: Fixed image assets not loading in the onboarding pages.” Confirms v1 still had multi-page onboarding in 2025. — [macOS v1 changelog](https://www.raycast.com/changelog/macos-v1)
- 11 June 2025, v1.100.0: added **Replace Spotlight with Raycast** command. — [v1.100.0 changelog](https://www.raycast.com/changelog/macos-v1/1-100-0)
- 26 June 2025, Windows v0.25: “Onboarding: Shipped a new onboarding flow” as Windows moved to beta. — [Windows v0.25 changelog](https://www.raycast.com/changelog/windows/0-25)
- 7 February 2026: detailed v1 Mac onboarding sequence still in the older multi-screen form. — [miyaRY777](https://note.com/miyary777/n/n16d1f6771ccb?hl=en)
- 13 May 2026, Mac v0.59: “Onboarding: Experience a brand new onboarding flow as a first time Raycast user, or choose to migrate from the previous version of Raycast as an existing user with the migration flow.” — [v0.59 changelog](https://www.raycast.com/changelog/macos/0-59)
- 19 May 2026, v0.60 public beta: during onboarding, users can import the existing Raycast setup. Beta installed next to v1. — [v0.60 changelog](https://www.raycast.com/changelog/macos/0-60)
- 20 May 2026, v0.61: “Onboarding: Tweaked copy of transfer setup to show correct command name.” Quick Fix got its own first-use onboarding guide for setting a hotkey. — [v0.61 changelog](https://www.raycast.com/changelog/macos/0-61)
- 13 May 2026 Reddit beta feedback: migration “walks you through everything in one step and disables all previous shortcuts.” User with 70 extensions had to wait for extension download during setup. — [Raycast V2 Beta Feedback](https://www.reddit.com/r/raycastapp/comments/1tc4x3b/raycast_v2_beta_feedback/)
- 25 August 2026, v2.0: v2 replaces v1; update is guided in-app; v1 import available during update if not already done; permissions may need re-authorization; sign-in starts 7-day Pro trial. — [v2.0 changelog](https://www.raycast.com/changelog/macos/2-0)
- Official v2 launch page: during onboarding, import existing setup. Requires v1.104.16+ for seamless onboarding/migration. v2 requires macOS Tahoe and Apple silicon. — [raycast.com/new](https://www.raycast.com/new)
- 27 November 2026, v2.14: Alfred snippet import added, but as a Snippets feature, not described as an onboarding step. Also macOS 27.3 app-protection permission walkthrough. — [v2.14 changelog](https://www.raycast.com/changelog/macos/2-14)
- 3 December 2026, v2.15: Team step for new users with a work email. — [v2.15 changelog](https://www.raycast.com/changelog/macos/2-15)
- 15 December 2026, v2.17: skip v1 import during setup; welcome window fit fix; Get Started with Dictation combined setup. — [v2.17 changelog](https://www.raycast.com/changelog/macos/2-17)
- Windows current docs: set Win key during onboarding, or later via Replace Start Menu. Fresh install default is the Windows key. Older Windows getting-started video used Alt Space as the default. — [Replace the Start Menu](https://manual.raycast.com/replace-start-menu); [Settings](https://manual.raycast.com/settings); [Windows getting started video](https://www.youtube.com/watch?v=AN1M88sC024)
- iOS, not Mac, but relevant to account friction: iOS changelog 3 December 2026, v1.5.8, “Start without an account.” iOS v1.5.2, 31 October 2026, added a new onboarding experience. — [iOS changelog](https://www.raycast.com/changelog/ios)

### Inferences
- The durable onboarding jobs stayed the same across years: get the launcher hotkey working, obtain OS access, show built-in value, optionally convert to Pro/account, and for returning users import prior setup. The container changed from walkthrough-in-launcher, to multi-page welcome, to v2 welcome window plus migration.
- v2 onboarding is not only a visual refresh. It added a migration path, later a skip for that path, and a work-email Team step.
- Windows onboarding is the closest official statement that hotkey replacement happens **during onboarding**. Mac docs currently emphasize Replace Spotlight during setup in MDM language, and Settings/FAQ for ordinary users.

### Gaps
- No official changelog describes the exact screen list of the May 2026 “brand new onboarding flow.”
- No dated first-hand v2.18 walkthrough naming every current screen was found. PiggyPik covers Core Features and Pro, not the full sequence.
- Intel / Sequoia users cannot run current v2; their first-run would still be v1. This research did not reconstruct a current v1 install path beyond the February 2026 walkthrough and older sources.

---

## What do users and reviewers praise or complain about in Raycast setup?

### Takeaway
Praise centers on a short path to a working launcher, showing features instead of explaining them, and not requiring an account. Complaints center on Accessibility feeling overly broad or mandatory, Spotlight hotkey conflicts that come back, Walkthrough clutter in older versions, migration waiting on extension downloads, and first-use complexity once the launcher is full of commands.

### Cited Findings
- PiggyPik praise: onboarding clips made it easier to decide what to try first; free core is usable without paying; Pro skip exists. Caveat: “getting the most out of Raycast means taking some time to set up your hotkeys.” — [PiggyPik](https://piggypik.com/raycast-for-mac/)
- February 2026 v1 walkthrough is written as easy Continue-through setup, with permissions framed as necessary to reach full potential. — [miyaRY777](https://note.com/miyary777/n/n16d1f6771ccb?hl=en)
- MacStories 2022 praise: smart design; ⌘K status-bar reminder helps beginners; aliases and hotkeys meet users at different experience levels. — [MacStories Selects 2022](https://www.macstories.net/stories/macstories-selects-2022-recognizing-the-best-apps-of-the-year/)
- Verge 2022: first use can be overwhelming because of how many fallback suggestions appear; reviewer bounced off earlier due to complexity, then learned it in an hour or two. — [The Verge](https://www.theverge.com/23170431/raycast-how-to-macos-search-extensions-alfred-spotlight)
- CEO interview 2024: first users asked why login was required; Raycast removed required login to reduce friction. — [Changelog Interviews #587](https://changelog.com/podcast/587)
- 14 May 2026 Reddit: v2 beta onboarding requiring Accessibility felt unnecessary and risky to a user who does not use window management. — [v2 beta thread](https://www.reddit.com/r/raycastapp/comments/1tculxb/raycast_v2_beta_is_out_now/)
- 22 August 2026 Reddit: a prospective user worried Raycast needs “full permission” and can see messages, photos, passwords; without full permission it would not be fully useful. — [Raycast v2 is out of beta](https://www.reddit.com/r/raycastapp/comments/1vsmihl/raycast_v2_is_out_of_beta/)
- 13 May 2026 beta feedback praise: migration felt seamless and disabled previous shortcuts in one step. Complaint: setup waited for 70 extensions to finish downloading. — [V2 Beta Feedback](https://www.reddit.com/r/raycastapp/comments/1tc4x3b/raycast_v2_beta_feedback/)
- Spotlight conflict complaints, 2025–2026: after replacing Spotlight, ⌘ Space sometimes opens Spotlight again until the user disables Spotlight’s shortcut in System Settings; one user had to redo Replace Spotlight after logout. — [Raycast is replaced by spotlight every time](https://www.reddit.com/r/raycastapp/comments/1q2llx4/raycast_is_replaced_by_spotlight_every_time/); [Cmd + Space opens Spotlight first](https://www.reddit.com/r/raycastapp/comments/1nlho5w/cmd_space_opens_spotlight_first_spacebar_tap/); [replacing spotlight with raycast](https://www.reddit.com/r/raycastapp/comments/1mmhi8h/replacing_spotlight_with_raycast/)
- March 2025: Walkthrough required clicking through tasks or finding Dismiss Walkthrough; user found setup unfriendly on additional computers. — [How to remove walkthrough?](https://www.reddit.com/r/raycastapp/comments/1ji98cd/how_to_remove_walkthrough/)
- 2022 V2EX: welcome/walkthrough occupying the first result row annoyed users; some later said completing it taught them the product. — [V2EX](https://www.v2ex.com/t/845048)
- Official docs themselves acknowledge setup friction around ⌘ Space: if it does not register, disable Spotlight, Input Sources switching, or Siri’s hold-⌘ Space shortcut. — [Settings](https://manual.raycast.com/settings)

### Inferences
- The setup praise is about speed-to-first-success and optional paid conversion. The setup complaints are about OS trust (Accessibility / broad permissions) and OS shortcut ownership (Spotlight), which Raycast cannot fully hide because macOS owns those controls.
- Older Walkthrough complaints suggest that a persistent checklist in the launcher can feel like leftover onboarding rather than help.
- Reviewers who like Raycast still treat hotkey setup as a second phase after install, not as something onboarding fully finishes.

### Gaps
- No systematic review corpus or survey of onboarding satisfaction was found.
- Reddit fetches often returned the post without full comment threads; some complaint evidence is from search snippets plus partial thread pages.
- No current v2.18 user thread was found that walks through every onboarding screen and rates each one.

---

## Official docs: getting started, permissions, hotkey conflicts with Spotlight.

### Takeaway
Official getting started is the Quickstart plus feature pages, not a first-run script. Official permission docs are feature-by-feature. Official Spotlight guidance is: default ⌥ Space; replace Spotlight by assigning ⌘ Space; if it fails, disable Spotlight, Input Sources, or Siri conflicts. MDM docs are the only official pages that explicitly say Replace Spotlight happens during setup.

### Cited Findings
- Manual home: “From your first launch to pro-level workflows.” Start Here includes Basics, Account, Teams. — [Raycast Manual](https://manual.raycast.com)
- Quickstart is the official new-user guide for Mac and Windows, updated 10 September 2026. It starts at “Press your Raycast hotkey,” not at welcome screens. — [Quickstart](https://manual.raycast.com/quickstart)
- Settings / FAQ hotkey docs: default Mac hotkey ⌥ Space; replace Spotlight by assigning ⌘ Space; if ⌘ Space does not register, uncheck Show Spotlight search; also check Input Sources and Siri hold-⌘ Space / hold-⌥ Space. — [Settings](https://manual.raycast.com/settings); [FAQ](https://www.raycast.com/faq)
- MDM: Replace Spotlight during setup takes over ⌘ Space and turns off Spotlight’s shortcut. `ReplaceDefaultLauncher` retries on a later launch if another app holds ⌘ Space. — [MDM Deployment](https://manual.raycast.com/enterprise/mdm-deployment)
- v1.100.0 added a **Replace Spotlight with Raycast** command for a smoother transition. Current v2 Settings docs describe the manual Settings path; this research did not confirm the command still exists in v2.18. — [v1.100.0 changelog](https://www.raycast.com/changelog/macos-v1/1-100-0); [Settings](https://manual.raycast.com/settings)
- Troubleshooting permissions checklist: Accessibility for hotkeys and snippets; Screen Recording listed as needed for window management; Microphone for dictation; Tahoe menu-bar allow list. — [Troubleshooting](https://manual.raycast.com/troubleshooting)
- File Search permissions and Spotlight dependency for Content Search are documented on the File Search page. — [File Search](https://manual.raycast.com/file-search)
- Search Bar permissions for Calendar and Contacts. — [Search Bar](https://manual.raycast.com/search-bar)
- Window Management permissions. — [Window Management](https://manual.raycast.com/window-management)
- Navigation permissions for Search Menu Bar Items and Switch Windows. — [Navigation](https://manual.raycast.com/navigation)
- Snippets troubleshooting: expansion needs Accessibility; Secure Input can block expansion. — [llms-full.txt Snippets troubleshooting](https://manual.raycast.com/llms-full.txt)
- v2 migration / import docs. — [raycast.com/new](https://www.raycast.com/new); [New in Raycast v2](https://manual.raycast.com/new-in-v2.md)
- Account docs: Mac account creation is described via the website; iOS has first-launch Create Account. FAQ says Mac use does not require login. — [Billing](https://manual.raycast.com/billing); [FAQ](https://www.raycast.com/faq)
- Keyboard Shortcuts page currently prints `⌘ Space / Alt Space` as the open/close default, which conflicts with Settings/FAQ naming ⌥ Space as the Mac default. Treat Settings/FAQ as the setup source of truth, and flag the shortcut page as inconsistent. — [Keyboard Shortcuts](https://manual.raycast.com/keyboard-shortcuts); [Settings](https://manual.raycast.com/settings)

### Inferences
- Official docs assume the user already has a working hotkey. They document recovery and replacement more thoroughly than they document the welcome walkthrough.
- For a Mac app pattern, Raycast’s official stance is: ship a non-conflicting default hotkey, recommend taking over the system launcher shortcut, and document the OS conflicts that make that takeover fail.
- Permission documentation is organized by feature, which matches just-in-time prompting better than a single first-run permissions chapter.

### Gaps
- No official “Onboarding” or “First launch” Manual page was found.
- No official current page lists every permission requested during the welcome walkthrough.
- Keyboard Shortcuts vs Settings default-hotkey inconsistency is unresolved in the current Manual.
- Whether **Replace Spotlight with Raycast** still exists as a v2 command was not confirmed.

---

## Reusable onboarding pattern extracted from sourced Raycast behavior

These are inferences for a Mac app, grounded in the findings above. They are not Raycast marketing claims.

1. **Separate the welcome window from the product window.** First launch uses a welcome walkthrough; daily use is a hotkey-summoned search window. MDM can skip the walkthrough without skipping later permission prompts.
2. **Default to a non-conflicting hotkey, then offer to inherit muscle memory.** Mac default ⌥ Space; optional takeover of ⌘ Space / Spotlight. Document the OS conflicts instead of pretending assignment always works.
3. **Do not require an account to reach first success.** Login only when a paid, sync, or org feature needs it. Offer Pro as a skippable screen.
4. **Show the product, then get out of the way.** v2 reviewers praise short clips of real features. Official Quickstart then asks the user to practice for a few days.
5. **Ask for OS access with a reason, and defer the rest.** First-launch for capabilities needed immediately (file index, some navigation features); first-use for Calendar, Contacts, Window Management, and similar. Provide System Settings recovery and relaunch where macOS requires it.
6. **Teach the command palette after the hotkey works.** ⌘K, aliases, snippets, and per-command hotkeys are post-setup skills. A persistent checklist in the launcher helped some beginners and annoyed others.
7. **Treat migration as its own first-run branch.** Returning users get import; new users should be able to skip it. Disable old shortcuts so two launchers do not fight.
8. **Keep a later path back into setup.** Older Raycast used Show Onboarding / Walkthrough. Current docs still allow dismissing migration and running it later.

### Remaining reconstruction limits
- Current v2.18 first-run cannot be listed as a verified ordered screen inventory from official sources.
- The most complete ordered inventory is the 7 February 2026 v1 walkthrough and should be labeled historical.
- This research did not install or screenshot Raycast.
