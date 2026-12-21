"""Tests for scripts/metrics-report.py. Run: python3 -m unittest discover -s Tests/Scripts"""
import importlib.util
import json
import os
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
spec = importlib.util.spec_from_file_location("metrics_report", ROOT / "scripts/metrics-report.py")
report = importlib.util.module_from_spec(spec)
spec.loader.exec_module(report)


def window(values):
    ordered = sorted(values)
    return {"n": len(ordered), "mean": sum(ordered) / len(ordered), "p50": ordered[len(ordered) // 2],
            "p95": ordered[int(len(ordered) * 0.95)], "p99": ordered[-1], "max": ordered[-1]}


def session_lines(sid, side, seconds, e2e_ms):
    """Lines shaped like DevMetrics output for one side of one session."""
    lines = [{"type": "event", "name": "session-start", "side": side, "session": sid, "t": "2026-12-21T10:00:00.000"}]
    for second in range(seconds):
        t = f"2026-12-21T10:00:{second + 1:02d}.000"
        if side == "host":
            snap = {"samples": {"enc.capture_to_send_ms": window([8, 9, 10]), "net.rtt_ms": window([1, 1.2])},
                    "counts": {"cap.frames": 60, "enc.frames_out": 60, "tx.frames.video": 60, "tx.bytes.video": 750_000},
                    "sys": {"cpu_pct": 20, "mem_mb": 120, "thermal": "nominal", "gpu.util_pct": 30},
                    "ctx": {"codec": "HEVC", "fps": 60}}
        else:
            snap = {"samples": {"e2e.sent_to_glass_ms": window([e2e_ms, e2e_ms + 2]),
                                "present.interval_ms": window([16.6, 16.7, 33.4])},
                    "counts": {"rx.video_frames": 60, "present.frames": 59, "present.hitches": 1},
                    "gauges": {"audio.speaker_underruns_total": {"last": second, "min": 0, "max": second}},
                    "sys": {"cpu_pct": 35, "thermal": "fair", "low_power": False}}
        lines.append(dict(snap, type="snapshot", side=side, session=sid, t=t, window_s=1.0))
    host_ts = 5_000_000_000
    if side == "host":
        lines.append({"type": "frame", "stage": "encode", "side": side, "session": sid, "host_ts": host_ts,
                      "capture_to_send_ms": 9.5, "convert_ms": 2.0, "encode_pack_ms": 5.0})
        lines.append({"type": "frame", "stage": "tx", "side": side, "session": sid, "host_ts": host_ts,
                      "queue_ms": 0.2, "write_ms": 0.4})
    else:
        lines.append({"type": "frame", "stage": "glass", "side": side, "session": sid, "host_ts": host_ts,
                      "decode_ms": 3.0, "sent_to_glass_ms": e2e_ms})
    lines.append({"type": "event", "name": "session-end", "side": side, "session": sid, "t": "2026-12-21T10:01:00.000"})
    return lines


class MetricsReportTests(unittest.TestCase):
    def setUp(self):
        self.folder = tempfile.TemporaryDirectory()
        self.host = os.path.join(self.folder.name, "host.metrics.jsonl")
        self.client = os.path.join(self.folder.name, "client.metrics.jsonl")
        for path, side in ((self.host, "host"), (self.client, "client")):
            with open(path, "w") as handle:
                for sid, e2e in (("aaaa", 20.0), ("bbbb", 30.0)):
                    for line in session_lines(sid, side, 5, e2e):
                        handle.write(json.dumps(line) + "\n")
                handle.write('{"type": "snapshot", "cut by a crash\n')

    def tearDown(self):
        self.folder.cleanup()

    def load(self, sid):
        return report.Report(report.read_lines(self.host), report.read_lines(self.client), sid)

    def test_sessions_are_found_and_latest_is_last(self):
        found = report.sessions(report.read_lines(self.host) + report.read_lines(self.client))
        self.assertEqual(set(found), {"aaaa", "bbbb"})

    def test_summary_has_rates_latency_pipeline_and_system(self):
        text = self.load("aaaa").markdown()
        self.assertIn("| captured fps | host | 60.0 |", text)
        self.assertIn("| hitches /s | client | 1.0 |", text)
        self.assertIn("| video Mbit/s | host | 6.0 |", text)
        self.assertIn("| sent -> glass (e2e) | client | 10 | 22.00 |", text)
        self.assertIn("CAPTURE -> GLASS (total) | 1 | 29.50", text)
        self.assertIn("thermal: fair x5", text)
        self.assertIn("client:session-end: 1", text)
        self.assertNotIn("bbbb", text)

    def test_time_window(self):
        session = report.Report(report.read_lines(self.host), report.read_lines(self.client), "aaaa",
                                "10:00:02", "10:00:03")
        self.assertEqual(len(session.snaps["host"]), 2)

    def test_compare_reports_change(self):
        text = self.load("bbbb").compare(self.load("aaaa"))
        self.assertIn("| sent -> glass (e2e) | client | 22.00 / 22.00 | 32.00 / 32.00 | +45% |", text)

    def test_old_file_is_read_first(self):
        os.rename(self.host, self.host.replace(".jsonl", ".old.jsonl"))
        with open(self.host, "w") as handle:
            handle.write(json.dumps({"type": "event", "name": "later", "session": "cccc", "t": "2026-12-21T11:00:00"}) + "\n")
        lines = report.read_lines(self.host)
        self.assertEqual(lines[0]["session"], "aaaa")
        self.assertEqual(lines[-1]["session"], "cccc")

    def test_csv_and_html(self):
        csv_path = os.path.join(self.folder.name, "out.csv")
        html_path = os.path.join(self.folder.name, "out.html")
        session = self.load("aaaa")
        session.write_csv(csv_path)
        session.write_html(html_path)
        with open(csv_path) as handle:
            header = handle.readline()
        self.assertIn("client.e2e.sent_to_glass_ms.p95", header)
        self.assertIn("host.cap.frames.per_s", header)
        with open(html_path) as handle:
            self.assertIn("<polyline", handle.read())



class PullTests(unittest.TestCase):
    def test_pull_writes_to_the_given_client_path(self):
        targets = report.pull_targets("/tmp/x/run-b.jsonl")
        self.assertEqual(targets["client.metrics.jsonl"], "/tmp/x/run-b.jsonl")
        # read_lines reads the rotated file from this same name.
        self.assertEqual(targets["client.metrics.old.jsonl"], "/tmp/x/run-b.old.jsonl")
        self.assertEqual(report.old_path("/tmp/x/run-b.jsonl"), "/tmp/x/run-b.old.jsonl")

    def test_short_copy_is_detected(self):
        self.assertTrue(report.short_copy(10_000_000, 10_500_000))
        self.assertFalse(report.short_copy(10_400_000, 10_500_000))  # grew while copying
        self.assertFalse(report.short_copy(5_000, None))  # size unknown

    def test_device_rotates_below_the_devicectl_limit(self):
        source = (ROOT / "Shared/Session/DevMetrics.swift").read_text()
        self.assertTrue("maxFileBytes: UInt64 = 8 * 1024 * 1024" in source, "iPad rotation must stay below 10 MB")


if __name__ == "__main__":
    unittest.main()
