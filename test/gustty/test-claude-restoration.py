#!/usr/bin/env python3
"""Offline Claude metadata/privacy checks; never launch Claude or access credentials."""

import importlib.util
import json
import os
from pathlib import Path
import tempfile
from types import SimpleNamespace
import unittest
from unittest.mock import patch


spec = importlib.util.spec_from_file_location("claude_probe", Path(__file__).with_name("probe-claude-restoration.py"))
probe = importlib.util.module_from_spec(spec)
spec.loader.exec_module(probe)
FIRST = "01234567-89ab-4cde-8fab-0123456789ab"
SECOND = "11234567-89ab-4cde-8fab-0123456789ab"


class ClaudeMetadataTests(unittest.TestCase):
    def setUp(self):
        self.directory = tempfile.TemporaryDirectory()
        self.addCleanup(self.directory.cleanup)
        self.work = Path(self.directory.name).resolve()

    def row(self, **values):
        return dict({"pid": 123, "cwd": str(self.work), "kind": "interactive", "sessionId": FIRST,
                     "status": "idle", "name": "Claude metadata fixture"}, **values)

    def test_ownership_filter_drops_other_processes_directories_and_content(self):
        rows = [self.row(prompt="private", transcript="private"), self.row(pid=456, name="foreign"),
                self.row(cwd=str(self.work / "elsewhere"), name="foreign")]
        value = probe.selected_row(rows, 123, self.work, True)
        self.assertEqual(value["sessionID"], FIRST)
        self.assertEqual(value["name"], "Claude metadata fixture")
        self.assertNotIn("prompt", value)
        self.assertNotIn("transcript", value)
        self.assertNotIn("foreign", json.dumps(value))

    def test_missing_ambiguous_malformed_and_dead_identity_stays_unknown(self):
        for rows, alive in [([], True), ([self.row(), self.row(sessionId=SECOND)], True),
                            ([self.row(sessionId="invalid")], True), ([self.row()], False)]:
            self.assertIsNone(probe.selected_row(rows, 123, self.work, alive)["sessionID"])

    def test_name_and_waiting_reason_update_without_a_remembered_identity(self):
        before = probe.selected_row([self.row()], 123, self.work, True)
        after = probe.selected_row([self.row(sessionId=SECOND, name="Renamed", status="waiting",
                                              waitingFor="input needed")], 123, self.work, True)
        self.assertEqual(before["sessionID"], FIRST)
        self.assertEqual(after["sessionID"], SECOND)
        self.assertEqual(after["name"], "Renamed")
        self.assertEqual(after["waitingFor"], "input needed")

    def test_unset_config_namespace_is_preserved_and_updates_are_disabled(self):
        with patch.dict(os.environ, {"GUSTTY_AGENT_ID": "foreign", "CLAUDECODE": "foreign"}, clear=True):
            provider = probe.ClaudeProvider()
            env = provider.environment(provider.primary)
        self.assertNotIn("CLAUDE_CONFIG_DIR", env)
        self.assertNotIn("GUSTTY_AGENT_ID", env)
        self.assertNotIn("CLAUDECODE", env)
        self.assertEqual(env["DISABLE_UPDATES"], "1")
        self.assertEqual(env["DISABLE_AUTOUPDATER"], "1")
        arguments = provider.arguments([])
        settings = json.loads(arguments[arguments.index("--settings") + 1])
        self.assertTrue(settings["disableAllHooks"])

    def test_custom_config_string_is_not_canonicalized_or_replaced(self):
        original = str(self.work / "alias/../profile")
        with patch.dict(os.environ, {"CLAUDE_CONFIG_DIR": original}, clear=True):
            provider = probe.ClaudeProvider()
            env = provider.environment(provider.primary)
        self.assertEqual(env["CLAUDE_CONFIG_DIR"], original)

    def test_unset_and_explicit_same_path_use_separate_query_environments(self):
        with patch.dict(os.environ, {}, clear=True):
            provider = probe.ClaudeProvider()
            selected = [("one", {"pid": 123, "home": provider.primary, "homeLabel": "primary"}),
                        ("two", {"pid": 456, "home": provider.primary, "homeLabel": "explicit"})]
            with patch.object(probe.os, "kill"), patch.object(probe.subprocess, "run", return_value=SimpleNamespace(stdout="[]")) as run:
                provider.observe("fixture", selected, None, self.work)
        self.assertEqual(run.call_count, 2)
        self.assertNotIn("CLAUDE_CONFIG_DIR", run.call_args_list[0].kwargs["env"])
        self.assertEqual(run.call_args_list[1].kwargs["env"]["CLAUDE_CONFIG_DIR"], str(provider.primary))

    def test_same_profile_is_queried_once_and_missing_or_invalid_data_is_not_reused(self):
        provider = probe.ClaudeProvider()
        selected = [("one", {"pid": 123, "home": provider.primary, "exited": False}),
                    ("two", {"pid": 456, "home": provider.primary, "exited": False})]
        data = json.dumps([self.row(), self.row(pid=456, sessionId=SECOND)])
        with patch.object(probe.os, "kill"), patch.object(probe.subprocess, "run", return_value=SimpleNamespace(stdout=data)) as run:
            rows = provider.observe("fixture", selected, None, self.work)
        self.assertEqual(run.call_count, 1)
        self.assertEqual([row["sessionID"] for row in rows], [FIRST, SECOND])
        with patch.object(probe.os, "kill"), patch.object(probe.subprocess, "run", return_value=SimpleNamespace(stdout="[]")):
            self.assertEqual([row["sessionID"] for row in provider.observe("fixture", selected, None, self.work)], [None, None])
        with patch.object(probe.os, "kill"), patch.object(probe.subprocess, "run", return_value=SimpleNamespace(stdout="{}")):
            with self.assertRaises(ValueError):
                provider.observe("fixture", selected, None, self.work)


if __name__ == "__main__":
    unittest.main()
