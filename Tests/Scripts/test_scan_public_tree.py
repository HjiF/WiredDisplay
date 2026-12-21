"""CL-018: scripts/scan-public-tree.sh reads every path, blob, UTF-16 text, PNG text chunk and the
commit message of a tree before it is published. Fixtures live in a throwaway git repository; nothing
is pushed."""
import os
import struct
import subprocess
import tempfile
import unittest
import zlib
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
SCANNER = ROOT / "scripts/scan-public-tree.sh"
RX = "jdoeexample|feedc0ffee42"
ALLOWED = "jdoeexample-public"


def png_with_chunk(chunk_type: bytes, body: bytes) -> bytes:
    def chunk(t, b):
        return struct.pack(">I", len(b)) + t + b + struct.pack(">I", zlib.crc32(t + b) & 0xFFFFFFFF)
    ihdr = struct.pack(">IIBBBBB", 1, 1, 8, 2, 0, 0, 0)
    return b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", ihdr) + chunk(chunk_type, body) + chunk(b"IEND", b"")


class ScanPublicTreeTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.repo = Path(self.tmp.name)
        self.git("init", "-q")
        (self.repo / "clean.txt").write_text("nothing personal here\n")

    def tearDown(self):
        self.tmp.cleanup()

    def git(self, *args):
        return subprocess.run(["git", *args], cwd=self.repo, check=True,
                              stdout=subprocess.PIPE, text=True).stdout.strip()

    def tree(self):
        self.git("add", "-A")
        return self.git("write-tree")

    def scan(self, message=None):
        env = dict(os.environ, WD_SCAN_RX=RX, WD_SCAN_ALLOWED=ALLOWED)
        args = ["bash", str(SCANNER), self.tree()]
        if message is not None:
            msg = self.repo.parent / f"{self.repo.name}-message.txt"
            msg.write_text(message)
            self.addCleanup(msg.unlink)
            args.append(str(msg))
        return subprocess.run(args, cwd=self.repo, env=env,
                              stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)

    def assert_flags(self, proc, needle):
        self.assertEqual(proc.returncode, 1, proc.stderr)
        self.assertIn(needle, proc.stderr)

    def test_clean_tree_and_message_pass(self):
        proc = self.scan("WiredDisplay 1.2.3: fixes")
        self.assertEqual(proc.returncode, 0, proc.stderr)

    def test_allowed_term_passes(self):
        (self.repo / "readme.md").write_text("see jdoeexample-public on GitHub\n")
        self.assertEqual(self.scan().returncode, 0)

    def test_text_file(self):
        (self.repo / "notes.md").write_text("owner: JDoeExample\n")
        self.assert_flags(self.scan(), "notes.md: identifier in the contents")

    def test_binary_of_any_type(self):
        # .webp and Assets.car were skipped by the old scan, which read only png/jpg/icns.
        (self.repo / "photo.webp").write_bytes(b"RIFF\0\0\0\0WEBP\0\x01feedc0ffee42\0\xff")
        (self.repo / "Assets.car").write_bytes(b"BOMStore\0\0\0jdoeexample\0\x00\xff")
        proc = self.scan()
        self.assert_flags(proc, "photo.webp: identifier in the contents")
        self.assertIn("Assets.car: identifier in the contents", proc.stderr)

    def test_utf16_text(self):
        (self.repo / "Localizable.strings").write_bytes("\ufeffname = jdoeexample;".encode("utf-16-le"))
        self.assert_flags(self.scan(), "Localizable.strings: identifier in UTF-16 text")

    def test_compressed_png_text_chunk(self):
        body = b"Author\0\0" + zlib.compress(b"jdoeexample")
        (self.repo / "icon.png").write_bytes(png_with_chunk(b"zTXt", body))
        self.assert_flags(self.scan(), "icon.png: identifier in a compressed PNG text chunk")

    def test_compressed_itxt_chunk(self):
        body = b"Author\0\x01\0\0\0" + zlib.compress(b"feedc0ffee42")
        (self.repo / "badge.png").write_bytes(png_with_chunk(b"iTXt", body))
        self.assert_flags(self.scan(), "badge.png: identifier in a compressed PNG text chunk")

    def test_file_name(self):
        (self.repo / "jdoeexample-notes.txt").write_text("ok\n")
        self.assert_flags(self.scan(), "jdoeexample-notes.txt: identifier in the file name")

    def test_archive_cannot_be_read(self):
        (self.repo / "bundle.zip").write_bytes(b"PK\x03\x04" + zlib.compress(b"jdoeexample"))
        self.assert_flags(self.scan(), "bundle.zip: archive cannot be scanned")

    def test_commit_message(self):
        self.assert_flags(self.scan("Release by jdoeexample"), "commit message: identifier in the message")

    def test_directory_mode_scans_a_mounted_image(self):
        image = self.repo / "image"
        (image / "WiredDisplayHost.app/Contents/Resources").mkdir(parents=True)
        (image / "README.txt").write_text("hello\n")
        car = image / "WiredDisplayHost.app/Contents/Resources/Assets.car"
        car.write_bytes(b"BOMStore\0jdoeexample\0")
        env = dict(os.environ, WD_SCAN_RX=RX, WD_SCAN_ALLOWED=ALLOWED)
        proc = subprocess.run(["bash", str(SCANNER), str(image)], cwd=self.repo, env=env,
                              stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
        self.assert_flags(proc, "WiredDisplayHost.app/Contents/Resources/Assets.car: identifier in the contents")
        car.write_bytes(b"BOMStore\0clean\0")
        proc = subprocess.run(["bash", str(SCANNER), str(image)], cwd=self.repo, env=env,
                              stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
        self.assertEqual(proc.returncode, 0, proc.stderr)

    def test_missing_pattern_is_a_usage_error(self):
        env = {k: v for k, v in os.environ.items() if k != "WD_SCAN_RX"}
        proc = subprocess.run(["bash", str(SCANNER), self.tree()], cwd=self.repo, env=env,
                              stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
        self.assertNotEqual(proc.returncode, 0)

    def test_publish_script_uses_the_scanner_with_the_message(self):
        script = (ROOT / "scripts/publish-public.sh").read_text(encoding="utf-8")
        self.assertIn('scripts/scan-public-tree.sh "$TREE" "$MESSAGE_FILE"', script)
        self.assertNotIn("-- '*.png' '*.jpg' '*.icns'", script)


if __name__ == "__main__":
    unittest.main()
