#!/usr/bin/env python3
"""Exercise provider launchers and advisory hooks without opening a desktop app."""

import argparse
import errno
import json
import os
from pathlib import Path
import pty
import select
import shlex
import shutil
import signal
import socket
import subprocess
import sys
import tempfile
import threading
import time
import unittest
import uuid


class ControlServer:
    def __init__(self, path, response):
        self.requests = []
        self.peer_pids = []
        self.errors = []
        self.response = response
        self.stopped = threading.Event()
        self.socket = socket.socket(socket.AF_UNIX)
        self.socket.bind(str(path))
        self.socket.listen()
        self.socket.settimeout(0.05)
        self.thread = threading.Thread(target=self.serve, daemon=True)
        self.thread.start()

    def serve(self):
        while not self.stopped.is_set():
            try:
                connection, _ = self.socket.accept()
            except socket.timeout:
                continue
            except OSError:
                break
            try:
                with connection:
                    connection.settimeout(2)
                    data = bytearray()
                    while not data.endswith(b"\n"):
                        chunk = connection.recv(8192)
                        if not chunk or len(data) + len(chunk) > 2_097_152:
                            raise ValueError("Incomplete or oversized fixture request")
                        data.extend(chunk)
                    request = json.loads(data)
                    # Darwin's LOCAL_PEERPID identifies our bounded CLI worker
                    # without inspecting arguments or the process environment.
                    self.peer_pids.append(int.from_bytes(connection.getsockopt(0, 2, 4), sys.byteorder)
                                          if sys.platform == "darwin" else None)
                    self.requests.append(request)
                    response = self.response(request)
                    encoded = response if isinstance(response, bytes) else json.dumps(response).encode()
                    connection.sendall(encoded + b"\n")
            except Exception as error:
                self.errors.append(str(error))

    def close(self):
        self.stopped.set()
        self.socket.close()
        self.thread.join(timeout=3)
        if self.thread.is_alive() or self.errors:
            raise AssertionError((self.thread.is_alive(), self.errors))


class ProviderCLITests(unittest.TestCase):
    binary = None
    invocation_count = 0

    def setUp(self):
        directory = tempfile.TemporaryDirectory(prefix="tp-", dir="/tmp")
        self.addCleanup(directory.cleanup)
        self.root = Path(directory.name)
        self.bin = self.root / "bin 'literal $()'"
        self.bin.mkdir()
        self.trace = self.root / "trace.jsonl"
        self.path = self.root / "control.sock"
        self.terminal = str(uuid.uuid4()).upper()
        self.agent = str(uuid.uuid4()).upper()
        self.agent_token = str(uuid.uuid4()).upper()
        self.install_providers()

    def install_providers(self, codex_version="codex-cli 0.167.1"):
        script = "#!" + sys.executable + "\n" + r'''
import json, os, sys, time
provider = os.path.basename(__file__)
arguments = sys.argv[1:]
version = arguments == ["--version"]
with open(os.environ.get("GUSTTY_PROVIDER_TRACE", __TRACE__), "a") as output:
    output.write(json.dumps({"kind": "version" if version else "run", "provider": provider,
                            "arguments": arguments, "pid": os.getpid(),
                            "agent": os.environ.get("GUSTTY_AGENT_ID"),
                            "tty": os.isatty(0) and os.isatty(1),
                            "private_env": os.environ.get("PRIVATE_HEALTH_SECRET"),
                            "updates_disabled": os.environ.get("DISABLE_UPDATES") == "1"
                                                and os.environ.get("DISABLE_AUTOUPDATER") == "1"}) + "\n")
if version:
    mode = os.environ.get("GUSTTY_PROVIDER_VERSION_MODE", "normal")
    if mode == "slow": time.sleep(10)
    if mode == "remove": os.unlink(__file__)
    print(os.environ.get("GUSTTY_PROVIDER_VERSION_OUTPUT", __CODEX_VERSION__ if provider == "codex" else "2.1.323 (Claude Code)"))
    sys.exit(int(os.environ.get("GUSTTY_PROVIDER_VERSION_EXIT", "0")))
options = arguments[:arguments.index("--")] if "--" in arguments else arguments
if provider == "codex" and options.count("--no-daemon") > 1:
    print("error: the argument '--no-daemon' cannot be used multiple times", file=sys.stderr)
    sys.exit(2)
print("PROVIDER READY")
sys.exit(17)
'''
        script = script.replace("__TRACE__", repr(str(self.trace)))
        script = script.replace("__CODEX_VERSION__", repr(codex_version))
        for provider in ("codex", "claude"):
            executable = self.bin / provider
            executable.write_text(script)
            executable.chmod(0o700)

    def environment(self, **changes):
        environment = dict(os.environ, PATH=str(self.bin), GUSTTY_PROVIDER_TRACE=str(self.trace),
                           GUSTTY_TERMINAL_ID=self.terminal, GUSTTY_SOCKET=str(self.path),
                           GUSTTY_AGENT_ID="", GUSTTY_AGENT_TOKEN="", CODEX_THREAD_ID="", CLAUDECODE="",
                           GUSTTY_INTEGRATION_SHELL="", GUSTTY_CODEX_WRAPPER="", GUSTTY_CLAUDE_WRAPPER="",
                           GUSTTY_DISABLE_CODEX_INTEGRATION="0", GUSTTY_DISABLE_CLAUDE_INTEGRATION="0",
                           GUSTTY_AGENT_COMMANDS="", GUSTTY_DISABLE_CUSTOM_AGENT_INTEGRATION="0",
                           CODEX_HOME=str(self.root / "codex-config"), CLAUDE_CONFIG_DIR=str(self.root / "claude-config"))
        environment.update(changes)
        if "GUSTTY_AGENT_PROTOCOL" not in changes:
            environment.pop("GUSTTY_AGENT_PROTOCOL", None)
        return environment

    def server(self, response=None):
        server = ControlServer(self.path, response or self.response)
        self.addCleanup(server.close)
        return server

    def response(self, request):
        self.assertEqual(request["version"], 1)
        if request["command"].startswith("agents.register-"):
            response = {"version": 1, "ok": True, "agent": {
                "id": self.agent, "terminalID": self.terminal, "tabID": str(uuid.uuid4()),
                "windowID": str(uuid.uuid4()), "name": request["name"],
                "source": request["command"].removeprefix("agents.register-"),
                "status": "unknown", "hasUnseenCompletion": False,
            }}
            if request["command"] == "agents.register-custom":
                response["agentToken"] = self.agent_token
            return response
        return {"version": 1, "ok": True}

    def calls(self):
        return [json.loads(line) for line in self.trace.read_text().splitlines()] if self.trace.exists() else []

    def install_custom_harness(self):
        harness = self.bin / "my-harness"
        harness.write_text("#!" + sys.executable + "\n" + r'''
import json, os, subprocess, sys
with open(os.environ["GUSTTY_PROVIDER_TRACE"], "a") as output:
    output.write(json.dumps({"arguments": sys.argv[1:], "pid": os.getpid(), "cwd": os.getcwd(),
                            "agent": os.environ.get("GUSTTY_AGENT_ID"),
                            "token": os.environ.get("GUSTTY_AGENT_TOKEN"),
                            "protocol": os.environ.get("GUSTTY_AGENT_PROTOCOL"),
                            "executable": os.environ.get("GUSTTY_AGENT_EXECUTABLE"),
                            "resume_token": os.environ.get("GUSTTY_RESUME_TOKEN"),
                            "tty": os.isatty(0) and os.isatty(1)}) + "\n")
if os.environ.get("GUSTTY_CUSTOM_TEST_REPORT") == "1":
    for sequence, state in enumerate(("working", "done"), 1):
        subprocess.run([os.environ["GUSTTY_CLI"], "+gustty", "agents", "report-custom"],
                       input=json.dumps({"version": 1, "sequence": sequence, "state": state}).encode(),
                       check=True, timeout=3)
sys.exit(17)
''')
        harness.chmod(0o700)
        return harness

    def test_automatic_custom_launch_preserves_identity_arguments_and_terminal(self):
        harness = self.install_custom_harness()
        server = self.server()
        arguments = ["--model", "two words", "", "$(literal)", "a; b"]
        status, output, pid = self.invoke(["agents", "auto-custom", "--", "my-harness", *arguments],
            environment=self.environment(GUSTTY_AGENT_COMMANDS="other:my-harness"), terminal=True)
        self.assertEqual(status, 17, output)
        self.assertEqual(len(server.requests), 1)
        self.assertEqual(server.requests[0]["name"], "my-harness")
        self.assertEqual(server.requests[0]["customLaunch"], {"app": "my-harness", "executable": str(harness)})
        self.assertEqual(server.requests[0]["processID"], pid)
        run = self.calls()[0]
        self.assertEqual((run["arguments"], run["pid"], run["tty"], run["agent"], run["token"], run["protocol"]),
                         (arguments, pid, True, self.agent, self.agent_token, "1"))

    def test_automatic_custom_launch_bypasses_unregistered_nested_disabled_and_non_tty(self):
        self.install_custom_harness()
        server = self.server()
        cases = [(False, {}), (True, {"GUSTTY_AGENT_COMMANDS": "other"}),
                 (True, {"GUSTTY_AGENT_COMMANDS": ""}), (True, {"GUSTTY_DISABLE_CUSTOM_AGENT_INTEGRATION": "1"}),
                 (True, {"GUSTTY_TERMINAL_ID": ""}), (True, {"GUSTTY_AGENT_ID": "parent"}),
                 (True, {"CODEX_THREAD_ID": "parent"}), (True, {"CLAUDECODE": "1"})]
        for terminal, changes in cases:
            with self.subTest(terminal=terminal, changes=changes):
                environment = dict(self.environment(GUSTTY_AGENT_COMMANDS="my-harness"), **changes)
                status, output, pid = self.invoke(["agents", "auto-custom", "--", "my-harness", "hello"],
                    environment=environment, terminal=terminal)
                self.assertEqual(status, 17, output)
                run = self.calls()[-1]
                self.assertEqual((run["arguments"], run["pid"], run["agent"], run["protocol"]),
                                 (["hello"], pid, environment["GUSTTY_AGENT_ID"], None))
        self.assertEqual(server.requests, [])

    def test_automatic_custom_launch_falls_back_on_registration_failure(self):
        self.install_custom_harness()
        server = self.server(lambda _: {"version": 1, "ok": False, "error": {"code": "agent_exists", "message": "Occupied"}})
        for socket_path in (self.path, self.root / "missing.sock"):
            with self.subTest(socket=socket_path):
                status, output, pid = self.invoke(["agents", "auto-custom", "--", "my-harness", "two words", ""],
                    environment=self.environment(GUSTTY_AGENT_COMMANDS="my-harness", GUSTTY_SOCKET=str(socket_path)), terminal=True)
                self.assertEqual(status, 17, output)
                self.assertIn(b"starting my-harness normally", output)
                run = self.calls()[-1]
                self.assertEqual((run["arguments"], run["pid"], run["agent"], run["protocol"]),
                                 (["two words", ""], pid, "", None))
        self.assertEqual(len(server.requests), 1)

    def test_custom_path_lookup_skips_directories_and_honors_empty_components(self):
        harness = self.install_custom_harness()
        (self.root / "my-harness").mkdir()
        server = self.server()
        status, output, _ = self.invoke(["agents", "auto-custom", "--", "my-harness"], terminal=True,
            environment=self.environment(GUSTTY_AGENT_COMMANDS="my-harness", PATH=":" + str(self.bin)))
        self.assertEqual(status, 17, output)
        self.assertEqual(server.requests[-1]["customLaunch"]["executable"], str(harness))
        local = self.root / "local-harness"
        harness.rename(local)
        status, output, _ = self.invoke(["agents", "auto-custom", "--", "local-harness"], terminal=True,
            environment=self.environment(GUSTTY_AGENT_COMMANDS="local-harness", PATH=str(self.bin) + ":"))
        self.assertEqual(status, 17, output)
        self.assertEqual(Path(server.requests[-1]["customLaunch"]["executable"]).resolve(), local.resolve())

    def test_codex_and_claude_path_lookup_skips_directories_and_honors_empty_components(self):
        server = self.server()
        for provider in ("codex", "claude"):
            # A same-named directory at the first PATH entry must not prevent
            # launching the executable at a later entry.
            local = self.root / provider
            local.mkdir()
            with self.subTest(provider=provider, path="directory first"):
                status, output, pid = self.invoke(["agents", "auto-" + provider, "--"], terminal=True,
                    environment=self.environment(PATH=":" + str(self.bin)))
                self.assertEqual(status, 17, output)
                self.assertEqual(server.requests[-1]["command"], "agents.register-" + provider)
                self.assertEqual((self.calls()[-1]["pid"], self.calls()[-1]["agent"]), (pid, self.agent))
            local.rmdir()
            (self.bin / provider).rename(local)
            for path in (":" + str(self.bin), str(self.bin) + ":", ""):
                with self.subTest(provider=provider, path=path):
                    status, output, pid = self.invoke(["agents", "auto-" + provider, "--"], terminal=True,
                        environment=self.environment(PATH=path))
                    self.assertEqual(status, 17, output)
                    self.assertEqual(server.requests[-1]["command"], "agents.register-" + provider)
                    self.assertEqual(server.requests[-1]["processID"], pid)
                    self.assertEqual((self.calls()[-1]["pid"], self.calls()[-1]["agent"]), (pid, self.agent))

    def test_registered_commands_report_through_real_shell_wrappers(self):
        self.install_custom_harness()
        server = self.server()
        integration = Path(__file__).resolve().parents[2] / "src/shell-integration/gustty"
        for shell, flags in [("zsh", ["-f"]), ("bash", ["--noprofile", "--norc"]), ("fish", ["--no-config"])]:
            executable = shutil.which(shell)
            if executable is None:
                continue
            with self.subTest(shell=shell):
                script = f"source {shlex.quote(str(integration / ('integration.' + shell)))}\nmy-harness 'two words' ''"
                before = len(server.requests)
                status, output, _ = self.invoke([], terminal=True,
                    command=[executable, *flags, "-c", script],
                    environment=self.environment(GUSTTY_CLI=str(self.binary), GUSTTY_AGENT_COMMANDS="my-harness",
                                                 GUSTTY_CUSTOM_TEST_REPORT="1"))
                self.assertEqual(status, 17, output)
                requests = server.requests[before:]
                self.assertEqual([r["command"] for r in requests],
                                 ["agents.register-custom", "agents.custom-report", "agents.custom-report"])
                self.assertEqual([r["customReport"]["state"] for r in requests[1:]], ["working", "done"])
                self.assertTrue(all(r["agentToken"] == self.agent_token for r in requests[1:]))
                run = self.calls()[-1]
                self.assertEqual((run["arguments"], run["pid"], run["tty"], run["agent"]),
                                 (["two words", ""], requests[0]["processID"], True, self.agent))

    def test_custom_harness_preserves_argv_pid_tty_and_exit_status(self):
        harness = self.install_custom_harness()
        server = self.server()
        arguments = ["--model", "two words", "", "';$(touch never-executed)'", "--name", "literal"]
        status, output, pid = self.invoke(["agents", "run", "--app", "my-harness", "--name", "My Harness",
                                         "--", "my-harness", *arguments], terminal=True)
        self.assertEqual(status, 17, output)
        self.assertEqual(len(server.requests), 1)
        request = server.requests[0]
        self.assertEqual(request["command"], "agents.register-custom")
        self.assertEqual(request["processID"], pid)
        self.assertEqual(request["customLaunch"], {"app": "my-harness", "executable": str(harness)})
        self.assertNotIn("resumeToken", request)
        self.assertEqual(self.calls(), [{"arguments": arguments, "pid": pid, "cwd": str(self.root.resolve()),
            "agent": self.agent, "token": self.agent_token, "protocol": "1", "executable": str(harness),
            "resume_token": None, "tty": True}])

    def test_custom_reports_use_inherited_context_and_versioned_json(self):
        server = self.server()
        environment = self.environment(GUSTTY_AGENT_PROTOCOL="1", GUSTTY_AGENT_ID=self.agent,
                                       GUSTTY_AGENT_TOKEN=self.agent_token)
        reports = [{"version": 1, "sequence": 1, "state": "blocked", "kind": "question", "msg": "Pick a branch"},
                   {"version": 1, "sequence": 2, "state": "working", "progress": 40},
                   {"version": 1, "sequence": 3, "resume": {"argv": ["/opt/harness", "resume", "exact-id"], "cwd": "/tmp"}},
                   {"version": 1, "sequence": 4, "resume": {"clear": True}}]
        for report in reports:
            status, output, _ = self.invoke(["agents", "report-custom"], environment=environment,
                                             input=json.dumps(report).encode())
            self.assertEqual(status, 0, output)
            self.assertEqual(server.requests[-1], {"version": 1, "command": "agents.custom-report",
                "agentID": self.agent, "agentToken": self.agent_token, "customReport": report})
            self.assertNotIn(self.agent_token.encode(), output)
        self.assertEqual(self.calls(), [])

    def test_custom_report_missing_context_and_invalid_input_do_not_contact_app(self):
        server = self.server()
        status, output, _ = self.invoke(["agents", "report-custom"], input=b"not JSON")
        self.assertEqual((status, output), (0, b""))
        environment = self.environment(GUSTTY_AGENT_PROTOCOL="1", GUSTTY_AGENT_ID=self.agent,
                                       GUSTTY_AGENT_TOKEN=self.agent_token)
        for data in [b"not JSON", b"x" * 65537, b'{"sequence":1,"state":"working"}',
                     b'{"version":2,"sequence":1,"state":"working"}',
                     b'{"version":1,"sequence":0,"state":"done"}',
                     b'{"version":1,"sequence":1,"state":"done","progress":100}']:
            status, output, _ = self.invoke(["agents", "report-custom"], environment=environment, input=data)
            self.assertEqual(status, 1, output)
        for changes in [{"GUSTTY_AGENT_PROTOCOL": "2"}, {"GUSTTY_AGENT_TOKEN": ""}]:
            status, output, _ = self.invoke(["agents", "report-custom"], environment=dict(environment, **changes), input=b"{}")
            self.assertEqual(status, 1, output)
        self.assertEqual(server.requests, [])

    def test_custom_launch_requires_foreground_terminal_and_registration(self):
        self.install_custom_harness()
        server = self.server(lambda _: {"version": 1, "ok": False, "error": {"code": "agent_exists", "message": "Occupied"}})
        arguments = ["agents", "run", "--app", "harness", "--", "my-harness"]
        status, output, _ = self.invoke(arguments)
        self.assertEqual(status, 1, output)
        self.assertEqual(server.requests, [])
        status, output, _ = self.invoke(arguments, terminal=True)
        self.assertEqual(status, 1, output)
        self.assertEqual(len(server.requests), 1)
        self.assertEqual(self.calls(), [])

    def test_custom_failed_exec_unregisters_the_agent(self):
        harness = self.bin / "invalid-executable"
        harness.write_text("This executable has no interpreter.\n")
        harness.chmod(0o700)
        server = self.server()
        status, output, _ = self.invoke(["agents", "run", "--app", "harness", "--", str(harness)], terminal=True)
        self.assertEqual(status, 1, output)
        self.assertEqual([r["command"] for r in server.requests], ["agents.register-custom", "agents.remove"])

    def test_custom_restore_reuses_exact_argv_cwd_and_a_fresh_report_token(self):
        harness = self.install_custom_harness()
        directory = self.root / "saved project"
        directory.mkdir()
        resume_token = str(uuid.uuid4()).upper()
        arguments = ["resume", "exact-id", "two words", ""]
        saved = {"version": 1, "launch": {"app": "my-harness", "executable": str(harness)}, "name": "My Harness",
                 "command": {"argv": [str(harness), *arguments], "cwd": str(directory)}}

        def respond(request):
            if request["command"] == "agents.claim-resume":
                return {"version": 1, "ok": True, "customResume": saved}
            return self.response(request)

        server = self.server(respond)
        status, output, pid = self.invoke(["agents", "restore", resume_token], terminal=True)
        self.assertEqual(status, 17, output)
        self.assertEqual([r["command"] for r in server.requests], ["agents.claim-resume", "agents.register-custom"])
        self.assertEqual(server.requests[-1]["resumeToken"], resume_token)
        run = self.calls()[-1]
        self.assertEqual((run["arguments"], run["cwd"], run["pid"], run["token"]),
                         (arguments, str(directory.resolve()), pid, self.agent_token))
        self.assertIsNone(run["resume_token"])

    def test_custom_restore_rejects_changed_executable_or_missing_cwd(self):
        harness = self.install_custom_harness()
        saved = {"version": 1, "launch": {"app": "harness", "executable": str(harness)}, "name": "Harness",
                 "command": {"argv": ["/bin/sh", "-c", "echo unsafe"], "cwd": str(self.root)}}
        server = self.server(lambda _: {"version": 1, "ok": True, "customResume": saved})
        for command in [saved["command"], {"argv": [str(harness), "resume", "id"], "cwd": str(self.root / "missing")}]:
            saved["command"] = command
            status, output, _ = self.invoke(["agents", "restore", str(uuid.uuid4())], terminal=True)
            self.assertEqual(status, 1, output)
            self.assertIn(b"This pane is available as a shell", output)
        self.assertEqual([r["command"] for r in server.requests], ["agents.claim-resume"] * 2)
        self.assertEqual(self.calls(), [])

    def health_context(self, **changes):
        context = {"shell": "zsh", "searchPath": str(self.bin), "codex": "active", "claude": "active",
                   "codexDisabled": False, "claudeDisabled": False}
        context.update(changes)
        return context

    def health_response(self, request):
        self.assertIn(request["command"], ("integrations.report-shell", "integrations.snapshot"))
        return {"version": 1, "ok": True, "integrationSnapshot": {
            "terminalID": self.terminal, "terminalAvailable": True,
            "shell": self.health_context(), "shellUpdatedAt": time.time(), "hooks": [],
        }}

    def test_health_check_is_read_only_and_does_not_retain_private_environment(self):
        server = self.server(self.health_response)
        environment = self.environment(GUSTTY_INTEGRATION_SHELL="zsh", GUSTTY_CODEX_WRAPPER="active",
                                       GUSTTY_CLAUDE_WRAPPER="active", PRIVATE_HEALTH_SECRET="PRIVATE_VALUE")
        status, output, _ = self.invoke(["integrations", "check"], environment=environment)
        self.assertEqual(status, 0, output)
        report = json.loads(self.last_stdout)["integrationHealth"]
        self.assertEqual(report["connection"]["state"], "passed")
        self.assertEqual([r["command"] for r in server.requests],
                         ["integrations.report-shell", "integrations.snapshot"])
        self.assertEqual(server.requests[0]["shellContext"], self.health_context())
        self.assertNotIn(b"PRIVATE_VALUE", self.last_stdout)
        for provider in report["providers"]:
            self.assertEqual([c["state"] for c in provider["checks"]], ["passed", "passed", "passed", "unknown"])
        calls = self.calls()
        self.assertEqual(len(calls), 2)
        self.assertTrue(all(c["arguments"] == ["--version"] and c["kind"] == "version" for c in calls))
        self.assertTrue(all(c["private_env"] is None and c["updates_disabled"] for c in calls))
        self.assertEqual(self.last_stderr, b"")

    def test_health_nested_checks_use_parent_context_without_overwriting_it(self):
        server = self.server(self.health_response)
        for marker in ("GUSTTY_AGENT_ID", "CODEX_THREAD_ID", "CLAUDECODE"):
            with self.subTest(marker=marker):
                status, output, _ = self.invoke(["integrations", "check"], environment=self.environment(
                    PATH="/no/providers/in/agent/subprocess", **{marker: "nested"}))
                self.assertEqual(status, 0, output)
                report = json.loads(self.last_stdout)["integrationHealth"]
                self.assertEqual(report["providers"][0]["executable"], str(self.bin / "codex"))
                self.assertEqual(report["providers"][0]["checks"][2]["state"], "passed")
        self.assertEqual([r["command"] for r in server.requests], ["integrations.snapshot"] * 3)
        self.assertEqual(len(self.calls()), 6)

    def test_codex_health_retains_only_recognized_native_versions(self):
        self.server(self.health_response)
        for output, version, state in (("codex-cli 0.169.0", "codex-cli 0.169.0", "passed"),
                                       ("codex-cli 0.167.0", "codex-cli 0.167.0", "attention"),
                                       ("Custom CLI\nUpstream Codex v0.169.0\nPRIVATE_VERSION_DIAGNOSTIC", None, "attention")):
            with self.subTest(output=output):
                self.install_providers(codex_version=output)
                status, output, _ = self.invoke(["integrations", "check"], environment=self.environment())
                self.assertEqual(status, 0, output)
                provider = json.loads(self.last_stdout)["integrationHealth"]["providers"][0]
                self.assertEqual(provider.get("version"), version)
                self.assertEqual(provider["checks"][1]["state"], state)
                self.assertNotIn(b"Custom CLI", self.last_stdout)
                self.assertNotIn(b"PRIVATE_VERSION_DIAGNOSTIC", self.last_stdout)

    def test_native_codex_versions_register_explicit_and_automatic_launches(self):
        server = self.server()
        for command in ("run-codex", "auto-codex"):
            for banner in ("codex-cli 0.167.1", "codex-cli 0.169.0", "  codex-cli\t0.169.0\r\n"):
                with self.subTest(command=command, banner=banner):
                    self.trace.write_text("")
                    server.requests.clear()
                    arguments = ["resume", "01234567-89ab-4cde-8fab-0123456789ab"]
                    status, output, pid = self.invoke(["agents", command, "--", *arguments],
                        environment=self.environment(GUSTTY_PROVIDER_VERSION_OUTPUT=banner), terminal=True)
                    self.assertEqual(status, 17, output)
                    run = self.calls()[-1]
                    self.assertEqual((run["agent"], run["pid"], run["tty"]), (self.agent, pid, True))
                    self.assertEqual(run["arguments"][-len(arguments):], arguments)
                    self.assertIn("--no-daemon", run["arguments"])
                    self.assertTrue(any(arg.startswith("hooks.") for arg in run["arguments"]))
                    self.assertEqual(server.requests[-1]["command"], "agents.register-codex")
                    self.assertNotIn(b"tracking unavailable", output)

    def test_custom_codex_banners_do_not_enable_tracking_without_override(self):
        server = self.server()
        for banner in ("Example Codex CLI v99.0.0", "OpenAI Codex v0.169.0", "Upstream Codex v0.169.0",
                       "│ codex-cli 0.169.0 │", "Custom CLI\ncodex-cli 0.169.0"):
            with self.subTest(banner=banner):
                self.trace.write_text("")
                server.requests.clear()
                status, output, _ = self.invoke(["agents", "auto-codex"],
                    environment=self.environment(GUSTTY_PROVIDER_VERSION_OUTPUT=banner), terminal=True)
                self.assertEqual(status, 17, output)
                self.assertEqual(self.calls()[-1]["agent"], "")
                self.assertEqual([r["command"] for r in server.requests], ["integrations.snapshot"])
                self.assertIn(b"tracking unavailable", output)

    def test_version_overrides_skip_probes_for_each_provider_and_reload_between_launches(self):
        settings = {"codex": True, "claude": True}

        def respond(request):
            if request["command"] == "integrations.snapshot":
                response = self.health_response(request)
                response["integrationSnapshot"]["versionChecks"] = dict(settings)
                return response
            return self.response(request)

        server = self.server(respond)
        for provider in ("codex", "claude"):
            other = "claude" if provider == "codex" else "codex"
            for launcher in ("run-", "auto-"):
                for enabled in (False, True):
                    with self.subTest(provider=provider, launcher=launcher, enabled=enabled):
                        settings.update({provider: enabled, other: True})
                        self.trace.write_text("")
                        server.requests.clear()
                        arguments = ["--model", "two words"]
                        status, output, pid = self.invoke(["agents", launcher + provider, "--", *arguments],
                            environment=self.environment(GUSTTY_PROVIDER_VERSION_OUTPUT="Custom " + provider + " build 0.1.0"), terminal=True)
                        if enabled:
                            self.assertEqual(status, 17 if launcher == "auto-" else 1, output)
                            self.assertEqual(self.calls()[0]["kind"], "version")
                            self.assertEqual([r["command"] for r in server.requests], ["integrations.snapshot"])
                        else:
                            self.assertEqual(status, 17, output)
                            self.assertEqual([c["kind"] for c in self.calls()], ["run"])
                            run = self.calls()[0]
                            self.assertEqual((run["pid"], run["tty"], run["agent"]), (pid, True, self.agent))
                            self.assertEqual(run["arguments"][-len(arguments):], arguments)
                            self.assertEqual(run["arguments"][0], "--no-daemon" if provider == "codex" else "--settings")
                            self.assertEqual([r["command"] for r in server.requests],
                                             ["integrations.snapshot", "agents.register-" + provider])

    def test_health_version_overrides_are_independent_and_report_assumed_compatibility(self):
        settings = {"codex": True, "claude": True}

        def respond(request):
            response = self.health_response(request)
            response["integrationSnapshot"]["versionChecks"] = dict(settings)
            return response

        self.server(respond)
        for skipped in ("codex", "claude", None):
            with self.subTest(skipped=skipped):
                settings.update({provider: provider != skipped for provider in settings})
                self.trace.write_text("")
                status, output, _ = self.invoke(["integrations", "check"])
                self.assertEqual(status, 0, output)
                report = json.loads(self.last_stdout)["integrationHealth"]
                for provider in report["providers"]:
                    check = next(c for c in provider["checks"] if c["id"] == "version")
                    if provider["provider"] == skipped:
                        self.assertEqual(check["state"], "disabled")
                        self.assertEqual(check["message"], "Compatibility assumed by configuration.")
                        self.assertNotIn("version", provider)
                    else:
                        self.assertEqual(check["state"], "passed")
                self.assertEqual([c["provider"] for c in self.calls()], [p for p in settings if p != skipped])

    def test_version_override_keeps_launch_restrictions(self):
        def respond(request):
            response = self.health_response(request)
            response["integrationSnapshot"]["versionChecks"] = {"codex": False, "claude": False}
            return response
        server = self.server(respond)
        for provider, arguments in (("codex", ["--remote", "example"]), ("claude", ["--settings", "example"])):
            with self.subTest(provider=provider):
                server.requests.clear()
                status, output, _ = self.invoke(["agents", "run-" + provider, "--", *arguments])
                self.assertEqual(status, 1, output)
                self.assertEqual(self.calls(), [])
                self.assertEqual([r["command"] for r in server.requests], ["integrations.snapshot"])

    def test_restoration_uses_current_version_override_for_both_providers(self):
        provider = "codex"
        session = str(uuid.uuid4())

        def respond(request):
            if request["command"] == "agents.claim-resume":
                return {"version": 1, "ok": True, "resume": {
                    "context": {"provider": provider, "workingDirectory": str(self.root), "options": [],
                                "canRelaunchWithoutSession": False}, "sessionID": session, "lastStatus": "done"}}
            if request["command"] == "integrations.snapshot":
                response = self.health_response(request)
                response["integrationSnapshot"]["versionChecks"] = {"codex": False, "claude": False}
                return response
            return self.response(request)

        server = self.server(respond)
        for provider in ("codex", "claude"):
            with self.subTest(provider=provider):
                self.trace.write_text("")
                server.requests.clear()
                status, output, _ = self.invoke(["agents", "restore", str(uuid.uuid4())],
                    environment=self.environment(GUSTTY_PROVIDER_VERSION_EXIT="7"), terminal=True)
                self.assertEqual(status, 17, output)
                self.assertEqual([c["kind"] for c in self.calls()], ["run"])
                self.assertEqual(self.calls()[0]["arguments"][-2:],
                                 ["resume" if provider == "codex" else "--resume", session])
                self.assertEqual([r["command"] for r in server.requests],
                                 ["agents.claim-resume", "integrations.snapshot", "agents.register-" + provider])

    def test_unavailable_or_malformed_version_settings_keep_checks_enabled(self):
        server = self.server()
        invalid = self.health_response({"command": "integrations.snapshot"})
        invalid["integrationSnapshot"]["versionChecks"] = {"codex": "false", "claude": False}
        for response in ({"version": 1, "ok": True}, {"version": 1, "ok": False}, invalid, b"not json"):
            server.response = lambda _, response=response: response
            for provider in ("codex", "claude"):
                with self.subTest(provider=provider, response=response):
                    self.trace.write_text("")
                    server.requests.clear()
                    status, output, _ = self.invoke(["agents", "run-" + provider],
                        environment=self.environment(GUSTTY_PROVIDER_VERSION_EXIT="7"))
                    self.assertEqual(status, 1, output)
                    self.assertEqual([c["kind"] for c in self.calls()], ["version"])
                    self.assertEqual([r["command"] for r in server.requests], ["integrations.snapshot"])

    def test_health_reports_missing_connection_and_independent_wrapper_options(self):
        status, output, _ = self.invoke(["integrations", "check"], environment=self.environment(
            GUSTTY_INTEGRATION_SHELL="bash", GUSTTY_CODEX_WRAPPER="active", GUSTTY_CLAUDE_WRAPPER="custom_function",
            GUSTTY_DISABLE_CODEX_INTEGRATION="1"))
        self.assertEqual(status, 0, output)
        report = json.loads(self.last_stdout)["integrationHealth"]
        self.assertEqual(report["connection"]["state"], "attention")
        self.assertEqual(report["providers"][0]["checks"][2]["state"], "disabled")
        self.assertEqual(report["providers"][1]["checks"][2]["state"], "unknown")
        self.assertEqual(len(self.calls()), 2)
        self.assertTrue(all(c["kind"] == "version" for c in self.calls()))

    def test_health_private_reports_are_quiet_and_invalid_invocations_do_not_connect(self):
        server = self.server(self.health_response)
        status, output, _ = self.invoke(["integrations", "report-shell"], environment=self.environment(
            GUSTTY_INTEGRATION_SHELL="fish", GUSTTY_CODEX_WRAPPER="missing"))
        self.assertEqual((status, output), (0, b""))
        self.assertEqual(server.requests[0]["shellContext"]["codex"], "missing")
        status, output, _ = self.invoke(["integrations", "report-shell"], environment=self.environment(GUSTTY_TERMINAL_ID="invalid"))
        self.assertEqual((status, output), (1, b""))
        status, output, _ = self.invoke(["integrations", "check", "unexpected"])
        self.assertEqual(status, 2, output)
        self.assertFalse(json.loads(self.last_stdout)["ok"])
        self.assertEqual(len(server.requests), 1)
        self.assertEqual(self.calls(), [])

    def test_health_old_app_is_actionable_and_missing_providers_are_optional(self):
        server = self.server()
        status, output, _ = self.invoke(["integrations", "check"], environment=self.environment(PATH="/no/providers"))
        self.assertEqual(status, 0, output)
        report = json.loads(self.last_stdout)["integrationHealth"]
        self.assertEqual(report["connection"]["state"], "attention")
        self.assertIn("restart", report["connection"]["guidance"])
        self.assertTrue(all(p["checks"][0]["state"] == "unknown" for p in report["providers"]))
        self.assertEqual([r["command"] for r in server.requests], ["integrations.snapshot"])
        self.assertEqual(self.calls(), [])

    def wait_for_health_worker(self, server, parent_pid):
        deadline = time.monotonic() + 3
        while len(server.requests) < 2 and time.monotonic() < deadline:
            time.sleep(0.01)
        self.assertEqual(len(server.requests), 2)
        worker = server.peer_pids[-1]
        if worker is not None:
            self.assertNotEqual(worker, parent_pid)
            while time.monotonic() < deadline:
                try:
                    os.kill(worker, 0)
                except ProcessLookupError:
                    break
                time.sleep(0.01)
            with self.assertRaises(ProcessLookupError):
                os.kill(worker, 0)

    def test_health_first_report_recovers_without_another_shell_prompt(self):
        server = self.server(lambda request: {"version": 1, "ok": False,
            "error": {"code": "terminal_not_found", "message": "Controller is still starting"}}
            if len(server.requests) == 1 else {"version": 1, "ok": True})
        status, output, pid = self.invoke(["integrations", "report-shell"], environment=self.environment(
            GUSTTY_INTEGRATION_SHELL="fish", GUSTTY_CODEX_WRAPPER="active", GUSTTY_CLAUDE_WRAPPER="active"))
        self.assertEqual((status, output), (1, b""))
        self.wait_for_health_worker(server, pid)
        self.assertEqual(server.requests[0]["shellContext"], self.health_context(shell="fish"))
        self.assertEqual(server.requests[1], server.requests[0])
        self.assertEqual(self.calls(), [])

    def test_health_report_recovers_when_listener_starts_after_first_attempt(self):
        status, output, pid = self.invoke(["integrations", "report-shell"], environment=self.environment(
            GUSTTY_INTEGRATION_SHELL="fish", GUSTTY_CODEX_WRAPPER="active", GUSTTY_CLAUDE_WRAPPER="active"))
        self.assertEqual((status, output), (1, b""))
        server = self.server()
        deadline = time.monotonic() + 3
        while not server.requests and time.monotonic() < deadline:
            time.sleep(0.01)
        self.assertEqual(len(server.requests), 1)
        worker = server.peer_pids[0]
        if worker is not None:
            self.assertNotEqual(worker, pid)
            while time.monotonic() < deadline:
                try:
                    os.kill(worker, 0)
                except ProcessLookupError:
                    break
                time.sleep(0.01)
            with self.assertRaises(ProcessLookupError):
                os.kill(worker, 0)
        self.assertEqual(self.calls(), [])

    def test_health_retry_worker_is_bounded_and_permanent_errors_do_not_retry(self):
        code = "terminal_not_found"
        server = self.server(lambda request: {"version": 1, "ok": False,
            "error": {"code": code, "message": "Unavailable"}})
        started = time.monotonic()
        status, output, _ = self.invoke(["integrations", "report-shell", "--retry"])
        self.assertEqual((status, output), (1, b""))
        self.assertEqual(len(server.requests), 6)
        self.assertTrue(all(request == server.requests[0] for request in server.requests))
        self.assertIsInstance(server.requests[0]["shellObservedAt"], (int, float))
        self.assertLess(time.monotonic() - started, 3)
        code = "unknown_command"
        status, output, _ = self.invoke(["integrations", "report-shell"])
        self.assertEqual((status, output), (1, b""))
        self.assertEqual(len(server.requests), 7)
        self.assertEqual(self.calls(), [])

    def test_health_private_reports_reject_nested_agent_context(self):
        server = self.server()
        for marker in ("GUSTTY_AGENT_ID", "CODEX_THREAD_ID", "CLAUDECODE"):
            status, output, _ = self.invoke(["integrations", "report-shell"], environment=self.environment(**{marker: "nested"}))
            self.assertEqual((status, output), (1, b""))
        self.assertEqual(server.requests, [])
        self.assertEqual(self.calls(), [])

    def invoke(self, arguments, *, environment=None, input=b"", terminal=False, command=None):
        ProviderCLITests.invocation_count += 1
        command = command or [str(self.binary), "+gustty", *arguments]
        environment = environment or self.environment()
        if not terminal:
            process = subprocess.Popen(command, env=environment, cwd=self.root, stdin=subprocess.PIPE,
                                       stdout=subprocess.PIPE, stderr=subprocess.PIPE)
            try:
                stdout, stderr = process.communicate(input, timeout=12)
            except BaseException:
                process.kill()
                process.communicate()
                raise
            self.last_stdout, self.last_stderr = stdout, stderr
            return process.returncode, stdout + stderr, process.pid
        pid, descriptor = pty.fork()
        if pid == 0:
            os.chdir(self.root)
            os.execve(command[0], command, environment)
        output = bytearray()
        deadline = time.monotonic() + 12
        try:
            while time.monotonic() < deadline:
                ready, _, _ = select.select([descriptor], [], [], 0.05)
                if not ready:
                    continue
                try:
                    chunk = os.read(descriptor, 8192)
                except OSError as error:
                    if error.errno == errno.EIO:
                        break
                    raise
                if not chunk:
                    break
                output.extend(chunk)
            else:
                raise TimeoutError("Launcher fixture timed out")
        except BaseException:
            os.killpg(pid, signal.SIGKILL)
            raise
        finally:
            os.close(descriptor)
            _, status = os.waitpid(pid, 0)
        return os.waitstatus_to_exitcode(status), bytes(output), pid

    def test_tracked_launches_keep_pid_tty_arguments_and_hook_settings(self):
        server = self.server()
        forwarded = ["--model", "two words", "", "quote's $(literal)"]
        for provider, launcher in (("codex", "run-codex"), ("claude", "run-claude"),
                                   ("codex", "auto-codex"), ("claude", "auto-claude")):
            with self.subTest(provider=provider, launcher=launcher):
                status, output, pid = self.invoke(["agents", launcher, "--", *forwarded], terminal=True)
                self.assertEqual(status, 17, output)
                run = self.calls()[-1]
                self.assertEqual(run["kind"], "run")
                self.assertEqual(run["arguments"][-len(forwarded):], forwarded)
                self.assertEqual((run["pid"], run["tty"], run["agent"]), (pid, True, self.agent))
                self.assertEqual(server.requests[-1]["processID"], pid)
                arguments = run["arguments"][:-len(forwarded)]
                if provider == "codex":
                    self.assertEqual(arguments[0], "--no-daemon")
                    self.assertTrue(all("agents codex-hook" in argument for argument in arguments[2::2]))
                else:
                    self.assertEqual(arguments[0], "--settings")
                    hooks = json.loads(arguments[1])["hooks"]
                    self.assertEqual(hooks["Notification"][0]["matcher"], "^permission_prompt$")
                self.assertIn(b"review the status hooks", output)

    def test_saved_codex_foreground_flag_survives_restoration_without_duplication(self):
        session_id = str(uuid.uuid4())
        options = ["--no-daemon", "--model", "example"]
        resume = {"context": {"provider": "codex", "workingDirectory": str(self.root), "options": options,
                              "canRelaunchWithoutSession": False}, "sessionID": session_id, "lastStatus": "done"}

        def response(request):
            if request["command"] == "agents.claim-resume":
                return {"version": 1, "ok": True, "resume": resume}
            return self.response(request)

        server = self.server(response)
        status, output, pid = self.invoke(["agents", "restore", str(uuid.uuid4())], terminal=True)
        self.assertEqual(status, 17, output)
        run = self.calls()[-1]
        self.assertEqual(run["arguments"].count("--no-daemon"), 1)
        self.assertEqual(run["arguments"][-len(options) - 2:], options + ["resume", session_id])
        self.assertEqual((run["pid"], run["tty"], run["agent"]), (pid, True, self.agent))
        self.assertEqual([request["command"] for request in server.requests],
                         ["agents.claim-resume", "integrations.snapshot", "agents.register-codex"])
        self.assertEqual(server.requests[-1]["resumeContext"]["options"], options)

    def test_restoration_displays_and_forwards_original_launch_options(self):
        session = str(uuid.uuid4())
        provider, options = "codex", []

        def response(request):
            if request["command"] == "agents.claim-resume":
                return {"version": 1, "ok": True, "resume": {
                    "context": {"provider": provider, "workingDirectory": str(self.root), "options": options,
                                "canRelaunchWithoutSession": False}, "sessionID": session}}
            return self.response(request)

        server = self.server(response)
        for provider, options in [
            ("codex", ["--sandbox", "danger-full-access", "--ask-for-approval", "never", "--approve-for-me",
                       "--config", 'sandbox_mode="danger-full-access"', "--config", 'approval_policy="never"']),
            ("claude", ["--permission-mode", "bypassPermissions", "--model", "a model's name"]),
            ("codex", []),
        ]:
            with self.subTest(provider=provider, options=options):
                self.trace.write_text("")
                server.requests.clear()
                status, output, _ = self.invoke(["agents", "restore", str(uuid.uuid4())], terminal=True)
                self.assertEqual(status, 17, output)
                self.assertIn(f"reopening {provider} session {session}".encode(), output)
                notice = [line for line in output.decode().splitlines() if line.startswith("Gustty: saved launch options: ")]
                if options:
                    self.assertEqual(len(notice), 1)
                    self.assertEqual(shlex.split(notice[0].removeprefix("Gustty: saved launch options: ")), options)
                else:
                    self.assertEqual(notice, [])
                resumed = options + ["resume" if provider == "codex" else "--resume", session]
                self.assertEqual(self.calls()[-1]["arguments"][-len(resumed):], resumed)
                self.assertEqual(server.requests[-1]["resumeContext"]["options"], options)

    def test_explicit_and_automatic_codex_keep_existing_foreground_flags_and_prompt_text(self):
        self.server()
        for launcher in ("run-codex", "auto-codex"):
            for forwarded in (["--no-daemon"], ["--no-daemon", "resume", "--last"], ["--", "--no-daemon"]):
                with self.subTest(launcher=launcher, forwarded=forwarded):
                    status, output, pid = self.invoke(["agents", launcher, "--", *forwarded], terminal=True)
                    self.assertEqual(status, 17, output)
                    run = self.calls()[-1]
                    arguments = run["arguments"]
                    options = arguments[:arguments.index("--")] if "--" in arguments else arguments
                    self.assertEqual(options.count("--no-daemon"), 1)
                    self.assertEqual(arguments[-len(forwarded):], forwarded)
                    self.assertEqual((run["pid"], run["tty"], run["agent"]), (pid, True, self.agent))

    def test_foreground_utilities_wait_for_matching_completion_without_provider_launch(self):
        active = {}

        def response(request):
            if request["command"] == "utility.open-named":
                active.update(token=request["utilityToken"], terminal=request["terminalID"],
                              kind="extension", polls=0)
            else:
                self.assertEqual(request["command"], "utility.status")
                self.assertEqual(request["utilityToken"], active["token"])
                active["polls"] += 1
            return {"version": 1, "ok": True, "utilitySession": {
                "id": active["token"], "terminalID": active["terminal"], "kind": active["kind"],
                "isActive": active["polls"] < 2}}

        server = self.server(response)
        for kind in ("session-tasks", "tasks", "agenda"):
            status, output, pid = self.invoke(["utility", kind], terminal=True)
            self.assertEqual(status, 0, output)
            self.assertEqual(active["polls"], 2)
            self.assertEqual(server.requests[-3]["name"], kind)
            self.assertEqual(server.requests[-3]["processID"], pid)
        self.assertEqual(self.calls(), [], "Utility commands must never start an agent provider")

    def test_foreground_utility_rejects_noninteractive_and_invalid_invocations(self):
        server = self.server()
        for arguments, terminal, changes in [(["utility", "tasks"], False, {}),
                                              (["utility", "tasks"], True, {"GUSTTY_TERMINAL_ID": ""}),
                                              (["utility", "invalid name"], True, {}),
                                              (["utility", "tasks", "extra"], True, {})]:
            status, output, _ = self.invoke(arguments, terminal=terminal, environment=self.environment(**changes))
            self.assertEqual(status, 2, output)
        self.assertEqual(server.requests, [])

    def test_native_extension_paths_are_rejected_without_contacting_the_app(self):
        server = self.server()
        status, output, _ = self.invoke(["utility", "--extension", "external Tasks.gustty"], terminal=True)
        self.assertEqual(status, 2, output)
        self.assertIn(b"Install Extension", output)
        self.assertEqual(server.requests, [])
        self.assertEqual(self.calls(), [])

    def test_native_extension_commands_preserve_json_and_reject_invalid_payloads(self):
        payload = '{"action":"add","title":"Literal $() and two words"}'
        result = '{"ok":true,"tasks":[{"title":"Sample"}]}'
        server = self.server(lambda _: {"version": 1, "ok": True, "utilityResult": result})
        status, output, _ = self.invoke(["utility", "invoke", self.terminal, payload])
        self.assertEqual(status, 0, output)
        self.assertEqual(json.loads(self.last_stdout), json.loads(result))
        self.assertEqual(server.requests[0]["utilityCommand"], payload)
        self.assertEqual(server.requests[0]["paneID"], self.terminal)
        for invalid in ("[]", "null", "bad", json.dumps({"value": "a" * 2048})):
            status, output, _ = self.invoke(["utility", "invoke", self.terminal, invalid])
            self.assertEqual(status, 2, output)
        self.assertEqual(len(server.requests), 1)
        server.response = lambda _: {"version": 1, "ok": True, "utilityResult": "[]"}
        status, output, _ = self.invoke(["utility", "invoke", self.terminal, payload])
        self.assertEqual(status, 3, output)

    def test_extension_inspection_reports_versions_actions_and_restart_without_a_terminal(self):
        installed = {"name": "session-tasks", "identifier": "example.tasks", "fingerprint": "new",
                     "apiVersion": 3, "version": "2.0", "build": "2"}
        info = {"installed": installed, "loaded": dict(installed, version="1.0", build="1", fingerprint="old"),
                "restartRequired": True, "actions": [{"id": "add_task", "title": "Add Task",
                                                        "keybindingAction": "extension:session-tasks:add_task"}]}
        server = self.server(lambda _: {"version": 1, "ok": True, "extensionInfo": info})
        for extra in ([], ["--load"]):
            status, output, _ = self.invoke(["utility", "inspect", "session-tasks"] + extra)
            self.assertEqual(status, 0, output)
            self.assertEqual(json.loads(self.last_stdout)["extensionInfo"], info)
        self.assertEqual([r["command"] for r in server.requests], ["utility.inspect", "utility.inspect-load"])
        self.assertTrue(all(r["name"] == "session-tasks" and "terminalID" not in r for r in server.requests))
        for args in (["inspect"], ["inspect", "list"], ["inspect", "../bad"], ["inspect", "session-tasks", "--bad"],
                     ["inspect", "session-tasks", "--load", "extra"]):
            status, output, _ = self.invoke(["utility"] + args)
            self.assertEqual(status, 2, output)
        self.assertEqual(len(server.requests), 2)
        server.response = lambda _: {"version": 1, "ok": False, "error": {"code": "extension_install_required", "message": "Install first"}}
        status, output, _ = self.invoke(["utility", "inspect", "session-tasks"])
        self.assertEqual(status, 1, output)
        self.assertEqual(json.loads(self.last_stdout)["error"]["code"], "extension_install_required")
        server.response = lambda _: {"version": 1, "ok": True}
        status, output, _ = self.invoke(["utility", "inspect", "session-tasks"])
        self.assertEqual(status, 3, output)
        self.assertEqual(self.calls(), [])

    def test_named_utilities_resolve_in_the_app_and_list_without_loading_bundles(self):
        active = {}
        def response(request):
            if request["command"] == "utility.list":
                return {"version": 1, "ok": True, "utilities": [
                    {"name": "session-tasks", "kind": "extension"}]}
            if request["command"] == "utility.open-named":
                self.assertEqual(request["name"], "session-tasks")
                self.assertNotIn("utilityBundlePath", request)
                active.update(token=request["utilityToken"], terminal=request["terminalID"])
                return {"version": 1, "ok": True, "utilitySession": {
                    "id": active["token"], "terminalID": active["terminal"], "kind": "extension", "isActive": True}}
            self.assertEqual(request["command"], "utility.status")
            return {"version": 1, "ok": True, "utilitySession": {
                "id": active["token"], "terminalID": active["terminal"], "isActive": False}}
        server = self.server(response)
        status, output, _ = self.invoke(["utility", "list"])
        self.assertEqual(status, 0, output)
        self.assertEqual([item["name"] for item in json.loads(self.last_stdout)["utilities"]], ["session-tasks"])
        status, output, _ = self.invoke(["utility", "session-tasks"], terminal=True)
        self.assertEqual(status, 0, output)
        self.assertEqual([request["command"] for request in server.requests], ["utility.list", "utility.open-named", "utility.status"])
        self.assertEqual(self.calls(), [])

    def test_unknown_utility_names_fail_without_fallback_and_bad_names_never_reach_the_app(self):
        server = self.server(lambda _: {"version": 1, "ok": False,
                                        "error": {"code": "utility_not_found", "message": "No utility named missing"}})
        status, output, _ = self.invoke(["utility", "missing"], terminal=True)
        self.assertEqual(status, 1, output)
        self.assertIn(b"No utility named missing", output)
        for name in ("bad name", "UPPER", "name\n", "-flag", "invoke"):
            status, output, _ = self.invoke(["utility", name], terminal=True)
            self.assertEqual(status, 2, output)
        self.assertEqual([request["command"] for request in server.requests], ["utility.open-named"])

    def test_foreground_utility_reports_app_errors_and_rejects_wrong_session(self):
        server = self.server(lambda _: {"version": 1, "ok": False,
                                        "error": {"code": "utility_running", "message": "Already running"}})
        status, output, _ = self.invoke(["utility", "tasks"], terminal=True)
        self.assertEqual(status, 1, output)
        self.assertIn(b"Already running", output)
        server.response = lambda request: {"version": 1, "ok": True, "utilitySession": {
            "id": str(uuid.uuid4()), "terminalID": request["terminalID"], "kind": "extension", "isActive": False}}
        status, output, _ = self.invoke(["utility", "tasks"], terminal=True)
        self.assertEqual(status, 3, output)

    def test_automatic_codex_passthrough_does_not_probe_or_register(self):
        for arguments, changes, terminal in [
            (["exec", "hello"], {}, True), (["--future-option", "value"], {}, True),
            (["--remote", "unix://fixture"], {}, True), ([], {"CODEX_THREAD_ID": "nested"}, True),
            ([], {"GUSTTY_DISABLE_CODEX_INTEGRATION": "1"}, True),
            (["--model", "two words", ""], {}, False),
        ]:
            with self.subTest(arguments=arguments, changes=changes, terminal=terminal):
                self.trace.write_text("")
                status, output, pid = self.invoke(["agents", "auto-codex", "--", *arguments],
                                                  environment=self.environment(**changes), terminal=terminal)
                self.assertEqual(status, 17, output)
                self.assertEqual([(call["kind"], call["arguments"], call["pid"]) for call in self.calls()], [("run", arguments, pid)])

    def test_automatic_claude_passthrough_does_not_probe_or_register(self):
        server = self.server()
        for arguments, changes, terminal in [
            (["auth", "status"], {}, True), (["--model", "haiku", "mcp", "list"], {}, True),
            (["--help"], {}, True), (["--version"], {}, True), (["-phello"], {}, True),
            (["--settings", "{}"], {}, True), (["--resume", "session", "--bg"], {}, True),
            (["--bare"], {}, True), (["--safe-mode"], {}, True), (["--brief"], {}, True),
            (["--remote-control"], {}, True), (["--future-option", "value"], {}, True),
            ([], {"CLAUDECODE": "1"}, True), ([], {"CODEX_THREAD_ID": "nested"}, True),
            ([], {"GUSTTY_AGENT_ID": self.agent}, True), ([], {"GUSTTY_TERMINAL_ID": "invalid"}, True),
            ([], {"GUSTTY_DISABLE_CLAUDE_INTEGRATION": "1"}, True),
            (["--model", "two words", ""], {}, False),
        ]:
            with self.subTest(arguments=arguments, changes=changes, terminal=terminal):
                self.trace.write_text("")
                status, output, pid = self.invoke(["agents", "auto-claude", "--", *arguments],
                                                  environment=self.environment(**changes), terminal=terminal)
                version = arguments == ["--version"]
                self.assertEqual(status, 0 if version else 17, output)
                self.assertEqual([(call["kind"], call["arguments"], call["pid"]) for call in self.calls()],
                                 [("version" if version else "run", arguments, pid)])
                self.assertEqual(server.requests, [])

    def test_automatic_claude_preserves_resume_selectors_and_literal_prompts(self):
        server = self.server()
        for arguments in (["--continue"], ["--resume", "auth"], ["--resume=session", "--fork-session"],
                          ["--model", "auth", "hello"], ["--", "--settings={}"], ["--", "--print"]):
            with self.subTest(arguments=arguments):
                status, output, pid = self.invoke(["agents", "auto-claude", "--", *arguments], terminal=True)
                self.assertEqual(status, 17, output)
                run = self.calls()[-1]
                self.assertEqual(run["arguments"][-len(arguments):], arguments)
                self.assertEqual(run["arguments"][0], "--settings")
                self.assertEqual((run["agent"], run["pid"], run["tty"]), (self.agent, pid, True))
                self.assertEqual(server.requests[-1]["command"], "agents.register-claude")

    def test_automatic_launchers_fall_back_when_version_or_registration_is_unavailable(self):
        for provider, old in (("codex", "codex-cli 0.167.0"), ("claude", "2.1.322 (Claude Code)")):
            for changes in ({"GUSTTY_PROVIDER_VERSION_OUTPUT": old}, {}):
                with self.subTest(provider=provider, changes=changes):
                    self.trace.write_text("")
                    arguments = ["--model", "two words", ""]
                    status, output, _ = self.invoke(["agents", "auto-" + provider, "--", *arguments],
                                                    environment=self.environment(**changes), terminal=True)
                    self.assertEqual(status, 17, output)
                    self.assertEqual([call["arguments"] for call in self.calls()], [["--version"], arguments])
                    self.assertIn(b"tracking unavailable", output)

    def test_failed_exec_cleans_registration_before_automatic_fallback(self):
        def respond(request):
            if request["command"] == "agents.remove":
                self.assertEqual(request["agentID"], self.agent)
                self.install_providers()
            return self.response(request)
        server = self.server(respond)
        for provider in ("codex", "claude"):
            with self.subTest(provider=provider):
                server.requests.clear()
                arguments = ["--model", "two words", ""]
                status, output, pid = self.invoke(["agents", "auto-" + provider, "--", *arguments],
                                                  environment=self.environment(GUSTTY_PROVIDER_VERSION_MODE="remove"), terminal=True)
                self.assertEqual(status, 17, output)
                self.assertEqual([request["command"] for request in server.requests], ["integrations.snapshot", "agents.register-" + provider, "agents.remove"])
                run = self.calls()[-1]
                self.assertEqual((run["arguments"], run["pid"]), (arguments, pid))
                self.assertIsNone(run["agent"], "Fallback must not inherit the failed tracked identity")

    def test_automatic_registration_rejection_preserves_original_invocation(self):
        server = self.server(lambda _: {"version": 1, "ok": False,
                                       "error": {"code": "unavailable", "message": "Tracking is unavailable"}})
        for provider in ("codex", "claude"):
            with self.subTest(provider=provider):
                server.requests.clear()
                arguments = ["--model", "two words", ""]
                status, output, pid = self.invoke(["agents", "auto-" + provider, "--", *arguments], terminal=True)
                self.assertEqual(status, 17, output)
                self.assertIn(b"tracking unavailable", output)
                self.assertEqual([request["command"] for request in server.requests], ["integrations.snapshot", "agents.register-" + provider])
                run = self.calls()[-1]
                self.assertEqual((run["arguments"], run["pid"]), (arguments, pid))
                self.assertFalse(run["agent"])

    def test_explicit_exec_failure_removes_either_provider(self):
        server = self.server()
        for provider in ("codex", "claude"):
            with self.subTest(provider=provider):
                self.install_providers()
                server.requests.clear()
                status, output, _ = self.invoke(["agents", "run-" + provider], environment=self.environment(GUSTTY_PROVIDER_VERSION_MODE="remove"))
                self.assertEqual(status, 1, output)
                self.assertEqual([request["command"] for request in server.requests], ["integrations.snapshot", "agents.register-" + provider, "agents.remove"])
                self.assertIn(b"launch ", output)

    def test_bad_or_timed_out_versions_never_register(self):
        server = self.server()
        for provider in ("codex", "claude"):
            for changes, message in [({"GUSTTY_PROVIDER_VERSION_EXIT": "7"}, b"requires"), ({"GUSTTY_PROVIDER_VERSION_MODE": "slow"}, b"Timed out")]:
                with self.subTest(provider=provider, changes=changes):
                    server.requests.clear()
                    status, output, _ = self.invoke(["agents", "run-" + provider], environment=self.environment(**changes))
                    self.assertEqual(status, 1, output)
                    self.assertIn(message, output)
                    self.assertEqual([r["command"] for r in server.requests], ["integrations.snapshot"])

    def test_hooks_forward_metadata_and_never_emit_control_responses(self):
        server = self.server(lambda _: {"version": 1, "ok": False, "error": {"code": "fixture", "message": "PRIVATE_RESPONSE"}})
        for provider in ("codex", "claude"):
            with self.subTest(provider=provider):
                payload = {"hook_event_name": "PermissionRequest", "session_id": "session", "tool_name": "Bash",
                           "prompt": "PRIVATE_INPUT", "tool_input": {"command": "PRIVATE_INPUT"}}
                status, output, _ = self.invoke(["agents", provider + "-hook"], input=json.dumps(payload).encode(),
                                                environment=self.environment(GUSTTY_AGENT_ID=self.agent))
                self.assertEqual((status, output), (0, b"{}\n"))
                self.assertEqual((self.last_stdout, self.last_stderr), (b"{}\n", b""))
                request = server.requests[-1]
                self.assertEqual((request["command"], request["agentID"]), ("agents." + provider + "-event", self.agent))
                self.assertNotIn("PRIVATE_INPUT", json.dumps(request))

    def test_codex_hooks_classify_symlinked_rollouts_with_empty_or_unset_codex_home(self):
        server = self.server()
        home = self.root / "home"
        config = home / ".codex"
        config.mkdir(parents=True)
        storage = self.root / "rollouts"
        storage.mkdir()
        for directory in ("sessions", "archived_sessions"):
            (config / directory).symlink_to(storage, target_is_directory=True)
        session = str(uuid.uuid4())
        for override in (None, "", str(config)):
            environment = self.environment(HOME=str(home), CODEX_HOME=override or "", GUSTTY_AGENT_ID=self.agent)
            if override is None:
                environment.pop("CODEX_HOME")
            for directory in ("sessions", "archived_sessions"):
                path = config / directory / f"rollout-test-{session}.jsonl"
                for source, expected in (("user", "persistent"), ("tui_side_chat", "side")):
                    path.write_text(json.dumps({"type": "session_meta", "payload": {
                        "id": session, "thread_source": source, "base_instructions": "PRIVATE_INSTRUCTIONS"
                    }}) + "\nPRIVATE_TRANSCRIPT\n")
                    for name in ("SessionStart", "UserPromptSubmit"):
                        with self.subTest(override=override, directory=directory, source=source, event=name):
                            payload = {"hook_event_name": name, "session_id": session, "source": "fork",
                                       "transcript_path": str(path), "prompt": "PRIVATE_PROMPT"}
                            status, output, _ = self.invoke(["agents", "codex-hook"], environment=environment,
                                                            input=json.dumps(payload).encode())
                            self.assertEqual((status, output), (0, b"{}\n"))
                            request = server.requests[-1]
                            self.assertEqual(request["codexEvent"]["conversationKind"], expected)
                            self.assertNotIn(str(self.root), json.dumps(request))
                            self.assertNotIn("PRIVATE_", json.dumps(request))
        for name, expected in (("SessionStart", "ephemeral"), ("PermissionRequest", None), ("Stop", None)):
            payload = {"hook_event_name": name, "session_id": session, "transcript_path": None}
            status, output, _ = self.invoke(["agents", "codex-hook"], environment=environment, input=json.dumps(payload).encode())
            self.assertEqual((status, output), (0, b"{}\n"))
            self.assertEqual(server.requests[-1]["codexEvent"].get("conversationKind"), expected)

    def test_codex_capture_remembers_custom_home_for_discovery_and_restoration(self):
        server = self.server()
        home = self.root / "custom-home"
        for override in (None, "", str(self.root / "explicit-codex")):
            environment = self.environment(HOME=str(home), CODEX_HOME=override or "")
            if override is None:
                environment.pop("CODEX_HOME")
            status, output, _ = self.invoke(["agents", "run-codex", "--", "resume", "--last"],
                                            environment=environment, terminal=True)
            self.assertEqual(status, 17, output)
            registration = next(r for r in reversed(server.requests) if r["command"] == "agents.register-codex")
            self.assertEqual(registration["resumeContext"]["configurationDirectory"], override or str(home / ".codex"))

    def test_invalid_or_unavailable_hooks_are_harmless(self):
        server = self.server()
        for provider in ("codex", "claude"):
            for payload, changes in [(b"bad json", {}), (b"x" * 1_048_577, {}),
                                     (b'{"hook_event_name":"FutureEvent","session_id":"session"}', {}),
                                     (b'{"hook_event_name":"Stop","session_id":"session","agent_id":"child"}', {}),
                                     (b"{}", {"GUSTTY_AGENT_ID": "invalid"})]:
                with self.subTest(provider=provider, changes=changes, size=len(payload)):
                    status, output, _ = self.invoke(["agents", provider + "-hook"], input=payload,
                                                    environment=self.environment(**{"GUSTTY_AGENT_ID": self.agent, **changes}))
                    self.assertEqual((status, output), (0, b"{}\n"))
                    self.assertEqual((self.last_stdout, self.last_stderr), (b"{}\n", b""))
                    self.assertFalse(server.requests)
        payload = b'{"hook_event_name":"Stop","session_id":"other"}'
        status, output, _ = self.invoke(["agents", "codex-hook"], input=payload,
                                        environment=self.environment(GUSTTY_AGENT_ID=self.agent, CODEX_THREAD_ID="parent"))
        self.assertEqual((status, output), (0, b"{}\n"))
        self.assertEqual((self.last_stdout, self.last_stderr), (b"{}\n", b""))
        self.assertFalse(server.requests)
        for provider in ("codex", "claude"):
            status, output, _ = self.invoke(["agents", provider + "-hook"], input=payload,
                                            environment=self.environment(GUSTTY_AGENT_ID=self.agent, GUSTTY_SOCKET=str(self.root / "missing.sock")))
            self.assertEqual((status, output), (0, b"{}\n"))
            self.assertEqual((self.last_stdout, self.last_stderr), (b"{}\n", b""))

    def test_hooks_ignore_malformed_control_responses(self):
        server = self.server(lambda _: b"not json")
        for provider in ("codex", "claude"):
            with self.subTest(provider=provider):
                status, output, _ = self.invoke(["agents", provider + "-hook"],
                                                input=b'{"hook_event_name":"Stop","session_id":"session"}',
                                                environment=self.environment(GUSTTY_AGENT_ID=self.agent))
                self.assertEqual((status, output), (0, b"{}\n"))
                self.assertEqual((self.last_stdout, self.last_stderr), (b"{}\n", b""))
        self.assertEqual(len(server.requests), 2)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--binary", type=Path, required=True, help="Built Gustty executable; only +gustty commands are run")
    args = parser.parse_args()
    ProviderCLITests.binary = args.binary.resolve(strict=True)
    suite = unittest.defaultTestLoader.loadTestsFromTestCase(ProviderCLITests)
    result = unittest.TextTestRunner(verbosity=2).run(suite)
    print(f"Provider subprocess invocations: {ProviderCLITests.invocation_count}")
    return 0 if result.testsRun and result.wasSuccessful() else 1


if __name__ == "__main__":
    sys.exit(main())
