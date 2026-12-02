#!/usr/bin/env python3
"""Run bounded desktop scenarios, with cancellation independent of Xcode or its app."""

import argparse
import fcntl
import importlib.util
import json
import os
from pathlib import Path
import platform
import shutil
import signal
import subprocess
import sys
import tempfile
import time
import uuid

import evidence


REPO = Path(__file__).resolve().parents[2]
BUILD = REPO / "macos/build/gustty"
CONTROL = BUILD / "control"
REGISTRY = BUILD / "ui-runner"
ACTIVE = REGISTRY / "active.json"
spec = importlib.util.spec_from_file_location("summarize_checks", Path(__file__).with_name("summarize-checks.py"))
summary = importlib.util.module_from_spec(spec)
spec.loader.exec_module(summary)


def write_json(path, value):
    temporary = path.with_name(path.name + ".tmp")
    temporary.write_text(json.dumps(value, indent=2) + "\n")
    temporary.replace(path)


def processes():
    # Keep the entire command after the two integer fields: executable paths can
    # contain spaces, and comm plus args is not a safely splittable record.
    output = subprocess.check_output(["ps", "-axww", "-o", "pid=,pgid=,command="], text=True)
    names = subprocess.check_output(["ps", "-axww", "-o", "pid=,comm="], text=True)
    executables = {}
    for line in names.splitlines():
        fields = line.strip().split(None, 1)
        if len(fields) == 2:
            executables[int(fields[0])] = fields[1]
    result = []
    for line in output.splitlines():
        fields = line.strip().split(None, 2)
        if len(fields) == 3:
            pid = int(fields[0])
            if pid in executables:
                result.append((pid, int(fields[1]), executables[pid], fields[2]))
    return result


def validated_state(state):
    run = Path(state["run"])
    products = Path(state["products"])
    if (state.get("uid") != os.getuid() or run.resolve() != run or run.parent != CONTROL.resolve()
            or not run.name.startswith("run-") or products != run / "ui/products" or products.resolve() != products
            or not state.get("bundle_id", "").startswith("local.gustty.i1tests.")):
        raise ValueError("Refusing to stop processes outside a registered isolated UI run")
    return run, products


def owned_processes(state, table):
    run, products = validated_state(state)
    executables = [
        products / "Debug/Gustty.app/Contents/MacOS/gustty",
        # Keep cancellation safe for registered runs built before the rename.
        products / "Debug/Gustty.app/Contents/MacOS/ghostty",
        products / "Debug/GhosttyUITests-Runner.app/Contents/MacOS/GhosttyUITests-Runner",
    ]
    targets, groups = set(), set()
    group = state.get("child_group")
    for pid, pgid, executable, command in table:
        if any(executable == str(path) or (Path(executable).name == path.name
               and (command == str(path) or command.startswith(str(path) + " "))) for path in executables):
            targets.add(pid)
        # Nushell/Xcode may put a child in its own job group. Identify the
        # actual executable separately from its arguments, then require this
        # run's private path. Never signal an unrelated foreground shell group.
        if str(run) in command and Path(executable).name in ("xcodebuild", "xcresulttool"):
            targets.add(pid)
            if pgid == pid:
                groups.add(pgid)
        # A stale PID/group number is insufficient authority to send a signal.
        # The group's command must also name this exact run and a known tool.
        if group and pgid == group and str(run) in command and any(
                tool in command for tool in ("xcodebuild", "build.nu", "evidence.py", "xcresulttool")):
            groups.add(pgid)
    return targets, groups


def terminate_owned(state, child=None, grace=1):
    """Kill only this run's app/runner paths and verified subprocess groups."""
    apps, groups = owned_processes(state, processes())
    if child is not None and child.poll() is None:
        groups.add(child.pid)  # This live Popen child owns its new process group.
    for sig in (signal.SIGTERM, signal.SIGKILL):
        if sig == signal.SIGKILL:
            apps, groups = owned_processes(state, processes())
            if child is not None and child.poll() is None:
                groups.add(child.pid)
        for pid in apps:
            try:
                os.kill(pid, sig)
            except ProcessLookupError:
                pass
        for group in groups:
            try:
                os.killpg(group, sig)
            except ProcessLookupError:
                pass
        if sig == signal.SIGTERM and (apps or groups):
            time.sleep(grace)
    if child is not None:
        try:
            child.wait(timeout=2)
        except subprocess.TimeoutExpired:
            raise RuntimeError("The registered subprocess did not stop")
    deadline = time.monotonic() + 2
    while True:
        remaining, _ = owned_processes(state, processes())
        if not remaining:
            break
        if time.monotonic() >= deadline:
            raise RuntimeError("An isolated test process is still running")
        # A launch already queued by testmanagerd can appear during shutdown.
        # Re-check identity on every pass instead of reusing old PID numbers.
        for pid in remaining:
            try:
                os.kill(pid, signal.SIGKILL)
            except ProcessLookupError:
                pass
        time.sleep(0.05)


def stop():
    if not ACTIVE.exists():
        print("No registered desktop test run.")
        return 0
    state = json.loads(ACTIVE.read_text())
    run, _ = validated_state(state)
    if state.get("status") in ("passed", "failed", "stopped"):
        print("No registered desktop run is active.")
        return 0
    (run / "stop.request").touch()
    # The running supervisor already has desktop/process access. Let it confirm
    # cleanup via the shared record first, so a stop request from a restricted
    # agent terminal normally needs no additional process-access approval.
    deadline = time.monotonic() + 2
    while time.monotonic() < deadline:
        latest = json.loads(ACTIVE.read_text())
        if latest.get("run") == str(run) and latest.get("status") == "stopped":
            print("Desktop automation stopped; isolated processes have been terminated.")
            print("Artifacts:", run)
            return 0
        time.sleep(0.05)
    # Recover directly if the original supervisor disappeared or stopped
    # responding, rather than depending on its tool session or event loop.
    terminate_owned(state)
    print("Stop requested; the isolated desktop app and runner have been terminated.")
    print("Artifacts:", run)
    return 0


class Stopped(Exception):
    pass


class StepFailed(Exception):
    def __init__(self, code, message):
        super().__init__(message)
        self.code = code


class Run:
    def __init__(self, selected, timeout):
        CONTROL.mkdir(parents=True, exist_ok=True)
        self.path = Path(tempfile.mkdtemp(prefix=time.strftime("run-%Y%m%d-%H%M%S-"), dir=CONTROL)).resolve()
        self.ui = self.path / "ui"
        self.ui.mkdir()
        self.products = self.ui / "products"
        self.selected, self.timeout = selected, timeout
        self.cancelled = False
        self.child = None
        self.state = {"uid": os.getuid(), "owner_pid": os.getpid(), "run": str(self.path),
                      "products": str(self.products), "bundle_id": "local.gustty.i1tests." + str(uuid.uuid4()),
                      "status": "running", "phase": "preflight", "child_group": None}
        self.results = []
        self.publish()

    def publish(self):
        write_json(self.path / "automation.json", self.state)
        write_json(ACTIVE, self.state)

    def log(self, message):
        print(message, flush=True)
        with (self.path / "runner.log").open("a") as output:
            output.write(message + "\n")

    def check_stop(self):
        if self.cancelled or (self.path / "stop.request").exists():
            raise Stopped()

    def step(self, command, log, timeout=900, env=None):
        self.check_stop()
        with log.open("w") as output:
            self.child = subprocess.Popen(command, cwd=REPO, env=env, stdout=output,
                                          stderr=subprocess.STDOUT, start_new_session=True)
            self.state["child_group"] = self.child.pid
            self.publish()
            deadline = time.monotonic() + timeout
            try:
                while self.child.poll() is None:
                    self.check_stop()
                    if time.monotonic() >= deadline:
                        raise StepFailed(124, "Timed out after %gs; see %s" % (timeout, log))
                    time.sleep(0.1)
                self.check_stop()
                code = self.child.returncode
            finally:
                terminate_owned(self.state, self.child)
                self.child = None
                self.state["child_group"] = None
                self.publish()
        if code:
            raise StepFailed(code if code > 0 else 128 - code, "Command failed; see " + str(log))

    def build_command(self, action, selection, result=None):
        command = [str(REPO / "macos/build.nu"), "--scheme", "GusttyControl", "--test-plan", "GhosttyControl",
                   "--configuration", "Debug", "--action", action, "--architecture", platform.machine(),
                   "--disable-code-coverage", "--only-testing", selection,
                   "--app-bundle-id", self.state["bundle_id"], "--products-dir", str(self.products),
                   "--derived-data-path", str(BUILD / "xcode-ui")]
        if result is not None:
            command += ["--result-bundle-path", str(result), "--ui-tests"]
        return command

    def export(self, directory):
        self.state["phase"] = "export"
        self.step([sys.executable, str(REPO / "test/gustty/evidence.py"), "export", str(directory)],
                  directory / "export-command.log", timeout=60)

    def execute(self):
        processes()  # Supervision must be available before starting any work.
        self.log("Desktop artifacts: " + str(self.path))
        self.log("Stop from another terminal: " + str(REPO / "test/gustty/test-control.sh") + " --stop")
        self.log("One scenario per Xcode invocation; first failure stops the batch. Test timeout: %gs." % self.timeout)
        for script, log in [("test-evidence.py", "evidence-tests.log"), ("test-ui-runner.py", "ui-runner-tests.log"),
                            ("test-agent-shell.py", "shell-tests.log")]:
            self.step([sys.executable, str(REPO / "test/gustty" / script)], self.path / log, timeout=120)
        evidence.capture_source(REPO, self.path)
        environment = dict(os.environ, ZIG_GLOBAL_CACHE_DIR=str(BUILD / "zig-global-cache"))
        self.step(["zig", "build", "-Demit-macos-app=false", "-Dxcframework-target=native"],
                  self.path / "zig-build.log", env=environment)
        fixture = self.products / "Debug/GusttyFixtures"
        fixture.mkdir(parents=True)
        for source, name in [("codex.sh", "codex"), ("claude.py", "claude")]:
            shutil.copy2(REPO / "test/gustty/fixtures" / source, fixture / name)
            (fixture / name).chmod(0o700)
        if any(selection.startswith("GusttyForegroundUtilityUITests/") for selection in self.selected):
            self.step([str(REPO / "macos/gustty/extensions/tasks/build.sh"),
                       "--output", str(fixture / "session-tasks.gustty")], self.path / "native-extension-build.log", timeout=120)
        self.log("Building app and tests (no desktop automation yet)...")
        self.state["phase"] = "build"
        evidence.verify_source(REPO, self.path)
        self.step(self.build_command("build-for-testing", "GhosttyUITests"), self.ui / "build.log")
        bundles = []
        for index, selected in enumerate(self.selected, 1):
            self.check_stop()
            evidence.verify_source(REPO, self.path)
            directory = self.ui if len(self.selected) == 1 else self.ui / "scenarios" / selected.replace("/", "-")
            directory.mkdir(parents=True, exist_ok=True)
            self.state.update(phase="test", scenario=selected)
            self.publish()
            self.log("Running %d/%d: %s (timeout %gs)" % (index, len(self.selected), selected, self.timeout))
            status = 0
            try:
                self.step(self.build_command("test-without-building", "GhosttyUITests/" + selected,
                                             directory / "Tests.xcresult"), directory / "test.log", self.timeout)
            except StepFailed as failure:
                status = failure.code
                self.log("UI runner: " + str(failure))
            (directory / "build-exit-code.txt").write_text(str(status) + "\n")
            self.results.append({"selection": selected, "path": str(directory), "exit": status})
            write_json(self.ui / "scenarios.json", {"selected": self.selected, "completed": self.results})
            if (directory / "Tests.xcresult").is_dir():
                self.export(directory)
            if status:
                raise StepFailed(status, "Stopped after failing scenario " + selected)
            evidence.verify_source(REPO, self.path)
            evidence.validate_results(directory, "ui", REPO, [selected])
            bundles.append(directory / "Tests.xcresult")
            self.log("Passed: " + selected)
        if len(bundles) > 1:
            self.state["phase"] = "merge"
            self.step(["xcrun", "xcresulttool", "merge", "--output-path", str(self.ui / "Tests.xcresult"),
                       *map(str, bundles)], self.ui / "merge.log", timeout=120)
            self.export(self.ui)
            complete = {case.removesuffix("()") for case in evidence.control_ui_cases(REPO)}
            if set(self.selected) == complete:
                evidence.validate_results(self.ui, "control-ui", REPO)
            else:
                evidence.validate_results(self.ui, "ui", REPO, self.selected)
        evidence.verify_source(REPO, self.path)

    def finish(self, status):
        terminate_owned(self.state, self.child)
        self.state.update(status="passed" if status == 0 else ("stopped" if status == 130 else "failed"),
                          phase="finished", child_group=None)
        self.publish()
        footer = summary.summarize(self.path, status, "--ui-only")
        (self.path / "result.txt").write_text(footer + "\n")
        self.log(footer)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    mode = parser.add_mutually_exclusive_group(required=True)
    mode.add_argument("--list-ui", action="store_true")
    mode.add_argument("--stop", action="store_true")
    mode.add_argument("--ui-only", action="store_true")
    target = parser.add_mutually_exclusive_group()
    target.add_argument("--only-testing", action="append", metavar="SUITE/METHOD",
                        help="select a scenario; repeat to run a selected batch in the given order")
    target.add_argument("--all", action="store_true", help="explicitly run every scenario, stopping on the first failure")
    parser.add_argument("--timeout", type=float, default=120, help="seconds allowed per desktop scenario (default: 120)")
    args = parser.parse_args()
    if not args.ui_only and (args.only_testing or args.all):
        parser.error("--only-testing and --all require --ui-only")
    if args.stop:
        return stop()
    choices = sorted(case.removesuffix("()") for case in evidence.control_ui_cases(REPO))
    if args.list_ui:
        print("\n".join(choices))
        return 0
    if not args.all and not args.only_testing:
        parser.error("choose one scenario with --only-testing, or explicitly request --all; use --list-ui")
    if args.timeout <= 0 or args.timeout == float("inf") or args.timeout != args.timeout:
        parser.error("--timeout must be a positive finite number")
    selections = list(dict.fromkeys(value.removeprefix("GhosttyUITests/").removesuffix("()")
                                   for value in args.only_testing or []))
    if not args.all and any(value not in choices for value in selections):
        parser.error("unknown scenario; use --list-ui for exact SUITE/METHOD selectors")
    REGISTRY.mkdir(parents=True, exist_ok=True)
    with (REGISTRY / "lock").open("w") as lock:
        try:
            fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError:
            parser.error("another desktop run is active; use --stop first")
        run = Run(choices if args.all else selections, args.timeout)
        previous = {}
        for sig in (signal.SIGINT, signal.SIGTERM):
            previous[sig] = signal.signal(sig, lambda *_: setattr(run, "cancelled", True))
        status = 1
        try:
            run.execute()
            status = 0
        except Stopped:
            status = 130
            run.log("UI runner: stopped by request; no further scenarios will start")
        except StepFailed as failure:
            status = failure.code
            run.log("UI runner: " + str(failure))
        except (OSError, ValueError, RuntimeError, subprocess.SubprocessError) as error:
            run.log("Evidence: " + str(error))
        finally:
            try:
                run.finish(status)
            finally:
                for sig, handler in previous.items():
                    signal.signal(sig, handler)
        return status


if __name__ == "__main__":
    try:
        sys.exit(main())
    except (OSError, ValueError, RuntimeError, subprocess.SubprocessError) as error:
        sys.exit("UI runner: " + str(error))
