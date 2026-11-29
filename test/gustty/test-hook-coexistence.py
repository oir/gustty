#!/usr/bin/env python3
"""Check installed providers' hook merging with the shipped Gustty launcher flags.

Uses disposable settings and no account/model calls. Codex only lists hooks;
Claude's fixture hooks block the prompt before a model request can start.
"""

import argparse
import importlib.util
import json
import os
from pathlib import Path
import select
import shlex
import shutil
import subprocess
import time
import unittest


spec = importlib.util.spec_from_file_location("provider_fixture", Path(__file__).with_name("test-provider-cli.py"))
provider_fixture = importlib.util.module_from_spec(spec)
spec.loader.exec_module(provider_fixture)


class HookCoexistenceTests(unittest.TestCase):
    binary = None
    codex = None
    claude = None

    def setUp(self):
        self.launcher = provider_fixture.ProviderCLITests()
        self.launcher.binary = self.binary
        self.launcher.setUp()
        self.addCleanup(self.launcher.doCleanups)
        self.server = self.launcher.server()
        self.root = self.launcher.root
        self.work = self.root / "work"
        self.work.mkdir()

    def launch_arguments(self, provider):
        status, output, _ = self.launcher.invoke(["agents", "run-" + provider])
        self.assertEqual(status, 17, output)
        return self.launcher.calls()[-1]["arguments"]

    def environment(self):
        # Do not inherit account credentials, provider settings or agent context.
        return {"PATH": os.environ["PATH"], "HOME": str(self.root), "TMPDIR": str(self.root),
                "CODEX_HOME": str(self.root / "codex"), "CLAUDE_CONFIG_DIR": str(self.root / "claude"),
                "DISABLE_UPDATES": "1", "DISABLE_AUTOUPDATER": "1", "CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC": "1"}

    def test_codex_lists_file_hooks_alongside_all_gustty_hooks(self):
        if not self.codex:
            self.skipTest("Codex is not installed")
        arguments = self.launch_arguments("codex")
        flags = [arg for arg in arguments if arg != "--no-daemon"]
        events = [arg.split("=", 1)[0].removeprefix("hooks.") for arg in flags if arg.startswith("hooks.")]
        config = self.root / "codex"
        config.mkdir()
        project = self.work / ".codex"
        project.mkdir()
        subprocess.run(["git", "init", "--quiet", str(self.work)], check=True, capture_output=True)
        expected = set()
        for directory, scope in ((config, "user"), (project, "project")):
            hooks = {}
            toml = "[analytics]\nenabled = false\n" if scope == "user" else ""
            if scope == "user":
                toml += f"[projects.{json.dumps(str(self.work.resolve()))}]\ntrust_level = 'trusted'\n"
            for event in events:
                for format in ("json", "toml"):
                    command = f"echo gustty-fixture-{scope}-{format}-{event}"
                    expected.add(command)
                    if format == "json":
                        hooks[event] = [{"hooks": [{"type": "command", "command": command}]}]
                    else:
                        toml += f"[[hooks.{event}]]\n[[hooks.{event}.hooks]]\ntype = 'command'\ncommand = {json.dumps(command)}\n"
            (directory / "hooks.json").write_text(json.dumps({"hooks": hooks}))
            (directory / "config.toml").write_text(toml)
        with (self.root / "codex-stderr").open("w") as errors:
            process = subprocess.Popen([self.codex, "app-server", *flags], cwd=self.work, env=self.environment(),
                                       stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=errors)
            try:
                def request(identifier, method, params):
                    process.stdin.write((json.dumps(dict(id=identifier, method=method, params=params)) + "\n").encode())
                    process.stdin.flush()
                    deadline = time.monotonic() + 15
                    while time.monotonic() < deadline:
                        if not select.select([process.stdout], [], [], max(0, deadline - time.monotonic()))[0]:
                            break
                        line = process.stdout.readline()
                        self.assertTrue(line, "Codex exited before responding")
                        response = json.loads(line)
                        if response.get("id") == identifier:
                            self.assertNotIn("error", response)
                            return response["result"]
                    self.fail(f"Codex did not answer {method}")

                request(1, "initialize", {"clientInfo": {"name": "gustty-hook-fixture", "version": "1"},
                                          "capabilities": {"experimentalApi": True}})
                process.stdin.write(b'{"method":"initialized"}\n')
                process.stdin.flush()
                result = request(2, "hooks/list", {"cwds": [str(self.work)]})
                hooks = [hook for row in result["data"] for hook in row["hooks"]]
                self.assertTrue(all(not row["errors"] for row in result["data"]))
                self.assertTrue(expected <= {hook.get("command") for hook in hooks})
                gustty = [hook for hook in hooks if " +gustty agents codex-hook" in hook.get("command", "")]
                self.assertEqual(len(gustty), len(events))
                self.assertEqual({hook["eventName"] for hook in gustty}, {event[0].lower() + event[1:] for event in events})
                self.assertTrue(all(hook["enabled"] and hook["trustStatus"] == "untrusted" for hook in gustty))
            finally:
                process.terminate()
                try:
                    process.wait(timeout=5)
                except subprocess.TimeoutExpired:
                    process.kill()
                    process.wait()
                process.stdin.close()
                process.stdout.close()

    def test_claude_runs_user_project_and_local_hooks_alongside_gustty(self):
        if not self.claude:
            self.skipTest("Claude Code is not installed")
        arguments = self.launch_arguments("claude")
        config = self.root / "claude"
        config.mkdir()
        project = self.work / ".claude"
        project.mkdir()
        trace = self.root / "hooks.txt"
        for path, scope in ((config / "settings.json", "user"), (project / "settings.json", "project"),
                            (project / "settings.local.json", "local")):
            hooks = {}
            for event in ("SessionStart", "UserPromptSubmit"):
                command = f"printf '%s\\n' {shlex.quote(scope + ':' + event)} >> {shlex.quote(str(trace))}"
                if event == "UserPromptSubmit":
                    command += "; exit 2"  # No prompt is allowed to reach a model.
                hooks[event] = [{"hooks": [{"type": "command", "command": command}]}]
            path.write_text(json.dumps({"hooks": hooks}))
        environment = dict(self.environment(), GUSTTY_AGENT_ID=self.launcher.agent, GUSTTY_SOCKET=str(self.launcher.path),
                           ANTHROPIC_API_KEY="gustty-fixture-not-a-key", ANTHROPIC_BASE_URL="http://127.0.0.1:9")
        result = subprocess.run([self.claude, *arguments, "--print", "--no-session-persistence", "--strict-mcp-config",
                                 "--mcp-config", '{"mcpServers":{}}', "--tools", "", "--", "Blocked fixture prompt"],
                                cwd=self.work, env=environment, capture_output=True, timeout=30)
        self.assertEqual(result.returncode, 0, result.stderr.decode())
        self.assertIn(b"blocked by hook", result.stdout)
        self.assertEqual(set(trace.read_text().splitlines()),
                         {f"{scope}:{event}" for scope in ("user", "project", "local")
                          for event in ("SessionStart", "UserPromptSubmit")})
        events = {request["claudeEvent"]["name"] for request in self.server.requests
                  if request["command"] == "agents.claude-event"}
        # A blocking prompt hook can cancel other prompt hooks. SessionStart
        # has no blockers, so it is the coexistence check for Gustty's handler.
        self.assertIn("SessionStart", events)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--binary", type=Path, required=True, help="Built Gustty executable")
    parser.add_argument("--codex", default=shutil.which("codex"))
    parser.add_argument("--claude", default=shutil.which("claude"))
    args, remaining = parser.parse_known_args()
    HookCoexistenceTests.binary = args.binary.resolve()
    HookCoexistenceTests.codex = args.codex
    HookCoexistenceTests.claude = args.claude
    unittest.main(argv=[__file__, *remaining])
