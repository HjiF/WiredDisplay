<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="iPadOSClient/WiredDisplayClient/Assets.xcassets/AppIconArt.imageset/AppIconArt-Dark.png">
    <source media="(prefers-color-scheme: light)" srcset="iPadOSClient/WiredDisplayClient/Assets.xcassets/AppIconArt.imageset/AppIconArt.png">
    <img src="iPadOSClient/WiredDisplayClient/Assets.xcassets/AppIconArt.imageset/AppIconArt.png" width="240" alt="WiredDisplay icon">
  </picture>
</p>

<h1 align="center">WiredDisplay</h1>

<p align="center">
  <strong>Your next monitor is your iPad.</strong><br>
  Make your iPad a full-time companion to your Mac: more room for your work,<br>
  with speakers and a webcam included. Open source, in public beta.
</p>

<p align="center">
  <a href="https://github.com/sibawono/WiredDisplay/releases/latest"><img src="https://img.shields.io/github/v/release/sibawono/WiredDisplay?label=Release&color=007AFF" alt="Latest release"></a>
  <a href="https://github.com/sibawono/WiredDisplay/releases"><img src="https://img.shields.io/github/downloads/sibawono/WiredDisplay/total?label=Downloads&color=34C759" alt="Total downloads"></a>
  <a href="https://github.com/sibawono/WiredDisplay/actions/workflows/tests.yml"><img src="https://github.com/sibawono/WiredDisplay/actions/workflows/tests.yml/badge.svg" alt="Tests"></a>
  <img src="https://img.shields.io/badge/macOS-14%2B%20%28Apple%20silicon%29-black?logo=apple" alt="macOS 14 or later, Apple silicon">
  <img src="https://img.shields.io/badge/iPadOS-17%2B-black?logo=apple" alt="iPadOS 17+">
  <a href="LICENSE"><img src="https://img.shields.io/github/license/sibawono/WiredDisplay?color=gray" alt="GPL-3.0 License"></a>
</p>

<p align="center">
  <a href="https://github.com/sibawono/WiredDisplay/releases/latest"><strong>⬇ Download for Mac</strong></a>
  &nbsp;·&nbsp;
  <a href="https://testflight.apple.com/join/Jv2ZT4GU"><strong>Install the iPad beta (TestFlight)</strong></a>
</p>

<p align="center">
  <a href="#install">Install steps</a>
  &nbsp;·&nbsp;
  <a href="docs/COMPATIBILITY.md">Compatibility</a>
  &nbsp;·&nbsp;
  <a href="docs/FEATURES.md">All features</a>
  &nbsp;·&nbsp;
  <a href="SECURITY.md">Security</a>
  &nbsp;·&nbsp;
  <a href="https://github.com/sibawono/WiredDisplay/discussions">Discussions</a>
</p>

<p align="center">
  <img src="docs/images/demo.webp" width="760" alt="WiredDisplay on an iPad: the app connects to the Mac, shows the Mac desktop, then disconnects">
</p>

The iPad next to your Mac is already a good screen. Keep your notes open on it while you
write, a call in view while you work, or your music playing.

You need an **Apple silicon Mac with macOS 14 or later** and an **iPad with iPadOS 17
or later**. One app goes on each.

## What changes on your desk

**You stop digging through windows.** Keep your work in front of you and leave the
chat, the timeline or the reference open on the iPad. Turn it upright for a long
document.[^display]

**You can reach out and touch it.** Tap a button, scroll a page, or sketch with
Apple Pencil on the Mac desktop. Nothing can control your Mac until you allow
it.[^input]

**You can take a call without extra gear.** The iPad can be the webcam, the
microphone and the speakers, so there is less on the desk.[^av]

**A Mac mini can do without a monitor.** Once you are logged in, the iPad can be its
only screen. Keep another way in for the login window after a restart, and
[read the limits first](docs/COMPATIBILITY.md#a-mac-with-no-monitor).

**You type your password less often.** Answer some of your Mac's password prompts
with Touch ID or Face ID on the iPad.[^bio] You can also copy on one device and paste
on the other, or send a file across. [See all features](docs/FEATURES.md).

[^display]: macOS sees a virtual display at the iPad's native resolution, in four HiDPI
    sizes, over USB‑C or encrypted local Wi‑Fi. Tested at 60 Hz.
[^input]: Off by default. It needs the Accessibility permission on the Mac.
[^av]: Optional. Sound and the microphone need the audio driver; the webcam needs the
    camera extension. Both install from **Settings…** on the Mac.
[^bio]: Touch ID and Face ID approval is a separate, optional install. Your Mac
    password still works, and is still needed after a restart.

## Why I made this

My MacBook Pro broke, and a Mac mini took its place. At home it was all I needed. Then I had to work somewhere else, and I had a computer I couldn't see. Monitors were too much to carry, and the portable ones made me miss my MacBook.

I did own a beautiful screen: my iPad. Sidecar let me use that screen and nothing else. The speakers, the microphones, the camera and Touch ID sat there doing nothing while I worked, and it bothered me. Why couldn't my Mac have the whole iPad?

So I built the app I was missing. I started with the microphone and speakers, because I had meetings to join. I still fuss over the picture more than anything, because I want you to forget you're looking at an iPad.

## Do you need it if you have Sidecar?

Maybe not. Sidecar is built into macOS, and from macOS 27 and iPadOS 27 it has broad
touch support. If both devices use the same Apple Account and you only want a second
screen, try Sidecar first.

WiredDisplay is worth a look when you want to:

- enjoy a beautiful picture that keeps up with your hands. Over the USB‑C cable, the Mac
  draws at your iPad's own resolution, pixel for pixel at the default size. The goal is
  to feel like a screen plugged straight into your Mac;[^native]
- approve with a fingerprint or a glance when your Mac has no Touch ID, such as a Mac
  mini without a Magic Keyboard with Touch ID. Your iPad's Touch ID or Face ID can
  unlock the Mac and answer admin prompts and `sudo`;[^bio]
- choose how you connect: stay on the cable, and the app never switches to Wi‑Fi by
  itself, or go wireless on your local network after pairing once by cable;
- use the iPad's camera or microphone on the Mac;
- use the iPad as the only screen of a Mac mini;
- connect an iPad that uses a different Apple Account;
- choose the picture quality yourself, or read the source code.

[^native]: Video is compressed to travel over the cable, so it is not identical to a
    monitor's signal. The delay of the whole picture has not been measured yet.

| | WiredDisplay | Apple Sidecar | Luna Display | Duet Display |
|---|---|---|---|---|
| Source code | Public, GPL‑3.0 | Closed | Closed | Closed |
| Extra hardware | None | None | USB‑C or HDMI adapter | None |
| Same Apple Account on both devices | Not needed | Required | Not stated | Not stated |
| Wired connection | USB‑C | USB | Yes | Not stated |
| Wireless connection | Local Wi‑Fi, after pairing by cable | Yes, within 10 m | Yes | Yes |
| Mac with no monitor | Yes, once logged in | Not stated | Yes, Headless Mode | Yes, as a server display |
| iPad camera as a Mac webcam | Yes, optional | Not stated | Not stated | Not stated |

Checked on 13 December 2026 against [Apple's Sidecar page](https://support.apple.com/en-us/102597),
[Astropad's Luna Display page](https://astropad.com/product/lunadisplay/),
[Duet's website](https://www.duetdisplay.com/) and its
[US App Store listing](https://apps.apple.com/us/app/duet-display/id935754064).
"Not stated" means those pages do not say, not that the feature is missing. Picture
quality and latency are left out because nobody has measured these apps side by side
here. [Tell us](https://github.com/sibawono/WiredDisplay/issues) if something has changed.

## Install

### 1. On the Mac

With Homebrew:

```bash
brew install --cask sibawono/tap/wireddisplay
```

Or with the disk image:

1. Download `WiredDisplay-<version>.dmg` from the [latest release](https://github.com/sibawono/WiredDisplay/releases/latest).
2. Drag **WiredDisplayHost** into **Applications**. The camera extension only works from there.
3. Open it. The app is signed with an Apple Developer ID and notarized by Apple. It
   lives in the menu bar and has no Dock icon.

### 2. On the iPad

<p>
  <a href="https://testflight.apple.com/join/Jv2ZT4GU">
    <img src="docs/images/testflight-badge.png" width="170" alt="Get WiredDisplay for iPad on TestFlight">
  </a>
</p>

1. Install Apple's **TestFlight** from the App Store.
2. Open [testflight.apple.com/join/Jv2ZT4GU](https://testflight.apple.com/join/Jv2ZT4GU) on the iPad and tap **Install**.

### 3. Connect

1. In the Setup Assistant on the Mac, keep **USB‑C** and allow **Screen Recording**.
   Allow **Accessibility** too if you want to control the Mac from the iPad.
2. Connect the iPad with a USB‑C **data** cable and open WiredDisplay on it. For Pro
   bitrate, use a 10 Gb/s USB‑C or Thunderbolt cable.
3. Check that both screens show the same 6-digit code, then accept it on both.
4. Optional: in the menu bar popover, turn on **Touch, Pencil & Keyboard**, and choose a
   **Display Space** and a **Quality** preset.

No picture? Try another cable first: many USB‑C cables only charge. After a Mac
restart, unplug the cable for about 10 seconds and plug it back in.

The audio driver, the camera and Touch ID / Face ID are separate, optional installs in
**Settings…** on the Mac. Each has its own **Uninstall**; use it before you delete the
app. The [install guide](docs/share/PANDUAN-INSTALASI.txt) covers them in English and
Bahasa Indonesia.

## What has been tested

The developer uses one setup every day: a Mac mini (M6) with an iPad Air 13‑inch (M2),
over USB‑C at 60 Hz. Users have reported a MacBook Pro, a Mac mini (M1) and an iPad Pro
that holds above 110 fps. Other combinations that meet the requirements should work, but
nobody has confirmed them yet.

[COMPATIBILITY.md](docs/COMPATIBILITY.md) lists every report. If you try WiredDisplay on
a MacBook or another iPad, [tell us how it went](https://github.com/sibawono/WiredDisplay/issues/new?template=compatibility_report.yml),
including when it did not work.

## Screenshots

**On the Mac:** the menu bar popover and the Settings window, in Light or Dark Mode.

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/images/host-popover-dark.png">
    <img src="docs/images/host-popover.png" width="230" alt="Menu bar popover: Display Space (Larger, Default, More, Most), Quality preset, brightness, input, audio, camera, connection mode, and Settings">
  </picture>
  &nbsp;&nbsp;
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/images/settings-display-dark.png">
    <img src="docs/images/settings-display.png" width="540" alt="WiredDisplay Settings window (Display): visual Display Space picker, Picture Quality & Color presets, searchable sidebar">
  </picture>
</p>

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/images/settings-overview-dark.png">
    <img src="docs/images/settings-overview.png" width="680" alt="WiredDisplay Settings window (Overview): live session status, telemetry, and quick controls">
  </picture>
</p>

**iPad:** the app while it waits for the Mac. Once connected, the whole
screen is the Mac display.

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/images/ipad-waiting-dark.png">
    <img src="docs/images/ipad-waiting.png" width="640" alt="iPad app waiting for the Mac, with the three setup steps">
  </picture>
</p>

The **Controls** button on the iPad opens display, audio, camera, input and file settings
without leaving the Mac desktop.

<p align="center">
  <img src="docs/images/ipad-controls.webp" width="640" alt="Mac desktop on an iPad with the Controls panel open on the Audio tab: Mac volume, Mac audio on iPad, and iPad microphone to Mac">
</p>

## Limitations

- **Private APIs.** The virtual display (`CGVirtualDisplay`) and the trackpad gesture
  events are not public macOS APIs. A future macOS release may break them.
- **Not sandboxed.** The Mac app cannot run in the App Sandbox, because it needs
  `usbmuxd`, the virtual display and input injection.
- **No picture before login.** The login window after a restart, the FileVault unlock
  and Recovery do not appear on the iPad.
- **No wake from system sleep.** The iPad can wake the displays, not a sleeping Mac. Turn
  on **Keep the Mac awake** to stop it from sleeping on its own while connected.
- **The iPad app must stay open** in the foreground for the picture.
- **Older iPads** may not decode the Ultra or Pro preset fast enough. The Mac steps down
  for that iPad and shows the limit in **Settings › Display**.
- **Trackpad swipes** with three or four fingers stay with iPadOS.

## How it works

```
Mac (WiredDisplayHost)                              iPad (WiredDisplay)
CGVirtualDisplay ─► ScreenCaptureKit ─► VideoToolbox HEVC ─┐
CoreAudio loopback ───────────────────────────────────────┤  usbmuxd over USB‑C,
CGEvent injection ◄── touch · keys · trackpad · gestures ──┤  or local Wi‑Fi;
WiredDisplay Camera ◄── iPad camera (H.264) ────────────────┤  encrypted, framed
                                                           └─► VideoToolbox decode ─► Metal
```

| Path | What's there |
|---|---|
| `macOSHost/Host` | Menu-bar popover, native Settings window, display, capture, encoder, input injection, audio bridge, Touch ID / SSH-agent bridge, clipboard & file sync |
| `macOSHost/Display/CVirtualDisplay` | Objective-C shim for the private `CGVirtualDisplay` API. It is resolved at runtime and fails closed. |
| `iPadOSClient/WiredDisplayClient` | iPad app (SwiftUI and UIKit) |
| `Shared/` | Swift packages for the protocol, session crypto, usbmux, transport, video, geometry and audio |
| `MacVirtualDevices/` | The audio driver (`AudioServerPlugIn`), native **WiredDisplay Camera** (`CMIOExtension`), and the Touch ID / Face ID PAM module and authorization plug-in |
| `docs/product-facts.json` | Product facts and the evidence for each public claim, checked by `scripts/check-product-facts.py` |
| `Tests/Unit` | Unit tests. Run them with `swift test` or `scripts/verify.sh`. |
| `docs/` | Decisions, change log, bug log, risks and the capability matrix |

## Build from source

You need Xcode 16 or later.

```bash
# Mac host: builds, signs and installs /Applications/WiredDisplayHost.app
scripts/build-host-app.sh
open /Applications/WiredDisplayHost.app
```

```bash
# iPad app: builds, signs with your team and installs on the iPad on USB
scripts/install-ipad-app.sh
```

The iPad script finds your team from the "Apple Development" certificate in
the keychain and uses the first iPad connected over USB. Set `TEAM_ID`,
`DEVICE` and `BUNDLE_PREFIX` to override these.

## Privacy

WiredDisplay has no telemetry and no relay server. Picture, sound and input go directly
between your Mac and your iPad, encrypted in every session. The Mac app asks GitHub
whether a newer release exists, and sends no device identifier. Details are in
[SECURITY.md](SECURITY.md).

## Contribute

The most useful contribution right now is a compatibility report. Bug reports,
documentation fixes and code are welcome too: start with [CONTRIBUTING.md](CONTRIBUTING.md).
Design notes are in [docs/DECISIONS.md](docs/DECISIONS.md) and the history of changes is in
[docs/CHANGELOG.md](docs/CHANGELOG.md).

## License

WiredDisplay is licensed under the [GNU General Public License v3.0](LICENSE). You may
use, study, share and modify it. If you distribute a modified version, it must also be under
the GPL‑3.0, with its source available.

WiredDisplay is a personal project and is not affiliated with Apple. Mac, MacBook, iPad,
macOS, iPadOS and Sidecar are trademarks of Apple Inc.
