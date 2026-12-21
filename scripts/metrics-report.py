#!/usr/bin/env python3
"""Summarise WiredDisplay dev metrics (host + iPad) for one session.

On the owner's Mac and iPad the metrics are always on (P-065: a marker file next to
each metrics file). Elsewhere:
  host:  open /Applications/WiredDisplayHost.app --args --dev-metrics
  iPad:  Debug build, or launch argument / user default -WDDevMetrics YES

The per-frame trace (DevTrace, P-066) runs whenever the metrics do, unless
WDDevTrace is NO (host: --dev-trace off). Its parts are in
~/Library/Logs/WiredDisplayHost.trace and the iPad's Documents/trace.

Examples:
  scripts/metrics-report.py --pull                       # pull the iPad file, report the latest session
  scripts/metrics-report.py --list                       # sessions in the files
  scripts/metrics-report.py --session 3fa1... --html out.html --csv out.csv
  scripts/metrics-report.py --baseline-session 9c02...   # A/B against an earlier session
  scripts/metrics-report.py --baseline-host old/host.jsonl --baseline-client old/client.jsonl
  scripts/metrics-report.py --pull --trace               # also pull Documents/trace; add the frame trace report
  scripts/metrics-report.py --trace --session 3fa1... --baseline-session 9c02...

--pull uses DEVICE (UDID) or the first wired iPad, and BUNDLE_ID or
BUNDLE_PREFIX.client (default app.wireddisplay.client), the same as
scripts/install-ipad-app.sh. Standard library only.
"""
import argparse
import bisect
import csv
import html
import json
import os
import re
import statistics
import subprocess
import sys
import tempfile
from collections import defaultdict

HOST_DEFAULT = os.path.expanduser("~/Library/Logs/WiredDisplayHost.metrics.jsonl")
CLIENT_DEFAULT = os.path.join("docs", "evidence", "metrics", "client.metrics.jsonl")

# The metrics that matter most, in pipeline order, for the summary and the A/B table.
KEY_SAMPLES = [
    ("host", "cap.interval_ms", "capture interval"),
    ("host", "enc.convert_ms", "convert (GPU)"),
    ("host", "enc.encode_pack_ms", "encode + pack"),
    ("host", "enc.capture_to_send_ms", "capture -> send queue"),
    ("host", "tx.video_queue_ms", "send queue wait"),
    ("host", "tx.video_write_ms", "socket write"),
    ("host", "net.rtt_ms", "control RTT"),
    ("client", "rx.arrival_interval_ms", "arrival interval"),
    ("client", "rx.sent_to_enqueue_ms", "sent -> enqueued"),
    ("client", "present.decode_ms", "decode"),
    ("client", "present.drawable_wait_ms", "drawable wait"),
    ("client", "present.gpu_ms", "render GPU"),
    ("client", "present.submit_to_glass_ms", "submit -> glass"),
    ("client", "present.enqueue_to_glass_ms", "enqueued -> glass"),
    ("client", "present.interval_ms", "present interval"),
    ("client", "present.added_jitter_ms", "added jitter vs Mac send gap"),
    ("client", "e2e.sent_to_glass_ms", "sent -> glass (e2e)"),
]
KEY_RATES = [
    ("host", "cap.frames", "captured fps"),
    ("host", "enc.frames_out", "encoded fps"),
    ("host", "tx.frames.video", "sent fps"),
    ("client", "rx.video_frames", "received fps"),
    ("client", "present.frames", "on glass fps"),
    ("client", "present.hitches", "hitches /s"),
    ("host", "tx.bytes.video", "video Mbit/s"),
]


def read_lines(path):
    if not path or not os.path.exists(path):
        return []
    out = []
    for name in (old_path(path) if path.endswith(".jsonl") else None, path):
        if not name or not os.path.exists(name):
            continue
        with open(name, encoding="utf-8") as handle:
            for raw in handle:
                raw = raw.strip()
                if not raw:
                    continue
                try:
                    line = json.loads(raw)
                except json.JSONDecodeError:
                    continue  # a line cut by a crash
                out.append(line)
    return out


def sessions(lines):
    """session id -> first and last wall time and line count."""
    found = {}
    for line in lines:
        sid = line.get("session")
        if not sid:
            continue
        entry = found.setdefault(sid, {"first": line.get("t", ""), "last": line.get("t", ""), "lines": 0})
        entry["last"] = line.get("t", entry["last"])
        entry["lines"] += 1
    return found


def pick(lines, sid):
    return [line for line in lines if line.get("session") == sid]


def snapshots(lines):
    return [line for line in lines if line.get("type") == "snapshot"]


def pct(values, p):
    if not values:
        return None
    ordered = sorted(values)
    return ordered[min(len(ordered) - 1, int(len(ordered) * p))]


def sample_summary(snaps, name):
    """Across windows: median p50, median p95, worst p99, max, total n (weighted by window)."""
    windows = [s["samples"][name] for s in snaps if name in s.get("samples", {}) and s["samples"][name].get("n")]
    if not windows:
        return None
    return {
        "n": sum(w["n"] for w in windows),
        "p50": statistics.median(w["p50"] for w in windows),
        "p95": statistics.median(w["p95"] for w in windows),
        "p99": max(w["p99"] for w in windows),
        "max": max(w["max"] for w in windows),
        "mean": sum(w["mean"] * w["n"] for w in windows) / sum(w["n"] for w in windows),
    }


def rate_summary(snaps, name):
    seconds = sum(s.get("window_s", 0) for s in snaps)
    total = sum(s.get("counts", {}).get(name, 0) for s in snaps)
    per_window = [s.get("counts", {}).get(name, 0) / s["window_s"] for s in snaps if s.get("window_s")]
    if not seconds:
        return None
    return {"total": total, "rate": total / seconds, "min": min(per_window, default=0),
            "p05": pct(per_window, 0.05) or 0}


def last_context(snaps):
    ctx = {}
    for snap in snaps:
        ctx.update(snap.get("ctx", {}))
    return ctx


def sys_ranges(snaps):
    keys = defaultdict(list)
    for snap in snaps:
        for key, value in snap.get("sys", {}).items():
            keys[key].append(value)
    out = {}
    for key, values in sorted(keys.items()):
        numbers = [v for v in values if isinstance(v, (int, float)) and not isinstance(v, bool)]
        if numbers and len(numbers) == len(values):
            out[key] = f"{statistics.median(numbers):g} (min {min(numbers):g}, max {max(numbers):g})"
        else:
            counts = defaultdict(int)
            for value in values:
                counts[str(value)] += 1
            out[key] = ", ".join(f"{v} x{c}" for v, c in sorted(counts.items(), key=lambda kv: -kv[1]))
    return out


def joined_frames(host_lines, client_lines):
    """host_ts -> merged fields from every stage on both sides."""
    frames = defaultdict(dict)
    for line in host_lines + client_lines:
        if line.get("type") != "frame":
            continue
        stage = line.get("stage", "?")
        merged = frames[line["host_ts"]]
        for key, value in line.items():
            if key in ("type", "side", "session", "t", "host_ts", "stage", "mono_ns"):
                continue
            merged[f"{stage}.{key}"] = value
    return frames


def pipeline(frames):
    """Per-stage distributions over frames seen on both sides, plus capture -> glass."""
    stages = [
        ("encode.capture_to_convert_ms", "capture -> convert start"),
        ("encode.convert_ms", "convert"),
        ("encode.convert_to_submit_ms", "convert -> encoder submit"),
        ("encode.encode_pack_ms", "encode + pack"),
        ("tx.queue_ms", "send queue wait"),
        ("tx.write_ms", "socket write"),
        ("rx.sent_to_rx_ms", "sent -> received (iPad)"),
        ("glass.decode_ms", "decode"),
        ("glass.ready_to_submit_ms", "decoded -> render submit"),
        ("glass.submit_to_glass_ms", "submit -> glass"),
        ("glass.sent_to_glass_ms", "sent -> glass"),
    ]
    rows = []
    for key, label in stages:
        values = [f[key] for f in frames.values() if isinstance(f.get(key), (int, float))]
        if values:
            rows.append((label, len(values), pct(values, 0.5), pct(values, 0.95), max(values)))
    total = [f["encode.capture_to_send_ms"] + f["glass.sent_to_glass_ms"] for f in frames.values()
             if isinstance(f.get("encode.capture_to_send_ms"), (int, float))
             and isinstance(f.get("glass.sent_to_glass_ms"), (int, float))]
    if total:
        rows.append(("CAPTURE -> GLASS (total)", len(total), pct(total, 0.5), pct(total, 0.95), max(total)))
    return rows


def events(lines):
    counts = defaultdict(int)
    for line in lines:
        if line.get("type") == "event":
            counts[f'{line.get("side", "?")}:{line.get("name")}'] += 1
    return counts


def fmt(value, digits=2):
    if value is None:
        return "-"
    return f"{value:.{digits}f}"


def within(lines, start, end):
    """Lines whose wall time (`t`, or its HH:MM:SS part) is in [start, end]."""
    def key(line, bound):
        t = line.get("t", "")
        return t[11:11 + len(bound)] if len(bound) <= 12 else t[:len(bound)]
    return [line for line in lines
            if (not start or key(line, start) >= start) and (not end or key(line, end) <= end)]


class Report:
    def __init__(self, host, client, sid, start=None, end=None):
        self.sid = sid
        self.host = within(pick(host, sid), start, end)
        self.client = within(pick(client, sid), start, end)
        self.snaps = {"host": snapshots(self.host), "client": snapshots(self.client)}

    def sample(self, side, name):
        return sample_summary(self.snaps[side], name)

    def rate(self, side, name):
        summary = rate_summary(self.snaps[side], name)
        if summary and name.startswith("tx.bytes"):
            summary = {k: (v * 8 / 1e6 if k != "total" else v) for k, v in summary.items()}
        return summary

    def markdown(self):
        out = [f"# WiredDisplay dev metrics, session `{self.sid}`", ""]
        for side in ("host", "client"):
            snaps = self.snaps[side]
            if not snaps:
                out.append(f"_{side}: no snapshots for this session_")
                continue
            span = sum(s.get("window_s", 0) for s in snaps)
            out.append(f"**{side}**: {len(snaps)} snapshots, {span:.0f} s, {snaps[0]['t']} -> {snaps[-1]['t']}")
            ctx = last_context(snaps)
            if ctx:
                out.append("  context: " + ", ".join(f"{k}={v}" for k, v in sorted(ctx.items())))
        out += ["", "## Throughput", "", "| metric | side | avg | worst second | p5 second |", "|---|---|---|---|---|"]
        for side, name, label in KEY_RATES:
            r = self.rate(side, name)
            if r:
                out.append(f"| {label} | {side} | {fmt(r['rate'], 1)} | {fmt(r['min'], 1)} | {fmt(r['p05'], 1)} |")
        out += ["", "## Latency (ms)", "",
                "Median of the per-second p50 and p95, worst per-second p99, and the max.", "",
                "| stage | side | n | p50 | p95 | p99 | max |", "|---|---|---|---|---|---|---|"]
        for side, name, label in KEY_SAMPLES:
            s = self.sample(side, name)
            if s:
                out.append(f"| {label} | {side} | {s['n']} | {fmt(s['p50'])} | {fmt(s['p95'])} | {fmt(s['p99'])} | {fmt(s['max'])} |")
        rows = pipeline(joined_frames(self.host, self.client))
        if rows:
            out += ["", "## One frame through the pipeline (sampled frames seen on both sides, ms)", "",
                    "| stage | frames | p50 | p95 | max |", "|---|---|---|---|---|"]
            for label, n, p50, p95, high in rows:
                out.append(f"| {label} | {n} | {fmt(p50)} | {fmt(p95)} | {fmt(high)} |")
        other = []
        for side in ("host", "client"):
            known = {name for s, name, _ in KEY_SAMPLES if s == side}
            names = sorted({n for snap in self.snaps[side] for n in snap.get("samples", {})} - known)
            for name in names:
                s = self.sample(side, name)
                other.append(f"| {name} | {side} | {s['n']} | {fmt(s['p50'])} | {fmt(s['p95'])} | {fmt(s['max'])} |")
        if other:
            out += ["", "## Other distributions", "", "| metric | side | n | p50 | p95 | max |", "|---|---|---|---|---|---|"] + other
        counters = []
        for side in ("host", "client"):
            names = sorted({n for snap in self.snaps[side] for n in snap.get("counts", {})})
            for name in names:
                r = rate_summary(self.snaps[side], name)
                counters.append(f"| {name} | {side} | {r['total']} | {fmt(r['rate'], 2)} |")
        if counters:
            out += ["", "## Counters", "", "| counter | side | total | per second |", "|---|---|---|---|"] + counters
        gauges = []
        for side in ("host", "client"):
            last = {}
            for snap in self.snaps[side]:
                for name, value in snap.get("gauges", {}).items():
                    entry = last.setdefault(name, {"last": value["last"], "min": value["min"], "max": value["max"]})
                    entry["last"] = value["last"]
                    entry["min"] = min(entry["min"], value["min"])
                    entry["max"] = max(entry["max"], value["max"])
            for name, value in sorted(last.items()):
                gauges.append(f"| {name} | {side} | {value['last']:g} | {value['min']:g} | {value['max']:g} |")
        if gauges:
            out += ["", "## Gauges", "", "| gauge | side | last | min | max |", "|---|---|---|---|---|"] + gauges
        for side in ("host", "client"):
            ranges = sys_ranges(self.snaps[side])
            if ranges:
                out += ["", f"## System ({side}): median (min, max)", ""]
                out += [f"- {key}: {value}" for key, value in ranges.items()]
        ev = events(self.host + self.client)
        if ev:
            out += ["", "## Events", ""] + [f"- {name}: {count}" for name, count in sorted(ev.items())]
        return "\n".join(out) + "\n"

    def compare(self, base):
        out = ["", f"## A/B: this session vs baseline `{base.sid}`", "",
               "| metric | side | baseline p50 / p95 | this p50 / p95 | change p95 |", "|---|---|---|---|---|"]
        for side, name, label in KEY_SAMPLES:
            a, b = base.sample(side, name), self.sample(side, name)
            if a and b:
                change = (b["p95"] - a["p95"]) / a["p95"] * 100 if a["p95"] else 0
                out.append(f"| {label} | {side} | {fmt(a['p50'])} / {fmt(a['p95'])} | {fmt(b['p50'])} / {fmt(b['p95'])} | {change:+.0f}% |")
        for side, name, label in KEY_RATES:
            a, b = base.rate(side, name), self.rate(side, name)
            if a and b:
                change = (b["rate"] - a["rate"]) / a["rate"] * 100 if a["rate"] else 0
                out.append(f"| {label} | {side} | {fmt(a['rate'], 1)} | {fmt(b['rate'], 1)} | {change:+.0f}% |")
        return "\n".join(out) + "\n"

    def series(self):
        """Per-second rows keyed by host-clock-free wall time, for CSV and charts."""
        rows = defaultdict(dict)
        for side in ("host", "client"):
            for snap in self.snaps[side]:
                row = rows[snap["t"][:19]]
                window = snap.get("window_s") or 1
                for name, value in snap.get("samples", {}).items():
                    if value.get("n"):
                        row[f"{side}.{name}.p50"] = value["p50"]
                        row[f"{side}.{name}.p95"] = value["p95"]
                for name, value in snap.get("counts", {}).items():
                    row[f"{side}.{name}.per_s"] = round(value / window, 3)
                for key, value in snap.get("sys", {}).items():
                    if isinstance(value, (int, float)) and not isinstance(value, bool):
                        row[f"{side}.sys.{key}"] = value
        return dict(sorted(rows.items()))

    def write_csv(self, path):
        rows = self.series()
        columns = sorted({c for row in rows.values() for c in row})
        with open(path, "w", newline="", encoding="utf-8") as handle:
            writer = csv.writer(handle)
            writer.writerow(["time"] + columns)
            for time, row in rows.items():
                writer.writerow([time] + [row.get(c, "") for c in columns])

    def write_html(self, path):
        rows = self.series()
        times = list(rows)
        charts = [
            ("Frame rate (per second)", ["host.cap.frames.per_s", "host.enc.frames_out.per_s",
                                         "client.rx.video_frames.per_s", "client.present.frames.per_s"]),
            ("End-to-end and stages, p95 (ms)", ["host.enc.capture_to_send_ms.p95", "host.tx.video_queue_ms.p95",
                                                 "client.present.decode_ms.p95", "client.e2e.sent_to_glass_ms.p95"]),
            ("Present interval and hitches", ["client.present.interval_ms.p95", "client.present.hitches.per_s"]),
            ("Network", ["host.net.rtt_ms.p95", "client.rx.sent_to_enqueue_ms.p95"]),
            ("CPU (% of one core)", ["host.sys.cpu_pct", "client.sys.cpu_pct", "host.sys.gpu.util_pct"]),
            ("Memory (MB)", ["host.sys.mem_mb", "client.sys.mem_mb"]),
        ]
        colors = ["#2563eb", "#d97706", "#059669", "#db2777"]
        parts = [f"<!doctype html><meta charset='utf-8'><title>WiredDisplay metrics {html.escape(self.sid)}</title>",
                 "<style>body{font:14px -apple-system,system-ui,sans-serif;margin:24px;color:#111}"
                 "h1{font-size:20px}h2{font-size:15px;margin:24px 0 4px}svg{background:#fafafa;border:1px solid #ddd}"
                 ".legend span{margin-right:16px}.legend i{display:inline-block;width:12px;height:3px;margin-right:4px;vertical-align:middle}"
                 "pre{background:#f5f5f5;padding:12px;overflow:auto}</style>",
                 f"<h1>WiredDisplay dev metrics, session {html.escape(self.sid)}</h1>"]
        width, height, pad = 900, 180, 36
        for title, series in charts:
            present = [s for s in series if any(s in rows[t] for t in times)]
            if not present or len(times) < 2:
                continue
            values = [rows[t][s] for s in present for t in times if s in rows[t]]
            high = max(values) * 1.1 or 1
            parts.append(f"<h2>{html.escape(title)}</h2><div class='legend'>" + "".join(
                f"<span><i style='background:{colors[i % 4]}'></i>{html.escape(s)}</span>" for i, s in enumerate(present)) + "</div>")
            svg = [f"<svg width='{width}' height='{height}' viewBox='0 0 {width} {height}'>"]
            for fraction in (0, 0.5, 1):
                y = height - pad / 2 - fraction * (height - pad)
                svg.append(f"<line x1='{pad}' x2='{width}' y1='{y:.1f}' y2='{y:.1f}' stroke='#e5e5e5'/>"
                           f"<text x='2' y='{y + 4:.1f}' font-size='10' fill='#666'>{high * fraction:.3g}</text>")
            for i, name in enumerate(present):
                points = []
                for index, time in enumerate(times):
                    if name in rows[time]:
                        x = pad + index / (len(times) - 1) * (width - pad - 4)
                        y = height - pad / 2 - rows[time][name] / high * (height - pad)
                        points.append(f"{x:.1f},{y:.1f}")
                svg.append(f"<polyline fill='none' stroke='{colors[i % 4]}' stroke-width='1.5' points='{' '.join(points)}'/>")
            svg.append(f"<text x='{pad}' y='{height - 2}' font-size='10' fill='#666'>{html.escape(times[0])}</text>"
                       f"<text x='{width - 130}' y='{height - 2}' font-size='10' fill='#666'>{html.escape(times[-1])}</text></svg>")
            parts.append("".join(svg))
        parts.append("<h2>Summary</h2><pre>" + html.escape(self.markdown()) + "</pre>")
        with open(path, "w", encoding="utf-8") as handle:
            handle.write("\n".join(parts))


# ---------------------------------------------------------------------------
# DevTrace: one record per frame (TELEMETRY_P0_PLAN v4.1)
# ---------------------------------------------------------------------------

TRACE_HOST_DEFAULT = os.path.expanduser("~/Library/Logs/WiredDisplayHost.trace")
TRACE_CLIENT_DEFAULT = os.path.join("docs", "evidence", "metrics", "trace")
TRACE_PART = re.compile(r"^trace-\d{8}-\d{6}-([0-9a-f]{16})-(\d{4,})\.jsonl$")
MS = 1e6  # nanoseconds per millisecond

# (label, start field, end field); fields prefixed "c." are iPad times on the host clock.
TRACE_STAGES = [
    ("capture -> convert start (d1->d2)", "d1", "d2"),
    ("convert (d2->d3)", "d2", "d3"),
    ("convert -> encoder submit (d3->d4)", "d3", "d4"),
    ("encode (d4->d5)", "d4", "d5"),
    ("encoder out -> send queue (d5->d6)", "d5", "d6"),
    ("send queue + write (d6->d7)", "d6", "d7"),
    ("sent -> received (d6->d8)", "d6", "c.d8"),
    ("received -> renderer (d8->d9)", "c.d8", "c.d9"),
    ("decode (d9->d10)", "c.d9", "c.d10"),
    ("decoded -> render submit (d10->d11)", "c.d10", "c.d11"),
    ("drawable wait (dreq->dacq)", "c.dreq", "c.dacq"),
    ("render GPU (g0->g1)", "c.g0", "c.g1"),
    ("submit -> glass (d11->d13)", "c.d11", "c.d13"),
    ("CAPTURE -> GLASS (d1->d13)", "d1", "c.d13"),
]


def trace_parts(folder):
    """sid -> part files in order."""
    found = defaultdict(list)
    if not folder or not os.path.isdir(folder):
        return found
    for name in sorted(os.listdir(folder)):
        match = TRACE_PART.match(name)
        if match:
            found[match.group(1)].append(os.path.join(folder, name))
    return found


def read_trace(files):
    """Lines of one side's parts: meta (first part's, updated by later parts), frames, writes, events."""
    side = {"meta": {}, "frames": [], "writes": [], "events": [], "bytes": 0, "bad_lines": 0, "parts": []}
    for path in files:
        side["bytes"] += os.path.getsize(path)
        part = {"path": path, "meta": None}
        with open(path, encoding="utf-8") as handle:
            for raw in handle:
                raw = raw.strip()
                if not raw:
                    continue
                try:
                    line = json.loads(raw)
                except json.JSONDecodeError:
                    side["bad_lines"] += 1  # a cut line: crash or short copy
                    continue
                kind = line.get("type")
                if kind == "meta":
                    part["meta"] = line
                    for key, value in line.items():
                        side["meta"].setdefault(key, value)
                    for key in ("lane", "width", "height", "fps_target", "codec", "preset"):
                        if line.get(key) is not None:
                            side["meta"][key] = line[key]
                elif kind == "f":
                    side["frames"].append(line)
                elif kind == "w":
                    side["writes"].append(line)
                elif kind == "ev":
                    side["events"].append(line)
        side["parts"].append(part)
    return side


def clock_offsets(client):
    """Sorted (iPad time, offset) from the iPad's `clock` events; host = iPad + off."""
    return sorted((e["t"], e["off"]) for e in client["events"]
                  if e.get("kind") == "clock" and isinstance(e.get("off"), int) and isinstance(e.get("t"), int))


def offset_at(offsets, t):
    if not offsets:
        return None
    idx = bisect.bisect_right(offsets, (t, float("inf"))) - 1
    return offsets[max(0, idx)][1]


def join_trace(host, client):
    """wts -> host frame fields, d7, and the iPad's fields under "c." on the host clock."""
    joined = {}
    for f in host["frames"]:
        if isinstance(f.get("wts"), int):
            joined[f["wts"]] = dict(f)
    for w in host["writes"]:
        if w.get("wts") in joined:
            joined[w["wts"]]["d7"] = w.get("d7")
    offsets = clock_offsets(client)
    for f in client["frames"]:
        wts = f.get("wts")
        if not isinstance(wts, int):
            continue
        entry = joined.setdefault(wts, {"wts": wts, "host_missing": True})
        off = offset_at(offsets, f.get("d8") or 0)
        for key, value in f.items():
            if key in ("type", "wts"):
                continue
            if key in ("d8", "d9", "d10", "dreq", "dacq", "d11", "g0", "g1", "d13") and isinstance(value, int):
                if key == "d13":
                    entry["c.raw_d13"] = value
                entry["c." + key] = value + off if off is not None else None
            else:
                entry["c." + key] = value
    return joined


def stats(values):
    if not values:
        return None
    return {"n": len(values), "p50": pct(values, 0.5), "p95": pct(values, 0.95), "p99": pct(values, 0.99),
            "max": max(values)}


def waterfall(joined):
    rows = []
    for label, start, end in TRACE_STAGES:
        values = [(f[end] - f[start]) / MS for f in joined.values()
                  if isinstance(f.get(start), int) and isinstance(f.get(end), int)]
        rows.append((label, stats(values)))
    return rows


def join_rate(joined):
    shown = [f for f in joined.values() if f.get("c.shown") is True]
    matched = [f for f in shown if not f.get("host_missing")]
    return len(matched), len(shown)


def frame_interval_ns(meta):
    fps = meta.get("fps_target") or 60
    return 1e9 / fps


def window_fps(times, window_ns=5e9):
    """Per 5 s window frame rates: (p50, min) over full windows."""
    times = sorted(times)
    if len(times) < 2:
        return None
    start, end = times[0], times[-1]
    counts = []
    edge = start
    index = 0
    while edge + window_ns <= end:
        n = 0
        while index < len(times) and times[index] < edge + window_ns:
            n += 1
            index += 1
        counts.append(n / (window_ns / 1e9))
        edge += window_ns
    if not counts:
        return None
    return pct(counts, 0.5), min(counts)


def hitches(joined, meta, host_events, client_events, offsets):
    """Glass gap minus the Mac's send gap over half a refresh period, with the suspect stage."""
    period = frame_interval_ns(meta)
    shown = sorted((f for f in joined.values()
                    if f.get("c.shown") is True and isinstance(f.get("c.d13"), int) and isinstance(f.get("d6"), int)),
                   key=lambda f: f["c.d13"])
    medians = {label: (s["p50"] if s else None) for label, s in waterfall(joined)}
    stage_of = {label: (start, end) for label, start, end in TRACE_STAGES[:-1]}
    events = [(e.get("t"), "host", e.get("kind")) for e in host_events if isinstance(e.get("t"), int)]
    for e in client_events:
        if isinstance(e.get("t"), int):
            off = offset_at(offsets, e["t"])
            if off is not None:
                events.append((e["t"] + off, "iPad", e.get("kind")))
    found = []
    for previous, current in zip(shown, shown[1:]):
        if isinstance(current.get("c.raw_d13"), int) and isinstance(previous.get("c.raw_d13"), int):
            glass_gap = current["c.raw_d13"] - previous["c.raw_d13"]
        else:
            glass_gap = current["c.d13"] - previous["c.d13"]
        send_gap = current["d6"] - previous["d6"]
        extra = glass_gap - send_gap
        if extra <= period / 2:
            continue
        suspect, worst = None, 0.0
        for label, (start, end) in stage_of.items():
            if isinstance(current.get(start), int) and isinstance(current.get(end), int) and medians.get(label) is not None:
                excess = (current[end] - current[start]) / MS - medians[label]
                if excess > worst:
                    suspect, worst = label, excess
        t = current["c.d13"]
        nearby = sorted(f"{side}:{kind}" for when, side, kind in events if t - 2e9 <= when <= t + 1e9)
        found.append({"wts": current["wts"], "glass_gap_ms": glass_gap / MS, "send_gap_ms": send_gap / MS,
                      "extra_ms": extra / MS, "suspect": suspect, "excess_ms": worst, "events": nearby})
    return found


def conditions(host):
    """Host power/thermal condition timeline: [(t, (ac, lpm, thermal))] from meta and events."""
    meta = host["meta"]
    state = {"ac": meta.get("ac"), "lpm": meta.get("lpm"), "thermal": meta.get("thermal")}
    timeline = [(0, (state["ac"], state["lpm"], state["thermal"]))]
    for e in sorted((e for e in host["events"] if isinstance(e.get("t"), int)), key=lambda e: e["t"]):
        if e.get("kind") == "power_source":
            for key in ("ac", "lpm"):
                if key in e:
                    state[key] = e[key]
        elif e.get("kind") == "thermal":
            try:
                state["thermal"] = int(e.get("to"))
            except (TypeError, ValueError):
                pass
        else:
            continue
        timeline.append((e["t"], (state["ac"], state["lpm"], state["thermal"])))
    return timeline


def by_condition(joined, host):
    timeline = conditions(host)
    groups = defaultdict(list)
    for f in joined.values():
        if not isinstance(f.get("d6"), int):
            continue
        current = timeline[0][1]
        for when, cond in timeline:
            if when > f["d6"]:
                break
            current = cond
        groups[current].append(f)
    rows = []
    for (ac, lpm, thermal), frames in groups.items():
        encode = [(f["d5"] - f["d4"]) / MS for f in frames if isinstance(f.get("d4"), int) and isinstance(f.get("d5"), int)]
        glass = [f["c.d13"] for f in frames if f.get("c.shown") is True and isinstance(f.get("c.d13"), int)]
        fps = window_fps(glass)
        rows.append({"ac": ac, "lpm": lpm, "thermal": thermal, "frames": len(frames),
                     "encode": stats(encode), "glass_fps": fps})
    return rows


def drop_counts(side):
    counts = defaultdict(int)
    for f in side["frames"]:
        if f.get("drop"):
            counts[f["drop"]] += 1
        elif f.get("shown") is False:
            counts["not_shown"] += 1
    return dict(counts)


def trace_summary(host, client):
    joined = join_trace(host, client)
    meta = host["meta"] or client["meta"]
    offsets = clock_offsets(client)
    period = frame_interval_ns(meta)
    encode = [(f["d5"] - f["d4"]) for f in joined.values() if isinstance(f.get("d4"), int) and isinstance(f.get("d5"), int)]
    span = []
    for side in (host, client):
        times = [e["t"] for e in side["events"] if isinstance(e.get("t"), int)]
        times += [f.get("d6") or f.get("d8") for f in side["frames"] if isinstance(f.get("d6") or f.get("d8"), int)]
        if times:
            span.append((max(times) - min(times)) / 1e9)
    checks = [e for e in client["events"] + host["events"] if e.get("kind") == "clock_check"]
    offs = [e.get("offs") for e in client["events"] if e.get("kind") == "clock" and isinstance(e.get("offs"), int)]
    return {
        "meta": meta, "client_meta": client["meta"], "joined": joined,
        "join": join_rate(joined),
        "waterfall": waterfall(joined),
        "fps": {"sent": window_fps([f["d6"] for f in joined.values() if isinstance(f.get("d6"), int)]),
                "glass": window_fps([f["c.d13"] for f in joined.values()
                                     if f.get("c.shown") is True and isinstance(f.get("c.d13"), int)])},
        "over_budget": (sum(1 for v in encode if v > period), len(encode)),
        "hitches": hitches(joined, meta, host["events"], client["events"], offsets),
        "drops": {"host": drop_counts(host), "iPad": drop_counts(client)},
        "conditions": by_condition(joined, host),
        "clock_checks": [(e.get("diff_ns")) for e in checks],
        "max_offs_ms": max(offs) / MS if offs else None,
        "bytes": {"host": host["bytes"], "iPad": client["bytes"]},
        "bad_lines": host["bad_lines"] + client["bad_lines"],
        "hours": max(span) / 3600 if span else None,
        "overflow": sum(e.get("dropped", 0) for e in host["events"] + client["events"] if e.get("kind") == "recorder_overflow"),
    }


def trace_markdown(summary, sid, baseline=None):
    out = [f"\n## Frame trace (session {sid})\n"]
    meta = summary["meta"]
    cmeta = summary["client_meta"]
    out.append(f"- Mac: {meta.get('model')} · {meta.get('app_version')} ({meta.get('build')}) · {meta.get('os')}")
    out.append(f"- iPad: {cmeta.get('model')} · {cmeta.get('app_version')} ({cmeta.get('build')})")
    out.append(f"- Stream: {meta.get('codec')} {meta.get('lane')} {meta.get('width')}x{meta.get('height')} "
               f"@ {meta.get('fps_target')} Hz · preset {meta.get('preset')} · {meta.get('transport')}")
    matched, shown = summary["join"]
    rate = matched / shown * 100 if shown else 0
    out.append(f"- Join: {matched} of {shown} frames shown on the iPad have a Mac record ({rate:.2f} %)")
    if summary["bad_lines"]:
        out.append(f"- **{summary['bad_lines']} cut lines** (crash or short copy)")
    if summary["overflow"]:
        out.append(f"- **{summary['overflow']} records lost to a full recorder**")
    checks = [c for c in summary["clock_checks"] if isinstance(c, int)]
    if checks:
        worst = max(abs(c) for c in checks) / MS
        out.append(f"- Clock check (CACurrentMediaTime vs CLOCK_UPTIME_RAW): worst {worst:.3f} ms"
                   + (" **over 1 ms**" if worst >= 1 else ""))
    if summary["max_offs_ms"] is not None:
        note = " **over 2 ms: transit numbers are loose**" if summary["max_offs_ms"] > 2 else ""
        out.append(f"- Clock offset spread: up to {summary['max_offs_ms']:.3f} ms{note}. "
                   "The offset is max(ping - iPad time), so d6->d8 reads low by the shortest one-way trip.")
    out.append("\n| stage | n | p50 ms | p95 ms | p99 ms | max ms |" + (" base p50 | base p95 |" if baseline else ""))
    out.append("|---|---|---|---|---|---|" + ("---|---|" if baseline else ""))
    base = dict(baseline["waterfall"]) if baseline else {}
    for label, s in summary["waterfall"]:
        if not s:
            continue
        row = f"| {label} | {s['n']} | {s['p50']:.2f} | {s['p95']:.2f} | {s['p99']:.2f} | {s['max']:.2f} |"
        if baseline:
            b = base.get(label)
            row += f" {b['p50']:.2f} | {b['p95']:.2f} |" if b else " - | - |"
        out.append(row)
    for name, value in summary["fps"].items():
        if value:
            out.append(f"\n- {name} fps per 5 s window: p50 {value[0]:.1f}, min {value[1]:.1f}")
    over, total = summary["over_budget"]
    if total:
        out.append(f"- Encode (d4->d5) over one frame interval: {over} of {total} ({over / total * 100:.1f} %)")
    out.append(f"\n### Hitches ({len(summary['hitches'])})\n")
    out.append("A frame skipped on the iPad widens the glass and send gaps alike, so it is counted under Drops, not here.\n")
    if summary["hitches"]:
        out.append("| wts | glass gap ms | send gap ms | extra ms | suspect stage | over p50 ms | events -2 s..+1 s |")
        out.append("|---|---|---|---|---|---|---|")
        for h in summary["hitches"][:50]:
            out.append(f"| {h['wts']} | {h['glass_gap_ms']:.1f} | {h['send_gap_ms']:.1f} | {h['extra_ms']:.1f} | "
                       f"{h['suspect'] or '-'} | {h['excess_ms']:.1f} | {', '.join(h['events'][:6]) or '-'} |")
    out.append("\n### Drops\n")
    for side, counts in summary["drops"].items():
        text = ", ".join(f"{k} {v}" for k, v in sorted(counts.items())) or "none"
        out.append(f"- {side}: {text}")
    out.append("\n### By power condition (Mac)\n")
    out.append("| AC | Low Power | thermal | frames | encode p50 | encode p95 | glass fps p50 | glass fps min |")
    out.append("|---|---|---|---|---|---|---|---|")
    for row in summary["conditions"]:
        e, g = row["encode"], row["glass_fps"]
        encode = f"{e['p50']:.2f} | {e['p95']:.2f}" if e else "- | -"
        glass = f"{g[0]:.1f} | {g[1]:.1f}" if g else "- | -"
        out.append(f"| {row['ac']} | {row['lpm']} | {row['thermal']} | {row['frames']} | {encode} | {glass} |")
    hours = summary["hours"]
    if hours:
        for side, size in summary["bytes"].items():
            out.append(f"\n- Trace size, {side}: {size / 1_048_576:.1f} MB over {hours * 60:.1f} min "
                       f"= {size / 1_048_576 / hours:.0f} MB/hour")
    return "\n".join(out) + "\n"


def device_trace_sizes(device, bundle):
    """Size of each part in the app's Documents/trace, from devicectl; {} when unknown."""
    with tempfile.NamedTemporaryFile(suffix=".json") as listing:
        subprocess.run(["xcrun", "devicectl", "device", "info", "files", "--device", device,
                        "--domain-type", "appDataContainer", "--domain-identifier", bundle,
                        "--subdirectory", "Documents/trace", "--json-output", listing.name],
                       stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        try:
            files = json.load(open(listing.name)).get("result", {}).get("files", [])
        except (OSError, json.JSONDecodeError):
            return {}
    return {f.get("name"): (f.get("metadata") or {}).get("size") for f in files}


def short_parts(folder, device_sizes_by_name):
    """Names of local parts clearly shorter than on the iPad, or missing."""
    short = []
    for name, size in device_sizes_by_name.items():
        if not name or not TRACE_PART.match(name) or size is None:
            continue
        path = os.path.join(folder, name)
        local = os.path.getsize(path) if os.path.exists(path) else -1
        if local < 0 or short_copy(local, size):
            short.append(name)
    return short


def pull_trace(destination, device, bundle):
    """Copies Documents/trace into `destination` (one devicectl call) and checks every part."""
    os.makedirs(destination, exist_ok=True)
    sizes = device_trace_sizes(device, bundle)
    result = subprocess.run(["xcrun", "devicectl", "device", "copy", "from", "--device", device,
                             "--domain-type", "appDataContainer", "--domain-identifier", bundle,
                             "--source", "Documents/trace", "--destination", destination],
                            capture_output=True, text=True)
    if result.returncode != 0:
        print(f"warning: could not pull Documents/trace:\n{result.stderr.strip()}", file=sys.stderr)
        return
    nested = os.path.join(destination, "trace")
    if os.path.isdir(nested):  # some devicectl versions copy the folder itself
        for name in os.listdir(nested):
            os.replace(os.path.join(nested, name), os.path.join(destination, name))
        os.rmdir(nested)
    short = short_parts(destination, sizes)
    if short:
        print(f"warning: {len(short)} trace part(s) shorter than on the iPad: {', '.join(short[:5])}", file=sys.stderr)
    print(f"pulled iPad trace to {destination}", file=sys.stderr)


def old_path(path):
    """`x.jsonl` -> `x.old.jsonl`, the rotated file `read_lines` reads first."""
    return path[:-len(".jsonl")] + ".old.jsonl" if path.endswith(".jsonl") else path + ".old"


def pull_targets(destination):
    """Where the iPad's current and rotated files go: the --client path and its .old file."""
    return {"client.metrics.jsonl": destination, "client.metrics.old.jsonl": old_path(destination)}


# devicectl stops copying a file at 10,000,000 bytes without an error (seen with a 10.5 MB file).
# The iPad rotates its file below this (DevMetrics.maxFileBytes), so a short copy means trouble.
SLACK_BYTES = 256 * 1024  # the iPad appends while the copy runs


def short_copy(local_size, device_size):
    """True when the copy holds clearly less than the device file did."""
    return device_size is not None and local_size + SLACK_BYTES < device_size


def device_sizes(device, bundle):
    """Size of each file in the app's Documents, from devicectl; {} when unknown."""
    with tempfile.NamedTemporaryFile(suffix=".json") as listing:
        subprocess.run(["xcrun", "devicectl", "device", "info", "files", "--device", device,
                        "--domain-type", "appDataContainer", "--domain-identifier", bundle,
                        "--subdirectory", "Documents", "--json-output", listing.name],
                       stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        try:
            files = json.load(open(listing.name)).get("result", {}).get("files", [])
        except (OSError, json.JSONDecodeError):
            return {}
    return {f.get("name"): (f.get("metadata") or {}).get("size") for f in files}


def resolve_device():
    """(UDID, bundle id) from DEVICE/BUNDLE_ID, or the first wired iPad."""
    device = os.environ.get("DEVICE")
    if not device:
        with tempfile.NamedTemporaryFile(suffix=".json") as listing:
            subprocess.run(["xcrun", "devicectl", "list", "devices", "--json-output", listing.name],
                           stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
            try:
                data = json.load(open(listing.name))
            except (OSError, json.JSONDecodeError):
                data = {}
        for entry in data.get("result", {}).get("devices", []):
            hardware = entry.get("hardwareProperties", {})
            if hardware.get("deviceType") == "iPad" and entry.get("connectionProperties", {}).get("transportType") == "wired":
                device = hardware.get("udid")
                break
    if not device:
        sys.exit("set DEVICE=<UDID> (no iPad found on USB)")
    bundle = os.environ.get("BUNDLE_ID") or os.environ.get("BUNDLE_PREFIX", "app.wireddisplay") + ".client"
    return device, bundle


def pull(destination, device, bundle):
    os.makedirs(os.path.dirname(destination) or ".", exist_ok=True)
    sizes = device_sizes(device, bundle)
    for name, target in pull_targets(destination).items():
        if name not in sizes and name != "client.metrics.jsonl" and sizes:
            # No rotated file on the iPad: drop an older local copy so it is not read as this one's.
            if os.path.exists(target):
                os.remove(target)
            continue
        result = subprocess.run(["xcrun", "devicectl", "device", "copy", "from", "--device", device,
                                 "--domain-type", "appDataContainer", "--domain-identifier", bundle,
                                 "--source", f"Documents/{name}", "--destination", target],
                                capture_output=True, text=True)
        if result.returncode != 0:
            if name == "client.metrics.jsonl":
                sys.exit(f"devicectl copy failed for {bundle}:\n{result.stderr.strip()}")
            continue
        local = os.path.getsize(target) if os.path.exists(target) else 0
        if short_copy(local, sizes.get(name)):
            print(f"warning: {name} is {sizes[name]} bytes on the iPad but only {local} were copied "
                  "(devicectl stops at 10 MB); the newest lines are missing", file=sys.stderr)
    print(f"pulled iPad metrics to {destination}", file=sys.stderr)


def trace_report(args, sid, baseline_sid=None):
    host_parts, client_parts = trace_parts(args.trace_host), trace_parts(args.trace_client)
    if sid not in host_parts and sid not in client_parts:
        return f"\n## Frame trace\n\nNo trace parts for session {sid} in {args.trace_host} / {args.trace_client}.\n"
    summary = trace_summary(read_trace(host_parts.get(sid, [])), read_trace(client_parts.get(sid, [])))
    baseline = None
    base_sid = baseline_sid or getattr(args, "baseline_session", None)
    if base_sid and (base_sid in host_parts or base_sid in client_parts):
        baseline = trace_summary(read_trace(host_parts.get(base_sid, [])), read_trace(client_parts.get(base_sid, [])))
    return trace_markdown(summary, sid, baseline)


def trace_only(args):
    """Trace folders without metrics files: report the latest (or given) trace session."""
    host_parts, client_parts = trace_parts(args.trace_host), trace_parts(args.trace_client)
    sids = sorted(set(host_parts) | set(client_parts), key=lambda s: os.path.basename((host_parts.get(s) or client_parts.get(s))[0]))
    if not sids:
        print(f"no trace parts in {args.trace_host} / {args.trace_client}", file=sys.stderr)
        return 1
    sid = args.session or sids[-1]
    text = trace_report(args, sid)
    if args.out:
        with open(args.out, "w", encoding="utf-8") as handle:
            handle.write(text)
    else:
        sys.stdout.write(text)
    return 0


def latest(found):
    return max(found, key=lambda sid: found[sid]["last"]) if found else None


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--host", default=HOST_DEFAULT, help="host metrics file")
    parser.add_argument("--client", default=CLIENT_DEFAULT, help="iPad metrics file")
    parser.add_argument("--pull", action="store_true", help="copy the iPad file to --client first")
    parser.add_argument("--list", action="store_true", help="list sessions and exit")
    parser.add_argument("--session", help="session id (default: latest)")
    parser.add_argument("--from", dest="start", help="only lines from this time (HH:MM:SS or full timestamp)")
    parser.add_argument("--to", dest="end", help="only lines up to this time")
    parser.add_argument("--baseline-session", help="compare with this session")
    parser.add_argument("--baseline-host", help="host file holding the baseline session")
    parser.add_argument("--baseline-client", help="iPad file holding the baseline session")
    parser.add_argument("--csv", help="write per-second series here")
    parser.add_argument("--html", help="write charts and the summary here")
    parser.add_argument("--out", help="write the Markdown summary here instead of stdout")
    parser.add_argument("--trace", action="store_true",
                        help="add the per-frame trace report (with --pull, also pull Documents/trace)")
    parser.add_argument("--trace-host", default=TRACE_HOST_DEFAULT, help="host trace folder")
    parser.add_argument("--trace-client", default=TRACE_CLIENT_DEFAULT, help="iPad trace folder")
    args = parser.parse_args()

    if args.pull:
        device, bundle = resolve_device()
        pull(args.client, device, bundle)
        if args.trace:
            pull_trace(args.trace_client, device, bundle)
    if args.trace and not os.path.exists(args.host) and not os.path.exists(args.client):
        return trace_only(args)
    host, client = read_lines(args.host), read_lines(args.client)
    found = sessions(host + client)
    if args.list or not found:
        if not found:
            print(f"no sessions in {args.host} / {args.client}", file=sys.stderr)
        for sid, info in sorted(found.items(), key=lambda kv: kv[1]["first"]):
            sides = [s for s, lines in (("host", host), ("iPad", client)) if any(l.get("session") == sid for l in lines)]
            print(f"{sid}  {info['first']} -> {info['last']}  {info['lines']} lines  ({' + '.join(sides)})")
        return 0 if found else 1
    sid = args.session or latest(found)
    if sid not in found:
        sys.exit(f"session {sid} not found; try --list")
    report = Report(host, client, sid, args.start, args.end)
    text = report.markdown()
    if args.baseline_session or args.baseline_host or args.baseline_client:
        base_host = read_lines(args.baseline_host) if args.baseline_host else host
        base_client = read_lines(args.baseline_client) if args.baseline_client else client
        base_found = sessions(base_host + base_client)
        base_sid = args.baseline_session or latest({k: v for k, v in base_found.items() if k != sid})
        if base_sid not in base_found:
            sys.exit(f"baseline session {base_sid} not found")
        text += report.compare(Report(base_host, base_client, base_sid))
    if args.trace:
        text += trace_report(args, sid)
    if args.out:
        with open(args.out, "w", encoding="utf-8") as handle:
            handle.write(text)
    else:
        sys.stdout.write(text)
    if args.csv:
        report.write_csv(args.csv)
    if args.html:
        report.write_html(args.html)
    return 0


if __name__ == "__main__":
    sys.exit(main())
