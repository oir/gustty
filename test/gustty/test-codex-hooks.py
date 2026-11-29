#!/usr/bin/env python3
"""Trace lifecycle metadata from a real Codex question in the tested Gustty app."""

import argparse
import datetime
import importlib.util
import json
import os
from pathlib import Path
import shlex
import subprocess
import sys
import tempfile
import time
import uuid


REPO = Path(__file__).resolve().parents[2]
BUILD = REPO / "macos/build/gustty"
EVENTS = ("SessionStart", "SessionEnd", "UserPromptSubmit", "PreModelRequest",
          "PostModelRequest", "PreToolUse", "PermissionRequest", "PostToolUse", "Stop", "Interrupt")


def metadata(data):
    """Allowlist identifiers only; never write raw hook input or response content."""
    value = json.loads(data)
    if not isinstance(value, dict):
        raise ValueError("Expected a hook object")
    record = {"time": time.time()}
    for key in ("hook_event_name", "session_id", "turn_id", "agent_id", "tool_name",
                "tool_use_id", "status", "source"):
        field = value.get(key)
        if isinstance(field, str) and len(field) <= 256:
            record[key] = field
    if value.get("hook_event_name") == "UserPromptSubmit":
        prompt = value.get("prompt")
        record["questionReply"] = isinstance(prompt, str) and "<send_user_message_question_reply>" in prompt
    return record


def relay():
    """Observe metadata, then forward the original input to the existing adapter."""
    try:
        data = sys.stdin.buffer.read(1_048_577)
        if len(data) > 1_048_576:
            return 0
        record = metadata(data)
        trace = os.environ.get("GUSTTY_HOOK_TRACE")
        if trace:
            try:
                descriptor = os.open(trace, os.O_WRONLY | os.O_CREAT | os.O_APPEND, 0o600)
                try:
                    os.write(descriptor, (json.dumps(record) + "\n").encode())
                finally:
                    os.close(descriptor)
            except OSError:
                pass
        subprocess.run([os.environ["GUSTTY_CLI"], "+gustty", "agents", "codex-hook"],
                       input=data, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, timeout=1)
    except (KeyError, OSError, ValueError, subprocess.SubprocessError):
        pass
    finally:
        # The trace never approves a tool, adds context, or changes continuation.
        print("{}")
    return 0


def configuration(run, work):
    hook = shlex.join([sys.executable, str(Path(__file__).resolve()), "--hook"])
    arguments = ["--cd", str(work), "--sandbox", "read-only"]
    for event in EVENTS:
        # Later CLI overrides replace the adapter's same-key hook definitions.
        arguments += ["-c", "hooks." + event + "=[{hooks=[{type=\"command\",command="
                      + json.dumps(hook) + ",timeout=2}]}]"]
    launcher = run / "launch.sh"
    launcher.write_text("#!/bin/sh\n"
                        "printf 'Gustty hook diagnostic. Review the diagnostic hooks using /hooks.\\n'\n"
                        '"$GUSTTY_CLI" +gustty agents run-codex -- ' + shlex.join(arguments) + "\n"
                        "printf '\\nCodex exited. Check that its row disappears, then Cmd-Q Gustty.\\n'\n"
                        'exec "${SHELL:-/bin/zsh}" -l\n')
    config = run / "ghostty.conf"
    config.write_text("\n".join([
        "initial-command = /bin/sh " + shlex.quote(str(launcher)),
        "working-directory = " + str(work),
        "window-save-state = never", "confirm-close-surface = false", "shell-integration = none",
        "macos-titlebar-style = tabs", "window-width = 110", "window-height = 32", "",
    ]))
    return config


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--control-run", type=Path, help="Use a specific passing control-run directory")
    args = parser.parse_args()
    spec = importlib.util.spec_from_file_location("live", Path(__file__).with_name("test-codex-live.py"))
    live = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(live)
    app, revision, app_revision = live.verified_app(args.control_run)
    binary = app / "Contents/MacOS/gustty"
    processes = subprocess.check_output(["/bin/ps", "-axo", "comm="], text=True).splitlines()
    if str(binary) in (line.strip() for line in processes):
        raise RuntimeError("Close the previous isolated Gustty test app first")
    stamp = datetime.datetime.now().strftime("%Y%m%d-%H%M%S")
    run = BUILD / "codex-hooks" / ("run-" + stamp + "-" + uuid.uuid4().hex[:6])
    work = run / "work"
    work.mkdir(parents=True)
    (work / "AGENTS.md").write_text("This is a Gustty hook diagnostic. Do not change files.\n")
    (run / "revision.txt").write_text(revision + "\n")
    (run / "app-revision.txt").write_text(app_revision + "\n")
    (run / "app-path.txt").write_text(str(app) + "\n")
    config = configuration(run, work)
    trace = run / "hooks.jsonl"
    print("Diagnostic artifacts:", run, flush=True)
    print("""
1. Review the diagnostic hooks with /hooks. Submit a fresh prompt afterward.
2. Ask Codex: Use request_user_input_async to ask me to choose red or blue,
   then wait for my answer before finishing.
3. Leave the question open for about ten seconds, answer it, and wait for Done.
4. Exit Codex, wait for its sidebar row to disappear, then Cmd-Q Gustty.

New tabs open normal shells. This records hook names/IDs and agent statuses,
without question text, answers, tool arguments/results, or screenshots.
This is diagnosis of the missing Blocked state, not a passing I4 check.
""", flush=True)
    previous = None
    failure = None
    with tempfile.TemporaryDirectory(prefix="gustty-hooks-", dir="/tmp") as endpoint, \
            (run / "states.jsonl").open("w") as states:
        socket = str(Path(endpoint) / "control.sock")
        environment = dict(os.environ, GHOSTTY_CONFIG_PATH=str(config), GUSTTY_APP_SOCKET=socket,
                           GUSTTY_DISABLE_CONTROL="0", GUSTTY_DISABLE_SIDEBAR="0", GUSTTY_HOOK_TRACE=str(trace))
        environment.pop("CODEX_THREAD_ID", None)
        environment.pop("GUSTTY_AGENT_ID", None)
        process = subprocess.Popen([str(binary)], cwd=work, env=environment,
                                   stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        start = time.monotonic()
        try:
            while process.poll() is None:
                if time.monotonic() - start > 1800:
                    raise RuntimeError("Diagnostic timed out after 30 minutes")
                result = subprocess.run([str(binary), "+gustty", "--socket", socket, "agents", "list"],
                                        capture_output=True, text=True, timeout=7)
                if result.returncode == 0:
                    snapshot = [{key: agent.get(key) for key in ("id", "source", "status", "statusDetail")}
                                for agent in json.loads(result.stdout).get("agents", [])
                                if agent.get("source") == "codex"]
                    if snapshot != previous:
                        states.write(json.dumps({"time": time.time(), "agents": snapshot}) + "\n")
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
    count = len(trace.read_text().splitlines()) if trace.exists() else 0
    summary = {"result": "Recorded" if count and failure is None else "Incomplete",
               "revision": revision, "appRevision": app_revision, "hookEvents": count,
               "error": failure, "appExitCode": process.returncode}
    (run / "summary.json").write_text(json.dumps(summary, indent=2) + "\n")
    print(summary["result"] + ": " + str(run / "summary.json"))
    return 0 if count and failure is None else 1


if __name__ == "__main__":
    try:
        if sys.argv[1:] == ["--hook"]:
            sys.exit(relay())
        sys.exit(main())
    except (RuntimeError, OSError, subprocess.SubprocessError) as error:
        print("Hook diagnostic:", error, file=sys.stderr)
        sys.exit(1)
