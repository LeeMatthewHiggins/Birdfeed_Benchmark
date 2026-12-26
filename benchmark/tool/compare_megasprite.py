#!/usr/bin/env python3
"""Compare 100k shader captures, with the first report as the reference."""

import argparse
import json
import sys
from pathlib import Path


def load(path):
    report = json.loads(path.read_text())
    provenance = report["provenance"]
    if (report["mode"] != "profile" or not report["passed"]
            or provenance["pixelChecks"] != "passed"):
        raise ValueError(f"{path}: need a profile capture with passing controls")
    rows = [r for r in report["runs"]
            if r["scene"] == "grid100k" and r["renderer"] == "shader"]
    if (not rows or sorted(r["repeat"] for r in rows) != list(range(1, report["repeats"] + 1))
            or any(not r["passed"] or r["frames"] != report["frames"]
                   or r["timedFrames"] != r["frames"] or r["elapsedUs"] <= 0
                   or r["sprites"] != 100000 or r["side"] != 1 or r["cell"] != 16
                   for r in rows)):
        raise ValueError(f"{path}: incomplete or incompatible 100k shader trials")
    settings = {key: report[key] for key in (
        "schema", "platform", "impeller", "width", "height", "dpr", "refreshHz",
        "seed", "warmup",
    )}
    settings["gridOnly"] = report.get("gridOnly", False)
    settings["activationRequested"] = provenance.get("activationRequested", False)
    settings.update(hardware=provenance["platform"], flutter=provenance["flutter"])
    return settings, rows


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("reference", type=Path)
    parser.add_argument("candidates", nargs="+", type=Path)
    args = parser.parse_args()
    reference, first = load(args.reference)
    baseline = rate(first)
    print("| Capture | Input | Fresh/s | Speedup | Fresh / paints | Repeats | Skips | Long gaps | Est. missed slots | Over budget | Peak bytes |")
    print("|---|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|")
    show(args.reference, first, baseline)
    for path in args.candidates:
        settings, rows = load(path)
        mismatch = [k for k in reference if reference[k] != settings[k]]
        if mismatch:
            raise ValueError(f"{path}: different {', '.join(mismatch)}")
        show(path, rows, baseline)


def rate(rows):
    # Trials with different durations must be weighted by elapsed time.
    return sum(r["freshDraws"] for r in rows) * 1e6 / sum(r["elapsedUs"] for r in rows)


def show(path, rows, baseline):
    def total(key):
        return sum(r[key] for r in rows)

    missed = (total("estimatedMissedSlots")
              if all("estimatedMissedSlots" in r for r in rows) else "—")
    hz = rate(rows)
    inputs = {r.get("submission", "list") for r in rows}
    if len(inputs) != 1 or not baseline:
        raise ValueError(f"{path}: need one input type and a nonzero baseline")
    print(f"| {path.stem} | {inputs.pop()} | {hz:.2f} | {hz / baseline:.2f}× "
          f"| {total('freshDraws'):,} / {total('frames'):,} | {total('repeated')} "
          f"| {total('skippedBetweenDraws')} | {total('longIntervals')} "
          f"| {missed} | {total('overBudgetFrames')} | {max(r['uploadBytes'] for r in rows):,} |")


if __name__ == "__main__":
    try:
        main()
    except (OSError, KeyError, TypeError, ValueError) as error:
        sys.exit(f"Comparison failed: {error}")
