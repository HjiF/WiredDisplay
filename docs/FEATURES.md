# WiredDisplay features

The full list, for people who want the details. The [README](../README.md) has the short version, and
[COMPATIBILITY.md](COMPATIBILITY.md) says what has been tested on which hardware.

- **Guided setup on the Mac.** On first launch a Setup Assistant, in the
  same design as the iPad app's welcome screen, walks through:
  - the connection: **USB‑C** (recommended), **Auto** or **Wi‑Fi**;
  - the permissions: Screen Recording, Accessibility and Microphone, each
    with its live status;
  - the optional extras: the audio driver, Touch ID / Face ID, and the native
    **WiredDisplay Camera** extension.

  Each extra can be skipped and installed later from **Settings…**.
  Reopen the assistant at any time from the **Settings** toolbar (**Setup Assistant**) or **Settings › General**.
- **USB‑C first, Wi‑Fi if you choose it.** The default is **USB‑C**: video,
  audio and input travel through `usbmuxd` over the cable, and the app does
  not switch to Wi‑Fi. Switch between **USB‑C**, **Auto**, and **Wi‑Fi** directly
  in the menu bar popover (or **Settings › General**) to use encrypted local
  Wi‑Fi. A new iPad must pair over the cable once first.
- **A real display.** A virtual display at the iPad's native resolution, with
  HiDPI "looks like" sizes: **Larger**, **Default**, **More** and **Most**,
  chosen from the menu bar popover or **Settings › Display** and remembered for
  each iPad. `More`/`Most` render at the full HiDPI framebuffer and downscale on
  the GPU with an area filter; `Larger` encodes and scans out 1:1 native pixels
  without scaling twice. Supports **Display P3** wide color, and can be the main
  display of a Mac with no monitor once you are logged in.
- **Picture quality presets.** HEVC with low-latency and full-detail lanes:
  - **Balanced:** low-latency 4:2:0
  - **Pro:** 4:2:0, 10-bit
  - **Ultra:** 4:4:4, 10-bit (a colour sample for every pixel, so coloured text edges stay sharp)

  You can switch presets live from the menu bar popover or **Settings › Display**.
  If an iPad can't decode a format, or can't decode it fast enough, the Mac
  steps down for that iPad automatically.
- **Follows the Mac's sleep and lock.**
  - Display sleep keeps the session: the iPad goes black and the picture
    comes back when the displays wake.
  - System sleep closes the session cleanly, and it reconnects after wake.
  - While the Mac is locked or in a screensaver, the iPad shows the lock
    screen, never the desktop. A tap or key on the iPad wakes the displays,
    but nothing is clicked or typed into the lock screen.
  - **Keep the display on** and **Keep the Mac awake** choose whether the
    displays, or the Mac itself, may sleep on their own while an iPad is
    connected.
- **Audio both ways.** Mac sound plays on the iPad speakers, and the iPad
  microphone can be used on the Mac. Both are optional and use an included
  audio driver, installed via a signed macOS `.pkg` (**Installer.app**) from
  **Settings › Audio** with a 3-step **Quick Audio Setup** checklist (driver
  install, Microphone permission check, and 1-click **Switch to iPad Speaker**).
  When the driver is installed or updated, audio reconnects automatically.
  **Both Speakers** plays on the Mac and the iPad together, in sync.
- **Sound that matches where your iPad sits.** With **Both Speakers** on, show
  where the iPad is on the **Mini Desk Map** in **Settings › Audio**, and
  **Acoustic Placement** shapes the sound for that spot:
  - **Left** or **Right**: each device leads the channel on its own side, so the
    stereo image spreads across your desk.
  - **Above**: the iPad plays a wide stereo image while the Mac below it fills in
    the lower tones, tuned to your Mac's own speaker.
  - **Standard**: both devices play the same stereo sound.

  You choose the position yourself; the iPad does not detect it. If you move the
  iPad, pick the new spot and the sound changes while it plays. **Test** plays a
  chime on the left, centre and right so you can check it by ear. While the iPad
  microphone is in use, the Mac speaker pauses to prevent echo.
- **iPad camera as a Mac webcam.** The front camera, with Center Stage where
  the iPad supports it, appears natively in video-call apps as **WiredDisplay
  Camera** through the app's own macOS camera extension (`CMIOExtension`), with
  no other software to install. FaceTime, Zoom, Microsoft Teams and WhatsApp
  were tested with the previous camera path; please report how the built-in
  extension works in your app. It is off until you turn it on.
- **Touch ID / Face ID on the iPad (optional).** Approve `sudo`, the Lock
  Screen, Finder's admin operations, admin dialogs, and `ssh` / `git commit -S`
  (via opt-in `ssh-agent`) on the iPad. The Secure Enclave on the iPad signs
  each approval, and your Mac password keeps working: cancel an admin or Finder
  request on the iPad, and the Mac falls back to the password prompt immediately.
- **2-way Shared Clipboard & File Transfer.** Copy and paste between the Mac
  and the iPad, and send files over the encrypted session. Both directions follow
  the Shared Clipboard switch on the Mac, and entries that password managers
  mark as concealed are skipped on both devices.
- **Apple Pencil.** Direct click and drag, palm rejection, pressure, and
  double-tap or squeeze actions.
- **Sidecar-style touch.**
  - Tap: click.
  - Drag: scroll, with momentum.
  - Hold, then drag: select or move.
  - Two-finger tap: right click.
  - Pinch: zoom.
  - Two-finger rotate: rotate.
  - Three-finger pinch, spread and swipe: copy, paste, undo and redo.
  - Four-finger tap anywhere: open or close the iPad Controls panel (works even
    when the floating Controls button is hidden).
- **Clean Display Mode.** Hide the floating Controls button on the iPad from
  Mac **Settings › Display** for a completely unobstructed screen. Tap with
  **4 fingers** anywhere on the iPad to summon Controls anytime, and the button
  reappears automatically when disconnected.
- **Magic Keyboard and trackpad.**
  - Full keyboard with key repeat.
  - Two-finger scrolling with trackpad phases and momentum.
  - Real macOS **pinch-to-zoom** and **rotate** gestures.
  - Secondary click.
- **Mac shortcuts iPadOS would keep.** These are sent to the Mac with Command:

  | On the iPad keyboard | The Mac receives |
  |---|---|
  | `⌃ Tab`, `⌃ ⇧ Tab` | `⌘ Tab`, `⌘ ⇧ Tab`. Hold `⌃` to keep cycling. |
  | `` ⌃ ` `` | `` ⌘ ` `` |
  | `⌃ Space` | `⌘ Space` (Spotlight) |
  | `⌃ ⇧ 3 / 4 / 5` | `⌘ ⇧ 3 / 4 / 5` (screenshots) |

  `⌃ ↑` and `⌃ ← / →` reach Mission Control and Spaces as they are.
- **Secure by default.**
  - Every session, over **USB‑C** or **Wi‑Fi**, uses an Ed25519 / X25519
    handshake and AES‑256‑GCM encryption.
  - You pair once with a 6-digit code shown on both screens.
  - Input from the iPad is off until you allow it in the menu.
- **Adapts to each iPad.** The iPad reports its panel size, pixel density,
  refresh rate and hardware HEVC support, and the Mac builds the display to
  match. The iPad's Controls panel shows the same details under **This iPad**,
  including the model identifier.
- **Automatic headphone switching.** When AirPods, Bluetooth headphones or
  USB-C earphones connect, sound and the microphone move to them. When they
  disconnect, everything goes back to the iPad. An "output only" option
  keeps the iPad microphone, so AirPods keep full sound quality.
- **Real iPad brightness.** The Mac's brightness keys and the slider in the menu
  bar popover (or **Settings › Display**) set the iPad's actual backlight
  instead of dimming the picture. This works with Apple keyboards and
  third-party keyboards.
- **Menu bar popover & native Settings window.**
  - Quick Liquid Glass **menu bar popover** for everyday controls: Display Space (`Larger`, `Default`, `More`, `Most`), Quality preset (`Balanced`, `Pro`, `Ultra`), iPad brightness, Input, Audio, Camera, and Connection mode (`USB‑C`, `Auto`, `Wi‑Fi`).
  - Dedicated **Settings…** window (`NavigationSplitView` with searchable sidebar and Back/Forward navigation) covering **Overview**, **General**, **Display**, **Audio** (with 3-step Quick Audio Setup), **Input**, **Camera**, **Biometrics & Security**, and **Files**.
- **Local cursor.** The pointer is drawn on the iPad from a separate position
  stream instead of travelling inside the video. A position update crosses the
  cable in about 1 ms on the test setup. That is transport time, not the delay
  from touch to picture.
- **Metal renderer.** The iPad decodes and shows each frame the moment it is
  ready. It never lets more than about 100 ms of frames wait for the decoder,
  so a slower iPad skips ahead instead of falling behind. The system video
  layer is available as an option.
- **Portrait.** Rotate the iPad, and the Mac display becomes a vertical
  monitor.
- **ProMotion.** The Mac can follow a 120 Hz iPad Pro, or stay at a fixed 60 Hz.
  A Reddit user with a MacBook Pro (M5) and an iPad Pro reports a steady frame
  rate above 110 fps on the latest build. The developer tests at 60 Hz only.
- **Several iPads at once.** Each iPad is its own display (not yet tested
  with two iPads). Audio goes to the first iPad that turns it on.
- **Next to Sidecar and DisplayLink.** The Mac app is designed to ignore another
  iPad on Sidecar, an iPhone on the cable and a DisplayLink monitor. This has
  not been tested.
- **Opens at login.** After a restart, log in to the Mac first; the picture
  then appears on the iPad. The login window itself is not shown on the iPad.

## Sharpest picture

- For **Default** / **More** / **Most Space**, setting iPadOS **Display Zoom to
  Default** (Settings › Display & Brightness) gives a 1:1 native stream with
  lowest encode latency.
- If you keep iPadOS **Display Zoom on More Space**, selecting **Larger** in
  WiredDisplay streams and scans out at 1:1 physical pixels, without scaling
  twice.
