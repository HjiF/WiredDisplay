# Contributing to WiredDisplay

You do not need to write code to help. In order of what the project needs most:

1. **Report your setup.** The developer has one Mac and one iPad, so every other
   combination depends on reports. Use the
   [compatibility report](https://github.com/sibawono/WiredDisplay/issues/new?template=compatibility_report.yml),
   whether it worked or not.
2. **Report a bug** with the [bug form](https://github.com/sibawono/WiredDisplay/issues/new?template=bug_report.yml).
   Steps that reproduce it matter more than a long log.
3. **Fix the documentation.** If a step in the README or the
   [install guide](docs/share/INSTALLATION-GUIDE.txt) confused you, it will confuse others.
4. **Send code.** Open an issue first for anything larger than a small fix.

Questions and ideas go to [Discussions](https://github.com/sibawono/WiredDisplay/discussions).
Report a security problem privately, as described in [SECURITY.md](SECURITY.md).

## Before you post a log

The Mac log is `~/Library/Logs/WiredDisplayHost.log`. Read what you paste and remove your
name, the names of your devices, serial numbers and identifiers (UDID), network names and
file names. Never post passwords, keys or tokens.

## Code

You need Xcode 26 or later on a Mac with Apple silicon.
[Building from source](docs/BUILDING.md) covers signing and where the apps are installed, and
[Architecture](docs/ARCHITECTURE.md) shows how the parts fit together.

```bash
swift build --product WiredDisplayHost
swift test
scripts/check-product-facts.py
```

- Keep a pull request to one change, and say which Mac and iPad you tested on.
  "Not tested on hardware" is a fine answer, as long as it is there.
- Add a test for a bug fix where the code can be tested without an iPad.
- Do not add telemetry, analytics or a cloud service. The project has none by design.
- If you change what the app requires or promises, update
  [docs/product-facts.json](docs/product-facts.json) with the evidence.

Contributions are accepted under the project's license, the
[GPL‑3.0](LICENSE).
