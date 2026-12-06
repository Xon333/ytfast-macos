#!/usr/bin/env python3
"""Verify or benchmark the packaged popover from the current macOS desktop."""
import argparse
from contextlib import contextmanager
from datetime import datetime, timezone
import hashlib
import json
from pathlib import Path
import plistlib
import signal
from statistics import median
import subprocess
from tempfile import TemporaryDirectory
import time

SCRIPTS = Path(__file__).resolve().parent
APP = SCRIPTS.parent / "dist/YTfast.app"
BINARY = APP / "Contents/MacOS/ytfast"
COLD_RUNS = 5
WARM_PER_RUN = 4
IDLE_SETTLE_SECONDS = 5


def output(*args):
    return subprocess.check_output(args, text=True, timeout=20).strip()


def clock_ns():
    # Match the WindowServer observer clock, including across processes.
    return time.clock_gettime_ns(time.CLOCK_MONOTONIC)


def process_exists(*args):
    result = subprocess.run(["/usr/bin/pgrep", *args], stdout=subprocess.DEVNULL, timeout=5)
    if result.returncode not in (0, 1):
        raise RuntimeError(f"pgrep failed with status {result.returncode}")
    return result.returncode == 0


def readiness(observer):
    subprocess.run([observer, "readiness"], check=True, timeout=5)
    data = json.loads(output("/usr/sbin/system_profiler", "-json", "SPDisplaysDataType"))
    displays = [
        {"name": display["_name"], "mode": display.get("_spdisplays_resolution"),
         "main": display.get("spdisplays_main") == "spdisplays_yes"}
        for gpu in data["SPDisplaysDataType"]
        for display in gpu.get("spdisplays_ndrvs", [])
        if display.get("spdisplays_online") == "spdisplays_yes"
    ]
    return {"accessibility_trusted": True, "awake_console_display": True,
            "simpledisplay_installed": any(
                (folder / "SimpleDisplay.app").is_dir()
                for folder in (Path("/Applications"), Path.home() / "Applications")
            ),
            "simpledisplay_running": process_exists("-x", "SimpleDisplay"),
            "online_displays": displays}


@contextmanager
def fixture():
    # Keep UNIX socket paths short and use a new home with no browser profiles.
    with TemporaryDirectory(prefix="ytfast-window-", dir="/tmp") as name:
        home = Path(name)
        env = {"HOME": name, "CFFIXED_USER_HOME": name, "YTFAST_TEST_RUNTIME_ROOT": name,
               "TMPDIR": name, "PATH": "/usr/bin:/bin:/usr/sbin:/sbin"}
        yield home, env


@contextmanager
def player(action=None):
    with fixture() as (home, env), (home / "app.log").open("w+") as log:
        command = [BINARY, action] if action else [BINARY]
        started = clock_ns()
        app = subprocess.Popen(command, env=env, stdout=log, stderr=log)
        try:
            yield app, env, started
            subprocess.run([BINARY, "quit"], env=env, timeout=6, check=True)
            if app.wait(timeout=6):
                raise RuntimeError("The fixture failed to quit cleanly")
        except Exception as error:
            log.seek(0)
            raise RuntimeError(f"Native fixture {app.pid}: {error}\n{log.read()}") from error
        finally:
            if app.poll() is None:
                app.terminate()
                try:
                    app.wait(timeout=3)
                except subprocess.TimeoutExpired:
                    app.kill()
                    app.wait()


def shown_after(observer, pid, action):
    with subprocess.Popen([observer, "wait-visible", str(pid)], stdout=subprocess.PIPE,
                          text=True) as watch:
        started = action()
        shown, _ = watch.communicate(timeout=6)
        if watch.returncode:
            raise RuntimeError("The warm popover never appeared in WindowServer")
        return milliseconds(started, int(shown))


def milliseconds(started, shown):
    if shown <= started:
        raise RuntimeError("The popover was already visible before the open request")
    return (shown - started) / 1e6


def popovers(observer, warm_runs):
    with player("show") as (app, env, started):
        pid = str(app.pid)
        cold = milliseconds(started, int(output(observer, "wait-visible", pid)))

        def cli_show():
            timestamp = clock_ns()
            subprocess.run([BINARY, "show"], env=env, timeout=6, check=True)
            return timestamp

        def press():
            return int(output(observer, "status-press", pid))

        warm_cli, warm_ax = [], []
        for _ in range(warm_runs):
            press()
            output(observer, "wait-hidden", pid)
            warm_cli.append(shown_after(observer, pid, cli_show))
            press()
            output(observer, "wait-hidden", pid)
            warm_ax.append(shown_after(observer, pid, press))
        return {"cold_cli_ms": cold, "warm_cli_ms": warm_cli, "warm_ax_ms": warm_ax}


def idle_memory(observer):
    with player() as (app, env, _):
        socket = Path(env["YTFAST_TEST_RUNTIME_ROOT"]) / "ytfast/ytfast.sock"
        deadline = time.monotonic() + 5
        while not socket.is_socket():
            if app.poll() is not None or time.monotonic() >= deadline:
                raise RuntimeError("The idle fixture never accepted IPC")
            time.sleep(0.02)
        time.sleep(IDLE_SETTLE_SECONDS)
        samples = []
        for index in range(3):
            if index:
                time.sleep(1)
            pid = str(app.pid)
            if (output(observer, "popover", pid) != "hidden"
                    or process_exists("-P", pid, "-x", "mpv|yt-dlp|deno")):
                raise RuntimeError("The idle fixture opened a window or started a playback helper")
            sample = json.loads(output(observer, "memory", pid))
            if min(sample.values()) <= 0:
                raise RuntimeError("Invalid process memory sample")
            samples.append(sample)
        return samples


def render_fixture():
    with fixture() as (_, env):
        raw = subprocess.check_output([BINARY, "--self-test"], env=env, timeout=90)
    result = json.loads(raw)
    if result["result"] != "pass":
        raise RuntimeError("The native rendering fixture failed")
    return {key: result[key] for key in ("render_1000_rows_ms", "draw_1000_rows_ms", "instantiated_rows")}


def benchmark(observer, report):
    plist = plistlib.loads((APP / "Contents/Info.plist").read_bytes())
    report.update(
        chip=output("sysctl", "-n", "machdep.cpu.brand_string"),
        model=output("sysctl", "-n", "hw.model"),
        os=output("sw_vers", "-productVersion"),
        os_build=output("sw_vers", "-buildVersion"),
        power_source=output("/usr/bin/pmset", "-g", "batt").splitlines()[0],
        source_revision=plist["YTfastSourceRevision"],
        executable_sha256=hashlib.sha256(BINARY.read_bytes()).hexdigest(),
        executable_bytes=BINARY.stat().st_size,
        bundle_bytes=sum(file.stat().st_size for file in APP.rglob("*") if file.is_file()),
    )
    report["idle_samples"] = idle_memory(observer)
    report["popover_trials"] = trials = [popovers(observer, WARM_PER_RUN) for _ in range(COLD_RUNS)]
    report["render_trials"] = [render_fixture() for _ in range(3)]
    report["median_ms"] = {
        "cold_cli": median(trial["cold_cli_ms"] for trial in trials),
        "warm_cli": median(sample for trial in trials for sample in trial["warm_cli_ms"]),
        "warm_ax": median(sample for trial in trials for sample in trial["warm_ax_ms"]),
        **{key: median(trial[key] for trial in report["render_trials"])
           for key in ("render_1000_rows_ms", "draw_1000_rows_ms")},
    }


def run(mode):
    if not BINARY.is_file():
        raise RuntimeError("Build the package with scripts/build-macos.sh first")
    if process_exists("-x", "ytfast"):
        raise RuntimeError("Another YTfast process is running")
    with TemporaryDirectory(prefix="ytfast-observer-") as name:
        observer = Path(name) / "observe"
        subprocess.run(["xcrun", "clang", "-O2", "-Wall", "-Wextra",
                        SCRIPTS / "macos-perf-observe.c", "-o", observer,
                        "-framework", "CoreAudio", "-framework", "CoreGraphics",
                        "-framework", "ApplicationServices"], check=True, timeout=30)
        report = {"started_utc": datetime.now(timezone.utc).isoformat(),
                  "readiness": readiness(observer)}
        if mode == "benchmark":
            benchmark(observer, report)
        else:
            report["popover_smoke"] = popovers(observer, 1)
            report["result"] = "pass"
    print(json.dumps(report, indent=2))


def terminate(signum, _frame):
    raise SystemExit(128 + signum)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("mode", choices=("smoke", "benchmark"))
    args = parser.parse_args()
    signal.signal(signal.SIGTERM, terminate)
    try:
        run(args.mode)
    except (RuntimeError, subprocess.SubprocessError, OSError) as error:
        parser.exit(1, f"{error}\n")


if __name__ == "__main__":
    main()
