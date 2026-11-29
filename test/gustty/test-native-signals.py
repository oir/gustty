#!/usr/bin/env python3
"""Offline checks for the native-signal probe; never launch coding agents."""

import importlib.util
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch


spec = importlib.util.spec_from_file_location("native_signals", Path(__file__).with_name("probe-native-signals.py"))
probe = importlib.util.module_from_spec(spec)
spec.loader.exec_module(probe)


class NativeSignalTests(unittest.TestCase):
    def observer(self, **options):
        records, replies = [], []
        return probe.Signals(records.append, replies.append, **options), records, replies

    def test_reports_survive_every_split_and_both_terminators(self):
        wire = (b"screen text\x1b]7501;state=working:app=codex\x1b\\"
                b"\x1b]7501;state=blocked:kind=question:app=codex\x07"
                b"\x9d7501;state=clear\x9c")
        expected = [
            {"source": "osc7501", "state": "working", "app": "codex", "root": True},
            {"source": "osc7501", "state": "blocked", "kind": "question", "app": "codex", "root": True},
            {"source": "osc7501", "state": "clear", "root": True},
        ]
        for split in range(len(wire) + 1):
            observer, records, replies = self.observer()
            observer.feed(wire[:split])
            observer.feed(wire[split:])
            self.assertEqual(records, expected, split)
            self.assertEqual(replies, [])

    def test_native_support_query_is_answered_even_one_byte_at_a_time(self):
        observer, records, replies = self.observer()
        for byte in b"\x1b]7501;?\x1b\\\x1b[6n\x1b[?u\x1b]11;?\x07":
            observer.feed(bytes([byte]))
        self.assertEqual(records, [{"source": "osc7501-query", "answered": True}])
        self.assertEqual(replies, [
            b"\x1b]7501;?:states=idle,working,done,blocked,error:kinds=permission,question,auth\x1b\\",
            b"\x1b[1;1R", b"\x1b[?0u", b"\x1b]11;rgb:1111/1111/1111\x1b\\",
        ])

    def test_unicode_continuation_bytes_cannot_swallow_the_next_report(self):
        wire = "▝⠝這".encode() + b"\x1b]7501;?\x07" + "▝⠝這".encode() + b"\x1b]7501;state=done:app=codex\x1b\\"
        for split in range(len(wire) + 1):
            observer, records, _ = self.observer()
            observer.feed(wire[:split])
            observer.feed(wire[split:])
            self.assertEqual(records, [{"source": "osc7501-query", "answered": True},
                                       {"source": "osc7501", "state": "done", "app": "codex", "root": True}], split)

    def test_unsupported_host_records_query_without_claiming_support(self):
        observer, records, replies = self.observer(answer_queries=False)
        observer.feed(b"\x1b]7501;?\x07")
        self.assertEqual(records, [{"source": "osc7501-query", "answered": False}])
        self.assertEqual(replies, [])

    def test_update_prompt_refuses_synthetic_input_but_update_banner_does_not(self):
        observer, _, _ = self.observer()
        observer.feed(b"Update available! Run brew upgrade --cask codex to update.")
        probe.guard_provider_input(observer)
        observer.feed(b"\r\n\x1b[1mUpdate now (runs `brew upgrade --cask codex`)\x1b[0m\r\nSkip")
        with self.assertRaises(probe.UpdatePromptBlocked):
            probe.guard_provider_input(observer)

    def test_malformed_oversized_and_unrelated_sequences_do_not_become_status(self):
        observer, records, _ = self.observer()
        observer.feed(b"\x1b]7501;state=future\x07\x1b]7501;not-a-field\x07\x1b]0;state=done\x07")
        observer.feed(b"\x1b]7501;state=working:msg=" + b"A" * 5000)
        self.assertLessEqual(len(observer.pending), 4096)
        observer.feed(b"\x1b\\\x1b]7501;state=done:app=codex\x07")
        self.assertEqual(records, [{"source": "osc7501", "state": "done", "app": "codex", "root": True}])

    def test_recording_omits_title_message_and_child_identity(self):
        observer, records, _ = self.observer()
        observer.feed(b"\x1b]7501;state=blocked:kind=permission:app=claude-code:id=child/1:title=cHJpdmF0ZQ==:msg=cHJpdmF0ZQ==\x07")
        self.assertEqual(records, [{"source": "osc7501", "state": "blocked", "kind": "permission",
                                    "app": "claude-code", "root": False}])
        observer.feed(b"output" * 20000)
        self.assertLessEqual(len(observer.screen), 65536)

    def test_environment_drops_inherited_tracking_and_nested_session_identity(self):
        with patch.dict(os.environ, {"GUSTTY_AGENT_ID": "foreign", "GUSTTY_CLI": "/foreign/app",
                                    "CODEX_THREAD_ID": "foreign", "CLAUDECODE": "1", "TMUX": "foreign",
                                    "CLAUDE_CONFIG_DIR": "/chosen/claude"}, clear=True):
            result = probe.environment()
        self.assertFalse(any(key.startswith(("GUSTTY_", "CODEX_")) for key in result))
        self.assertNotIn("CLAUDECODE", result)
        self.assertNotIn("TMUX", result)
        self.assertEqual(result["CLAUDE_CONFIG_DIR"], "/chosen/claude")

    def test_already_exited_child_is_reaped_without_signalling_a_stale_group(self):
        with patch.object(probe.os, "waitpid", return_value=(42, 0)) as wait, patch.object(probe.os, "killpg") as kill:
            probe.stop(42)
        wait.assert_called_once_with(42, os.WNOHANG)
        kill.assert_not_called()

    def test_darwin_rejected_group_is_rechecked_without_broadening_the_target(self):
        with patch.object(probe.os, "waitpid", side_effect=[(0, 0), (42, 0)]), \
                patch.object(probe.os, "killpg", side_effect=PermissionError) as kill:
            probe.stop(42)
        kill.assert_called_once_with(42, probe.signal.SIGTERM)

    def test_darwin_exiting_group_gets_time_to_become_waitable(self):
        with patch.object(probe.os, "waitpid", side_effect=[(0, 0), (0, 0), (42, 0)]), \
                patch.object(probe.os, "killpg", side_effect=PermissionError) as kill:
            self.assertTrue(probe.stop(42))
        kill.assert_called_once_with(42, probe.signal.SIGTERM)

    def test_job_cleanup_refuses_a_group_outside_our_pty_session(self):
        with patch.object(probe.os, "getsid", return_value=99), patch.object(probe.os, "killpg") as kill:
            self.assertFalse(probe.stop_job(42, 17))
        kill.assert_not_called()

    def test_real_pty_eof_records_success_and_removes_the_credentials_link(self):
        # Copy the recorder into a private checkout and substitute a tiny provider.
        # This exercises PTY EOF/EIO and finally, without an account or a model.
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            helper = root / "test/gustty/probe-native-signals.py"
            helper.parent.mkdir(parents=True)
            shutil.copyfile(probe.__file__, helper)
            binary = root / "bin/codex"
            binary.parent.mkdir()
            binary.write_text("#!" + sys.executable + "\nimport os, sys\n"
                "if '--version' in sys.argv: print('codex-cli fixture')\n"
                "else: os.write(1, b'\\x1b]7501;state=idle:app=fixture\\x07')\n")
            binary.chmod(0o700)
            home = root / "home"
            home.mkdir()
            (home / "auth.json").write_text("fixture credentials, never used")
            env = dict(os.environ, PATH=str(binary.parent) + os.pathsep + os.environ.get("PATH", ""),
                       CODEX_HOME=str(home))
            with subprocess.Popen([sys.executable, str(helper), "--provider", "codex", "--timeout", "10"],
                                  env=env, stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                                  stderr=subprocess.PIPE, text=True) as process:
                try:
                    process.wait(timeout=10)
                finally:
                    if process.poll() is None:
                        process.kill()
                output, error = process.communicate()
            self.assertEqual(process.returncode, 0, error)
            records = [json.loads(line) for line in output.splitlines()]
            summary = records[-1]
            self.assertEqual(summary["result"], "Recorded")
            self.assertEqual(summary["endReason"], "exited")
            self.assertTrue(summary["processCleaned"])
            self.assertEqual(summary["oscStates"], ["idle"])
            artifacts = Path(records[0]["artifacts"])
            self.assertEqual((artifacts / "codex-home/config.toml").read_text(),
                             "check_for_update_on_startup = false\n")
            self.assertFalse((artifacts / "codex-home/auth.json").is_symlink())
            self.assertEqual((home / "auth.json").read_text(), "fixture credentials, never used")


if __name__ == "__main__":
    unittest.main(verbosity=2)
