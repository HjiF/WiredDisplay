# Security Policy

## Security Architecture

WiredDisplay is designed to run **100% locally** with **zero telemetry** and no cloud relay servers:

- **Transport & Encryption:** Video, audio, clipboard, file transfers, and input travel directly over USB‑C (`usbmuxd`) by default, or over encrypted local Wi‑Fi for already-paired devices. Every session uses an **Ed25519 / X25519** handshake with **6-digit SAS pairing** and **AES‑256‑GCM** authenticated encryption.
- **Input Safety:** Input from the iPad is disabled by default. While the Mac is locked, sleeping, or in a screensaver, clicks, drags, and keystrokes are blocked at the host (`InputGate`) so no tap or keystroke reaches the Lock Screen password field.
- **Biometrics (Opt-In Touch ID / Face ID):**
  - Approvals are signed inside the iPad's **Secure Enclave** (`BiometricAuthKey`).
  - The host PAM/Authorization bridge serves `root` only, verifies key files with hardened `openat`/`O_NOFOLLOW`/`fstat` checks, and always falls back cleanly to your Mac password if canceled or disconnected.
- **Clipboard Privacy:** Shared Clipboard skips concealed and transient items, such as those from password managers, on both devices. The iPad sends copied text only while Shared Clipboard is on at the Mac.
- **Updates:** The host checks GitHub's public `releases/latest` API; no device identifiers are sent. An update is downloaded and installed only when you choose to. The download must come from this repository's GitHub release assets and stay within a size limit. Before the app is replaced, the new copy must pass a strict code-signature check, carry the same Developer ID team as the running app, pass Gatekeeper (`spctl`), and be newer than the installed version. If `/Applications` is not writable by your account, macOS asks for an administrator password, and the checks run again as root before the copy.

## Supported Versions

Security fixes are provided for the latest released version of WiredDisplay.

## Reporting a Vulnerability

If you discover a security vulnerability (especially in `SecureChannel`, the PAM / `AuthorizationPlugin` bridge, or `SSHAgentServer`), please report it privately rather than opening a public issue:

- Use **GitHub Private Vulnerability Reporting** under the **Security** tab of this repository (`Security › Advisories › Report a vulnerability`).

Please include reproduction steps, affected version, and macOS/iPadOS versions. We will acknowledge reports promptly and coordinate a fix before public disclosure.
