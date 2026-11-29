#!/usr/bin/env python3
"""Observe exact Codex identities using Gustty's production macOS FD lookup.

Fresh private homes/workspaces only; hooks disabled; no desktop automation.
JSON controls: {"start":"one","arguments":[]}, {"target":"one","send":"/status"},
{"target":"one","key":"enter"}, {"snapshot":true}, {"stop":true}.
Recordings are observations, not automatic restoration-parity passes.
"""

import argparse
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
import time
import uuid


REPO = Path(__file__).resolve().parents[2]
spec = importlib.util.spec_from_file_location("native_signals", Path(__file__).with_name("probe-native-signals.py"))
native = importlib.util.module_from_spec(spec)
spec.loader.exec_module(native)
NAME = re.compile(r"[a-zA-Z0-9_-]{1,32}")


def name(value):
    if not isinstance(value, str) or not NAME.fullmatch(value):
        raise ValueError("Expected a short alphanumeric probe label")
    return value


def compile_lookup(run):
    sources = [REPO / "macos/Sources/Features/Gustty/GusttyCodexSessionMetadata.swift",
               REPO / "macos/Sources/Features/Gustty/GusttyAgentResume.swift",
               Path(__file__).with_name("fixtures") / "codex-session-metadata.swift"]
    source_dir = run / "sources"
    source_dir.mkdir()
    copied = []
    for source in sources:
        path = source_dir / ("main.swift" if source.suffix == ".swift" and source.name == "codex-session-metadata.swift" else source.name)
        shutil.copyfile(source, path)
        copied.append(path)
    protocol = (REPO / "macos/Sources/Features/Gustty/GusttyControlProtocol.swift").read_text()
    status = re.search(r"enum GusttyAgentStatus:.*?\n}\n", protocol, re.DOTALL)
    if not status:
        raise ValueError("Cannot extract the production status value type")
    status_source = source_dir / "Status.swift"
    status_source.write_text("import Foundation\n\n" + status[0])
    copied.append(status_source)
    for source in [Path(__file__), Path(__file__).with_name("probe-native-signals.py")]:
        shutil.copyfile(source, source_dir / source.name)
    manifest = {p.name: hashlib.sha256(p.read_bytes()).hexdigest() for p in source_dir.iterdir()}
    (run / "source.json").write_text(json.dumps(manifest, indent=2) + "\n")
    binary = run / "lookup"
    with (run / "compile.log").open("w") as log:
        subprocess.run(["xcrun", "swiftc", "-swift-version", "5", "-O", "-module-cache-path", str(run / "module-cache"),
                        *map(str, copied), "-o", str(binary)], stdout=log, stderr=log, check=True, timeout=120)
    return binary


def main(provider=None):
    parser = argparse.ArgumentParser(description=provider.description if provider else __doc__)
    parser.add_argument("--timeout", type=int, default=1200)
    args = parser.parse_args()
    if not 10 <= args.timeout <= 3600:
        parser.error("Use a timeout between 10 and 3600 seconds")
    provider_name = provider.name if provider else "codex"
    codex = shutil.which(provider_name)
    if not codex:
        parser.error(provider_name + " is not on PATH")
    version = subprocess.check_output([codex, "--version"], text=True, stderr=subprocess.DEVNULL).strip()
    output = REPO / "macos/build/gustty" / (provider.output_name if provider else "codex-native-restoration")
    output.mkdir(parents=True, exist_ok=True)
    run = Path(tempfile.mkdtemp(prefix="run-" + datetime.datetime.now().strftime("%Y%m%d-%H%M%S") + "-", dir=str(output)))
    run.chmod(0o700)
    print(json.dumps({"artifacts": str(run), "compiling": True}), flush=True)
    lookup = compile_lookup(run)
    if provider:
        provider.capture_source(run)
    normal_home = Path(os.environ.get("CODEX_HOME", str(Path.home() / ".codex")))
    homes, sessions, credentials = {}, {}, []
    started = time.monotonic()
    phase = "startup"
    count = 0
    commands = bytearray()
    scheduled = []
    sequence = 0
    reason, failure = "stopped", None
    log = (run / "metadata.jsonl").open("w")
    workspace = tempfile.TemporaryDirectory(prefix="gustty-" + provider_name + "-identity-")
    work = Path(workspace.name).resolve()
    (run / "workspace.json").write_text(json.dumps({"path": str(work)}) + "\n")
    (work / "AGENTS.md").write_text("Synthetic session-identity test. Do not use tools, read other files, or make changes. Reply only as requested.\n")
    if provider:
        (work / "CLAUDE.md").write_text("Synthetic identity test. Do not read outside this directory, change files, or spawn agents. Follow only the small test prompts.\n")
    next_snapshot = started

    def record(value):
        nonlocal count
        value = dict(value, elapsed=round(time.monotonic() - started, 3), phase=phase)
        count += 1
        log.write(json.dumps(value) + "\n")
        log.flush()
        print(json.dumps(value), flush=True)

    def home_for(label):
        label = name(label)
        if label not in homes:
            if provider:
                homes[label] = provider.home_for(label, run)
                return homes[label]
            home = run / ("home-" + label)
            home.mkdir(mode=0o700)
            (home / "config.toml").write_text("check_for_update_on_startup = false\n")
            if (normal_home / "auth.json").is_file():
                link = home / "auth.json"
                link.symlink_to(normal_home / "auth.json")
                credentials.append(link)
            homes[label] = home
        return homes[label]

    def write(session, data):
        os.write(session["fd"], data)

    def observations(force=False, target=None, other_home=None):
        selected = [(label, s) for label, s in sessions.items() if target is None or label == target]
        if not selected:
            return
        if provider:
            rows = provider.observe(codex, selected, home_for(other_home) if other_home else None, work)
        else:
            arguments = []
            for _, session in selected:
                arguments += [str(session["pid"]), str(home_for(other_home) if other_home else session["home"])]
            result = subprocess.run([str(lookup)] + arguments, capture_output=True, text=True, check=True, timeout=5)
            rows = [json.loads(line) for line in result.stdout.splitlines()]
        if len(rows) != len(selected):
            raise ValueError("Incomplete metadata lookup")
        for (label, session), row in zip(selected, rows):
            if force or other_home or row != session.get("previous"):
                record(dict(row, source=provider.metadata_source if provider else "production-metadata", target=label,
                            lookupHome=other_home or session["homeLabel"]))
                if not other_home:
                    session["previous"] = row

    def save_processes():
        (run / "processes.json").write_text(json.dumps({label: {k: s[k] for k in ("pid", "homeLabel", "exited")}
                                                      for label, s in sessions.items()}, indent=2) + "\n")

    def interrupted(_signum, _frame):
        raise KeyboardInterrupt

    def command_now(command):
        nonlocal phase
        if "phase" in command:
            phase = name(command["phase"])
            record({"source": "phase"})
        if "terminate" in command:
            label = name(command["terminate"])
            session = sessions[label]
            if not session["exited"]:
                os.close(session["fd"])
                session["closed"] = True
                if not native.stop(session["pid"]):
                    raise ValueError("Could not stop owned probe process")
                session["exited"] = True
                save_processes()
                record({"source": "exit", "target": label, "pid": session["pid"], "method": "pty-close"})
        if "start" in command:
            label = name(command["start"])
            if label in sessions:
                raise ValueError("Use a new label for every process")
            home_label = name(command.get("home", "primary"))
            home = home_for(home_label)
            forwarded = command.get("arguments", [])
            if not isinstance(forwarded, list) or not all(isinstance(a, str) for a in forwarded):
                raise ValueError("Expected an argv array")
            if provider:
                env = provider.environment(home, explicit=home_label == "explicit")
                arguments = provider.arguments(forwarded)
            else:
                arguments = ["--no-daemon", "--disable", "hooks", "--sandbox", "read-only", "--ask-for-approval", "on-request",
                             "--model", "gpt-6.1-sol", "-c", 'model_reasoning_effort="low"'] + forwarded
                env = dict(native.environment(), CODEX_HOME=str(home))
                arguments += ["-c", "check_for_update_on_startup=false"]
            if not os.access(codex, os.X_OK):
                raise ValueError(provider_name + " executable disappeared; stopping before another launch")
            pid, descriptor = pty.fork()
            if pid == 0:
                try:
                    os.chdir(work)
                    fcntl.ioctl(0, termios.TIOCSWINSZ, struct.pack("HHHH", 45, 160, 0, 0))
                    os.execve(codex, [codex] + arguments, env)
                except BaseException:
                    # A failed exec must not run the parent's copied cleanup.
                    os.write(2, b"Probe provider launch failed.\r\n")
                    os._exit(127)
            session = {"label": label, "pid": pid, "fd": descriptor, "home": home,
                       "homeLabel": home_label, "exited": False, "closed": False}
            session["signals"] = native.Signals(
                lambda value: record(dict(value, target=label)), lambda data: write(session, data))
            sessions[label] = session
            save_processes()
            record({"source": "start", "target": label, "pid": pid, "home": home_label,
                    "arguments": forwarded})
        target = command.get("target")
        if any(key in command for key in ("send", "key", "screen", "readSessionID", "clearScreen")):
            session = sessions[target]
            if session["exited"] and any(key in command for key in ("send", "key")):
                raise ValueError("That probe process has exited")
            if "send" in command or "key" in command:
                native.guard_provider_input(session["signals"])
            if command.get("clearScreen"):
                session["signals"].screen.clear()
            if "send" in command:
                write(session, command["send"].encode())
            if "key" in command:
                write(session, native.KEYS[command["key"]])
            if command.get("screen"):
                print(json.dumps({"target": target, "screen": session["signals"].peek()}), flush=True)
            if command.get("readSessionID"):
                pattern = provider.session_pattern if provider else r"Session:\s*([0-9a-fA-F-]{36})"
                ids = re.findall(pattern, session["signals"].peek())
                record({"source": "provider-status-view", "target": target,
                        "sessionID": str(uuid.UUID(ids[-1])) if ids else None})
        if command.get("snapshot") or "lookupHome" in command:
            observations(force=True, target=target, other_home=command.get("lookupHome"))
        if command.get("inventory"):
            inventories = {}
            for label, home in homes.items():
                ids = []
                for path in (home / "sessions").rglob("rollout-*.jsonl"):
                    try:
                        ids.append(str(uuid.UUID(path.stem[-36:])))
                    except ValueError:
                        pass
                inventories[label] = sorted(set(ids))
            record({"source": "inventory", "homes": inventories})
        if "expect" in command:
            observations(force=True)
            for label, expected in command["expect"].items():
                actual = sessions[label]["previous"]
                passed = all(actual.get(key) == value for key, value in expected.items())
                record({"source": "assertion", "target": label, "passed": passed, "expected": expected})
                if not passed:
                    raise ValueError("Identity assertion failed for " + label)
        if command.get("stop"):
            raise KeyboardInterrupt

    for sig in (signal.SIGTERM, signal.SIGHUP):
        signal.signal(sig, interrupted)
    print(json.dumps({"ready": True, "version": version, "hooksDisabled": True, "desktopAutomation": False}), flush=True)
    try:
        while time.monotonic() - started < args.timeout:
            while scheduled and scheduled[0][0] <= time.monotonic():
                _, _, command = heapq.heappop(scheduled)
                command_now(command)
            descriptors = [s["fd"] for s in sessions.values() if not s["exited"] and not s["closed"]]
            ready, _, _ = select.select(descriptors + [sys.stdin], [], [], 0.25)
            for session in list(sessions.values()):
                if session["exited"] or session["closed"] or session["fd"] not in ready:
                    continue
                try:
                    chunk = os.read(session["fd"], 65536)
                except OSError as error:
                    if error.errno != errno.EIO:
                        raise
                    chunk = b""
                if chunk:
                    session["signals"].feed(chunk)
                else:
                    session["exited"] = True
                    native.stop(session["pid"])
                    os.close(session["fd"])
                    session["closed"] = True
                    save_processes()
                    record({"source": "exit", "target": session["label"], "pid": session["pid"]})
            if sys.stdin in ready:
                chunk = os.read(sys.stdin.fileno(), 8192)
                if not chunk:
                    reason = "controller_closed"
                    break
                commands.extend(chunk)
                while b"\n" in commands:
                    line, _, rest = commands.partition(b"\n")
                    commands = bytearray(rest)
                    command = json.loads(line)
                    delay = command.pop("after", 0)
                    if delay:
                        sequence += 1
                        heapq.heappush(scheduled, (time.monotonic() + delay, sequence, command))
                    else:
                        command_now(command)
            if time.monotonic() >= next_snapshot:
                observations()
                next_snapshot = time.monotonic() + 1
        else:
            reason = "timeout"
    except KeyboardInterrupt:
        reason = "stopped"
    except (OSError, ValueError, KeyError, subprocess.SubprocessError) as error:
        reason, failure = "probe_error", str(error)
    finally:
        cleaned = []
        for session in sessions.values():
            if not session["closed"]:
                os.close(session["fd"])
                session["closed"] = True
            try:
                cleaned.append(native.stop(session["pid"]))
            except OSError as cleanup_error:
                cleaned.append(False)
                record({"source": "cleanup-error", "target": session["label"],
                        "error": type(cleanup_error).__name__, "errno": cleanup_error.errno})
        for link in credentials:
            link.unlink(missing_ok=True)
        try:
            observations(force=True)
        except (OSError, ValueError, subprocess.SubprocessError) as error:
            failure = str(error)
        workspace.cleanup()
        log.close()
        complete = reason == "stopped" and all(cleaned) and failure is None
        summary = {"result": "Recorded" if complete else "Incomplete", "version": version,
                   "hooksDisabled": True, "desktopAutomation": False, "endReason": reason,
                   "processesCleaned": all(cleaned), "error": failure, "records": count}
        (run / "summary.json").write_text(json.dumps(summary, indent=2) + "\n")
        print(json.dumps(summary), flush=True)
    return 0 if complete else 1


if __name__ == "__main__":
    sys.exit(main())
