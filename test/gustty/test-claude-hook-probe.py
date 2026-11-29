#!/usr/bin/env python3
"""Check the real launcher/reducer probe using a fake Claude; no account or GUI."""

import argparse
import hashlib
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest


REPO = Path(__file__).resolve().parents[2]


class ClaudeHookProbeTests(unittest.TestCase):
    binary = None
    app_revision = None

    def test_real_launcher_decoder_reducer_privacy_and_normal_exit(self):
        for automatic in (False, True):
            with self.subTest(automatic=automatic):
                self.check_probe(automatic)

    def check_probe(self, automatic):
        with tempfile.TemporaryDirectory(prefix="gustty-hook-fixture-") as folder:
            work = Path(folder)
            executable = work / "claude"
            executable.write_text("#!" + sys.executable + "\n" + r'''
import json, os, subprocess, sys
if sys.argv[1:] == ["--version"]:
    print("2.1.329 (Claude Code)")
    sys.exit(0)
session = "01234567-89ab-4cde-8fab-0123456789ab"
for name, extra in [
    ("SessionStart", {"source": "startup"}),
    ("UserPromptSubmit", {}),
    ("PreToolUse", {"tool_name": "AskUserQuestion", "tool_use_id": "question"}),
    ("PermissionRequest", {"tool_name": "AskUserQuestion"}),
    ("PostToolUse", {"tool_name": "AskUserQuestion", "tool_use_id": "question"}),
    ("PostToolBatch", {}),
    ("Stop", {}),
    ("SessionEnd", {})]:
    data = dict(hook_event_name=name, session_id=session, prompt_id="prompt", cwd=os.getcwd(),
                prompt="DO_NOT_RETAIN_FIXTURE_PROMPT", tool_input={"private": "DO_NOT_RETAIN_TOOL_INPUT"}, **extra)
    result = subprocess.run([os.environ["GUSTTY_CLI"], "+gustty", "agents", "claude-hook"],
                            input=json.dumps(data).encode(), capture_output=True, timeout=5)
    assert result.returncode == 0 and result.stdout == b"{}\n", (result.returncode, result.stdout)
''')
            executable.chmod(0o700)
            command = [sys.executable, str(Path(__file__).with_name("probe-claude-hooks.py")),
                       "--binary", str(self.binary), "--app-revision", self.app_revision,
                       "--expected-sha256", hashlib.sha256(self.binary.read_bytes()).hexdigest(), "--timeout", "10"]
            if automatic:
                command.append("--automatic")
            env = dict(os.environ, PATH=str(work) + os.pathsep + os.environ.get("PATH", ""))
            with (work / "stdout").open("w") as output, (work / "stderr").open("w") as errors:
                process = subprocess.Popen(command, cwd=REPO, env=env, stdin=subprocess.PIPE,
                                           stdout=output, stderr=errors)
                try:
                    status = process.wait(timeout=150)
                finally:
                    process.stdin.close()
                    if process.poll() is None:
                        process.terminate()
                        try:
                            process.wait(timeout=10)
                        except subprocess.TimeoutExpired:
                            process.kill()
                            process.wait()
            stdout, stderr = (work / "stdout").read_text(), (work / "stderr").read_text()
            self.assertEqual(status, 0, stdout + stderr)
            rows = [json.loads(line) for line in stdout.splitlines()]
            run = Path(rows[0]["artifacts"])
            trace = (run / "hooks.jsonl").read_text()
            self.assertNotIn("DO_NOT_RETAIN", trace)
            states = [row for row in rows if row.get("source") == "production-reducer"]
            self.assertEqual([row["status"] for row in states],
                             ["unknown", "unknown", "working", "blocked", "blocked", "blocked", "working", "done", "unknown"])
            self.assertTrue(all(row["accepted"] for row in states))
            summary = json.loads((run / "summary.json").read_text())
            self.assertEqual(summary["result"], "Recorded")
            self.assertTrue(summary["processesCleaned"])
            self.assertEqual(summary["acceptedEvents"], 8)
            self.assertEqual(summary["launcher"], "auto-claude" if automatic else "run-claude")
            pid = json.loads((run / "process.json").read_text())["pid"]
            with self.assertRaises(ProcessLookupError):
                os.kill(pid, 0)
            print("Offline probe evidence:", run)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--binary", type=Path, required=True)
    parser.add_argument("--app-revision", required=True)
    args, remaining = parser.parse_known_args()
    ClaudeHookProbeTests.binary = args.binary.resolve()
    ClaudeHookProbeTests.app_revision = args.app_revision
    unittest.main(argv=[sys.argv[0]] + remaining)
