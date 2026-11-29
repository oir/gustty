#!/usr/bin/env python3
"""Launch an isolated, already-tested Gustty app for a manual real Codex check."""

import argparse
import datetime
import json
import os
from pathlib import Path
import plistlib
import subprocess
import sys
import tempfile
import time
import uuid

from evidence import validate_results


REPO = Path(__file__).resolve().parents[2]
BUILD = REPO / "macos/build/gustty"


def verified_app(control_run=None):
    revision = subprocess.check_output(["git", "rev-parse", "HEAD"], cwd=REPO, text=True).strip()
    dirty = subprocess.check_output(["git", "status", "--porcelain"], cwd=REPO, text=True).strip()
    if dirty:
        raise RuntimeError("Commit the current changes before the live check")
    runs = [control_run.resolve()] if control_run else sorted((BUILD / "control").glob("run-*"), reverse=True)
    for run in runs:
        try:
            tested_revision = (run / "revision.txt").read_text().strip()
            if (run / "source-status.txt").read_text().strip():
                continue
            # Runner/documentation moves do not invalidate an unchanged native
            # app. Compare tracked app/build inputs, excluding helper files and
            # the separate UI-test target.
            unchanged = subprocess.run(
                ["git", "diff", "--quiet", tested_revision, revision, "--", ".",
                 ":(exclude)test/gustty", ":(exclude)macos/gustty",
                 ":(exclude)macos/GhosttyUITests", ":(exclude).gitignore"], cwd=REPO)
            if unchanged.returncode != 0:
                continue
            validate_results(run / "ui", "control-ui")
            app = run / "ui/products/Debug/Gustty.app"
            info = plistlib.loads((app / "Contents/Info.plist").read_bytes())
            if info["CFBundleIdentifier"].startswith("local.gustty.i1tests."):
                return app, revision, tested_revision
        except (FileNotFoundError, KeyError, ValueError):
            continue
    raise RuntimeError("Run ./test/gustty/test-control.sh successfully with the current native sources first")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--control-run", type=Path, help="Use a specific passing control-run directory")
    args = parser.parse_args()
    app, revision, app_revision = verified_app(args.control_run)
    binary = app / "Contents/MacOS/gustty"
    processes = subprocess.check_output(["/bin/ps", "-axo", "comm="], text=True).splitlines()
    if str(binary) in (line.strip() for line in processes):
        raise RuntimeError("Close the previous isolated test app before starting this live check")
    stamp = datetime.datetime.now().strftime("%Y%m%d-%H%M%S")
    run = BUILD / "codex-live" / ("run-" + stamp + "-" + uuid.uuid4().hex[:6])
    work = run / "work"
    work.mkdir(parents=True)
    (run / "revision.txt").write_text(revision + "\n")
    (run / "app-revision.txt").write_text(app_revision + "\n")
    (run / "app-path.txt").write_text(str(app) + "\n")
    # Keep the work folder free of inherited repository instructions.
    (work / "AGENTS.md").write_text("This is a Gustty status integration check. Do not change files.\n")
    # Start a real zsh with automatic Ghostty integration, using temporary
    # startup files. The user launches plain codex, just as in an ordinary tab.
    (run / ".zshrc").write_text("""unset HISTFILE
PROMPT='Gustty live check> '
printf 'Run: codex --sandbox read-only\\n'
""")
    config = run / "ghostty.conf"
    config.write_text("\n".join([
        "command = /bin/zsh", "working-directory = " + str(work),
        "window-save-state = never", "confirm-close-surface = false", "shell-integration = zsh",
        "macos-titlebar-style = tabs", "window-width = 110", "window-height = 32", "",
    ]))
    print("Live-check artifacts:", run, flush=True)
    print("""
In the isolated Gustty window:
1. Run: codex --sandbox read-only
   Review Gustty's hooks using /hooks if Codex requests it. Then send a fresh prompt.
2. Ask: Run /bin/sleep 5, then reply 'working check complete'. Watch Working -> Done.
3. Ask: Use request_user_input_async to ask me to choose red or blue. Wait for
   my answer before finishing. Leave the question open for about ten seconds:
   the row should stay Blocked / Needs input. Answer it, then wait for Done.
   Synchronous request_user_input questions and ordinary tool approvals also
   report Blocked, but this regression check specifically needs the async tool.
4. Exit Codex. Its row should disappear while the terminal stays open. Then Cmd-Q.

New tabs open ordinary shells. This helper records status metadata, without prompts,
terminal text, or screenshots. Its result checks statuses and exit, not tool identity.
""", flush=True)
    seen = {}
    removed = set()
    previous_ids = set()
    previous = None
    failure = None
    with tempfile.TemporaryDirectory(prefix="gustty-live-", dir="/tmp") as endpoint, \
            (run / "states.jsonl").open("w") as states:
        socket = str(Path(endpoint) / "control.sock")
        environment = dict(os.environ, GHOSTTY_CONFIG_PATH=str(config), GUSTTY_APP_SOCKET=socket,
                           GUSTTY_DISABLE_CONTROL="0", GUSTTY_DISABLE_SIDEBAR="0",
                           GUSTTY_DISABLE_CODEX_INTEGRATION="0", ZDOTDIR=str(run))
        # Don't accidentally inherit another Codex session's identity.
        environment.pop("CODEX_THREAD_ID", None)
        environment.pop("GUSTTY_AGENT_ID", None)
        process = subprocess.Popen([str(binary)], cwd=work, env=environment,
                                   stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        start = time.monotonic()
        try:
            while process.poll() is None:
                if time.monotonic() - start > 1800:
                    raise RuntimeError("Live check timed out after 30 minutes")
                result = subprocess.run([str(binary), "+gustty", "--socket", socket, "agents", "list"],
                                        capture_output=True, text=True, timeout=7)
                if result.returncode == 0:
                    agents = json.loads(result.stdout).get("agents", [])
                    snapshot = [{key: agent.get(key) for key in ("id", "source", "status", "statusDetail")}
                                for agent in agents if agent.get("source") == "codex"]
                    ids = {agent["id"] for agent in snapshot}
                    removed.update(previous_ids - ids)
                    previous_ids = ids
                    for agent in snapshot:
                        seen.setdefault(agent["id"], set()).add(agent["status"])
                    if snapshot != previous:
                        record = {"elapsedSeconds": round(time.monotonic() - start, 3), "agents": snapshot}
                        states.write(json.dumps(record) + "\n")
                        states.flush()
                        print("Status:", snapshot or "no live Codex row", flush=True)
                        previous = snapshot
                time.sleep(0.5)
        except (KeyboardInterrupt, OSError, ValueError, RuntimeError, subprocess.SubprocessError) as error:
            failure = str(error) or "Interrupted"
        finally:
            if process.poll() is None:
                process.terminate()
                try:
                    process.wait(timeout=10)
                except subprocess.TimeoutExpired:
                    process.kill()
                    process.wait()
    passed = failure is None and any({"working", "blocked", "done"} <= statuses and agent in removed
                                    for agent, statuses in seen.items())
    summary = {"result": "Passed" if passed else "Incomplete", "revision": revision, "appRevision": app_revision,
               "observedStatuses": {agent: sorted(statuses) for agent, statuses in seen.items()},
               "removedWhileAppRunning": sorted(removed), "error": failure, "appExitCode": process.returncode}
    (run / "summary.json").write_text(json.dumps(summary, indent=2) + "\n")
    print(summary["result"] + ": " + str(run / "summary.json"))
    return 0 if passed else 1


if __name__ == "__main__":
    try:
        sys.exit(main())
    except (RuntimeError, OSError, subprocess.SubprocessError) as error:
        print("Live check:", error, file=sys.stderr)
        sys.exit(1)
