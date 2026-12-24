# Changelog

## 0.4.0 — 2026-12-24

- **Install this version by hand, once.** Curtain 0.3.0 and earlier can't update
  themselves: download 0.4.0, quit Curtain, and replace the app in Applications. From
  then on it updates itself.
- **Curtain updates itself.** It checks its latest GitHub release about 30 seconds after
  it starts and about once a day while it runs. It installs a new version only if the
  checksum matches, the new version is signed by Laldinsoft and notarized by Apple, and the
  copy that is running is still where it was. It then swaps the new version in, in one
  step, moves the old copy to the Trash and reopens. **Check for Updates…**,
  **Check Automatically** and **Install Automatically** are in the menu under **Updates**.
- An update can download behind the curtain, but it never installs, restarts Curtain or
  shows a window while the curtain is closed, closing or opening. An automatic install
  waits until the curtain has been open for a minute. So does one you clicked if the
  curtain closed before it went in. **Not Now** cancels an earlier click and holds back
  automatic installs of that version for a day.
- Curtain now goes online for updates, and only for them. It reads the repository's
  latest release on GitHub, and downloads a new version from there when
  **Install Automatically** is on or you choose to install it. **Check Automatically**
  turns the checks off.
- Still for macOS 14 or later, on Apple Silicon and Intel. Releases are now built on
  GitHub's macOS 26 runner.

## 0.3.0 — 2026-10-03

- The first release built, signed, notarized and published by GitHub Actions
  from the `v0.3.0` tag. The app is unchanged from 0.2.0.

## 0.2.0 — 2026-10-02

- **Let Apps and Agents Type and Click** (While Closed menu): with Accessibility access,
  only the physical keyboard, trackpad and mouse are blocked while the curtain is closed,
  and only a physical Esc opens it. Clicks and keystrokes posted by software, such as
  automation and AI agents, reach the apps behind the curtain. Without the access, all
  input is blocked as before.

## 0.1.0 — 2026-10-01

First release.

- Menu bar app with no window and no Dock icon. **Close Curtain** from the menu or
  with Control–Option–C turns the screen black and the keyboard light off while the
  Mac keeps running. **Esc** brings both back exactly as they were.
- Covers every display, above the menu bar, the Dock, full-screen apps and
  notifications. Keys, clicks and the pointer are swallowed while it is closed, and
  Command–Tab is blocked.
- Takes built-in and Apple displays to zero brightness and turns the keyboard
  backlight off, pausing auto-brightness so the light sensor cannot turn it back on.
  Your levels and auto-brightness settings are restored when it opens.
- Keeps the Mac awake while closed, so it neither sleeps nor locks behind the
  curtain (can be turned off in the menu).
- Safe to quit or kill: a logout or `kill` restores the lights before exiting, and
  after a crash the next launch puts them back.
- Launch at Login from the menu.
