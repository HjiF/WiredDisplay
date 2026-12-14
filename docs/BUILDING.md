# Building from source

You don't need this page to use WiredDisplay. The [install steps](../README.md#install) use the signed Mac download and TestFlight.

## What you need

- A Mac with Apple silicon.
- Xcode 26 or later. The apps use Liquid Glass, which older versions can't compile.
- For the iPad app: an iPad on USB with Developer Mode on, and an Apple Account added in **Xcode › Settings › Accounts**. A free Personal Team works, but its installs expire after 7 days.

## Check the code

```bash
swift build
swift test
```

Both are safe to run: they install nothing and don't change your displays. `scripts/verify.sh` runs them too, along with the iPad SDK builds and two read-only probes.

## Mac app

```bash
scripts/build-host-app.sh
```

The script builds a release version, signs it and installs it. The last line it prints is the exact path and the command that opens the app.

**It replaces an installed copy.** The app goes to `/Applications/WiredDisplayHost.app`, or to `~/Applications` if your account can't write to `/Applications`. A WiredDisplayHost already in that folder is removed first, including the official download. To keep that one, choose another folder:

```bash
INSTALL_DIR="$HOME/Applications/WiredDisplay-dev" scripts/build-host-app.sh
```

Quit the running app before you open the new one. If the old version still appears, check that you opened the path the script printed.

### Signing

The script uses the first Developer ID Application certificate in your keychain, then the first Apple Development certificate. Without either, it signs ad hoc.

| Variable | What it does |
|---|---|
| `SIGN_IDENTITY` | Uses another certificate. `-` signs ad hoc. |
| `INSTALL_DIR` | Installs to another folder. |
| `CONFIG` | `debug` instead of `release`. |

- With an ad hoc signature, macOS may ask for Screen Recording and Accessibility again after each build. A certificate keeps those permissions.
- Your build has a different bundle ID from the official app, so macOS asks for permissions separately.
- The audio driver and the Touch ID / Face ID modules are built with the app. Install them from **Settings…**, like in the official version.
- The camera extension is left out unless you supply provisioning profiles for the app and the extension (`HOST_PROFILE` and `CAMERA_PROFILE`).

## iPad app

Connect the iPad with a USB data cable, unlock it, and choose a bundle prefix of your own:

```bash
BUNDLE_PREFIX=com.example.yourname scripts/install-ipad-app.sh
```

The script builds a release version and installs it, but doesn't open it.

| Variable | Default |
|---|---|
| `BUNDLE_PREFIX` | `app.wireddisplay`, which belongs to the official app. Set your own. |
| `TEAM_ID` | The team of the first Apple Development certificate in your keychain. |
| `DEVICE` | The first iPad connected over USB. With more than one, set the UDID. `xcrun devicectl list devices` lists them. |
| `BUNDLE_ID` | An App ID you have already registered, if your team can't create another. Installing over another app's ID replaces that app. |
| `CONFIG` | `Release`. `Debug` is slower. |

If the script finds no certificate, create one in **Xcode › Settings › Accounts › Manage Certificates**.

## Next

- [How the apps fit together](ARCHITECTURE.md)
- [Contributing](../CONTRIBUTING.md), including what to remove from a log before you post it
