import os
import subprocess
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]


class AudioDextPackagingTests(unittest.TestCase):
    def test_build_audio_dext_fails_when_profile_missing(self):
        env = dict(os.environ)
        env["AUDIO_DEXT_PROFILE"] = "/nonexistent/WiredDisplayAudioDext.provisionprofile"
        proc = subprocess.run(
            ["bash", str(ROOT / "scripts/build-audio-dext.sh")],
            cwd=ROOT,
            env=env,
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            text=True,
        )
        self.assertNotEqual(proc.returncode, 0)
        self.assertIn("provisioning profile not found", proc.stderr)

    def test_build_host_and_dmg_hard_fail_when_wd_audio_dext_enabled(self):
        host_script = (ROOT / "scripts/build-host-app.sh").read_text(encoding="utf-8")
        dmg_script = (ROOT / "scripts/build-dmg.sh").read_text(encoding="utf-8")

        self.assertIn('WD_AUDIO_DEXT=1 requires the AudioDriverKit .dext', host_script)
        self.assertIn('WD_AUDIO_DEXT=1 requires a signed host build', host_script)
        self.assertNotIn('skipping optional AudioDriverKit .dext embed', host_script)

        self.assertIn('WD_AUDIO_DEXT="${WD_AUDIO_DEXT:-0}" ./scripts/build-host-app.sh', dmg_script)
        self.assertIn('lipo -archs "$DEXT_BUNDLE/app.wireddisplay.host.audio"', dmg_script)
        self.assertIn('LSMinimumSystemVersion', dmg_script)
        self.assertIn('codesign --verify --strict --deep "$DEXT_BUNDLE"', dmg_script)


if __name__ == "__main__":
    unittest.main()
