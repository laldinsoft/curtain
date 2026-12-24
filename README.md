# Curtain

[![CI](https://github.com/laldinsoft/curtain/actions/workflows/ci.yml/badge.svg)](https://github.com/laldinsoft/curtain/actions/workflows/ci.yml)
[![License: MIT](https://img.shields.io/badge/License-MIT-blue.svg)](LICENSE)
![Platform](https://img.shields.io/badge/platform-macOS%2014%2B%20Apple%20Silicon%20%26%20Intel-lightgrey)

<img src="docs/icon.png" width="128" align="right" alt="Curtain icon">

A tiny, native macOS menu bar utility that draws a curtain over your Mac: the screen
goes black and the keyboard light goes off, as if the Mac were switched off, while
everything keeps running underneath. Press **Esc** and it all comes back.

**Control + Option + C → screen and keyboard dark → Esc → back exactly as it was.**

- **Only Esc opens it.** Other keys, clicks, the trackpad and Command–Tab are swallowed,
  so nothing you brush against wakes the screen or types into a hidden window.
- **Agents keep working.** With Accessibility access, only the *physical* keyboard,
  trackpad and mouse are blocked. Clicks and keystrokes that software posts (automation,
  AI agents, scripts) still reach the apps behind the curtain.
- **Really dark.** Every display is covered in black, above the menu bar, the Dock,
  full-screen apps and notifications, and the pointer is hidden. Built-in and Apple
  displays also go to zero brightness, and the keyboard backlight turns off.
- **Puts things back.** Your screen brightness, keyboard brightness and auto-brightness
  settings are saved before anything changes and restored when you press Esc, even
  after a crash.
- **Keeps the Mac awake** while closed, so it doesn't sleep or lock behind the curtain:
  long downloads, builds, trading bots and backups carry on. This can be turned off.
- **Stays out of the way.** No window, no Dock icon, no account, no telemetry.
- **Goes online for one thing only: updates.** About 30 seconds after it starts, and then about
  once a day while it runs, Curtain reads the description of this repository's latest release
  on GitHub. When there is a newer version and **Install Automatically** is on, it downloads it
  from there too. Nothing about you is sent beyond an ordinary web request, which names the app
  and its version. **Updates ▸ Check Automatically** in the menu turns the checks off.

## Download

**[Download Curtain for Mac](https://github.com/laldinsoft/curtain/releases/latest/download/Curtain.dmg)** (under 2 MB, macOS 14 or later, Apple Silicon or Intel)

1. Open the downloaded `Curtain.dmg`.
2. Drag **Curtain** onto the **Applications** folder in that window.
3. Open Curtain from Applications. A curtain icon appears in the menu bar; there is no window.
4. Press **Control + Option + C** (or choose **Close Curtain** from the menu). Press **Esc** to open it.

The download is signed by Laldinsoft Ltd and notarized by Apple, so it opens normally. No
permissions are needed for the curtain itself; to let apps and agents keep typing and
clicking behind it, choose **While Closed ▸ Let Apps and Agents Type and Click** and allow
Curtain in Privacy & Security ▸ Accessibility. To uninstall, quit Curtain from its menu and
move it to the Trash.

### Updates

From the release after 0.3.0, Curtain updates itself. It checks this repository's latest
release about 30 seconds after it starts and then about once a day while it runs (a Mac that
is asleep, or a copy with checking off, doesn't check). A new version goes in only if its
checksum matches, it is signed by Laldinsoft and notarized by Apple, and it is newer than the
copy that is running. It then takes that copy's place in one step, the old copy goes to the
Trash (never deleted), and Curtain reopens. If the Trash refuses it, the menu's update line says
where it was left. If the copy was moved or replaced since Curtain started, if its folder can't
be changed, or if its disk can't swap two folders in one step, nothing is replaced: quit and
reopen Curtain, or download the new version and replace the app by hand. Curtain says why in a
window if you asked for the update, and otherwise on the menu's update line.

**What waits for the curtain.** Reopening the app would light the screen and release the
keyboard, so an update never installs, restarts Curtain or shows a window while the curtain is
closed, closing or opening. Checking, downloading and verifying can still happen behind it.
- An automatic install waits until the curtain has been open for a minute, and until the latest
  check has succeeded and still offers that version.
- An install you click while the curtain is open goes in as soon as it is downloaded and
  verified. If the curtain closes before then, it waits until the curtain has been open for a minute.
- **Not Now** cancels an install you clicked earlier, and holds back automatic installs of that
  version for a day, also after Curtain restarts. Choosing Install for that version ends it.
- If brightness levels saved when the curtain closed are still on disk, nothing installs by
  itself (a restart would put those old levels back); the menu's update line says so.

**Updates ▸ Check for Updates…** in the menu checks at once. **Updates ▸ Check Automatically**
turns off the checks at launch and every day. **Install Automatically** turns off only the
downloading and installing: a new version that a check finds is offered when you check, and
waits in the menu as **Install X.Y.Z and Relaunch**.

**Accessibility access.** macOS ties it to the app's bundle id and Developer ID signature,
and every release published here has the same ones, so when one release replaces another the
access is expected to carry over.
If **While Closed ▸ Let Apps and Agents Type and Click** says **Needs Access…** after an update,
choose it to allow Curtain again. If that isn't enough, remove Curtain from System Settings ▸
Privacy & Security ▸ Accessibility with **−** and allow it again.

Curtain 0.3.0 and earlier have no updater: download the new version once, by hand, and replace
the app in Applications. After that it updates itself.

## Using it

| | |
|---|---|
| Close the curtain | **⌃⌥C**, or **Close Curtain** in the menu bar menu |
| Open it | **Esc**. ⌃⌥C opens it too while Curtain has no Accessibility access; with access, only Esc on the keyboard does |
| While Closed ▸ Turn Off Keyboard Light | on by default; greyed out on a Mac without a backlit keyboard |
| While Closed ▸ Dim the Display | on by default; takes brightness to zero as well as covering the screen |
| While Closed ▸ Keep Mac Awake | on by default; off lets macOS sleep and lock as usual |
| While Closed ▸ Let Apps and Agents Type and Click | on once Curtain has Accessibility access; until then all input, software included, is blocked |
| Updates ▸ Check Automatically | on by default; checks about 30 s after Curtain starts and about once a day while it runs |
| Updates ▸ Install Automatically | on by default; downloads a new version and installs it once the curtain has been open for a minute, then reopens Curtain |
| Updates ▸ Check for Updates… | checks now and offers a new version |
| Launch at Login | from the menu |

### What it does and doesn't do

Curtain does not put the display to sleep. A sleeping display wakes on any key or touch
and may ask for your password; Curtain's job is that only Esc brings the screen back. So
the display stays powered with black pixels and zero brightness, which on Apple Silicon
MacBooks and mini-LED or OLED screens looks and behaves like off. External displays
whose brightness macOS can't control are covered in black.

macOS has no public interface for the keyboard backlight or display brightness. Curtain
uses the same private frameworks as Control Centre (CoreBrightness and DisplayServices),
looked up at run time: if a future macOS changes them, those switches grey out and the
curtain stays black. This is also why Curtain is distributed here, not on the Mac App Store.

With Accessibility access, Curtain drops every event that comes from the keyboard,
trackpad or mouse hardware (except Esc) before macOS acts on it, including system shortcuts
and the brightness and media keys, and passes on every event that a process posted. Screen
Sharing and other remote control also count as software and get through. The covers then
let clicks through to the apps underneath, and the app that was in front keeps the keyboard.
If the access is withdrawn while the curtain is closed, it falls back to blocking all input
within a couple of seconds, so Esc always works.

The power button and Touch ID still work as usual, and without Accessibility access the
brightness keys still change brightness (the screen stays black until Esc).

## Build from source

Requirements: macOS 14 or later, Xcode or the Command Line Tools.

```bash
git clone https://github.com/laldinsoft/curtain.git
cd curtain
make install        # builds dist/Curtain.app and copies it to /Applications
```

`make build ARCH=host` is quicker while developing; `make run` builds and launches; `make test`
runs the unit tests; `make icon` redraws the icon. See [RELEASING.md](RELEASING.md) for the
signed, notarized release process.

A copy built from source updates itself like any other: when a release newer than its
version is published, it replaces your build with Laldinsoft's. Turn off **Updates ▸ Check
Automatically** to keep your own. Your build is signed differently from a release, so after a
release replaces it you will probably need to allow Accessibility access again (see
[Updates](#updates)).

### Debug flags

```bash
dist/Curtain.app/Contents/MacOS/Curtain --probe          # report which controls this Mac offers, change nothing
dist/Curtain.app/Contents/MacOS/Curtain --close-for 5    # close at launch and open again after 5 seconds
```

## Layout

| Path | What |
|---|---|
| `Sources/CurtainCore` | Pure logic: the curtain's phases, the wake key, the shortcut, the options, the restore record, and the update feed and when an update may go in. Unit-tested. |
| `Sources/Curtain` | The app: menu bar menu, Carbon hot keys, the black covers, keyboard backlight and display brightness, power assertion, the updater and its installer. |
| `Tests` | `swift test`. The installer's end-to-end tests also need a published `Curtain.dmg` and `Curtain.dmg.sha256` in `tmp/update-fixture/`; without them they are skipped. |
| `icon/` | `make-icon.swift` draws the icon in code; `build-icns.sh` packs `Resources/AppIcon.icns`. |
| `scripts/` | `build.sh` assembles and signs the app; `release.sh` notarizes and builds the DMG. |

## License

MIT, see [LICENSE](LICENSE).
