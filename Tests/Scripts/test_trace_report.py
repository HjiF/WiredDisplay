"""Tests for the DevTrace part of scripts/metrics-report.py. Run: python3 -m unittest discover -s Tests/Scripts"""
import importlib.util
import json
import os
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
spec = importlib.util.spec_from_file_location("metrics_report_trace", ROOT / "scripts/metrics-report.py")
report = importlib.util.module_from_spec(spec)
spec.loader.exec_module(report)

SID = "00000000000000ab"
MS = 1_000_000
FRAME = 16_666_667
OFF = 1_000_000_000  # host = iPad + OFF
BASE = 50_000_000_000


def host_frame(i, d6):
    return {"type": "f", "wts": d6, "lane": "444/10", "key": i == 0, "replay": False, "bytes": 90_000,
            "dirty": 0.2, "cap_pts": d6 - 21 * MS, "d1": d6 - 20 * MS, "d2": d6 - 15 * MS, "d3": d6 - 12 * MS,
            "d4": d6 - 11 * MS, "d5": d6 - 1 * MS, "d6": d6, "qd": 0, "drop": None}


def client_frame(d6, decode_ms=5, shown=True):
    d8 = d6 + 2 * MS - OFF
    d9 = d8 + MS // 10
    d10 = d9 + decode_ms * MS
    d11 = d10 + 2 * MS
    return {"type": "f", "wts": d6, "d8": d8, "path": "metal", "d9": d9, "d10": d10, "dreq": d10 + MS // 2,
            "dacq": d10 + MS, "d11": d11, "g0": d11 + MS // 10, "g1": d11 + MS, "d13": d11 + 10 * MS if shown else None,
            "shown": shown, "drop": None if shown else "replaced_before_shown"}


class TraceReportTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.host = os.path.join(self.tmp.name, "host")
        self.client = os.path.join(self.tmp.name, "client")
        os.makedirs(self.host)
        os.makedirs(self.client)

    def tearDown(self):
        self.tmp.cleanup()

    def write_parts(self, folder, dev, chunks, meta=None):
        for n, lines in enumerate(chunks, start=1):
            first = {"type": "meta", "dev": dev, "schema": 1, "sid": SID, "part": n, "fps_target": 60,
                     "model": "Mac16,10" if dev == "host" else "iPad14,10", "lane": "444/10",
                     "app_version": "0.5.19", "build": "35", "transport": "usb"}
            first.update(meta or {})
            path = os.path.join(folder, f"trace-20261221-120000-{SID}-{n:04d}.jsonl")
            with open(path, "w") as handle:
                for line in [first] + lines:
                    handle.write(json.dumps(line) + "\n")

    def session(self, count=120, slow=None, send_gap=FRAME, host_events=(), host_meta=None, split=True):
        sends = [BASE + i * send_gap for i in range(count)]
        hosts = [host_frame(i, d6) for i, d6 in enumerate(sends)]
        writes = [{"type": "w", "wts": d6, "d7": d6 + MS // 2} for d6 in sends]
        clients = [client_frame(d6, decode_ms=45 if i == slow else 5) for i, d6 in enumerate(sends)]
        host_lines = list(host_events) + hosts + writes
        half = len(host_lines) // 2
        self.write_parts(self.host, "host", [host_lines[:half], host_lines[half:]] if split else [host_lines],
                         host_meta)
        clock = [{"type": "ev", "kind": "clock", "t": BASE - OFF - 10 * MS, "off": OFF, "offs": 200_000},
                 {"type": "ev", "kind": "clock_check", "t": BASE - OFF, "diff_ns": 20_000}]
        self.write_parts(self.client, "client", [clock + clients])

    def summary(self):
        host = report.read_trace(report.trace_parts(self.host)[SID])
        client = report.read_trace(report.trace_parts(self.client)[SID])
        return report.trace_summary(host, client)

    def test_join_and_waterfall(self):
        self.session(count=360)  # 6 s: one full 5 s window
        s = self.summary()
        self.assertEqual(s["join"], (360, 360))
        stages = dict(s["waterfall"])
        self.assertAlmostEqual(stages["sent -> received (d6->d8)"]["p50"], 2.0, places=3)
        self.assertAlmostEqual(stages["encode (d4->d5)"]["p50"], 10.0, places=3)
        self.assertAlmostEqual(stages["send queue + write (d6->d7)"]["p50"], 0.5, places=3)
        # 20 (capture -> send) + 2 + 0.1 + 5 + 2 + 10
        self.assertAlmostEqual(stages["CAPTURE -> GLASS (d1->d13)"]["p50"], 39.1, places=3)
        self.assertEqual(s["hitches"], [])
        self.assertEqual(s["over_budget"], (0, 360))
        self.assertAlmostEqual(s["fps"]["glass"][0], 60.0, delta=0.5)

    def test_parts_are_read_in_order_with_their_meta(self):
        self.session()
        files = report.trace_parts(self.host)[SID]
        self.assertEqual([os.path.basename(f)[-10:] for f in files], ["0001.jsonl", "0002.jsonl"])
        side = report.read_trace(files)
        self.assertEqual(len(side["frames"]), 120)
        self.assertEqual(len(side["writes"]), 120)
        self.assertEqual(side["meta"]["model"], "Mac16,10")

    def test_one_slow_decode_is_a_hitch_with_decode_as_suspect(self):
        self.session(slow=60)
        hitches = self.summary()["hitches"]
        self.assertEqual(len(hitches), 1)
        self.assertEqual(hitches[0]["suspect"], "decode (d9->d10)")
        self.assertAlmostEqual(hitches[0]["extra_ms"], 40.0, places=2)

    def test_a_clock_offset_change_is_not_a_hitch(self):
        self.session()
        path = report.trace_parts(self.client)[SID][0]
        with open(path, "a") as handle:  # offset moves by 30 ms in the middle of the session
            handle.write(json.dumps({"type": "ev", "kind": "clock", "t": BASE + 60 * FRAME - OFF,
                                     "off": OFF + 30 * MS, "offs": 200_000}) + "\n")
        self.assertEqual(self.summary()["hitches"], [])

    def test_part_numbers_past_9999_are_read(self):
        self.assertTrue(report.TRACE_PART.match(f"trace-20261221-120000-{SID}-10000.jsonl"))

    def test_a_still_screen_is_not_a_hitch(self):
        # The Mac sends twice a second; the glass follows. Long gaps, no hitch.
        self.session(count=20, send_gap=500 * MS)
        self.assertEqual(self.summary()["hitches"], [])

    def test_split_by_power_condition(self):
        switch = {"type": "ev", "kind": "power_source", "t": BASE + 60 * FRAME + 1, "ac": False, "lpm": True}
        self.session(host_events=[switch], host_meta={"ac": True, "lpm": False, "thermal": 0})
        rows = {(r["ac"], r["lpm"]): r for r in self.summary()["conditions"]}
        self.assertEqual(rows[(True, False)]["frames"], 61)
        self.assertEqual(rows[(False, True)]["frames"], 59)

    def test_cut_line_and_short_part_are_reported(self):
        self.session(split=False)
        path = report.trace_parts(self.client)[SID][0]
        with open(path, "a") as handle:
            handle.write('{"type":"f","wts":12')
        s = self.summary()
        self.assertEqual(s["bad_lines"], 1)
        text = report.trace_markdown(s, SID)
        self.assertIn("1 cut lines", text)
        name = os.path.basename(path)
        size = os.path.getsize(path)
        self.assertEqual(report.short_parts(self.client, {name: size + 1_000_000}), [name])
        self.assertEqual(report.short_parts(self.client, {name: size}), [])
        self.assertEqual(report.short_parts(self.client, {"trace-20261221-120000-00000000000000cd-0001.jsonl": 10}),
                         ["trace-20261221-120000-00000000000000cd-0001.jsonl"])

    def test_markdown_and_baseline_columns(self):
        self.session()
        s = self.summary()
        text = report.trace_markdown(s, SID, baseline=s)
        self.assertIn("(100.00 %)", text)
        self.assertIn("base p50", text)
        self.assertIn("Mac16,10", text)
        self.assertIn("MB/hour", text)

    def test_frames_the_ipad_did_not_show_count_as_drops(self):
        self.session(count=10)
        path = report.trace_parts(self.client)[SID][0]
        with open(path, "a") as handle:
            handle.write(json.dumps(client_frame(BASE + 10 * FRAME, shown=False)) + "\n")
        self.assertEqual(self.summary()["drops"]["iPad"], {"replaced_before_shown": 1})


if __name__ == "__main__":
    unittest.main()
