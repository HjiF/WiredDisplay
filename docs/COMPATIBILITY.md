# Compatibility

Last reviewed: 13 December 2026, for version 0.5.18.

WiredDisplay is in public beta and the developer owns one Mac and one iPad. This page
separates what the apps require, what has been tested, and what users have reported.

## Requirements

| | Minimum |
|---|---|
| Mac | Apple silicon (M1 or later), macOS 14 Sonoma. The download contains no Intel code. |
| iPad | iPadOS 17 |
| Cable | USB‑C **data** cable. Charge-only cables do not work. |
| Cable for **Pro bitrate** | A 10 Gb/s USB‑C or Thunderbolt cable is recommended. Pro bitrate needs a link of at least 5 Gb/s. |
| Wi‑Fi (optional) | The same local network, after pairing once over the cable |
| Permission | Screen Recording on the Mac. Accessibility for touch, Pencil and keyboard. |

**Why the cable matters.** Pro bitrate sends up to 200 Mb/s, which keeps fast motion
clearer. It turns on only when the Mac and the iPad connect at 5 Gb/s or more. On a slower
cable WiredDisplay still works, at a lower bitrate. The iPad's port counts too: the iPad
(10th generation), for example, has a USB 2 port, so a faster cable makes no difference
there.

## Tested by the developer

| Mac | iPad | Connection | Result |
|---|---|---|---|
| Mac mini (M6), macOS 27.2 | iPad Air 13‑inch (M2), iPadOS 27 | USB‑C | Daily use at 60 Hz, also with no monitor attached |

## Reported by users

The developer has not reproduced these.

| Mac | iPad | Version | Result |
|---|---|---|---|
| Mac mini (M1), macOS 26.0.1 | iPad (10th generation) | 0.3.3, 0.4.0 | Smooth on 0.3.3, lag on 0.4.0 ([issue 1](https://github.com/sibawono/WiredDisplay/issues/1)). A fix shipped in 0.5.1. The reporter has not confirmed it yet. |
| MacBook Pro (M5) | iPad Pro, 120 Hz | Latest build when reported, December 2026 | Holds above 110 fps. An earlier report gave 100 to 110 fps, after the 0.5.14 changes. |
| MacBook Pro, model not recorded | Not recorded | Before 0.5.17 | In use. Mac speaker playback was silent; 0.5.17 includes a fix. |

**Add yours:** [send a compatibility report](https://github.com/sibawono/WiredDisplay/issues/new?template=compatibility_report.yml).
Reports from a MacBook Air, a MacBook Pro, an iPad mini, a standard iPad or an iPad Pro
help most. A report that something failed is as useful as one that it worked.

## Not tested

- A MacBook Air, iMac or Mac Studio, and a MacBook by the developer.
- Two iPads at the same time.
- Running next to Sidecar or a DisplayLink monitor.
- Intel Macs. The download does not run on them, and nobody has tried a source build.

## Features with extra conditions

| Feature | What it needs |
|---|---|
| Ultra and Pro quality | An iPad that decodes the format fast enough. The Mac steps down if it cannot. |
| Mac sound on the iPad, iPad microphone | The optional audio driver and the Microphone permission. The standard HAL audio driver supports macOS 14 and later. The optional AudioDriverKit system extension requires `WiredDisplayHost.app` in `/Applications` and has only been tested by the developer on current macOS (not yet tested on macOS 14, standard non-admin accounts, or MDM-managed Macs; keep the standard HAL driver on those setups). |
| iPad camera as a webcam | The optional camera extension, with the Mac app in `/Applications`. FaceTime, Zoom, Teams and WhatsApp were tested with the previous camera path, not yet with the built-in extension. |
| Touch ID / Face ID approval | An optional administrator install, and an iPad with Touch ID or Face ID. Your Mac password keeps working. |
| Apple Pencil pressure | A Pencil that has it. Pressure has not been verified in every drawing app. |

## A Mac with no monitor

The iPad can be the only screen of a Mac mini, but only after you log in. WiredDisplay
runs inside your user session, so these never appear on the iPad:

- the login window after a restart;
- the FileVault unlock;
- macOS Recovery.

Before you unplug the monitor:

1. Pair the iPad and check that the picture works.
2. Turn on **Open at login**, and **Keep the Mac awake** if you want it.
3. Set up a second way in, such as Screen Sharing or SSH from another device, and test it.
   If FileVault is on, also keep a monitor and keyboard within reach for restarts.
4. Restart once while the monitor is still connected, to learn what you will see.

If the iPad stays on the waiting screen after a restart, unplug the cable for about 10
seconds and plug it back in.
