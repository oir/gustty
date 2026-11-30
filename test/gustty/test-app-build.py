#!/usr/bin/env python3
"""Validate the app and logs produced by macos/gustty/build.sh, without rebuilding."""

import argparse
import json
import os
from pathlib import Path
import plistlib
import re
import subprocess
import sys


REPO = Path(__file__).resolve().parents[2]


def require(condition, message):
    if not condition:
        raise RuntimeError(message)


def check_commit(commit, revision, dirty):
    if revision == "unknown":
        require(commit == "unknown", f"Expected About commit unknown, found {commit!r}")
        return
    require(re.fullmatch(r"(?:[0-9a-f]{40}|[0-9a-f]{64})", revision),
            f"Invalid recorded revision: {revision!r}")
    suffix = "-dirty" if dirty else ""
    # Git may lengthen --short=9 to keep the abbreviation unique. Validate it
    # against the recorded full hash without needing the original repository.
    match = re.fullmatch(r"([0-9a-f]{9,64})" + suffix, commit or "")
    require(match is not None and revision.startswith(match[1]),
            f"Expected About commit {revision[:9]}…{suffix}, found {commit!r}")


def run_logged(command, log, *, env=None):
    with log.open("w") as output:
        try:
            subprocess.run(command, cwd=REPO, env=env, stdout=output,
                           stderr=subprocess.STDOUT, check=True, timeout=120)
        except subprocess.SubprocessError:
            print(log.read_text(), file=sys.stderr, end="")
            raise
    return log.read_text()


def check_artwork(app, logs):
    forbidden = {"Ghostty", "AppIconImage", "BlueprintImage", "ChalkboardImage", "GlassImage",
                 "HolographicImage", "MicrochipImage", "PaperImage", "RetroImage", "XrayImage",
                 "GusttyWoodblockImage"}
    require(not list(app.rglob("Ghostty.icns")) and not list(app.rglob("Ghostty.icon")),
            "App still bundles the inherited Ghostty icon")
    catalogs = sorted(app.rglob("Assets.car"))
    require(app / "Contents/Resources/Assets.car" in catalogs, "Missing app asset catalog")
    for index, catalog in enumerate(catalogs):
        entries = json.loads(run_logged(["/usr/bin/assetutil", "--info", str(catalog)],
                                        logs / f"artwork-{index}.json"))
        names = {entry.get("Name", "") for entry in entries}
        obsolete = {name for name in names if name in forbidden or name.startswith("CustomIcon")}
        require(not obsolete, f"Obsolete artwork in {catalog}: {sorted(obsolete)}")
        if catalog == app / "Contents/Resources/Assets.car":
            require({"Gustty", "GusttyImage", "GusttyLightImage"} <= names,
                    "Missing Gustty icon, fallback, or alternative artwork")
    print("Verified app and nested asset catalogs contain no obsolete artwork.", flush=True)


def check(configuration, logs):
    app = REPO / "macos/build" / configuration / "Gustty.app"
    info = plistlib.loads((app / "Contents/Info.plist").read_bytes())
    identity = "local.gustty.release" if configuration == "ReleaseLocal" else "local.gustty.debug"
    name = "Gustty" if configuration == "ReleaseLocal" else "Gustty[DEBUG]"
    for key, expected in {
        "CFBundleIdentifier": identity,
        "CFBundleExecutable": "gustty",
        "CFBundleName": "Gustty",
        "CFBundleDisplayName": name,
        "CFBundleIconName": "Gustty",
    }.items():
        require(info.get(key) == expected, f"Expected {key}={expected!r}, found {info.get(key)!r}")
    require((app / "Contents/Resources/Gustty.icns").is_file(), "Missing Gustty app icon")
    require(info.get("SUEnableAutomaticChecks") is False, "Automatic update checks must be disabled")
    require("SUFeedURL" not in info and "SUPublicEDKey" not in info,
            "Local builds must not configure a Sparkle update feed or signing key")
    check_artwork(app, logs)

    # Use the build's recorded revision/status, even if the checkout has changed since.
    check_commit(info.get("GhosttyCommit"), (logs / "revision.txt").read_text().strip(),
                 bool((logs / "source-status.txt").read_text().strip()))
    print("Verified About commit: " + info["GhosttyCommit"], flush=True)
    build_version = info.get("CFBundleVersion", "")
    require(re.fullmatch(r"[0-9]{8}\.[0-9]{6}", build_version),
            f"Invalid local build number: {build_version!r}")
    require("CURRENT_PROJECT_VERSION=" + build_version in (logs / "macos-build.log").read_text(),
            "App build number does not match the recorded Xcode invocation")
    (logs / "build-number.txt").write_text(build_version + "\n")
    print("Verified local build number: " + build_version, flush=True)

    run_logged(["/usr/bin/codesign", "--verify", "--deep", "--strict", str(app)],
               logs / "signature.log")
    print(run_logged([sys.executable, str(REPO / "test/gustty/test-app-resources.py"), str(app)],
                     logs / "resources.log"), end="", flush=True)
    print(run_logged([sys.executable, str(REPO / "macos/gustty/licenses.py"), "--app", str(app)],
                     logs / "licenses.log"), end="", flush=True)
    binary = app / "Contents/MacOS/gustty"
    version = run_logged([str(binary), "+version"], logs / "app-version.txt",
                         env=dict(os.environ, LLVM_PROFILE_FILE=str(logs / "version.profraw")))
    if configuration == "ReleaseLocal":
        require(re.search(r"(?:mode|optimize)\s*:\s*\.?(?:fast|ReleaseFast)\b", version, re.I),
                "Release app does not report an optimized core")
        sections = run_logged(["/usr/bin/otool", "-l", str(binary)],
                              logs / "binary-load-commands.txt")
        require(not re.search(r"sectname\s+__llvm_(?:prf|cov)", sections),
                "Release app contains coverage instrumentation")
        print("Verified optimized core and absence of release coverage instrumentation.")
    print("Verified Gustty name, identity, disabled updates, and signature.")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--release", action="store_true",
                        help="validate ReleaseLocal instead of Debug")
    arguments = parser.parse_args()
    configuration = "ReleaseLocal" if arguments.release else "Debug"
    logs = REPO / "macos/build/gustty/logs" / configuration
    try:
        check(configuration, logs)
    except (OSError, ValueError, RuntimeError, subprocess.SubprocessError) as error:
        print(f"GUSTTY BUILD VALIDATION: FAILED: {error}\nLogs: {logs}", file=sys.stderr)
        return 1
    print(f"GUSTTY BUILD VALIDATION: PASSED\nLogs: {logs}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
