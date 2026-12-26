#!/usr/bin/env python3
"""Run the local MegaSprite controls and macOS profile benchmark."""

import argparse
import hashlib
import json
import platform
import subprocess
import sys
import threading
from pathlib import Path
from urllib.parse import unquote, urljoin, urlsplit


ROOT = Path(__file__).resolve().parents[1]
PACKAGE = "../../megasprite"
APP = ROOT / "build/macos/Build/Products/Profile/benchmark.app/Contents/MacOS/benchmark"


def read(*args, cwd=ROOT):
    return subprocess.check_output(args, cwd=cwd, text=True).strip()


def verify_package():
    config = ROOT / ".dart_tool/package_config.json"
    packages = json.loads(config.read_text())["packages"]
    roots = [p["rootUri"] for p in packages if p["name"] == "megasprite"]
    if len(roots) != 1:
        raise ValueError("Missing or ambiguous megasprite dependency")
    uri = urlsplit(urljoin(config.as_uri(), roots[0]))
    if (uri.scheme != "file" or uri.netloc
            or Path(unquote(uri.path)).resolve() != (ROOT / PACKAGE).resolve()):
        raise ValueError(f"Refusing to benchmark anything except {PACKAGE}")


def source_info(root):
    # Include new source files before staging, without embedding machine paths.
    files = ("*.dart", "*.frag", "*.vert", "pubspec.yaml", "pubspec.lock",
             "tool/run_megasprite.py")
    names = subprocess.check_output(
        ["git", "ls-files", "-coz", "--exclude-standard", "--", *files], cwd=root
    )
    digest = hashlib.sha256()
    for name in sorted(set(names.split(b"\0")) | {b"pubspec.lock"}):
        path = root / name.decode()
        if path.is_file():
            digest.update(name + b"\0" + hashlib.sha256(path.read_bytes()).digest())
    return {
        "revision": read("git", "rev-parse", "HEAD", cwd=root),
        "dirty": bool(read("git", "status", "--porcelain", "--", *files, cwd=root)),
        "sourceSha256": digest.hexdigest(),
    }


def provenance(skip_checks):
    version = json.loads(read("flutter", "--version", "--machine"))
    return {
        "flutter": {key: version[key] for key in (
            "flutterVersion", "frameworkRevision", "engineRevision", "dartSdkVersion"
        )},
        "platform": {
            "macOS": platform.mac_ver()[0],
            "architecture": platform.machine(),
            "model": read("sysctl", "-n", "hw.model"),
            "cpu": read("sysctl", "-n", "machdep.cpu.brand_string"),
        },
        "benchmark": source_info(ROOT),
        "megasprite": source_info((ROOT / PACKAGE).resolve()),
        "localPackagePath": PACKAGE,
        "pixelChecks": "skipped" if skip_checks else "passed",
    }


def run_profile(timeout, activate=False):
    reports = []
    with subprocess.Popen([APP], cwd=ROOT, stdout=subprocess.PIPE, text=True) as app:
        # A blocked read (including an app that prints nothing) must time out.
        timer = threading.Timer(timeout, app.kill)
        timer.start()
        try:
            for line in app.stdout:
                if line.startswith("MEGASPRITE_PROGRESS "):
                    if activate:
                        # The first progress event means the bundle is running.
                        # Request focus once, during setup before timed paints.
                        subprocess.run(["open", APP.parents[2]], check=True)
                        activate = False
                    print(line.rstrip(), flush=True)
                elif line.startswith("MEGASPRITE_JSON "):
                    reports.append(line.split(" ", 1)[1])
            status = app.wait()
        finally:
            timer.cancel()
            if app.poll() is None:
                app.kill()
        if status:
            raise ValueError(f"Profile app exited with status {status} (timeout {timeout}s)")
    if len(reports) != 1:
        raise ValueError(f"Expected one benchmark report, got {len(reports)}")
    report = json.loads(reports[0])
    if (not isinstance(report, dict) or not isinstance(report.get("passed"), bool)
            or not isinstance(report.get("runs"), list) or not report["runs"]
            or not all(isinstance(run, dict) and run for run in report["runs"])):
        raise ValueError("Missing control result or invalid benchmark runs")
    return report


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--frames", type=int, default=120)
    parser.add_argument("--warmup", type=int, default=30)
    parser.add_argument("--repeats", type=int, default=2)
    parser.add_argument("--seed", type=int, default=42)
    parser.add_argument("--timeout", type=int, default=300, help="Profile app timeout in seconds")
    parser.add_argument("--output", type=Path, default=ROOT / "build/megasprite-baseline.json")
    parser.add_argument("--skip-pixel-checks", action="store_true")
    parser.add_argument("--activate", action="store_true",
                        help="Bring the running benchmark window to the front once at startup")
    parser.add_argument("--grid-only", action="store_true",
                        help="Time only the 100k grid, retaining both renderers and headless controls")
    parser.add_argument("--shader-batch", action="store_true",
                        help="Use a preallocated SpriteBatch in shader trials only")
    parser.add_argument("--require-clean-100k", action="store_true",
                        help="Fail if any 100k shader pass misses the 120 Hz target")
    args = parser.parse_args()
    if min(args.frames, args.repeats, args.timeout, args.warmup) < 1:
        parser.error("frames, repeats, warmup and timeout must be positive")

    subprocess.run(["flutter", "pub", "get"], cwd=ROOT, check=True)
    verify_package()
    if not args.skip_pixel_checks:
        subprocess.run(
            ["flutter", "test", "--no-pub", "test/megasprite_render_check_test.dart"],
            cwd=ROOT, check=True,
        )
    # The Rive plugin links a native library before Xcode runs its setup phase.
    subprocess.run(["dart", "run", "rive_native:setup", "--platform", "macos"],
                   cwd=ROOT, check=True)
    metadata = provenance(args.skip_pixel_checks)
    defines = [f"--dart-define=BENCH_{key.upper()}={getattr(args, key)}"
               for key in ("frames", "warmup", "repeats", "seed")]
    defines.append(f"--dart-define=BENCH_GRID_ONLY={str(args.grid_only).lower()}")
    defines.append(f"--dart-define=BENCH_SHADER_BATCH={str(args.shader_batch).lower()}")
    subprocess.run(
        ["flutter", "build", "macos", "--profile", "--no-pub",
         "-t", "lib/megasprite_profile.dart", *defines], cwd=ROOT, check=True,
    )
    metadata["activationRequested"] = args.activate
    report = run_profile(args.timeout, args.activate)
    scenes = ["grid100k"] if args.grid_only else [
        "scatter2k", "scatter10k", "grid100k", "overflow"
    ]
    expected = {(i, scene, renderer)
                for i in range(1, args.repeats + 1)
                for scene in scenes for renderer in ("atlas", "shader")}
    actual = {(run.get("repeat"), run.get("scene"), run.get("renderer"))
              for run in report["runs"]}
    if (report.get("mode") != "profile"
            or report.get("gridOnly") is not args.grid_only
            or len(report["runs"]) != len(expected) or actual != expected
            or report.get("shaderBatch") is not args.shader_batch
            or any(run.get("submission") != (
                "batch" if args.shader_batch and run["renderer"] == "shader" else "list"
            ) for run in report["runs"])
            or any(report.get(k) != getattr(args, k) for k in ("frames", "warmup", "repeats", "seed"))):
        raise ValueError("Incomplete suite or stale profile build")
    report["provenance"] = metadata
    result = json.dumps(report, indent=2, allow_nan=False)
    args.output.parent.mkdir(parents=True, exist_ok=True)
    args.output.write_text(result + "\n")
    print(f"Wrote {args.output} (controls passed={report['passed']})")
    grid = [r for r in report["runs"]
            if r["scene"] == "grid100k" and r["renderer"] == "shader"]
    if len(grid) != args.repeats or any(r["elapsedUs"] <= 0 for r in grid):
        raise ValueError("Incomplete 100k shader results")
    clean = (report["passed"] and report["refreshHz"] >= 119.5
             and all(r["cleanCadence"] and r["freshDrawHz"] >= 119.5 for r in grid))
    hz = sum(r["freshDraws"] for r in grid) * 1e6 / sum(r["elapsedUs"] for r in grid)
    print(f"100k shader: {hz:.2f} fresh/s, "
          f"{sum(r['repeated'] for r in grid)} repeats, "
          f"{sum(r['skippedBetweenDraws'] for r in grid)} skips, "
          f"{sum(r['longIntervals'] for r in grid)} long intervals, "
          f"{sum(r['estimatedMissedSlots'] for r in grid)} estimated missed slots, "
          f"{sum(r['overBudgetFrames'] for r in grid)} stage overruns, "
          f"clean 120 Hz={clean}")
    return 0 if report["passed"] and (clean or not args.require_clean_100k) else 1


if __name__ == "__main__":
    try:
        sys.exit(main())
    except (OSError, subprocess.CalledProcessError, ValueError, KeyError) as error:
        sys.exit(f"MegaSprite benchmark failed: {error}")
