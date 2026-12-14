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
  Extend or mirror your Mac display over USB-C, or use encrypted local Wi-Fi after pairing.<br>
  Add your iPad’s speakers, microphone and camera with optional setup.<br>
  Open source · Public beta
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
  <a href="https://github.com/sibawono/WiredDisplay/releases/latest"><strong>Download the Mac app from Releases</strong></a>
  &nbsp;·&nbsp;
  <a href="https://testflight.apple.com/join/Jv2ZT4GU"><strong>Get the iPad beta on TestFlight</strong></a>
</p>

**Install both apps.** You’ll need an Apple silicon Mac running macOS 14 or later, an iPad running iPadOS 17 or later, and a USB-C data cable for the first connection.

[Quick start](#install) · [Compatibility](docs/COMPATIBILITY.md) · [Get help](#get-help) · [Website](https://wireddisplay.bawono.pro/)

<p align="center">
  <img src="docs/images/demo.webp" width="760" alt="WiredDisplay on an iPad: the app connects to the Mac, shows the Mac desktop, then disconnects">
</p>

<p align="center">
  <img src="docs/images/settings-tour.webp" width="760" alt="A tour on the Mac: the WiredDisplay menu bar popover opens, then Settings goes through Overview, General, Display, Audio, Input, Camera, Biometrics &amp; Security and Files"><br>
  The menu bar and Settings on the Mac. The frame rate reads low here because little on the screen is moving.
</p>

## Install

**Using an iPad as your only screen?** WiredDisplay starts after you log in. Your iPad won’t show the login window after a restart, FileVault unlock or Recovery. [Prepare a backup before disconnecting your monitor](docs/COMPATIBILITY.md#a-mac-with-no-monitor).

### 1. Install on your Mac

Download the `WiredDisplay-<version>.dmg` file from the [latest release](https://github.com/sibawono/WiredDisplay/releases/latest). Open it, drag **WiredDisplayHost** into **Applications**, then open the app. Look for it in the menu bar. The official Mac download is signed and notarized.

<details>
<summary>Prefer Homebrew?</summary>

Use this instead of downloading the disk image, then open WiredDisplayHost.

```bash
brew install --cask sibawono/tap/wireddisplay
```

</details>

### 2. Install on your iPad

Install **TestFlight** from the App Store. Open the [WiredDisplay beta invitation](https://testflight.apple.com/join/Jv2ZT4GU) on your iPad and tap **Install**.

### 3. Connect

1. In the Mac Setup Assistant, choose **USB-C** and allow **Screen Recording**.
2. Connect the iPad with a USB-C data cable. Open WiredDisplay on the iPad and keep it in the foreground.
3. When the iPad shows a six-digit code, tap **Pair**. The Mac accepts your first iPad without asking. If you add another iPad later, the Mac asks too: check that both show the same code.

You can now move a window to your iPad or mirror your Mac. To go wireless, select Wi-Fi on the Mac after pairing by cable. For the **Pro bitrate** option, use a 10 Gb/s USB-C or Thunderbolt cable.

[Detailed setup instructions in English and Indonesian](docs/share/PANDUAN-INSTALASI.txt)

## Get help

- **No picture?** Check that you’re logged in on the Mac and that the cable carries data. After a restart, try unplugging it for about 10 seconds and reconnecting.
- **No touch input?** Allow Accessibility on the Mac and enable **Touch, Pencil & Keyboard** in the menu bar.
- **Removing the app?** In WiredDisplay Settings on your Mac, use **Uninstall** for each optional component you installed before deleting the app.

[Ask a question](https://github.com/sibawono/WiredDisplay/discussions) · [Report a bug](https://github.com/sibawono/WiredDisplay/issues/new?template=bug_report.yml) · [Share your setup](https://github.com/sibawono/WiredDisplay/issues/new?template=compatibility_report.yml)

GitHub issues are public. Remove personal information from logs and screenshots. [Report security concerns privately](SECURITY.md).

## What you can do

Keep notes on your iPad while you write on your Mac. Scroll through a document with two fingers, use your keyboard, or draw with Apple Pencil. Input is off by default. Pencil pressure hasn’t been verified across drawing apps.

For calls, install the optional audio driver and camera extension in WiredDisplay Settings on the Mac. Keep the app in **Applications** for the camera extension. Try a test call before your meeting.

You can also copy text on one device and paste it on the other, or send files across. An optional administrator installation lets you approve selected Mac prompts with Touch ID or Face ID on your iPad. Your Mac password remains available and is required after a restart.

[Explore all features](docs/FEATURES.md)

## Already using Sidecar?

If both devices use the same Apple Account and you just need a second screen, try Sidecar first. WiredDisplay is worth a look when you want to:

- care for the picture. Over USB-C, the Mac draws at your iPad’s own resolution, and you choose the quality. The goal is to feel like a screen plugged straight into your Mac;
- approve with a fingerprint or a glance on a Mac without Touch ID, such as a Mac mini;
- stay on the cable, or go wireless on your local network after pairing;
- use your iPad’s camera or microphone on your Mac;
- connect an iPad that uses a different Apple Account.

[Compare display options](https://wireddisplay.bawono.pro/#compare)

## Guides

- [Use an iPad as a second monitor for your Mac](https://wireddisplay.bawono.pro/guides/ipad-as-second-monitor-mac/)
- [Use an iPad as your Mac mini’s only display](https://wireddisplay.bawono.pro/guides/ipad-only-display-mac-mini/)
- [Use an iPad as a webcam and speakers for your Mac](https://wireddisplay.bawono.pro/guides/ipad-webcam-speakers-mac/)
- [Connect a work Mac and a personal iPad with different Apple Accounts](https://wireddisplay.bawono.pro/guides/sidecar-different-apple-account/)
- [Build a portable Mac mini setup](https://wireddisplay.bawono.pro/articles/portable-mac-mini/)
- [Check if an iPad can help with a broken MacBook screen](https://wireddisplay.bawono.pro/guides/macbook-broken-screen/)

[See all guides and comparisons](https://wireddisplay.bawono.pro/articles/)

## What has been tested

I use a Mac mini (M6) with a 13-inch iPad Air (M2) over USB-C at 60 Hz. Other users have reported setups with a MacBook Pro, a Mac mini (M1) or an iPad Pro. Performance at 120 Hz hasn’t been verified. Video is compressed, and full display latency hasn’t been measured.

[See tested setups and community reports](docs/COMPATIBILITY.md)

## Limitations

- **Private APIs.** The virtual display (`CGVirtualDisplay`) and the trackpad gesture
  events are not public macOS APIs. A future macOS release may break them.
- **Not sandboxed.** The Mac app runs outside the App Sandbox.
- **No picture before login.** The login window after a restart, the FileVault unlock
  and Recovery do not appear on the iPad.
- **No wake from system sleep.** The iPad can wake the displays, not a sleeping Mac. Turn
  on **Keep the Mac awake** to stop it from sleeping on its own while connected.
- **The iPad app must stay open** in the foreground for the picture.
- **Older iPads** may not decode the highest quality settings fast enough. The Mac reduces quality
  for that iPad and shows the limit in **Settings › Display**.
- **Trackpad swipes** with three or four fingers stay with iPadOS.

## Privacy

WiredDisplay sends your screen, sound and input directly between your devices over an encrypted connection. The app uses no cloud relay or usage telemetry. The Mac app checks GitHub for updates without sending a device identifier. [Read about security](SECURITY.md).

## Why I made this

When my MacBook Pro broke, I switched to a Mac mini. Then I needed to work away from home. I started looking for a portable monitor before I realised I already had a screen I loved on my desk.

I started with the microphone and speakers because I had meetings to join. These days, once I’ve logged in, my iPad is the only screen I use with my Mac mini. Some days I spend more than five hours working on it.

## Screenshots

<details>
<summary>See the Mac menu bar, Settings and iPad controls</summary>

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
    <img src="docs/images/settings-overview.png" width="680" alt="WiredDisplay Settings window (Overview): live session status, local performance statistics, and quick controls">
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

</details>

## For developers

[Building from source](docs/BUILDING.md) · [Architecture](docs/ARCHITECTURE.md) · [Contributing](CONTRIBUTING.md) · [Security](SECURITY.md)

## License

WiredDisplay is licensed under the [GNU General Public License v3.0](LICENSE). You may
use, study, share and modify it. If you distribute a modified version, it must also be under
the GPL‑3.0, with its source available.

WiredDisplay is a personal project and is not affiliated with Apple. Mac, MacBook, iPad,
macOS, iPadOS and Sidecar are trademarks of Apple Inc.
