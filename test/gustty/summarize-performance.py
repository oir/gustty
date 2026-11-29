#!/usr/bin/env python3
"""Summarize xcresulttool performance samples without inventing regression limits."""

import argparse
import json
import math
from pathlib import Path
import statistics


EXPECTED = {"testIdleOneTerminal", "testIdleEightTerminals", "testOutput32MiB"}


def tests_with_metrics(value):
    if isinstance(value, dict):
        if "testIdentifier" in value and "testRuns" in value:
            yield value
        else:
            for child in value.values():
                yield from tests_with_metrics(child)
    elif isinstance(value, list):
        for child in value:
            yield from tests_with_metrics(child)


def summarize(run):
    summary = json.loads((run / "summary.json").read_text())
    if summary.get("passedTests") != 3 or summary.get("failedTests") != 0 or summary.get("skippedTests") != 0:
        raise ValueError("Expected three passing performance tests and no failures/skips")
    raw = json.loads((run / "metrics.json").read_text())
    rows, seen = [], set()
    for test in tests_with_metrics(raw):
        name = test["testIdentifier"].rsplit("/", 1)[-1].removesuffix("()")
        if name not in EXPECTED:
            continue
        runs = test["testRuns"]
        if len(runs) != 1:
            raise ValueError(f"Expected one serial test run for {name}, found {len(runs)}")
        metric_names = set()
        for metric in runs[0]["metrics"]:
            samples = metric["measurements"]
            if len(samples) != 3 or not all(isinstance(v, (int, float)) and math.isfinite(v) for v in samples):
                raise ValueError(f"Expected three finite recorded samples: {name} / {metric['displayName']}")
            identity = metric.get("identifier", metric["displayName"])
            metric_names.add((identity + " " + metric["displayName"]).lower())
            rows.append({"test": name, "metric": metric["displayName"], "identifier": identity,
                         "unit": metric["unitOfMeasurement"], "samples": samples,
                         "median": statistics.median(samples), "min": min(samples), "max": max(samples)})
        for category in ["cpu", "memory"]:
            if not any(category in key for key in metric_names):
                raise ValueError(f"Missing {category} measurements for {name}")
        if not any("clock" in key or "time, seconds" in key or "wall" in key for key in metric_names):
            raise ValueError(f"Missing elapsed-time measurements for {name}")
        seen.add(name)
    if seen != EXPECTED:
        raise ValueError(f"Missing metrics for {sorted(EXPECTED - seen)}")
    return rows


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("run_directory", type=Path)
    args = parser.parse_args()
    run = args.run_directory
    try:
        rows = summarize(run)
    except (OSError, ValueError, KeyError, TypeError) as error:
        parser.exit(1, f"Performance results incomplete: {error}\nInspect {run}\n")
    (run / "baseline.json").write_text(json.dumps(rows, indent=2) + "\n")
    lines = ["# Gustty performance baseline", "",
             "Three recorded iterations per scenario after an unrecorded warm-up. No regression thresholds set.", "",
             "| Scenario | Metric | Unit | Median | Min | Max |", "| --- | --- | --- | ---: | ---: | ---: |"]
    for row in rows:
        lines.append(f"| {row['test']} | {row['metric']} | {row['unit']} | "
                     f"{row['median']:.6g} | {row['min']:.6g} | {row['max']:.6g} |")
    lines += ["", "CPU and memory metrics target the app process, excluding fixture child processes.",
              "Idle elapsed time is a fixed 10-second observation window, not a speed score.",
              "Output elapsed time covers a 32 MiB corpus through a terminal-parser acknowledgement,",
              "including up to 10 ms of completion polling. It does not measure final display or input latency.",
              "Compare only matching hardware, power/thermal state, display, config, corpus hash, and build modes.",
              "Inspect conditions-before/after attachments for low-power mode, thermal state, and display settings.",
              "Wakeups, frame hitches, and hands-on typing/scrolling remain separate checks."]
    (run / "baseline.md").write_text("\n".join(lines) + "\n")
    print(f"Performance samples collected. Report: {run / 'baseline.md'}")


if __name__ == "__main__":
    main()
