#!/usr/bin/env python3
"""Measure a source-built native package with generated audio and no account."""
import argparse
from contextlib import contextmanager
import csv
from datetime import datetime, timezone
from functools import partial
import hashlib
import json
import os
from pathlib import Path
import plistlib
import re
import shutil
import signal
import socket
import subprocess
import tempfile
import time
from urllib.parse import urlsplit

SCRIPTS = Path(__file__).resolve().parent
RUNTIME = Path(f"/tmp/ytfast-{os.geteuid()}")
TRACK_ID = "FixtureA001"
INTERVAL_MS = 3000
POWER = ["/usr/bin/sudo", "-n", "/usr/bin/powermetrics", "-i", str(INTERVAL_MS),
         "-a", "0", "-f", "plist", "--samplers", "tasks,cpu_power,gpu_power,battery,thermal",
         "--show-process-energy", "--show-process-gpu", "--handle-invalid-values"]
PROCESSES = ("app", "mpv", "windowserver", "coreaudiod")
TASK_FIELDS = {
    "cpu_pct": "cputime_sample_ms_per_s",
    "intr_wakeups_s": "intr_wakeups_per_s",
    "idle_wakeups_s": "idle_wakeups_per_s",
    "energy_impact_s": "energy_impact_per_s",
    "gpu_ms_s": "gpu_time_ms_per_s",
}
POWER_FIELDS = {"cpu_mw": "cpu_power", "gpu_mw": "gpu_power", "combined_mw": "combined_power"}


def output(*args, timeout=10):
    return subprocess.check_output(args, text=True, timeout=timeout).strip()


def wait_for(check, seconds=8):
    deadline = time.monotonic() + seconds
    while time.monotonic() < deadline:
        found = check()
        if found:
            return found
        time.sleep(0.05)
    raise RuntimeError(f"Timed out waiting for {check.__name__}")


def digest(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def ipc(path, key):
    with socket.socket(socket.AF_UNIX) as sock:
        sock.settimeout(0.8)
        sock.connect(str(path))
        command = {"command": ["get_property", key], "request_id": 1}
        sock.sendall((json.dumps(command) + "\n").encode())
        with sock.makefile("rb") as reader:
            for line in reader:
                event = json.loads(line)
                if event.get("request_id") == 1:
                    return event.get("data")


def player(app, exclude=None):
    for path in RUNTIME.glob("mpv-*.sock"):
        try:
            pid = ipc(path, "pid")
            if pid and pid != exclude and output("ps", "-p", str(pid), "-o", "ppid=") == str(app):
                position = ipc(path, "time-pos")
                if position is not None and ipc(path, "pause") is False:
                    return pid, path, position
        except (OSError, subprocess.SubprocessError):
            continue
    return None


def condition(observer, app_pid, shown, child=None, online=False):
    result = output(observer, "popover", str(app_pid))
    if result != ("visible" if shown else "hidden"):
        raise RuntimeError(f"Unexpected popover state: {result}")
    state = {"popover": result}
    if child is None:
        if list(RUNTIME.glob("mpv-*.sock")):
            raise RuntimeError("Idle app started a player")
        return state
    pid, path, _ = child
    state.update({key: ipc(path, key) for key in
                  ("current-ao", "audio-out-params", "pause", "time-pos", "volume", "mute")})
    state["route"] = output(observer, "route", str(pid))
    if online:
        source = urlsplit(ipc(path, "path") or "")
        if source.scheme != "https" or not (source.hostname or "").endswith(".googlevideo.com"):
            raise RuntimeError("The player did not load YouTube-hosted HTTPS media")
        state["youtube_https_media"] = True
    audio = state["audio-out-params"] or {}
    if (state["route"] != "built-in speakers" or state["current-ao"] in (None, "null")
            or audio.get("samplerate") != 48000 or audio.get("channel-count") != 2
            or state["pause"] is not False or state["mute"] is not False):
        raise RuntimeError(f"Playback or route check failed: {state}")
    return state


def memory(pid):
    footprint = output("footprint", "--noCategories", "-f", "bytes", "-p", str(pid))
    return {
        "rss_bytes": 1024 * int(output("ps", "-p", str(pid), "-o", "rss=")),
        "physical_footprint_bytes": int(re.search(r"phys_footprint: (\d+) B", footprint)[1]),
    }


def samples(raw, app, child_pids):
    elapsed = 0
    for part in raw.split(b"\x00"):
        if not part.strip():
            continue
        data = plistlib.loads(part)
        seconds = data["elapsed_ns"] / 1e9
        elapsed += seconds
        tasks = data["tasks"]
        group = {
            "app": [task for task in tasks if task["pid"] == app],
            "mpv": [task for task in tasks if task["pid"] in child_pids],
            "windowserver": [task for task in tasks if task["name"] == "WindowServer"],
            "coreaudiod": [task for task in tasks if task["name"] == "coreaudiod"],
        }
        processor = data["processor"]
        cpu_idle = [cpu["idle_ratio"] for cluster in processor["clusters"]
                    for cpu in cluster["cpus"] if "idle_ratio" in cpu]
        row = {"elapsed_s": round(elapsed, 6), "interval_s": seconds,
               "timestamp_utc": data["timestamp"].replace(tzinfo=timezone.utc).isoformat(),
               "thermal_pressure": data.get("thermal_pressure"),
               "battery_percent": data.get("battery", {}).get("percent_charge"),
               "host_cpu_active_pct": 100 * (1 - sum(cpu_idle) / len(cpu_idle)) if cpu_idle else None,
               "mpv_processes_sampled": len(group["mpv"])}
        for name, members in group.items():
            for field, key in TASK_FIELDS.items():
                values = [task[key] for task in members if key in task]
                if values:
                    row[f"{name}_{field}"] = sum(values) / 10 if field == "cpu_pct" else sum(values)
        row.update({field: processor.get(key) for field, key in POWER_FIELDS.items()})
        idle_ratio = data.get("gpu", {}).get("idle_ratio")
        if idle_ratio is not None:
            row["gpu_active_pct"] = 100 * (1 - idle_ratio)
        yield row


def measure(phase, args, observer, app, child=None, restart=None):
    shown = phase == "popover"
    initial = condition(observer, app.pid, shown, child, bool(args.youtube_id))
    before = {"app": memory(app.pid)}
    if child:
        before["mpv"] = memory(child[0])
    before_counters = json.loads(output(observer, "counters", str(app.pid)))
    started = time.monotonic()
    with tempfile.TemporaryFile() as errors:
        with subprocess.Popen([*POWER, "-n", str(args.samples)], stdout=subprocess.PIPE,
                              stderr=errors) as meter:
            recovery = None
            try:
                new_child = child
                if restart:
                    time.sleep(1.5)
                    new_child, recovery = restart(child, started)
                raw = meter.communicate(timeout=args.samples * INTERVAL_MS / 1000 + 10)[0]
                if meter.returncode:
                    errors.seek(0)
                    raise RuntimeError(errors.read().decode(errors="replace").strip())
            finally:
                if meter.poll() is None:
                    meter.kill()
                    meter.wait()
    span = time.monotonic() - started
    after_counters = json.loads(output(observer, "counters", str(app.pid)))
    counters = {
        "span_s": span, "before": before_counters, "after": after_counters,
        "cpu_pct": 100e-9 * (after_counters["cpu_ns"] - before_counters["cpu_ns"]) / span,
        "intr_wakeups_s": (after_counters["intr_wakeups"] - before_counters["intr_wakeups"]) / span,
        "idle_wakeups_s": (after_counters["idle_wakeups"] - before_counters["idle_wakeups"]) / span,
    }
    final = condition(observer, app.pid, shown, new_child, bool(args.youtube_id))
    if child and final["time-pos"] <= initial["time-pos"] + 1:
        raise RuntimeError("Fixture playback did not advance")
    after = {"app": memory(app.pid)}
    if new_child:
        after["mpv"] = memory(new_child[0])
    pids = {item[0] for item in (child, new_child) if item}
    rows = list(samples(raw, app.pid, pids))
    if len(rows) != args.samples or (child and any(
            row["mpv_processes_sampled"] == 0 for row in rows[1:])):
        raise RuntimeError(f"Missing measurements in {phase}")
    if not child and any(row["mpv_processes_sampled"] for row in rows):
        raise RuntimeError("Unexpected player while idle")
    report = {"phase": phase, "before": initial, "after": final, "recovery": recovery,
              "app_counters": counters, "memory_at_start": before, "memory_at_end": after,
              "power_samples": rows}
    return report, new_child


@contextmanager
def isolated_app(binary, work, mpv, media, youtube_id):
    if subprocess.run(["pgrep", "-x", "ytfast"], stdout=subprocess.DEVNULL).returncode == 0:
        raise RuntimeError("An existing YTfast process is running")
    RUNTIME.mkdir(mode=0o700)  # Refuse to reuse a live or stale runtime.
    identity = RUNTIME.stat().st_ino
    home = work / "home"
    cache = home / "Library/Caches/ytfast"
    proc = None
    try:
        cache.mkdir(parents=True)
        tools = work / "bin"
        tools.mkdir()
        (tools / "mpv").symlink_to(mpv)
        track = {"video_id": youtube_id or TRACK_ID, "artists": [],
                 "title": "Public YouTube fixture" if youtube_id else "Synthetic 440 Hz tone",
                 "duration": 0 if youtube_id else 240}
        session = {"queue": {"entries": [{"track": track, "added": False}], "context": [0]},
                   "index": 0, "position": 0 if youtube_id else 65.25, "volume": 35, "shuffle": False,
                   "repeat": "Off", "autoplay": False, "normalize": False}
        (cache / "session.json").write_text(json.dumps(session))
        if not youtube_id:
            stream = {"itag": 251, "url": str(media), "expires": int(time.time()) + 3600}
            (RUNTIME / "streams.json").write_text(json.dumps({"scope": None, "streams": {TRACK_ID: stream}}))
        # Permit network playback only for the public recording. The real
        # browser and Keychain directories stay blocked for both workloads.
        library = str(Path.home() / "Library").replace("\\", "\\\\").replace('"', '\\"')
        network = "" if youtube_id else '(deny network-outbound (remote ip "*:*"))'
        profile = f"""(version 1)(allow default){network}
(deny file-read* file-write* (subpath "{library}/Application Support")
(subpath "{library}/Keychains") (subpath "{library}/Caches/ytfast"))"""
        command = ["/usr/bin/sandbox-exec", "-p", profile, str(binary)]
        env = {"HOME": str(home), "CFFIXED_USER_HOME": str(home), "TMPDIR": str(work),
               "PATH": f"{tools}:/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin",
               "LANG": "en_US.UTF-8"}

        def cli(action):
            if proc.poll() is not None or not (RUNTIME / "ytfast.sock").is_socket():
                raise RuntimeError("Lost the isolated fixture process")
            with socket.socket(socket.AF_UNIX) as control:
                control.settimeout(3)
                control.connect(str(RUNTIME / "ytfast.sock"))
                control.sendall((action + "\n").encode())
                control.shutdown(socket.SHUT_WR)
                control.recv(1)

        with (work / "app.log").open("w") as log:
            proc = subprocess.Popen(command, env=env, stdout=log, stderr=log)
        wait_for(lambda: (RUNTIME / "ytfast.sock").is_socket() and proc.poll() is None)
        yield proc, cli
    finally:
        if proc and proc.poll() is None:
            proc.terminate()
            try:
                proc.wait(timeout=6)
            except subprocess.TimeoutExpired:
                proc.kill()
                proc.wait()
        if RUNTIME.is_dir() and RUNTIME.stat().st_ino == identity:
            shutil.rmtree(RUNTIME)


def run(args, work):
    media = work / "fixture.webm"
    if not args.youtube_id:
        subprocess.run(["ffmpeg", "-hide_banner", "-loglevel", "error", "-f", "lavfi", "-i",
                        "sine=frequency=440:sample_rate=48000:duration=240", "-ac", "2",
                        "-c:a", "libopus", "-b:a", "256k", "-fflags", "+bitexact", str(media)],
                       check=True, timeout=60)
    observer = work / "observe"
    subprocess.run(["xcrun", "clang", "-O2", "-Wall", "-Wextra",
                    SCRIPTS / "macos-perf-observe.c", "-o", observer,
                    "-framework", "CoreAudio", "-framework", "CoreGraphics",
                    "-framework", "ApplicationServices"], check=True, timeout=30)
    binary = args.app / "Contents/MacOS/ytfast"
    bundle = plistlib.loads((args.app / "Contents/Info.plist").read_bytes())
    version = output(args.mpv, "--version").splitlines()[0]
    volume = output("osascript", "-e", "get volume settings")
    power_source = re.search(r"'([^']+)'", output("pmset", "-g", "batt"))[1]
    if "output muted:false" not in volume or "output volume:0," in volume:
        raise RuntimeError("The speaker output is muted or at zero volume")
    report = {
        "revision": args.revision, "trial": args.trial, "source_revision": bundle["YTfastSourceRevision"],
        "binary_sha256": digest(binary), "mpv_version": version, "mpv_sha256": digest(args.mpv),
        "chip": output("sysctl", "-n", "machdep.cpu.brand_string"),
        "model": output("sysctl", "-n", "hw.model"), "os": output("sw_vers", "-productVersion"),
        "os_build": output("sw_vers", "-buildVersion"), "power_source": power_source,
        "system_output_volume": int(re.search(r"output volume:(\d+)", volume)[1]),
        "collector_sha256": digest(Path(__file__)),
        "observer_sha256": digest(SCRIPTS / "macos-perf-observe.c"),
        "sample_interval_ms": INTERVAL_MS, "phase_samples": args.samples,
        "started_utc": datetime.now(timezone.utc).isoformat(), "phases": [],
    }

    if args.youtube_id:
        report.update(fixture="Public on-demand YouTube recording; signed-out HTTPS streaming; built-in speakers",
                      youtube_video_id=args.youtube_id, yt_dlp_version=output("yt-dlp", "--version"))
    else:
        report.update(fixture="240 s generated Opus, 440 Hz, stereo, 48 kHz, 256 kbps target; built-in speakers",
                      fixture_sha256=digest(media), ffmpeg_version=output("ffmpeg", "-version").splitlines()[0])

    def capture(phase, app, child=None, restart=None):
        print(f"{args.revision} {args.trial} {phase}", flush=True)
        record, current = measure(phase, args, observer, app, child, restart)
        report["phases"].append(record)
        if args.stack_dir and not restart:
            for name, pid in (("app", app.pid), ("mpv", child[0] if child else None)):
                if pid:
                    path = args.stack_dir / f"{args.revision}-{phase}-{name}.txt"
                    subprocess.run(["sample", str(pid), "6", "1", "-file", path],
                                   check=True, timeout=15, stdout=subprocess.DEVNULL)
        return current

    with isolated_app(binary, work, args.mpv, media, args.youtube_id) as (app, cli):
        time.sleep(5)
        if not args.youtube_id:
            capture("idle", app)
        cli("play")
        old = wait_for(lambda: player(app.pid), seconds=45 if args.youtube_id else 8)
        time.sleep(5)
        capture("playback", app, old)

        if not args.youtube_id:
            def restart(child, started):
                position = ipc(child[1], "time-pos")
                if int(output("ps", "-p", str(child[0]), "-o", "ppid=")) != app.pid:
                    raise RuntimeError("The player is no longer a child of the fixture app")
                exited = time.monotonic()
                os.kill(child[0], signal.SIGKILL)
                new = wait_for(lambda: player(app.pid, exclude=child[0]))
                wait_for(lambda: output(observer, "route", str(new[0])) == "built-in speakers")
                if abs(position - new[2]) > 2:
                    raise RuntimeError("Recovery did not preserve the position within 2 s")
                return new, {"exit_s_after_sampler_launch": exited - started,
                             "replacement_route_s_after_exit": time.monotonic() - exited,
                             "position_before_exit_s": position, "replacement_position_s": new[2]}

            current = capture("recovery", app, old, restart)
            for _ in range(3):
                cli("show")
                wait_for(lambda: output(observer, "popover", str(app.pid)) == "visible")
                time.sleep(5)
                if output(observer, "popover", str(app.pid)) == "visible":
                    break
            capture("popover", app, current)
        cli("quit")
        if app.wait(timeout=8):
            raise RuntimeError("The fixture app failed to quit cleanly")
    return report


def write_csv(reports, path):
    fields = ["revision", "trial", "phase", "elapsed_s", "interval_s",
              "timestamp_utc", "thermal_pressure", "battery_percent", "host_cpu_active_pct",
              "mpv_processes_sampled"]
    fields += [f"{name}_{field}" for name in PROCESSES for field in TASK_FIELDS]
    fields += ["gpu_active_pct", *POWER_FIELDS]
    fields += ["app_counter_cpu_pct", "app_counter_intr_wakeups_s", "app_counter_idle_wakeups_s"]
    fields += [f"{name}_{field}_mib" for name in ("app", "mpv") for field in ("rss", "footprint")]
    with path.open("w", newline="") as stream:
        writer = csv.DictWriter(stream, fieldnames=fields, lineterminator="\n")
        writer.writeheader()
        for report in reports:
            for phase in report["phases"]:
                rows = phase["power_samples"]
                for i, sample in enumerate(rows):
                    row = {"revision": report["revision"], "trial": report["trial"],
                           "phase": phase["phase"], **sample}
                    if i == 0:
                        for field in ("cpu_pct", "intr_wakeups_s", "idle_wakeups_s"):
                            row[f"app_counter_{field}"] = phase["app_counters"][field]
                    # Keep blanks between the two out-of-window snapshots.
                    boundary = "memory_at_start" if i == 0 else "memory_at_end" if i == len(rows) - 1 else None
                    if boundary:
                        for name, data in phase[boundary].items():
                            row[f"{name}_rss_mib"] = data["rss_bytes"] / 2**20
                            row[f"{name}_footprint_mib"] = data["physical_footprint_bytes"] / 2**20
                    writer.writerow(row)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--app", type=Path, required=True, help="path to a locally built YTfast.app")
    parser.add_argument("--mpv", type=Path, required=True, help="path to the mpv executable")
    parser.add_argument("--revision", choices=("baseline", "candidate"), required=True)
    parser.add_argument("--trial", type=int, required=True)
    parser.add_argument("--samples", type=int, default=6, help="3-second intervals per phase")
    parser.add_argument("--out", type=Path, required=True, help="directory for paired JSON and CSV")
    parser.add_argument("--youtube-id", help="stream a public YouTube recording in a separate capture directory")
    parser.add_argument("--stack-dir", type=Path, help="sample stacks outside the measured windows")
    args = parser.parse_args()
    if args.samples < 2 or args.trial < 1:
        parser.error("use at least two samples and a positive trial number")
    if args.youtube_id and not re.fullmatch(r"[a-zA-Z0-9_-]{11}", args.youtube_id):
        parser.error("provide a public YouTube video ID")
    args.app, args.mpv = args.app.resolve(), args.mpv.resolve(strict=True)
    if (args.app.name != "YTfast.app" or args.app.is_relative_to("/Applications")
            or args.app.is_relative_to(Path.home() / "Applications")):
        parser.error("use a worktree-built YTfast.app outside Applications")
    args.out.mkdir(parents=True, exist_ok=True)
    if args.stack_dir:
        args.stack_dir.mkdir(parents=True, exist_ok=True)
    destination = args.out / f"{args.revision}-{args.trial:02}.json"
    if destination.exists():
        parser.error(f"trial already exists: {destination.name}")
    reports = sorted(args.out.glob("baseline-*.json")) + sorted(args.out.glob("candidate-*.json"))
    if any(json.loads(path.read_text()).get("youtube_video_id") != args.youtube_id for path in reports):
        parser.error("use separate output directories for each workload")
    os.umask(0o077)
    with tempfile.TemporaryDirectory(prefix="ytfast-perf-") as directory:
        work = Path(directory)
        try:
            report = run(args, work)
        except Exception:
            log = work / "app.log"
            if log.exists() and not args.youtube_id:
                print(log.read_text())
            raise
    destination.write_text(json.dumps(report, indent=2) + "\n")
    reports = [json.loads(path.read_text())
               for path in sorted(args.out.glob("baseline-*.json")) + sorted(args.out.glob("candidate-*.json"))]
    write_csv(reports, args.out / "samples.csv")


if __name__ == "__main__":
    main()
