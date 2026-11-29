#!/usr/bin/env python3
"""Observe real Claude hooks through the shipped launcher and production reducer.

Headless synthetic workspace only. A private registry fixture replaces the GUI;
this does not test sidebar rendering, notifications or app process monitoring.
JSON controls: {"send":"..."}, {"key":"enter"}, {"screen":true}, {"stop":true}.
"""

import argparse
from contextlib import ExitStack
import datetime
import errno
import fcntl
import hashlib
import heapq
import importlib.util
import json
import os
from pathlib import Path
import pty
import re
import select
import shutil
import signal
import struct
import subprocess
import sys
import tempfile
import termios
import threading
import time
import uuid


REPO = Path(__file__).resolve().parents[2]


def module(name, filename):
    spec = importlib.util.spec_from_file_location(name, Path(__file__).with_name(filename))
    value = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(value)
    return value


native = module("native_signals", "probe-native-signals.py")
provider = module("provider_fixture", "test-provider-cli.py")


def compile_reducer(run):
    sources = run / "sources"
    sources.mkdir()
    copied = []
    for filename in ("GusttyClaudeState.swift", "GusttyHookOrder.swift", "GusttyAgentResume.swift"):
        target = sources / filename
        shutil.copyfile(REPO / "macos/Sources/Features/Gustty" / filename, target)
        copied.append(target)
    target = sources / "main.swift"
    shutil.copyfile(Path(__file__).with_name("fixtures") / "claude-hook-state.swift", target)
    copied.append(target)
    protocol = (REPO / "macos/Sources/Features/Gustty/GusttyControlProtocol.swift").read_text()
    definitions = [re.search(r"(?:enum|protocol) " + name + r"\b.*?\n}\n", protocol, re.DOTALL)
                   for name in ("GusttyAgentStatus", "GusttyAgentState")]
    if not all(definitions):
        raise ValueError("Cannot extract the production status protocol")
    target = sources / "Status.swift"
    target.write_text("import Foundation\n\n" + "\n".join(match[0] for match in definitions))
    copied.append(target)
    for filename in ("probe-claude-hooks.py", "probe-native-signals.py", "test-provider-cli.py"):
        shutil.copyfile(Path(__file__).with_name(filename), sources / filename)
    manifest = {p.name: hashlib.sha256(p.read_bytes()).hexdigest() for p in sources.iterdir()}
    (run / "source.json").write_text(json.dumps(manifest, indent=2) + "\n")
    binary = run / "reducer"
    with (run / "compile.log").open("w") as log:
        subprocess.run(["xcrun", "swiftc", "-swift-version", "5", "-O", "-module-cache-path", str(run / "module-cache"),
                        *map(str, copied), "-o", str(binary)], stdout=log, stderr=log, check=True, timeout=120)
    return binary


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--binary", type=Path, required=True, help="Verified built Gustty executable")
    parser.add_argument("--app-revision", required=True, help="Source revision of that app")
    parser.add_argument("--expected-sha256", required=True, help="Binary hash from its passing build record")
    parser.add_argument("--timeout", type=int, default=600)
    parser.add_argument("--automatic", action="store_true", help="Exercise the automatic launcher used by shell wrappers")
    parser.add_argument("arguments", nargs=argparse.REMAINDER, help="Additional Claude arguments after --")
    args = parser.parse_args()
    if not 10 <= args.timeout <= 1800:
        parser.error("Use a timeout between 10 and 1800 seconds")
    binary = args.binary.resolve()
    digest = hashlib.sha256(binary.read_bytes()).hexdigest()
    if digest != args.expected_sha256:
        raise ValueError("Binary does not match the supplied build record")
    subprocess.run(["git", "diff", "--exit-code", args.app_revision, "--", "macos/Sources",
                    "macos/Ghostty.xcodeproj", "macos/Assets.xcassets", "macos/Base.lproj", "src/shell-integration"],
                   cwd=REPO, check=True, stdout=subprocess.DEVNULL)
    forwarded = args.arguments[1:] if args.arguments[:1] == ["--"] else args.arguments
    output = REPO / "macos/build/gustty/claude-hooks"
    output.mkdir(parents=True, exist_ok=True)
    run = Path(tempfile.mkdtemp(prefix="run-" + datetime.datetime.now().strftime("%Y%m%d-%H%M%S") + "-", dir=output))
    run.chmod(0o700)
    print(json.dumps({"artifacts": str(run), "compiling": True}), flush=True)
    reducer_binary = compile_reducer(run)
    environment = native.environment()
    environment.update(DISABLE_UPDATES="1", DISABLE_AUTOUPDATER="1", CLAUDE_CODE_AUTO_CONNECT_IDE="false")
    if args.automatic:
        # Fresh Gustty panes clear the inherited nested-Claude marker.
        environment["CLAUDECODE"] = ""
    claude = shutil.which("claude", path=environment.get("PATH"))
    if not claude:
        raise ValueError("Claude is not on PATH")
    version = subprocess.check_output([claude, "--version"], env=environment, text=True, timeout=10).strip()
    revision = subprocess.check_output(["git", "rev-parse", "HEAD"], cwd=REPO, text=True).strip()
    (run / "build.json").write_text(json.dumps({"revision": revision, "appRevision": args.app_revision,
        "binary": str(binary), "binarySHA256": digest, "version": version}, indent=2) + "\n")
    began = time.monotonic()
    phase = "startup"
    lock = threading.Lock()
    records = []
    pid = descriptor = None
    cleaned = False
    reason, failure = "stopped", None
    with tempfile.TemporaryDirectory(prefix="tch-", dir="/tmp") as endpoint, \
            tempfile.TemporaryDirectory(prefix="gustty-claude-hooks-") as workspace, \
            (run / "hooks.jsonl").open("w") as trace, \
            (run / "reducer-errors.log").open("w") as reducer_errors, ExitStack() as processes:
        work = Path(workspace).resolve()
        (run / "workspace.json").write_text(json.dumps({"path": str(work)}) + "\n")
        (work / "CLAUDE.md").write_text("Synthetic Gustty hook test. Do not read outside this directory, change files or spawn agents. Follow only the small test prompts.\n")
        settings = work / ".claude"
        settings.mkdir()
        (settings / "settings.json").write_text(json.dumps({"permissions": {"ask": ["Bash"]}}) + "\n")
        reducer = processes.enter_context(subprocess.Popen(
            [str(reducer_binary)], stdin=subprocess.PIPE, stdout=subprocess.PIPE,
            stderr=reducer_errors, text=True, bufsize=1))
        (run / "reducer-process.json").write_text(json.dumps({"pid": reducer.pid}) + "\n")

        def record(value):
            with lock:
                row = dict(value, elapsed=round(time.monotonic() - began, 3), phase=phase)
                records.append(row)
                trace.write(json.dumps(row) + "\n")
                trace.flush()
                print(json.dumps(row), flush=True)

        terminal, agent, tab, window = [str(uuid.uuid4()) for _ in range(4)]

        def respond(request):
            if request["command"] in ("agents.register-claude", "agents.claude-event"):
                value = dict(request, agentID=agent)
                reducer.stdin.write(json.dumps(value) + "\n")
                reducer.stdin.flush()
                if not select.select([reducer.stdout], [], [], 2)[0]:
                    raise TimeoutError("Production reducer did not reply")
                snapshot = json.loads(reducer.stdout.readline())
                record(dict(snapshot, source="production-reducer", command=request["command"]))
            response = {"version": 1, "ok": True}
            if request["command"] == "agents.register-claude":
                response["agent"] = {"id": agent, "terminalID": terminal, "tabID": tab, "windowID": window,
                    "name": "Claude Code", "source": "claude", "status": "unknown", "hasUnseenCompletion": False}
            return response

        socket_path = Path(endpoint) / "control.sock"
        server = provider.ControlServer(socket_path, respond)
        environment.update(GUSTTY_CLI=str(binary), GUSTTY_TERMINAL_ID=terminal, GUSTTY_SOCKET=str(socket_path))
        arguments = ["--model", "haiku", "--permission-mode", "manual", "--setting-sources", "project",
                     "--strict-mcp-config", "--tools", "Bash,AskUserQuestion"] + forwarded
        launcher = "auto-claude" if args.automatic else "run-claude"
        pending, sequence, commands = [], 0, bytearray()

        def interrupted(_signum, _frame):
            raise KeyboardInterrupt

        for sig in (signal.SIGTERM, signal.SIGHUP):
            signal.signal(sig, interrupted)
        try:
            pid, descriptor = pty.fork()
            if pid == 0:
                try:
                    os.chdir(work)
                    fcntl.ioctl(0, termios.TIOCSWINSZ, struct.pack("HHHH", 45, 160, 0, 0))
                    os.execve(str(binary), [str(binary), "+gustty", "agents", launcher, "--"] + arguments, environment)
                except BaseException:
                    os.write(2, b"Probe launcher exec failed.\r\n")
                    os._exit(127)
            (run / "process.json").write_text(json.dumps({"pid": pid, "agentID": agent, "arguments": arguments, "launcher": launcher}) + "\n")
            signals = native.Signals(lambda _value: None, lambda data: os.write(descriptor, data))
            print(json.dumps({"ready": True, "pid": pid, "version": version, "hooksEnabled": True,
                              "desktopAutomation": False, "registryFixture": True, "launcher": launcher}), flush=True)

            def command_now(command):
                nonlocal phase
                if "phase" in command:
                    phase = command["phase"]
                    record({"source": "phase"})
                if "send" in command or "key" in command:
                    native.guard_provider_input(signals)
                if "send" in command:
                    os.write(descriptor, command["send"].encode())
                if "key" in command:
                    os.write(descriptor, native.KEYS[command["key"]])
                if command.get("screen"):
                    print(json.dumps({"screen": signals.peek()}), flush=True)
                if command.get("clearScreen"):
                    signals.screen.clear()
                if command.get("stop"):
                    raise KeyboardInterrupt

            while time.monotonic() - began < args.timeout:
                if server.errors:
                    raise RuntimeError("Private registry failed: " + server.errors[0])
                while pending and pending[0][0] <= time.monotonic():
                    _, _, command = heapq.heappop(pending)
                    command_now(command)
                ready, _, _ = select.select([descriptor, sys.stdin], [], [], 0.25)
                if descriptor in ready:
                    try:
                        chunk = os.read(descriptor, 65536)
                    except OSError as error:
                        if error.errno != errno.EIO:
                            raise
                        chunk = b""
                    if not chunk:
                        reason = "exited"
                        record({"source": "provider-exit", "pid": pid})
                        break
                    signals.feed(chunk)
                if sys.stdin in ready:
                    chunk = os.read(sys.stdin.fileno(), 8192)
                    if not chunk:
                        reason = "controller_closed"
                        break
                    commands.extend(chunk)
                    while b"\n" in commands:
                        line, _, commands = commands.partition(b"\n")
                        command = json.loads(line)
                        delay = command.pop("after", 0)
                        if delay:
                            sequence += 1
                            heapq.heappush(pending, (time.monotonic() + delay, sequence, command))
                        else:
                            command_now(command)
            else:
                reason = "timeout"
        except KeyboardInterrupt:
            reason = "stopped"
        except (OSError, ValueError, KeyError, RuntimeError, subprocess.SubprocessError) as error:
            reason, failure = "probe_error", str(error)
        finally:
            if descriptor is not None:
                os.close(descriptor)
            if pid:
                try:
                    cleaned = native.stop(pid)
                except OSError as error:
                    failure = "Owned provider cleanup failed: " + type(error).__name__
            try:
                server.close()
            except AssertionError as error:
                failure = str(error)
            reducer.stdin.close()
            try:
                reducer.wait(timeout=5)
            except subprocess.TimeoutExpired:
                reducer.kill()
                reducer.wait()
                failure = "Production reducer did not exit"
    complete = reason in ("exited", "stopped") and cleaned and failure is None
    summary = {"result": "Recorded" if complete else "Incomplete", "version": version,
        "hooksEnabled": True, "desktopAutomation": False, "registryFixture": True, "launcher": launcher,
        "endReason": reason, "processesCleaned": cleaned, "error": failure,
        "acceptedEvents": sum(r.get("accepted", False) and r.get("event") is not None for r in records),
        "observedStatuses": sorted({r["status"] for r in records if "status" in r})}
    (run / "summary.json").write_text(json.dumps(summary, indent=2) + "\n")
    print(json.dumps(summary), flush=True)
    return 0 if complete else 1


if __name__ == "__main__":
    sys.exit(main())
