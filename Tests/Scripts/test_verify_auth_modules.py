"""CL-006/CL-007: install-pam.sh installs only signed modules from a root-only copy, and reads the
iPad key only from a cache file the user alone can write. The verifier runs without root on
ad-hoc signed fixtures; nothing is installed."""
import shutil
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
VERIFY = ROOT / "scripts/verify-auth-modules.sh"
INSTALL = ROOT / "scripts/install-pam.sh"


def sign(path: Path):
    subprocess.run(["codesign", "--force", "--sign", "-", str(path)], check=True,
                   stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)


@unittest.skipUnless(sys.platform == "darwin" and shutil.which("codesign"), "requires macOS codesign")
class VerifyAuthModulesTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.dir = Path(self.tmp.name)
        src = self.dir / "m.c"
        src.write_text("int wd_marker(void) { return 1; }\n")
        so = self.dir / "pam_wireddisplay.so"
        subprocess.run(["clang", "-shared", "-o", str(so), str(src)], check=True)
        src.unlink()
        bundle = self.dir / "WiredDisplayAuth.bundle/Contents/MacOS"
        bundle.mkdir(parents=True)
        shutil.copy(so, bundle / "WiredDisplayAuth")
        (self.dir / "WiredDisplayAuth.bundle/Contents/Info.plist").write_text(
            '<?xml version="1.0" encoding="UTF-8"?>\n<plist version="1.0"><dict>'
            "<key>CFBundleIdentifier</key><string>org.example.auth</string>"
            "<key>CFBundleExecutable</key><string>WiredDisplayAuth</string></dict></plist>\n")
        sign(so)
        sign(self.dir / "WiredDisplayAuth.bundle")

    def tearDown(self):
        self.tmp.cleanup()

    def run_verify(self, *args):
        return subprocess.run(["bash", str(VERIFY), str(self.dir), *args],
                              stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)

    def test_adhoc_modules_built_by_root_pass(self):
        proc = self.run_verify("--allow-adhoc")
        self.assertEqual(proc.returncode, 0, proc.stderr)

    def test_adhoc_modules_fail_when_a_team_is_required(self):
        proc = self.run_verify("--team", "ABCDE12345")
        self.assertEqual(proc.returncode, 1)
        self.assertIn("not signed by a team", proc.stderr)

    def test_a_changed_module_fails(self):
        with open(self.dir / "pam_wireddisplay.so", "ab") as f:
            f.write(b"\0tampered")
        proc = self.run_verify("--allow-adhoc")
        self.assertEqual(proc.returncode, 1)
        self.assertIn("no valid code signature", proc.stderr)

    def test_an_unsigned_bundle_fails(self):
        subprocess.run(["codesign", "--remove-signature", str(self.dir / "WiredDisplayAuth.bundle")], check=True)
        proc = self.run_verify("--allow-adhoc")
        self.assertEqual(proc.returncode, 1)

    def test_a_linked_module_fails(self):
        real = self.dir / "real.so"
        (self.dir / "pam_wireddisplay.so").rename(real)
        (self.dir / "pam_wireddisplay.so").symlink_to(real)
        proc = self.run_verify("--allow-adhoc")
        self.assertEqual(proc.returncode, 1)
        self.assertIn("missing or linked", proc.stderr)

    def test_an_unsigned_carrier_app_fails(self):
        app = self.dir / "Fake.app/Contents"
        app.mkdir(parents=True)
        proc = self.run_verify("--app", str(self.dir / "Fake.app"))
        self.assertEqual(proc.returncode, 1)
        self.assertIn("app that carries the modules", proc.stderr)

    def test_bad_usage(self):
        self.assertEqual(self.run_verify().returncode, 2)
        self.assertEqual(self.run_verify("--team", "short").returncode, 2)


class InstallPamWiringTests(unittest.TestCase):
    def setUp(self):
        self.script = INSTALL.read_text(encoding="utf-8")

    def test_installs_the_verified_copies(self):
        self.assertIn('bash "${VERIFY}" "${STAGED_MODULES}"', self.script)
        self.assertIn('TMP_SO="${STAGED_MODULES}/pam_wireddisplay.so"', self.script)
        self.assertIn('TMP_BUNDLE="${STAGED_MODULES}/WiredDisplayAuth.bundle"', self.script)
        self.assertNotIn('TMP_BUNDLE="${MODULES}/', self.script)

    def test_prebuilt_outside_the_app_needs_a_team(self):
        self.assertIn("--prebuilt modules outside WiredDisplayHost.app need --team TEAMID", self.script)

    def test_key_cache_is_checked_and_yes_needs_a_fingerprint(self):
        self.assertIn("is a symbolic link; refusing to read the iPad key", self.script)
        self.assertIn("--yes installs a new biometric key only with --expect-fingerprint", self.script)

    def test_app_ships_the_verifier(self):
        build = (ROOT / "scripts/build-host-app.sh").read_text(encoding="utf-8")
        self.assertIn("scripts/verify-auth-modules.sh", build)


if __name__ == "__main__":
    unittest.main()
