#!/usr/bin/env python3
"""Check executable identity and resource selection through the built app's CLI."""

import argparse
import os
from pathlib import Path
import plistlib
import subprocess
import tempfile


def check(app):
    app = app.resolve()
    info = plistlib.loads((app / "Contents/Info.plist").read_bytes())
    if info.get("CFBundleExecutable") != "gustty":
        raise RuntimeError("Expected CFBundleExecutable=gustty")
    binary = app / "Contents/MacOS/gustty"
    themes = app / "Contents/Resources/ghostty/themes"
    if not binary.is_file() or not themes.is_dir():
        raise RuntimeError("Expected a built Gustty.app with bundled themes")
    with tempfile.TemporaryDirectory(prefix="gustty-resources-") as temporary:
        root = Path(temporary)
        environment = dict(os.environ, XDG_CONFIG_HOME=str(root / "config"),
                           LLVM_PROFILE_FILE=str(root / "identity.profraw"),
                           GUSTTY_AGENT_ID="00000000-0000-4000-8000-000000000001",
                           GUSTTY_SOCKET=str(root / "unused.sock"))
        # Hold a no-op hook on stdin so ps observes the real executable name.
        # Empty JSON never reports an event or contacts a running Gustty app.
        with subprocess.Popen([str(binary), "+gustty", "agents", "codex-hook"], env=environment,
                              stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE,
                              text=True) as process:
            try:
                name = subprocess.check_output(["/bin/ps", "-p", str(process.pid), "-o", "ucomm="],
                                               text=True, timeout=10).strip()
                if name != "gustty":
                    raise RuntimeError(f"Expected process name gustty, found {name!r}")
                output, error = process.communicate("{}", timeout=10)
                if process.returncode or output.strip() != "{}" or error:
                    raise RuntimeError("Identity probe did not finish as a no-op hook")
            finally:
                if process.poll() is None:
                    process.kill()
                    process.communicate(timeout=10)
        print("App executable: bundle metadata and process name gustty (passed)")
        foreign = root / "Other Terminal.app/Contents/Resources/ghostty"
        (foreign / "themes").mkdir(parents=True)
        marker = "GusttyResourceRegressionForeignTheme"
        (foreign / "themes" / marker).write_text("background = #123456\n")
        for label, inherited in [("unset", None), ("another app", foreign), ("missing path", root / "missing")]:
            environment = dict(os.environ, XDG_CONFIG_HOME=str(root / "config"),
                               LLVM_PROFILE_FILE=str(root / "probe.profraw"))
            environment.pop("GHOSTTY_RESOURCES_DIR", None)
            if inherited is not None:
                environment["GHOSTTY_RESOURCES_DIR"] = str(inherited)
            result = subprocess.run([str(binary), "+list-themes", "--plain", "--path"],
                                    env=environment, capture_output=True, text=True, timeout=20)
            # Theme lookup shares the global resource root used by shell injection.
            # This catches the optimized core's environment-first lookup without
            # opening windows, running a shell, or accessing provider history.
            if result.returncode or str(themes) + "/" not in result.stdout or marker in result.stdout:
                raise RuntimeError(f"Inherited resources {label}: app did not use its own bundled resources")
            print(f"App resources: {label} -> current bundle (passed)")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("app", type=Path)
    arguments = parser.parse_args()
    try:
        check(arguments.app)
    except (OSError, RuntimeError, subprocess.SubprocessError) as error:
        parser.exit(1, f"App resources: FAILED: {error}\n")
