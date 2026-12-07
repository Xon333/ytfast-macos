#!/usr/bin/env python3
"""Render the macOS benchmark CSV as three self-contained SVGs."""

import argparse
from collections import defaultdict
import csv
from html import escape
import math
from pathlib import Path
from statistics import median


PHASES = {
    "idle": "Idle",
    "playback": "Playback, closed",
    "recovery": "Child exit, closed",
    "popover": "Playback, open",
}
REVISIONS = {
    "baseline": ("Baseline", "#24568e", "#b3cde7"),
    "candidate": ("Candidate", "#9b410d", "#fac6a1"),
}
CHARTS = (
    (
        "process-cost.svg", "CPU, wakeups and Energy Impact",
        "App CPU and wakeups use process counters. Other rates use powermetrics.",
        (
            ("app_counter_cpu_pct", "YTfast CPU", "% of one CPU core"),
            ("mpv_cpu_pct", "mpv CPU", "% of one CPU core"),
            ("app_counter_intr_wakeups_s", "YTfast interrupt wakeups", "wakeups per second"),
            ("mpv_intr_wakeups_s", "mpv interrupt wakeups", "wakeups per second"),
            ("app_counter_idle_wakeups_s", "YTfast package idle wakeups", "wakeups per second"),
            ("mpv_idle_wakeups_s", "mpv package idle wakeups", "wakeups per second"),
            ("app_energy_impact_s", "YTfast Energy Impact", "score per second"),
            ("mpv_energy_impact_s", "mpv Energy Impact", "score per second"),
        ),
    ),
    (
        "process-memory.svg", "Resident memory and physical footprint",
        "Memory is shown separately for each process.",
        (
            ("app_rss_mib", "YTfast RSS", "MiB"),
            ("mpv_rss_mib", "mpv RSS", "MiB"),
            ("app_footprint_mib", "YTfast physical footprint", "MiB"),
            ("mpv_footprint_mib", "mpv physical footprint", "MiB"),
        ),
    ),
    (
        "graphics-power.svg", "Compositor, GPU and power",
        "WindowServer serves all apps. GPU residency and rail power cover the whole Mac.",
        (
            ("windowserver_cpu_pct", "WindowServer CPU", "% of one CPU core"),
            ("gpu_active_pct", "GPU active residency", "% of sample time"),
            ("app_gpu_ms_s", "YTfast GPU time", "milliseconds per second"),
            ("windowserver_gpu_ms_s", "WindowServer GPU time", "milliseconds per second"),
            ("cpu_mw", "CPU rail power", "mW, whole Mac"),
            ("gpu_mw", "GPU rail power", "mW, whole Mac"),
            ("combined_mw", "CPU + GPU + ANE rail power", "mW, whole Mac"),
        ),
    ),
)


def read_trials(path):
    fields = [field for _, _, _, panels in CHARTS for field, _, _ in panels]
    samples = defaultdict(list)
    with path.open(newline="") as source:
        for row in csv.DictReader(source):
            revision, phase, trial = row["revision"], row["phase"], int(row["trial"])
            if revision not in REVISIONS or phase not in PHASES:
                raise ValueError(f"Unknown revision or phase in {path}: {revision!r}, {phase!r}")
            for field in fields:
                value = row.get(field)
                if value:
                    number = float(value)
                    if not math.isfinite(number) or number < 0:
                        raise ValueError(f"Invalid {field} in {path}: {value!r}")
                    samples[field, phase, revision, trial].append(number)
    trials = defaultdict(list)
    for (field, phase, revision, _), values in samples.items():
        trials[field, phase, revision].append(median(values))
    return trials


def axis_max(peak):
    if not peak:
        return 1
    unit = 10 ** math.floor(math.log10(peak))
    return next(unit * step for step in (1, 2, 2.5, 5, 10) if unit * step >= peak)


def label(x, y, text, size=13, fill="#17263a", extra=""):
    return f'<text x="{x}" y="{y}" font-size="{size}" fill="{fill}" {extra}>{escape(text)}</text>'


def metric_value(value):
    return f"{value:,.0f}" if value >= 1000 else f"{value:.3g}"


def metric_panel(x, y, height, phases, panel, trials):
    field, title, unit = panel
    plot_x, plot_width = x + 136, 294
    peak = max((value for phase in phases for revision in REVISIONS
                for value in trials.get((field, phase, revision), ())), default=0)
    maximum = axis_max(peak)
    parts = [
        f'<rect x="{x}" y="{y}" width="496" height="{height}" rx="8" fill="#f5f7fa"/>',
        label(x + 16, y + 23, title, 17, extra='font-weight="600"'),
        label(x + 16, y + 41, unit, 12, "#46556b"),
    ]
    for fraction in (0, 0.5, 1):
        tick_x = plot_x + plot_width * fraction
        parts += [
            f'<path d="M {tick_x} {y + 54} v {height - 79}" stroke="#cfd8e3"/>',
            label(tick_x, y + height - 10, metric_value(maximum * fraction), 11, "#46556b", 'text-anchor="middle"'),
        ]
    for index, phase in enumerate(phases):
        top = y + 57 + 33 * index
        parts.append(label(x + 16, top + 16, PHASES[phase], 12))
        for lane, (revision, (name, ink, tint)) in enumerate(REVISIONS.items()):
            center = top + 6 + 13 * lane
            values = trials.get((field, phase, revision), ())
            number = "—"
            if values:
                value = median(values)
                bar = plot_width * value / maximum
                parts.append(f'<rect x="{plot_x}" y="{center - 3}" width="{bar:.2f}" height="6" fill="{tint}"/>')
                for sample in values:
                    dot = plot_x + plot_width * sample / maximum
                    parts.append(f'<circle cx="{dot:.2f}" cy="{center}" r="2.5" fill="{ink}">'
                                 f'<title>{name} trial · {sample:,.5g}</title></circle>')
                number = metric_value(value)
            parts.append(label(x + 480, center + 4, number, 11, ink, 'text-anchor="end"'))
    return parts


def render(title, subtitle, panels, trials, workload):
    available = {field for field, _, _ in trials}
    missing = [title for field, title, _ in panels if field not in available]
    panels = [panel for panel in panels if panel[0] in available]
    phases = [phase for phase in PHASES if any(key[1] == phase for key in trials)]
    panel_height = 80 + 33 * len(phases)
    stride = panel_height + 16
    footer_y = 140 + stride * ((len(panels) + 1) // 2)
    height = footer_y + (46 if missing else 26)
    parts = [
        f'<svg xmlns="http://www.w3.org/2000/svg" width="1040" height="{height}" viewBox="0 0 1040 {height}" '
        'role="img" aria-labelledby="chart-title chart-desc">',
        f'<title id="chart-title">{escape(workload)} · {escape(title)}</title>',
        '<desc id="chart-desc">Baseline and candidate measurements by phase. Bars show the median of trial '
        'medians. Each dot shows one trial median. The adjacent CSV contains all samples.</desc>',
        f'<rect width="1040" height="{height}" rx="10" fill="#ffffff"/>',
        '<g font-family="-apple-system, BlinkMacSystemFont, Segoe UI, sans-serif">',
        label(16, 40, title, 29, extra='font-weight="650"'),
        label(16, 66, f"{workload} · {subtitle}", 15, "#46556b"),
    ]
    for index, (name, ink, tint) in enumerate(REVISIONS.values()):
        x = 16 + 114 * index
        parts += [f'<rect x="{x}" y="88" width="24" height="8" fill="{tint}"/>',
                  f'<circle cx="{x + 16}" cy="92" r="3" fill="{ink}"/>', label(x + 32, 97, name, 13, ink)]
    parts.append(label(244, 97, "Bars and right-hand values show medians. Each dot shows one trial median.", 13, "#46556b"))
    for index, panel in enumerate(panels):
        x = 16 + index % 2 * 512
        y = 116 + index // 2 * stride
        parts.extend(metric_panel(x, y, panel_height, phases, panel, trials))
    parts.append(label(16, footer_y, "— = no sample. Scales start at zero and vary by metric.", 13, "#46556b"))
    if missing:
        parts.append(label(16, footer_y + 20, "Unavailable in this capture · " + ", ".join(missing), 13, "#46556b"))
    parts.extend(("</g>", "</svg>"))
    return "\n".join(parts) + "\n"


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("samples", type=Path, help="write SVGs beside this CSV")
    parser.add_argument("--workload", default="MacBook Pro (14-inch, 2021) · Local Opus", help="device and workload label")
    args = parser.parse_args()
    trials = read_trials(args.samples)
    if not trials:
        parser.error("CSV contains no measurements")
    for name, title, subtitle, panels in CHARTS:
        rendered = render(title, subtitle, panels, trials, args.workload)
        args.samples.with_name(name).write_text(rendered, encoding="utf-8")


if __name__ == "__main__":
    main()
