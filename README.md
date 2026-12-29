**English** | [Português](README.pt-BR.md)

# MeuDock

A dock for macOS that does things: it takes the place of Apple's Dock and adds widgets, themes and alerts. Built in Swift with SwiftUI and AppKit.

<img src="docs/images/en/dock.png" alt="The MeuDock dock with app icons and live widgets at the bottom of the screen" width="100%">

## What it is

MeuDock is a dock of your own, with your apps and folders, plus widgets that show information and act on it without opening another app. While it runs, Apple's Dock stays out of the way, and it comes back when you quit.

It is an independent project inspired by dock apps for macOS, not affiliated with any of them. The interface is available in English and Portuguese: MeuDock uses whichever comes first in your Mac's language list, and English when neither is there.

## Features

**The dock**

- Pinned and open apps, folders and the Trash, with magnification, badges, window previews and minimized windows
- Bottom, left or right edge, on one display or several, with optional auto-hide
- Browser profiles pinned next to your apps
- Dock sets: saved groups of apps and widgets, switched with a shortcut, with ready-made sets for health, work, design, development, study, creators and home

**Widgets**

- **Time and planning:** clock, weather (Open-Meteo), calendar, reminders, next meeting, timers and focus blocks, water
- **Media and sound:** now playing with synced lyrics (LRCLIB), volume and devices, per-app volume and equalizer (macOS 14.2 or later), voice memos
- **Search and files:** web search, file search, recent files, file shelf, AirDrop, links
- **Tools:** clipboard history, terminal, quick note, color picker, screenshots, unit converter, emoji, quick toggles and keyboard lock, keep awake, app switcher, Apple Shortcuts
- **System:** CPU, memory, network, battery and storage
- **Work:** unread mail, contacts, GitHub contributions and GitHub Actions
- **Your own widgets:** a folder with a `widget.json`, running a command or showing a web page, which scripts can update with the `meudock` command

![The widget gallery with a preview of each widget](docs/images/en/widgets.png)

![The calendar panel open above the dock, with the month and the upcoming events](docs/images/en/calendar.png)

**AI agents**

- Sessions from Claude Code, Codex, Cursor, Copilot, Gemini and Antigravity: what each one is doing, with a notice when it finishes or needs you
- Approvals from Claude Code and Codex, and questions from Claude Code, can be answered from the dock
- Usage limits for Claude, Codex, Cursor, Copilot, Grok, Cline, Z.ai, OpenCode and Antigravity, and today's tokens for Claude Code and Codex

![The agents panel open above the dock, listing AI agent sessions and their status](docs/images/en/agents.png)

**Look**

- Fourteen themes, from the system glass to animated scenes
- Built-in icon packs, your own packs and an icon editor
- Pets that walk on the dock: a cat, a drone and Santa

![The theme gallery with a preview of each dock theme](docs/images/en/themes.png)

**Window switcher**

- An optional switcher that lists windows instead of apps, on ⌥Tab or replacing ⌘Tab, in six styles

## Installation

There are three ways to install MeuDock. All of them need macOS 14 or later, on a Mac with Apple Silicon.

### Terminal

```bash
curl -fsSL https://github.com/LucasRuon/MeuDock/releases/latest/download/install.sh | bash
```

The script downloads the latest release, checks its SHA-256 and its signature, quits a running MeuDock so Apple's Dock comes back, replaces the app and opens it. If the new app is signed differently from the one you have, such as a build you made yourself, the script also resets MeuDock's permissions and tells you.

### .dmg

Download the `.dmg` from the [latest release](https://github.com/LucasRuon/MeuDock/releases/latest), open it and drag MeuDock to the Applications folder.

MeuDock is not notarized by Apple, so macOS refuses to open it the first time when you download the `.dmg` with a browser. Try to open it once, then allow it in **System Settings › Privacy & Security › Open Anyway**. Or remove the download mark and open the app again:

```bash
xattr -dr com.apple.quarantine /Applications/MeuDock.app
```

### Build from source

To build it you also need Xcode 26 or later. From a copy of the source, run:

```bash
./scripts/build-app.sh --install
```

The script builds the app, signs it, quits a running MeuDock, updates `/Applications/MeuDock.app` in place and opens it. If that copy is already from this commit or a later one, the script says so and does nothing. It signs with your "Apple Development" identity when there is one, and ad hoc otherwise. With an ad hoc signature, macOS may ask for the permissions again after each build. Without `--install`, the app stays in `build/MeuDock.app`.

## First launch

Open MeuDock from Applications. On the first launch it:

- brings in the apps and folders from Apple's Dock
- hides Apple's Dock (you can turn this off in the tour or in Settings)
- shows a short welcome tour: theme, widgets, permissions, window switcher and opening at login

MeuDock does not show an icon of its own in the Dock. Open Settings from the menu bar icon or by right-clicking the dock.

## Permissions

MeuDock asks for a permission only when you use the feature that needs it, or when you press its button in the welcome tour or in Settings › Permissions.

| Permission | What it is for |
|---|---|
| Accessibility | Listing, focusing, minimizing and closing windows, keeping maximized windows above the dock, reading badges, the volume and brightness keys and the keyboard lock |
| Screen Recording | Window images in previews and in the minimize effect, and screenshots |
| Input Monitoring | The window switcher, the minimize effect on ⌘M and the brightness indicator |
| Calendar | The calendar and next meeting widgets |
| Reminders | The reminders widget |
| Contacts | The contacts widget |
| Microphone | Recording voice memos |
| System audio recording | Changing the volume of a single app. Nothing is recorded or sent |
| Bluetooth | Turning Bluetooth on and off in the quick toggles widget |
| Automation (Finder, Mail, Music, Spotify) | Emptying the Trash, counting unread mail and controlling playback from the dock menu |
| Downloads, Desktop and Documents folders | Recent files, file search and screenshot history |

Others may show up: notifications, if you turn on alerts as macOS notifications; access to another app's data, if you pin browser profiles or open a browser's menu in the dock; and Keychain access, if the AI usage widget reads the login another tool saved there.

Connecting an AI agent adds hooks to that agent's settings file, next to the existing ones, with a copy made before every change. Disconnecting removes only MeuDock's.

## How Apple's Dock comes back

To hide Apple's Dock, MeuDock turns on its auto-hide with a very long delay. It also shrinks Apple's Dock, turns off its magnification and moves it to MeuDock's edge, so that in Mission Control it stays behind MeuDock's bar. Your previous settings are saved first, to `~/Library/Application Support/MeuDock/`, and all of this is restored:

- when you quit, with **Quit and return to Apple's Dock**
- when the process receives SIGTERM, SIGINT or SIGHUP
- by a watchdog process, if MeuDock crashes or is force quit
- when you turn off **Hide Apple's Dock** in Settings

If the Dock still does not come back, run:

```bash
/Applications/MeuDock.app/Contents/MacOS/MeuDock --restore-native-dock
```

## Privacy

MeuDock has no account, analytics or server of its own. What it keeps stays on your Mac, and it uses the network only for these:

- **Updates:** once a day it asks GitHub which release is the latest. Turn it off in Settings › About.
- **Weather** asks Open-Meteo about the city you chose, and **lyrics** sends the artist and title of what is playing to LRCLIB.
- **Links** fetches icons from the sites you save, and **GitHub** widgets ask GitHub with your sign-in.
- **AI usage** reads nothing until you pick a provider. For each one you pick, it reads the sign-in that tool keeps on this Mac (Keychain or its files) and asks that service for your limits: Anthropic, ChatGPT, Cursor, GitHub, Grok, Cline, Z.ai, OpenCode or Antigravity.
- **Your own widgets** can use the network after you allow them.

The clipboard history is off until you turn it on. It is stored on your Mac, without encryption of its own, and skips what password managers mark as confidential.

## Updates and uninstall

To update, run the Terminal command of [Installation](#installation) again, or replace the app with the one in the latest `.dmg`.

To uninstall:

1. Disconnect your AI agents in Settings, so that their hooks are removed.
2. Turn off opening at login, and remove the `meudock` command if you installed it.
3. Quit with **Quit and return to Apple's Dock**.
4. Delete `/Applications/MeuDock.app`.
5. To remove your data too, run:

```bash
rm -rf ~/Library/Application\ Support/MeuDock
defaults delete com.lucasruon.MeuDock
tccutil reset All com.lucasruon.MeuDock
```

If the app is already gone and Apple's Dock is still hidden, this brings back Apple's default settings for it:

```bash
defaults delete com.apple.dock autohide-delay
defaults delete com.apple.dock autohide
defaults delete com.apple.dock tilesize
defaults delete com.apple.dock magnification
defaults delete com.apple.dock orientation
killall Dock
```

## Build and test

Run these from the root of the source. The unit tests build the app. The Python checks need only the standard library, except `site_test.py`, which needs Playwright for Python with Chromium.

```bash
./scripts/build-app.sh                  # build and sign build/MeuDock.app
swift test                              # unit tests
python3 Tests/scripts/run_tests.py      # unit tests, failing if any went missing
python3 scripts/check-strings.py        # translations and source language
python3 Tests/scripts/check_strings_test.py
python3 Tests/scripts/readme_test.py    # both READMEs
bash Tests/scripts/language-selection.sh
python3 Tests/scripts/signing_test.py -v
python3 Tests/scripts/release_test.py -v
python3 Tests/scripts/install_test.py -v
python3 Tests/scripts/dmg_test.py -v
python3 Tests/scripts/site_test.py -v    # the site in a browser
./scripts/make-dmg.sh                   # requires the MeuDock signing certificate
```

## Licenses

MeuDock's own code is under the [MIT License](LICENSE). Third-party components keep their own licenses.

| Component | License | Used for |
|---|---|---|
| [SwiftTerm](https://github.com/migueldeicaza/SwiftTerm) | MIT | The terminal widget |
| [mediaremote-adapter](https://github.com/ungive/mediaremote-adapter) | BSD-3-Clause | Reading what is playing |
| Voulum (adapted code) | MIT | Per-app volume and equalizer |
| Chakra Petch, Jersey 15, Space Grotesk, Zen Kaku Gothic New | SIL Open Font License 1.1 | Theme fonts |

Their license texts ship inside the app. The site uses Bagel Fat One and Onest (SIL Open Font License 1.1), with their licenses in `site/fonts/`.
