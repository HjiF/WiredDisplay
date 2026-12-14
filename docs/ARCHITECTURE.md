# Architecture

WiredDisplay is two apps that talk directly to each other: a menu bar app on the Mac and an app on the iPad. There is no server between them.

```mermaid
flowchart LR
  subgraph Mac["Mac: WiredDisplayHost"]
    VD["Virtual display"] --> CAP["ScreenCaptureKit"] --> ENC["HEVC encoder"]
    AUD["Audio driver (optional)"]
    INJ["Input events"]
    CAM["Camera extension (optional)"]
  end
  LINK{{"USB-C or local Wi-Fi, encrypted"}}
  subgraph iPad["iPad: WiredDisplay"]
    DEC["HEVC decoder"] --> MET["Metal"]
    SPK["Speakers and microphone"]
    TCH["Touch, Pencil, keyboard, trackpad"]
    FRO["Front camera"]
  end
  ENC --> LINK --> DEC
  AUD <--> LINK
  LINK <--> SPK
  TCH --> LINK --> INJ
  FRO --> LINK --> CAM
```

<details>
<summary>The same paths in words</summary>

- **Picture.** The Mac creates a virtual display, captures it with ScreenCaptureKit and compresses it as HEVC with VideoToolbox. The iPad decodes it and draws it with Metal.
- **Sound.** An optional audio driver adds an iPad speaker and an iPad microphone to macOS. Sound travels both ways.
- **Input.** Touch, Apple Pencil, keyboard and trackpad events go to the Mac, which turns them into macOS input events. This is off until you allow it.
- **Camera.** The iPad's front camera is sent as H.264 and appears on the Mac through an optional camera extension.

</details>

## Connection

Over USB-C the apps use `usbmuxd`, the macOS service that carries data to iPads and iPhones over a cable. Wi-Fi stays on the local network and works only with an iPad already paired by cable. Every session is encrypted. [SECURITY.md](../SECURITY.md) has the details.

**Pairing.** The iPad always asks before it pairs with a Mac it doesn't know. The Mac accepts the first iPad connected by cable without asking, because a Mac with no monitor has nowhere to show the question. Once an iPad is paired, the Mac asks before it adds another. [Decision D-023](DECISIONS.md) explains why.

## Where things are

| Path | What's there |
|---|---|
| `macOSHost/Host` | The Mac app: menu bar panel, Settings, capture, encoder, input, audio, Touch ID and SSH agent bridges, clipboard and file transfer |
| `macOSHost/Display/CVirtualDisplay` | Objective-C shim for the private `CGVirtualDisplay` API. It is looked up at runtime, and the app shows no display if macOS removes it. |
| `iPadOSClient/WiredDisplayClient` | The iPad app, in SwiftUI and UIKit |
| `Shared/` | Swift modules for the protocol, sessions and encryption, transport, video, geometry and audio |
| `Shared/HostCore` | The Mac app's decisions about power, display sizes and capture sizes, kept separate so they can be tested without hardware |
| `MacVirtualDevices/` | The optional parts: audio driver, camera extension, and the Touch ID / Face ID modules |
| `Tests/Unit`, `Tests/Vectors` | Unit tests, and test vectors for the protocol |
| `scripts/` | Build, install, check and release scripts |
| `docs/product-facts.json` | Each public claim with its evidence, checked by `scripts/check-product-facts.py` |

## Read more

- [Design decisions](DECISIONS.md)
- [Change log](CHANGELOG.md)
- [Capability matrix](CAPABILITY_MATRIX.md) and [risks](RISKS.md)
- [Sleep, lock and wake](POWER_LOCK_WAKE.md)
- [Building from source](BUILDING.md)
