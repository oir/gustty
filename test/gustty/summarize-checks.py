#!/usr/bin/env python3
"""Print a compact footer after all Xcode result/attachment exports finish."""

import json
from pathlib import Path
import re
import sys


def read(path):
    try:
        return path.read_text(errors="replace")
    except OSError:
        return ""


def summarize(run, status, mode):
    building = mode == "--build-only"
    title = "BUILD" if building else "CHECKS"
    outcome = "PASSED" if status == 0 else ("STOPPED" if status in (130, 143) else "FAILED")
    lines = ["", f"GUSTTY {title}: {outcome} (exit {status})"]
    details = []
    stages = [(name, run / name) for name in
              ("units", "ui", "default-policy", "scrolling", "restoration", "window-restoration")
              if (run / name).is_dir()]
    if (run / "ui/scenarios").is_dir() and not (run / "ui/summary.json").is_file():
        stages = [(name, path) for name, path in stages if name != "ui"]
        stages += [("ui/" + path.name, path) for path in sorted((run / "ui/scenarios").iterdir()) if path.is_dir()]
        try:
            batch = json.loads(read(run / "ui/scenarios.json"))
            remaining = len(batch["selected"]) - len(batch["completed"])
            lines.append(f"  Desktop scenarios not run: {remaining}")
        except (ValueError, KeyError):
            pass
    if not stages:
        stages = [(run.parent.name, run)]
    for stage, directory in stages:
        try:
            summary = json.loads(read(directory / "summary.json"))
        except ValueError:
            summary = {}
        if not isinstance(summary, dict):
            summary = {}
        code = read(directory / "build-exit-code.txt").strip()
        if summary:
            lines.append(f"  {stage}: {summary.get('passedTests', 0)} passed, "
                         f"{summary.get('failedTests', 0)} failed, {summary.get('skippedTests', 0)} skipped")
            for failure in summary.get("testFailures", [])[:5]:
                name = failure.get("testIdentifierString") or failure.get("testName") or stage
                message = " ".join(failure.get("failureText", "See test log").split())
                details += [f"  FAIL: {name}", f"    {message[:600]}"]
            remaining = len(summary.get("testFailures", [])) - 5
            if remaining > 0:
                details.append(f"  ... {remaining} more failures in {directory / 'summary.json'}")
        elif building and (code == "0" or status == 0):
            lines.append(f"  {stage}: build succeeded; tests not run")
        else:
            lines.append(f"  {stage}: no complete test results" + (f" (build exit {code})" if code else ""))
            logs = "\n".join(read(directory / name) for name in ("zig-build.log", "xcode-build.log", "build.log", "test.log"))
            errors = [line.strip() for line in logs.splitlines()
                      if re.search(r"(?:fatal )?error:|Testing failed:|\*\* (?:BUILD|TEST) FAILED", line)]
            details.extend(f"  {line[:600]}" for line in errors[-5:])
        validation = read(directory / "validation.log").strip().splitlines()
        if validation and not validation[-1].startswith(stage + ": "):
            details.append("  Validation: " + validation[-1][:600])
            details.append(f"  Validation log: {directory / 'validation.log'}")
            details.append(f"  Export log: {directory / 'artifact-export.log'}")
        if code not in ("", "0") or summary.get("failedTests"):
            details.append(f"  Test log: {directory / 'test.log'}")
    if status != 0:
        # Preflight/source checks and subprocess tests can fail outside an Xcode
        # stage. Keep their last diagnostic in the final footer after all exports.
        errors = [line.strip() for line in read(run / "runner.log").splitlines()
                  if re.search(r"^Evidence:|^UI runner:|^FAILED\b|^ERROR:|^FAIL:", line)]
        details.extend(f"  {line[:600]}" for line in errors[-3:] if line not in "\n".join(details))
    lines.extend(details)
    lines += [f"Runner log: {run / 'runner.log'}", f"Artifacts:  {run}"]
    return "\n".join(lines)


if __name__ == "__main__":
    print(summarize(Path(sys.argv[1]), int(sys.argv[2]), sys.argv[3]))
