"""Tests for scripts/check-product-facts.py. Run: python3 -m unittest discover -s Tests/Scripts"""
import importlib.util
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
spec = importlib.util.spec_from_file_location("facts_check", ROOT / "scripts/check-product-facts.py")
check = importlib.util.module_from_spec(spec)
spec.loader.exec_module(check)

TF = "https://testflight.apple.com/join/AAAA1111"
FACTS = {"links": {"testflight": TF}, "claim_statuses": {"VERIFIED_SOFTWARE": "", "UNSUPPORTED": ""}, "claims": []}
BUILD = {"version": "1.2.3", "build": "9", "macos": "14.0", "ipados": {"17.0"},
         "ipad_versions": {"1.2.3"}, "ipad_builds": {"9"}}


class DocumentChecks(unittest.TestCase):
    def document(self, text, name="README.md"):
        with tempfile.TemporaryDirectory() as folder:
            (Path(folder) / "there.md").write_text("x")
            return check.check_document(name, text, FACTS, BUILD, Path(folder))

    def test_clean_text_passes(self):
        self.assertEqual(self.document(f"# Install\n[go](#install) [f](there.md) {TF} WiredDisplay-1.2.3.dmg"), [])

    def test_flags_second_testflight_link(self):
        self.assertIn("TestFlight", self.document("https://testflight.apple.com/join/BBBB2222")[0])

    def test_flags_old_dmg_and_unsupported_claims(self):
        self.assertIn("names DMG 1.2.2", self.document("WiredDisplay-1.2.2.dmg")[0])
        for text in ("Works on any iPad", "zero latency", "Install with SideStore", "Apple Silicon is recommended"):
            self.assertEqual(len(self.document(text)), 1, text)

    def test_flags_price_claims(self):
        self.assertTrue(self.document("Free and open source."))
        self.assertFalse(self.document("Open source, in public beta."))

    def test_flags_missing_file_image_and_anchor(self):
        errors = self.document('[a](gone.md) <img src="gone.png"> [b](#nowhere)')
        self.assertEqual(len(errors), 3)

    def test_ignores_links_inside_code(self):
        self.assertEqual(self.document("```\n[a](gone.md)\n```\n`[b](gone.md)`"), [])

    def test_anchor_matches_github(self):
        self.assertEqual(check.slug("A Mac with no monitor"), "a-mac-with-no-monitor")
        self.assertEqual(check.slug("1. On the `Mac`, now"), "1-on-the-mac-now")


class FactChecks(unittest.TestCase):
    def test_version_and_build_must_match_on_both_apps(self):
        self.assertEqual(check.check_builds(BUILD), [])
        self.assertEqual(len(check.check_builds({**BUILD, "ipad_versions": {"1.2.2"}, "ipad_builds": {"8"}})), 2)

    def test_claim_needs_known_status_and_existing_evidence(self):
        claims = [{"id": "a", "status": "SURE", "wording": "w", "evidence": ["nope.md"]},
                  {"id": "a", "status": "VERIFIED_SOFTWARE", "wording": "w", "evidence": []}]
        errors = "\n".join(check.check_claims({**FACTS, "claims": claims}, ROOT))
        for part in ("unknown status", "does not exist", "duplicate id", "no evidence"):
            self.assertIn(part, errors)

    def test_requirements_must_be_stated(self):
        self.assertEqual(check.check_requirements("g", "Apple silicon, macOS 14, iPadOS 17", BUILD), [])
        self.assertEqual(len(check.check_requirements("g", "macOS 15", BUILD)), 3)


class LinkChecks(unittest.TestCase):
    def test_only_gone_pages_are_errors(self):
        self.assertEqual([check.classify(s) for s in (200, 301, 404, 410, 403, 429, 500)],
                         ["ok", "ok", "broken", "broken", "unknown", "unknown", "unknown"])

    def test_unencoded_url_is_reported_not_raised(self):
        self.assertEqual(check.fetch_status("https://example.com/·")[0], "broken")

    def test_unreachable_network_is_an_error_not_a_pass(self):
        def offline_release():
            raise OSError("offline")
        errors, warnings = check.run_online(ROOT, FACTS, BUILD, fetch=lambda url: ("unknown", "offline"),
                                            latest_release=offline_release)  # no real request (CR-040)
        self.assertTrue(any("no link could be checked" in e for e in errors))
        self.assertTrue(any("could not read the latest release" in w for w in warnings))

    def test_repository_is_clean(self):
        self.assertEqual(check.run_offline(ROOT)[2], [])


if __name__ == "__main__":
    unittest.main()
