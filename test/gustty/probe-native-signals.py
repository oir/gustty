#!/usr/bin/env python3
"""Record a real provider's native status without a GUI or Gustty hooks.

Control with JSON lines on stdin: {"phase":"question"}, {"send":"..."},
{"key":"escape"}, {"screen":true}, {"snapshot":true}, {"stop":true}.
The recorder log contains only status metadata. Screen diagnostics are on demand and
in memory; use a fresh synthetic workspace, never an existing conversation.
"""

import argparse
import datetime
import errno
import fcntl
import hashlib
import heapq
import json
import os
from pathlib import Path
import pty
import re
import select
import shlex
import shutil
import signal
import struct
import subprocess
import sys
import tempfile
import termios
import time


KEYS = {"enter": b"\r", "escape": b"\x1b", "ctrl-c": b"\x03", "ctrl-z": b"\x1a",
        "up": b"\x1b[A", "down": b"\x1b[B", "shift-tab": b"\x1b[Z"}
STATES = {"idle", "working", "done", "blocked", "error", "clear"}
KINDS = {"permission", "question", "auth"}
ANSI = re.compile(r"\x1b(?:\[[0-?]*[ -/]*[@-~]|\][^\x07\x1b]*(?:\x07|\x1b\\)|[@-_])")


class UpdatePromptBlocked(ValueError):
    """Never accept an installer prompt with synthetic terminal input."""


def guard_provider_input(observer):
    screen = re.sub(r"\s+", "", observer.peek()).lower()
    if "updatenow(runs" in screen:
        raise UpdatePromptBlocked("Refusing input to a provider update prompt")


class Signals:
    """Bounded streaming OSC/CSI observer; never interprets screen text as status."""

    def __init__(self, report, reply, answer_queries=True):
        self.report = report
        self.reply = reply
        self.pending = bytearray()
        self.screen = bytearray()
        self.state = "text"
        self.answer_queries = answer_queries
        self.utf8_remaining = 0

    def feed(self, chunk):
        self.screen.extend(chunk)
        del self.screen[:-65536]
        for byte in chunk:
            if self.state == "text":
                # C1 bytes can also be continuation bytes in Unicode banners.
                if self.utf8_remaining:
                    self.utf8_remaining -= 1
                    if 128 <= byte <= 191:
                        continue
                    self.utf8_remaining = 0
                if 194 <= byte <= 244:
                    self.utf8_remaining = 1 if byte < 224 else 2 if byte < 240 else 3
                    continue
                if byte == 27:
                    self.state = "escape"
                elif byte == 157:
                    self.pending.clear()
                    self.state = "osc"
            elif self.state == "escape":
                self.pending.clear()
                self.state = "osc" if byte == 93 else "csi" if byte == 91 else "text"
            elif self.state == "csi":
                self.pending.append(byte)
                if 64 <= byte <= 126:
                    self.csi(bytes(self.pending))
                    self.state = "text"
                elif len(self.pending) > 64:
                    self.state = "text"
            elif self.state == "osc":
                if byte in (7, 156):
                    self.osc(bytes(self.pending))
                    self.state = "text"
                elif byte == 27:
                    self.state = "osc-escape"
                elif len(self.pending) < 4096:
                    self.pending.append(byte)
                else:
                    self.state = "discard"
            elif self.state == "osc-escape":
                if byte == 92:
                    self.osc(bytes(self.pending))
                    self.state = "text"
                else:
                    self.state = "discard"
            elif self.state == "discard":
                if byte in (7, 156):
                    self.state = "text"
                elif byte == 27:
                    self.state = "discard-escape"
            elif self.state == "discard-escape":
                self.state = "text" if byte == 92 else "discard"

    def csi(self, data):
        if data == b"6n":
            self.reply(b"\x1b[1;1R")
        elif data in (b"c", b"0c"):
            self.reply(b"\x1b[?1;2c")
        elif data == b"?u":
            self.reply(b"\x1b[?0u")
        elif data == b"?2026$p":
            self.reply(b"\x1b[?2026;2$y")

    def osc(self, data):
        if data == b"7501;?":
            if self.answer_queries:
                self.reply(b"\x1b]7501;?:states=idle,working,done,blocked,error:kinds=permission,question,auth\x1b\\")
            self.report({"source": "osc7501-query", "answered": self.answer_queries})
            return
        if data in (b"10;?", b"11;?"):
            color = b"dddd/dddd/dddd" if data.startswith(b"10;") else b"1111/1111/1111"
            self.reply(b"\x1b]" + data[:2] + b";rgb:" + color + b"\x1b\\")
            return
        if not data.startswith(b"7501;"):
            return
        try:
            fields = dict(part.split("=", 1) for part in data[5:].decode("ascii").split(":"))
        except (ValueError, UnicodeDecodeError):
            return
        if fields.get("state") not in STATES:
            return
        record = {"source": "osc7501", "state": fields["state"]}
        if fields.get("kind") in KINDS:
            record["kind"] = fields["kind"]
        if re.fullmatch(r"[a-zA-Z0-9_.-]{1,32}", fields.get("app", "")):
            record["app"] = fields["app"]
        record["root"] = not fields.get("id")
        self.report(record)

    def peek(self):
        return ANSI.sub("", self.screen.decode("utf-8", errors="replace"))[-5000:]


def environment():
    result = dict(os.environ, TERM="xterm-256color", COLORTERM="truecolor", TERM_PROGRAM="ghostty")
    for key in list(result):
        if key.startswith(("GUSTTY_", "CODEX_", "CLAUDECODE", "CLAUDE_CODE_")):
            result.pop(key, None)
    for key in ("TMUX", "TMUX_PANE", "STY"):
        result.pop(key, None)
    return result


def stop(pid):
    """Only signal the process group created by our own forkpty child."""
    try:
        if os.waitpid(pid, os.WNOHANG)[0]:
            return True
    except ChildProcessError:
        return True
    for sig, seconds in ((signal.SIGTERM, 2), (signal.SIGKILL, 2)):
        rejected = None
        try:
            os.killpg(pid, sig)
        except ProcessLookupError:
            pass
        except PermissionError as error:
            # Darwin can reject an exiting PTY group before its child becomes
            # waitable. Give that direct child the same bounded reap window.
            # Never broaden the process target or hide a still-live rejection.
            rejected = error
        deadline = time.monotonic() + seconds
        while time.monotonic() < deadline:
            try:
                found, _ = os.waitpid(pid, os.WNOHANG)
            except ChildProcessError:
                return True
            if found:
                return True
            time.sleep(0.05)
        if rejected is not None:
            raise rejected
    return False


def stop_job(group, session):
    """A foreground job may have its own group, but must share our PTY session."""
    for sig in (signal.SIGCONT, signal.SIGTERM, signal.SIGKILL):
        try:
            if os.getsid(group) != session:
                return False
            os.killpg(group, sig)
        except ProcessLookupError:
            return True
        if sig != signal.SIGCONT:
            deadline = time.monotonic() + 2
            while time.monotonic() < deadline:
                try:
                    os.killpg(group, 0)
                except ProcessLookupError:
                    return True
                time.sleep(0.05)
    return False


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--provider", required=True, choices=("codex", "claude"))
    parser.add_argument("--timeout", type=int, default=1800)
    parser.add_argument("--no-status-query-reply", action="store_true", help="Simulate a host without OSC 7501 support")
    parser.add_argument("--job-control", action="store_true", help="Launch through an isolated interactive zsh for Ctrl-Z/fg checks")
    args = parser.parse_args()
    if not 10 <= args.timeout <= 3600:
        parser.error("Use a timeout between 10 and 3600 seconds")
    binary = shutil.which(args.provider)
    if not binary:
        parser.error("Provider is not on PATH")
    version = subprocess.check_output([binary, "--version"], stderr=subprocess.DEVNULL, text=True).strip()
    repo = Path(__file__).resolve().parents[2]
    stamp = datetime.datetime.now().strftime("%Y%m%d-%H%M%S")
    output = repo / "macos/build/gustty/native-signals"
    output.mkdir(parents=True, exist_ok=True)
    run = Path(tempfile.mkdtemp(prefix="run-" + stamp + "-", dir=str(output)))
    run.chmod(0o700)
    source = Path(__file__).read_bytes()
    (run / "probe-source.py").write_bytes(source)
    (run / "probe-source.sha256").write_text(hashlib.sha256(source).hexdigest() + "\n")
    env = environment()
    credentials = None
    if args.provider == "codex":
        home = run / "codex-home"
        home.mkdir(mode=0o700)
        # Timed Enter presses must never accept the CLI's startup updater.
        (home / "config.toml").write_text("check_for_update_on_startup = false\n")
        normal = Path(os.environ.get("CODEX_HOME", str(Path.home() / ".codex")))
        if (normal / "auth.json").is_file():
            credentials = home / "auth.json"
            credentials.symlink_to(normal / "auth.json")
        env["CODEX_HOME"] = str(home)
        arguments = ["--no-daemon", "-c", "check_for_update_on_startup=false",
                     "--sandbox", "read-only", "--ask-for-approval", "on-request",
                     "--disable", "hooks", "--model", "gpt-6.1-sol", "-c", 'model_reasoning_effort="low"']
    else:
        arguments = ["--setting-sources", "", "--settings", json.dumps({"disableAllHooks": True,
                      "permissions": {"ask": ["Bash"]}}), "--permission-mode", "manual"]
    started = time.monotonic()
    phase = "startup"
    record_count = 0
    osc_states = set()
    last_snapshot = None
    with tempfile.TemporaryDirectory(prefix="gustty-native-work-") as directory, (run / "signals.jsonl").open("w") as log:
        work = Path(directory).resolve()
        (work / "AGENTS.md").write_text("This is a synthetic terminal-status test. Do not read outside this directory, change files, or start persistent services. Follow only the small test prompts.\n")

        def record(value):
            nonlocal record_count
            value = dict(value, elapsed=round(time.monotonic() - started, 3), phase=phase)
            record_count += 1
            if value.get("source") == "osc7501":
                osc_states.add(value["state"])
            log.write(json.dumps(value) + "\n")
            log.flush()
            print(json.dumps(value), flush=True)

        pid, descriptor = pty.fork()
        if pid == 0:
            os.chdir(work)
            fcntl.ioctl(0, termios.TIOCSWINSZ, struct.pack("HHHH", 40, 140, 0, 0))
            if args.job_control:
                env.update(ZDOTDIR=str(work), HISTFILE="/dev/null")
                os.execve("/bin/zsh", ["/bin/zsh", "-d", "-f", "-i"], env)
            os.execve(binary, [binary] + arguments, env)

        provider_pid = None if args.job_control else pid
        job_groups = set()

        def process_record():
            (run / "process.json").write_text(json.dumps({"probePID": os.getpid(), "ptyPID": pid,
                "providerPID": provider_pid, "jobGroups": sorted(job_groups),
                "provider": args.provider, "work": str(work)}) + "\n")

        process_record()

        def write(data):
            try:
                os.write(descriptor, data)
            except OSError:
                pass

        signals = Signals(record, write, answer_queries=not args.no_status_query_reply)
        if args.job_control:
            write(("PS1='native-status> '; " + shlex.join([binary] + arguments) + "\n").encode())

        def snapshot():
            nonlocal last_snapshot
            if provider_pid is None:
                return
            before = time.monotonic()
            result = subprocess.run([binary, "agents", "--json"], capture_output=True, text=True, env=env, timeout=5)
            if result.returncode:
                record({"source": "claude-json", "error": "query_failed", "exit": result.returncode})
                return
            rows = json.loads(result.stdout)
            selected = [r for r in rows if r.get("pid") == provider_pid and Path(r.get("cwd", "")).resolve() == work]
            current = [{k: r[k] for k in ("kind", "status", "waitingFor", "state") if k in r} for r in selected]
            if current != last_snapshot:
                record({"source": "claude-json", "matches": current,
                        "querySeconds": round(time.monotonic() - before, 3)})
                last_snapshot = current

        print(json.dumps({"ready": True, "provider": args.provider, "version": version, "pid": pid,
                          "artifacts": str(run), "hooksDisabled": True, "desktopAutomation": False,
                          "jobControl": args.job_control,
                          "answersStatusQueries": not args.no_status_query_reply}), flush=True)
        commands = bytearray()
        scheduled = []
        sequence = 0
        next_snapshot = started
        reason = "exited"
        error = None

        def interrupted(_signum, _frame):
            raise KeyboardInterrupt

        signal.signal(signal.SIGTERM, interrupted)
        signal.signal(signal.SIGHUP, interrupted)

        def command_now(command):
            nonlocal phase
            if "phase" in command:
                phase = command["phase"]
                record({"source": "phase"})
            if "send" in command or "key" in command:
                guard_provider_input(signals)
            if "send" in command:
                write(command["send"].encode())
            if "key" in command:
                write(KEYS[command["key"]])
            if command.get("screen"):
                print(json.dumps({"screen": signals.peek()}), flush=True)
            if command.get("snapshot") and args.provider == "claude":
                snapshot()
            if command.get("stop"):
                raise KeyboardInterrupt

        try:
            while time.monotonic() - started < args.timeout:
                if args.job_control:
                    group = os.tcgetpgrp(descriptor)
                    if group != pid and group > 0 and group not in job_groups and os.getsid(group) == pid:
                        job_groups.add(group)
                        provider_pid = group
                        process_record()
                        record({"source": "foreground-job", "providerPID": provider_pid})
                while scheduled and scheduled[0][0] <= time.monotonic():
                    _, _, command = heapq.heappop(scheduled)
                    command_now(command)
                readable, _, _ = select.select([descriptor, sys.stdin], [], [], 0.2)
                if descriptor in readable:
                    try:
                        chunk = os.read(descriptor, 65536)
                    except OSError as read_error:
                        if read_error.errno == errno.EIO:
                            break
                        raise
                    if not chunk:
                        break
                    signals.feed(chunk)
                if sys.stdin in readable:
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
                if args.provider == "claude" and time.monotonic() >= next_snapshot:
                    snapshot()
                    next_snapshot = time.monotonic() + 1
            else:
                reason = "timeout"
        except KeyboardInterrupt:
            reason = "stopped"
        except (OSError, ValueError, subprocess.SubprocessError) as failure:
            reason, error = "probe_error", type(failure).__name__
        finally:
            os.close(descriptor)
            try:
                jobs_cleaned = all([stop_job(group, pid) for group in job_groups])
                cleaned = stop(pid)
                cleaned = cleaned and jobs_cleaned
            except OSError as failure:
                cleaned, error = False, type(failure).__name__
            if credentials:
                credentials.unlink(missing_ok=True)
            complete = reason in ("exited", "stopped") and cleaned
            summary = {"provider": args.provider, "version": version, "result": "Recorded" if complete else "Incomplete", "endReason": reason,
                       "hooksDisabled": True, "desktopAutomation": False, "records": record_count,
                       "processCleaned": cleaned, "error": error,
                       "answersStatusQueries": not args.no_status_query_reply,
                       "jobControl": args.job_control,
                       "oscStates": sorted(osc_states)}
            (run / "summary.json").write_text(json.dumps(summary, indent=2) + "\n")
            print(json.dumps(summary), flush=True)
    return 0 if complete else 1


if __name__ == "__main__":
    sys.exit(main())
