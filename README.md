# Defrost

[![Tests](https://github.com/macmus82/defrost/actions/workflows/test.yml/badge.svg)](https://github.com/macmus82/defrost/actions/workflows/test.yml)

**A macOS menu bar app that finds whatever is slowing your Mac down, says why in plain words, and fixes it in a click or two.**

Activity Monitor gives you a long list of processes and leaves the rest to you. Defrost adds up each app with all its helpers, tells you which one is the problem and why, and offers the mildest fix that helps.

- **It judges every app by the same rules.** There is no list of known offenders.
- **Nothing happens behind your back.** The Defrost button shows a plan, and you tick what should happen. It acts by itself only if you switch that on, and notes everything it did.
- **Nothing leaves your Mac.** There is no network code in it, no account and no analytics.
- **Light:** about 1.4% of one core and 30 MB in the background, measured on an M4 Max.

| When your Mac struggles | The plan |
|---|---|
| <img src="docs/panel-sample-bad-day.png" width="400" alt="Panel listing five problems, each with a fix button"> | <img src="docs/panel-sample-plan.png" width="400" alt="Plan with four fixes ticked and a forced restart left unticked"> |

<sub>All pictures show made-up apps and numbers.</sub>

## What it watches

| Area | What Defrost looks at |
|---|---|
| **Every app** | CPU, memory, graphics, disk and wake-ups, with all helper processes added up, and whether it has stopped responding. Helpers too short-lived to show up in any list are counted too |
| **The whole Mac** | Load, memory pressure, swap, heat, free disk space, window drawing |
| **Audio** | `coreaudiod`, audio dropouts, virtual devices running at needlessly high sample rates, and the Rogue Amoeba helper if you have it |
| **Stage Manager** | How long every switch takes: typical, slow, worst |
| **The past** | Which programs were busier in the minutes when the Mac was slow, over 24 hours or 7 days. Charts of load, stalls, drawing and audio go back 14 days |
| **Caches** | How much space every app and developer tool keeps in caches, how it grew, and what is in use right now. Measured every 6 hours |
| **Checkup** | Crash and overuse reports from macOS, background jobs, Intel apps, system extensions, uptime |

<img src="docs/panel-sample-cause.png" width="400" alt="Panel naming the likely cause of a stalled screen, and asking what to do about an app that keeps coming back">

![Apps page: every app ranked by impact, with a reason next to the heavy ones](docs/page-apps-sample.png)

## What it can do

- **Defrost:** makes a list of fixes for what's wrong right now. Anything that could cost you unsaved work starts unticked.
- **Slow down** an app or a process. It keeps running, but only on the efficiency cores. Helpers the app starts later are slowed too. You can undo it.
- **Tell you whether it helped:** a minute or so after a fix it measures again and says what changed, such as “Load went from 42 to 11”, or that nothing did.
- **Name the likely cause of a stalled screen**, with the evidence: an app that stopped answering, one that crowds out the rest, or one that was busy in most of the last stalls but rarely otherwise. When nothing points to one app, it says that instead of guessing.
- **Deal with repeat offenders for good:** an app that was the problem three times in a week, on more than one day, gets one question: keep it slow in the background from now on, turn off its background job, or leave it alone.
- **Interrupt you only when it matters:** a problem that comes and goes counts as one, and a warning shows up when it lasts. Serious ones show up right away.
- **Suggest ways to speed up**, on a page of their own. Nothing closes, quits or gets switched off until you say so:
  - **Memory:** apps that keep growing, with a restart that gives it back.
  - **More than usual:** apps that take far more than *they* normally do. Defrost learns what's normal for each one from the past week.
  - **Forgotten apps and windows:** what you haven't used for 3 days but is still open.
  - **Leftovers:** helpers that keep running after their app was closed or deleted.
  - **Startup:** what starts with your Mac and what it has cost since then.
- **Close browser tabs you don't need:** the ones open twice, and the ones you haven't looked at for 3 days. You tick which, and can open them again. Works with Safari, Chrome, Edge, Brave, Vivaldi, Opera and Comet, once you switch it on.
- **Find disk space:** old installers, big files you haven't used for 3 months and apps you haven't opened for 6. It looks only when you ask, and what you tick goes to the Trash, with a button to put it back. It also warns when the disk is filling up.
- **Act before an overload:** when a lot starts at once, it can slow heavy background jobs a minute or more before the usual warning. That's part of automatic defrost.
- **Sum up your week:** screen stalls, time overloaded, audio trouble and stage switches next to the week before, and which apps worked the hardest. A short note comes once a week, and you can turn it off.
- **Search what happened:** the timeline keeps up to 90 days of problems, fixes and changes.
- **Open at login**, if you say yes. When it wasn't running for a while, it tells you from when to when.
- **Pause, quit or restart** an app or a process. Pausing can be undone too.
- **Keep an app slow** whenever it isn't in front.
- **Restart** macOS audio, the Dock, Stage Manager or screenshots when they are stuck.
- **Speed up screenshots:** save them right away instead of after the preview in the corner is gone, which takes about 5 seconds. It also tells you when they are saved to a network drive or a synced folder.
- **Turn background jobs off and on.**
- **Clear caches** of the apps and tools you tick: web caches inside apps, compiled graphics code, and downloads of uv, npm, Homebrew, Go, Xcode and others.
- **Free up memory:** clear the copies of files macOS keeps there. macOS asks for your password.
- **Defrost automatically**, off by default: slows heavy background jobs when the Mac is overloaded, hot or about to be, and restarts a stuck audio helper. You can set quiet hours in which it does nothing. Two extras are off until you add them:
  - **Caches:** cleared at most once a day, when the Mac is calm and enough can go (10 GB unless you change it), or when the disk is nearly full.
  - **Memory:** when it's tight, background helpers that hold a lot of it are asked to quit and opened again. Apps with a Dock icon are left alone.

![Speed up page: suggestions with a button each, what Defrost looks for, and what starts with your Mac](docs/page-speed-sample.png)

![Disk space page: old installers, big files and apps with a tick box each](docs/page-disk-sample.png)

![Browser tabs page: tabs that are open twice or unused, with a tick box each](docs/page-tabs-sample.png)

![Your week page: this week next to the week before, and the apps that worked the hardest](docs/page-week-sample.png)

![Caches page: a chart of the total size, then each app and tool with its size and a tick box](docs/page-caches-sample.png)

## What it never does

- Slow, pause or quit parts of macOS. The only exceptions are the restart buttons for audio, the Dock, Stage Manager and screenshots.
- Touch an app you marked as protected, unless you do it by hand.
- Stop an app by force, unless you agreed to it. When a forced restart was agreed to because the app was stuck, Defrost checks again first, and asks politely if the app has recovered.
- Clear a cache that is in use. That's checked again right before. It clears caches by itself only if you switched that on, and never ones it doesn't recognize or ones you set to “Only clear by hand”.
- Touch logins, cookies, website data or macOS's own caches. Folders it doesn't recognize, downloaded AI models and test browsers never start ticked.
- Delete files. Apart from caches, things only go to the Trash, after you ticked them, and only if they haven't changed since they were found. Big files and apps never start ticked, and hidden files and the Library are left out.
- Close the tab you're looking at. Each tab is checked again right before, and stays if it shows another page by then.
- Ask for your password by itself. Only restarting macOS audio and clearing file copies from memory need it, and macOS shows the password window.

Three things need a permission, and macOS asks when you first use them:

- **Closing unused windows:** Accessibility. Used only to list an app's windows and press their close button.
- **Browser tabs:** Automation, once for each browser. Used only to list tabs and close the ones you ticked.
- **Finding disk space:** access to Downloads, Documents and the Desktop.

If you build Defrost again, macOS may want you to allow them once more.

These rules live in [`Policy.swift`](Sources/DefrostCore/Policy.swift) and are covered by tests.

## Install

You need macOS 15 or later and Xcode or its command line tools with Swift 6 (`xcode-select --install`). It was built and tested on macOS 27 with Apple silicon.

```bash
git clone https://github.com/macmus82/defrost.git
cd defrost
scripts/build.sh --install
```

This builds the app, puts it in `~/Applications` and opens it. Run it again to update.

There is no download, because the app isn't signed with an Apple developer certificate and macOS would block it. An app you build yourself opens normally.

**To remove it:** undo anything you slowed down, turn off "Open at login" in its settings, quit it, then delete `~/Applications/Defrost.app` and `~/Library/Application Support/Defrost`.

## Limits

- **"Not responding" can miss an app.** It uses a macOS call that only reports an app after it ignores a click or key press. An app that hangs unnoticed in the background isn't reported.
- **Some numbers are missing for macOS services.** Memory, disk and wake-ups can only be read for your own processes.
- **"Busier when slow" and "most likely" are hints.** They show what happened at the same time, not what caused it. macOS doesn't log which app held up the screen. It takes at least four stalls before Defrost sees a pattern.
- **The thresholds come from one 16-core Mac.** The overload limits scale with your number of cores. The others are in [`Rules.swift`](Sources/DefrostCore/Rules.swift) and [`Apps.swift`](Sources/DefrostCore/Apps.swift).
- **Clearing a cache can free less than it says.** Some tools share files between their cache and your projects, and those stay on the disk as long as a project uses them.
- **Caches of macOS and of sandboxed apps aren't counted.** Sandboxed apps include most from the App Store. Looking into those folders makes macOS ask for permission, and Defrost doesn't need it.
- **Which apps open at login can only be changed in System Settings.** Defrost can switch off background jobs, but not those.
- **Unused means not in front.** An app that works for you in the background, such as a music player, can be suggested too. Hide it with the ×.
- **Browsers tell only so much.** Pinned tabs, and tabs playing sound, can't be told apart from others. A tab you look at for less than a minute can count as unused. Safari doesn't say which windows are private. Closing tabs was tested in Chrome; in Safari only finding them was. Firefox and Arc aren't supported.
- **Moving files to the Trash frees nothing yet.** The space is free once you empty it.
- **A few readings use undocumented macOS features**, such as the "not responding" check. A macOS update can break them.

## Privacy

Defrost stores its settings and history in `~/Library/Application Support/Defrost`: names and paths of apps, their numbers per minute, sizes of caches, when each app and window was last in front, and what it did. Windows are noted by number only. It never records window titles or contents. If you switch on browser tabs, it keeps a fingerprint of each address and when you last saw it, not the address. Someone who has the file could still check whether a certain address is in it. Tabs you closed can be opened again until Defrost quits, and are never written to disk. **Look through those files before you share them**, because app names and paths can say a lot about you.

## Works with FreezeWatch

[FreezeWatch](https://github.com/macmus82/freezewatch) is a separate set of scripts that logs what your Mac is doing every minute. Defrost keeps its own history and doesn't need it. If it's installed, Defrost uses its logs to fill the times it wasn't running itself, and adds a "Mark lag" button.

## Working on it

```bash
swift test                                                       # parsing, grouping, caches, warning rules, weekly summary, safety policy
scripts/build.sh                                                 # builds build/Defrost.app
build/Defrost.app/Contents/MacOS/Defrost --selftest              # tries every control on throwaway processes
build/Defrost.app/Contents/MacOS/Defrost --selftest-tabs         # closes tabs in a throwaway copy of Chrome
build/Defrost.app/Contents/MacOS/Defrost --snapshot <folder>     # draws every screen to image files
build/Defrost.app/Contents/MacOS/Defrost --restart-screenshots   # the same as the button
open -n build/Defrost.app --args --measure <file>                # measures caches; stops at a folder if macOS asks for permission
```

GitHub runs the unit tests and builds the app on every push. The self-test needs a real desktop, so it runs only by hand.

`Sources/DefrostCore` holds the logic, without side effects. `Sources/Defrost` holds the app: reading the system, acting on it, and the interface. The self-test never touches your own apps, caches, audio or displays. The pictures it draws of live pages show your real apps; only the ones with `sample` in the name are made up.

## License

[MIT](LICENSE)
