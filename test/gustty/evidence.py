#!/usr/bin/env python3
"""Source snapshots and strict Xcode result validation shared by Gustty runners."""

import argparse
import hashlib
import json
import os
from pathlib import Path
import re
import shutil
import stat
import subprocess
import sys


REPO = Path(__file__).resolve().parents[2]
BENCHMARK = "test://com.apple.xcode/Ghostty/GhosttyTests/BenchmarkTests/example()"


def git(repo, *args):
    return subprocess.check_output(["git", "-C", str(repo), *args])


def source_state(repo):
    paths = set(git(repo, "ls-files", "--cached", "--others", "--exclude-standard", "-z").split(b"\0")) - {b""}
    files = {}
    for raw in sorted(paths):
        name = os.fsdecode(raw)
        path = repo / name
        try:
            mode = path.lstat().st_mode
        except FileNotFoundError:
            files[name] = {"kind": "missing"}
            continue
        if stat.S_ISLNK(mode):
            files[name] = {"kind": "symlink", "target": os.readlink(path)}
        elif stat.S_ISREG(mode):
            files[name] = {"kind": "file", "mode": stat.S_IMODE(mode),
                           "sha256": hashlib.sha256(path.read_bytes()).hexdigest()}
        else:
            raise ValueError(f"Unsupported source entry: {name}")
    return {"revision": git(repo, "rev-parse", "HEAD").decode().strip(),
            "status": git(repo, "status", "--short", "--untracked-files=all").decode(), "files": files}


def capture_source(repo, run):
    state = source_state(repo)
    run.mkdir(parents=True, exist_ok=True)
    (run / "revision.txt").write_text(state["revision"] + "\n")
    (run / "source-status.txt").write_text(state["status"])
    # HEAD -> working tree includes both staged and unstaged changes, including
    # binary files. Preserve the index separately so staging isn't lost either.
    for name, args in [("source.patch", ["HEAD"]), ("index.patch", ["--cached", "HEAD"])]:
        (run / name).write_bytes(git(repo, "diff", "--binary", "--no-ext-diff", "--no-textconv", *args))
    for raw in git(repo, "ls-files", "--others", "--exclude-standard", "-z").split(b"\0"):
        if raw:
            path = Path(os.fsdecode(raw))
            target = run / "source-untracked" / path
            target.parent.mkdir(parents=True, exist_ok=True)
            shutil.copy2(repo / path, target, follow_symlinks=False)
    if source_state(repo) != state:
        raise ValueError("Source changed while capturing evidence; start a new run")
    (run / "source.json").write_text(json.dumps(state, indent=2, sort_keys=True) + "\n")


def verify_source(repo, run):
    if source_state(repo) != json.loads((run / "source.json").read_text()):
        raise ValueError("Source changed since this run's snapshot; start a new run")


def export_results(run):
    """Try every export even after a test/build failure; validation rejects missing data."""
    bundle = run / "Tests.xcresult"
    if not bundle.is_dir():
        return
    with (run / "artifact-export.log").open("a") as log:
        for name in ("summary", "tests"):
            with (run / f"{name}.json").open("w") as output:
                subprocess.run(["xcrun", "xcresulttool", "get", "test-results", name, "--path", str(bundle)],
                               stdout=output, stderr=log, check=False)
        subprocess.run(["xcrun", "xcresulttool", "export", "attachments", "--path", str(bundle),
                        "--output-path", str(run / "attachments")], stdout=log, stderr=log, check=False)


def cases(value):
    if isinstance(value, dict):
        if value.get("nodeType") == "Test Case":
            yield value
        for child in value.values():
            yield from cases(child)
    elif isinstance(value, list):
        for child in value:
            yield from cases(child)


def unit_cases(repo):
    # These files use named Swift Testing suites and @Test functions. Compare
    # function names (not dynamic argument runs) with Xcode's Test Case nodes.
    expected = set()
    for path in (repo / "macos/Tests").rglob("*.swift"):
        source = path.read_text()
        for test in re.finditer(r"@Test\b[\s\S]*?\bfunc\s+(\w+)\s*\(", source):
            suites = list(re.finditer(r"\b(?:struct|class)\s+(\w+Tests)\b", source[:test.start()]))
            if not suites:
                raise ValueError(f"No named suite found for @Test in {path}")
            expected.add(f"{suites[-1].group(1)}/{test.group(1)}")
    return expected - {"BenchmarkTests/example"}


def ui_cases(repo, selections):
    expected = set()
    for selection in selections:
        suite, _, method = selection.partition("/")
        source = (repo / "macos/GhosttyUITests" / f"{suite}.swift").read_text()
        methods = set(re.findall(r"\bfunc\s+(test\w+)\s*\(", source))
        if method:
            methods &= {method.removesuffix("()")}
        if not methods:
            raise ValueError(f"No XCTest methods found for selected suite: {selection}")
        expected.update(f"{suite}/{name}()" for name in methods)
    if not expected:
        raise ValueError("No UI scenarios selected")
    return expected


def control_ui_cases(repo):
    plan = json.loads((repo / "macos/GhosttyControl.xctestplan").read_text())
    target = next(t for t in plan["testTargets"] if t["target"]["name"] == "GhosttyUITests")
    return ui_cases(repo, target["selectedTests"])


def validate_results(run, profile, repo=REPO, selections=(), minimum_images=4):
    summary = json.loads((run / "summary.json").read_text())
    tests = list(cases(json.loads((run / "tests.json").read_text())))
    passed = [t for t in tests if t.get("result") == "Passed"]
    skipped = [t for t in tests if t.get("result") == "Skipped"]
    units = profile == "units"
    if (summary.get("result") != "Passed" or not passed or summary.get("failedTests") != 0
            or summary.get("passedTests") != len(passed) or summary.get("skippedTests") != len(skipped)
            or len(tests) != len(passed) + len(skipped)):
        raise ValueError("Incomplete or inconsistent test results; inspect summary.json and tests.json")
    if skipped and not (units and len(skipped) == 1 and skipped[0].get("nodeIdentifierURL") == BENCHMARK):
        raise ValueError("Unexpected skipped tests (including isolation-guard skips)")
    identifiers = [t["nodeIdentifier"] for t in passed]
    if len(identifiers) != len(set(identifiers)):
        raise ValueError("Duplicate test results; expected one serial configuration")
    if units:
        expected = unit_cases(repo)
        actual = {identifier.split("(")[0] for identifier in identifiers}
        if actual != expected:
            raise ValueError(f"Unit tests differ from source; missing={sorted(expected - actual)}, "
                             f"unexpected={sorted(actual - expected)}")
    else:
        expected = control_ui_cases(repo) if profile == "control-ui" else ui_cases(repo, selections)
        if set(identifiers) != expected:
            raise ValueError(f"UI scenarios differ from selection; missing={sorted(expected - set(identifiers))}, "
                             f"unexpected={sorted(set(identifiers) - expected)}")
        manifest = json.loads((run / "attachments/manifest.json").read_text())
        all_images = set()
        for identifier in expected:
            images = {a["exportedFileName"] for test in manifest if test["testIdentifier"] == identifier
                      for a in test["attachments"] if a["exportedFileName"].endswith(".png")}
            required = minimum_images if profile == "control-ui" else 1
            if len(images) < required or any(not (run / "attachments" / name).is_file() for name in images):
                raise ValueError(f"Missing retained screenshots for {identifier} (need {required})")
            all_images.update(images)
        if len(all_images) < minimum_images:
            raise ValueError(f"Missing retained screenshots (need {minimum_images} across selected scenarios)")
    return f"{len(passed)} passed, {len(skipped)} skipped; evidence: {run}"


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("action", choices=("capture", "verify", "export", "validate"))
    parser.add_argument("run", type=Path)
    parser.add_argument("--repo", type=Path, default=REPO)
    parser.add_argument("--profile", choices=("units", "control-ui", "ui"))
    parser.add_argument("--select", action="append", default=[])
    parser.add_argument("--minimum-images", type=int, default=4)
    parser.add_argument("--label")
    args = parser.parse_args()
    if args.action == "capture":
        capture_source(args.repo, args.run)
    elif args.action == "verify":
        verify_source(args.repo, args.run)
    elif args.action == "export":
        export_results(args.run)
    else:
        if args.profile is None:
            parser.error("validate requires --profile")
        label = args.label or args.profile
        print(f"{label}: " + validate_results(args.run, args.profile, args.repo, args.select, args.minimum_images))


if __name__ == "__main__":
    try:
        main()
    except (OSError, ValueError, KeyError, StopIteration, subprocess.SubprocessError) as error:
        sys.exit(f"Evidence: {error}")
