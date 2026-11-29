#!/usr/bin/env python3
"""Exercise desktop supervision with fake Xcode and disposable Python processes only."""

import importlib.util
import json
import os
from pathlib import Path
import signal
import subprocess
import sys
import time
import unittest
from unittest.mock import patch


HERE = Path(__file__).resolve().parent


def module(name, path):
    spec = importlib.util.spec_from_file_location(name, path)
    result = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(result)
    return result


runner = module("gustty_ui_runner", HERE / "ui-runner.py")
fixtures = module("gustty_runner_fixtures", HERE / "test-evidence.py")


class DesktopRunnerTests(unittest.TestCase):
    def setUp(self):
        fixtures.RunnerTests.setUp(self)
        fixtures.RunnerTests.setup_runner(self)
        self.environment = dict(os.environ, GUSTTY_EVIDENCE_CASE="pass",
                                PATH=str(self.repo / "tools") + os.pathsep + os.environ["PATH"])
        self.command = ["bash", "test/gustty/test-control.sh"]
        self.registry = self.repo / "macos/build/gustty/ui-runner"
        self.addCleanup(self.cleanup_processes)

    def cleanup_processes(self):
        path = self.repo / "macos/build/offline-processes.json"
        if path.exists():
            for pid, _, _ in json.loads(path.read_text()):
                try:
                    os.kill(pid, signal.SIGKILL)
                except ProcessLookupError:
                    pass

    def cli(self, *args, case="pass"):
        environment = dict(self.environment, GUSTTY_EVIDENCE_CASE=case)
        return subprocess.run(self.command + list(args), cwd=self.repo, env=environment,
                              capture_output=True, text=True, timeout=25)

    def start_hung(self):
        process = subprocess.Popen(self.command + ["--ui-only", "--only-testing", "FixtureUITests/testWorks"],
                                   cwd=self.repo, env=dict(self.environment, GUSTTY_EVIDENCE_CASE="hang"),
                                   stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
        self.addCleanup(lambda: process.kill() if process.poll() is None else None)
        deadline = time.monotonic() + 15
        while time.monotonic() < deadline:
            if (self.repo / "macos/build/offline-app-ready").exists():
                return process
            if process.poll() is not None:
                self.fail(process.communicate()[0])
            time.sleep(0.02)
        self.fail("Offline test process did not start")

    def calls(self):
        path = self.repo / "macos/build/offline-build-calls.jsonl"
        return [json.loads(line) for line in path.read_text().splitlines()] if path.exists() else []

    def test_list_and_missing_selection_never_build_or_start_desktop_work(self):
        result = self.cli("--list-ui")
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertIn("FixtureUITests/testWorks", result.stdout)
        for args in [("--ui-only",), ("--ui-only", "--only-testing", "FixtureUITests/testTypo"),
                     ("--ui-only", "--only-testing", "FixtureUITests/testWorks", "--only-testing", "FixtureUITests/testTypo"),
                     ("--ui-only", "--all", "--timeout", "nan")]:
            result = self.cli(*args)
            self.assertEqual(result.returncode, 2, result.stdout + result.stderr)
        self.assertEqual(self.calls(), [])

    def test_single_scenario_builds_once_then_runs_only_the_selected_method(self):
        result = self.cli("--ui-only", "--only-testing", "GhosttyUITests/FixtureUITests/testWorks")
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        calls = self.calls()
        self.assertEqual([args[args.index("--action") + 1] for args in calls],
                         ["build-for-testing", "test-without-building"])
        self.assertEqual(calls[1][calls[1].index("--only-testing") + 1], "GhosttyUITests/FixtureUITests/testWorks")
        self.assertIn("--stop", result.stdout)
        self.assertIn("GUSTTY CHECKS: PASSED", result.stdout)

    def add_second_scenario(self):
        path = self.repo / "macos/GhosttyUITests/FixtureUITests.swift"
        path.write_text("class FixtureUITests { func testWorks() {} func testAnother() {} }")

    def test_explicit_batch_uses_separate_invocations_and_native_result_merge(self):
        self.add_second_scenario()
        result = self.cli("--ui-only", "--all")
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        calls = self.calls()
        self.assertEqual([args[args.index("--action") + 1] for args in calls],
                         ["build-for-testing", "test-without-building", "test-without-building"])
        self.assertEqual({args[args.index("--only-testing") + 1] for args in calls[1:]},
                         {"GhosttyUITests/FixtureUITests/testWorks", "GhosttyUITests/FixtureUITests/testAnother"})
        state = json.loads((self.registry / "active.json").read_text())
        merged = Path(state["run"]) / "ui/Tests.xcresult"
        self.assertEqual(json.loads((merged / "summary.json").read_text())["passedTests"], 2)

    def test_first_failed_scenario_stops_the_batch_before_the_next_can_start(self):
        self.add_second_scenario()
        result = self.cli("--ui-only", "--all", case="test-failure")
        self.assertEqual(result.returncode, 65, result.stdout + result.stderr)
        self.assertEqual(len(self.calls()), 2)
        self.assertIn("Desktop scenarios not run: 1", result.stdout)
        self.assertIn("Stopped after failing scenario", result.stdout)

    def test_selected_batch_preserves_order_deduplicates_and_validates_only_its_subset(self):
        path = self.repo / "macos/GhosttyUITests/FixtureUITests.swift"
        path.write_text("class FixtureUITests { func testWorks() {} func testAnother() {} func testUnused() {} }")
        result = self.cli("--ui-only", "--only-testing", "FixtureUITests/testWorks",
                          "--only-testing", "GhosttyUITests/FixtureUITests/testAnother()",
                          "--only-testing", "FixtureUITests/testWorks")
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        calls = self.calls()
        self.assertEqual([args[args.index("--action") + 1] for args in calls],
                         ["build-for-testing", "test-without-building", "test-without-building"])
        self.assertEqual([args[args.index("--only-testing") + 1] for args in calls[1:]],
                         ["GhosttyUITests/FixtureUITests/testWorks", "GhosttyUITests/FixtureUITests/testAnother"])
        state = json.loads((self.registry / "active.json").read_text())
        stages = json.loads((Path(state["run"]) / "ui/scenarios.json").read_text())
        self.assertEqual(stages["selected"], ["FixtureUITests/testWorks", "FixtureUITests/testAnother"])
        self.assertIn("GUSTTY CHECKS: PASSED", result.stdout)

    def test_selected_batch_stops_on_failure(self):
        self.add_second_scenario()
        result = self.cli("--ui-only", "--only-testing", "FixtureUITests/testWorks",
                          "--only-testing", "FixtureUITests/testAnother", case="test-failure")
        self.assertEqual(result.returncode, 65, result.stdout + result.stderr)
        self.assertEqual(len(self.calls()), 2)
        self.assertIn("Desktop scenarios not run: 1", result.stdout)

    def test_timeout_kills_unresponsive_detached_app_and_stops_the_run(self):
        result = self.cli("--ui-only", "--only-testing", "FixtureUITests/testWorks", "--timeout", "0.5", case="hang")
        self.assertEqual(result.returncode, 124, result.stdout + result.stderr)
        self.assertIn("Timed out", result.stdout)
        self.assertEqual(len(self.calls()), 2)
        self.assert_no_registered_processes()

    def assert_no_registered_processes(self):
        process_table = subprocess.check_output([str(self.repo / "tools/ps")], cwd=self.repo, text=True)
        self.assertEqual(process_table.strip(), "")

    def test_ctrl_c_cleans_up_even_when_app_and_build_ignore_sigterm(self):
        process = self.start_hung()
        process.send_signal(signal.SIGINT)
        output, _ = process.communicate(timeout=10)
        self.assertEqual(process.returncode, 130, output)
        self.assertIn("GUSTTY CHECKS: STOPPED", output)
        self.assert_no_registered_processes()

    def test_separate_stop_command_works_without_the_launching_terminal(self):
        process = self.start_hung()
        result = self.cli("--stop")
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        output, _ = process.communicate(timeout=10)
        self.assertEqual(process.returncode, 130, output)
        self.assert_no_registered_processes()

    def test_second_desktop_run_cannot_replace_the_active_run_registration(self):
        process = self.start_hung()
        result = self.cli("--ui-only", "--only-testing", "FixtureUITests/testWorks")
        self.assertEqual(result.returncode, 2, result.stdout + result.stderr)
        self.assertIn("another desktop run is active", result.stderr)
        self.assertEqual(len(self.calls()), 2)
        self.assertEqual(self.cli("--stop").returncode, 0)
        output, _ = process.communicate(timeout=10)
        self.assertEqual(process.returncode, 130, output)
        self.assert_no_registered_processes()

    def test_stop_can_recover_orphaned_app_after_the_supervisor_is_killed(self):
        process = self.start_hung()
        process.kill()
        process.wait(timeout=3)
        result = self.cli("--stop")
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assert_no_registered_processes()
        process.stdout.close()

    def test_healthy_stop_uses_the_supervisor_without_caller_process_access(self):
        state = dict(self.state(), status="running")
        self.registry.mkdir(parents=True)
        active = self.registry / "active.json"
        active.write_text(json.dumps(state))
        def acknowledge(_):
            active.write_text(json.dumps(dict(state, status="stopped")))
        with patch.object(runner, "CONTROL", Path(state["run"]).parent), \
                patch.object(runner, "ACTIVE", active), patch.object(runner.time, "sleep", side_effect=acknowledge), \
                patch.object(runner, "terminate_owned") as cleanup, patch.object(runner, "processes") as inspect:
            self.assertEqual(runner.stop(), 0)
            cleanup.assert_not_called()
            inspect.assert_not_called()
            self.assertTrue((Path(state["run"]) / "stop.request").is_file())

    def state(self):
        path = (self.repo / "macos/build/gustty/control/run-fixture").resolve()
        path.mkdir(parents=True)
        return {"uid": os.getuid(), "run": str(path), "products": str(path / "ui/products"),
                "bundle_id": "local.gustty.i1tests.fixture", "child_group": 10}

    def test_process_scope_requires_exact_app_paths_or_verified_run_groups(self):
        state = self.state()
        with patch.object(runner, "CONTROL", Path(state["run"]).parent):
            app = state["products"] + "/Debug/Gustty.app/Contents/MacOS/gustty"
            legacy_app = state["products"] + "/Debug/Gustty.app/Contents/MacOS/ghostty"
            apps, groups = runner.owned_processes(state, [
                (11, 10, "/usr/bin/xcodebuild", "/usr/bin/xcodebuild --result " + state["run"] + "/ui/Tests.xcresult"),
                (12, 12, app, app + " --fixture"),
                (13, 13, str(Path.home() / "Applications/Gustty.app/Contents/MacOS/gustty"), "daily app"),
                (14, 10, "/unrelated/process", "/unrelated/process"),
                (15, 15, app + "-unrelated", app + "-unrelated"),
                (16, 16, "gustty", app + " --fixture"),
                (17, 17, legacy_app, legacy_app + " --fixture"),
                (18, 18, "ghostty", legacy_app + " --fixture"),
                (19, 19, str(Path.home() / "Applications/Gustty.app/Contents/MacOS/ghostty"), "old daily app"),
                (20, 20, "gustty", app + "-unrelated --fixture"),
            ])
            self.assertEqual(apps, {11, 12, 16, 17, 18})
            self.assertEqual(groups, {10})
            self.assertEqual(runner.owned_processes(state, [(14, 10, "/unrelated", "/unrelated")]), (set(), set()))
            with self.assertRaises(ValueError):
                runner.validated_state(dict(state, products=str(Path.home() / "Applications")))

    def test_pid_reuse_cannot_turn_term_cleanup_into_killing_an_unrelated_process(self):
        state = self.state()
        app = state["products"] + "/Debug/Gustty.app/Contents/MacOS/gustty"
        with patch.object(runner, "CONTROL", Path(state["run"]).parent), \
                patch.object(runner, "processes", side_effect=[[(12, 12, app, app)], [(12, 12, "/unrelated", "/unrelated")], []]), \
                patch.object(runner.os, "kill") as kill, patch.object(runner.os, "killpg") as killpg:
            runner.terminate_owned(state, grace=0)
            kill.assert_called_once_with(12, signal.SIGTERM)
            killpg.assert_not_called()

    def test_xcode_in_an_independent_job_group_is_owned_but_argument_lookalikes_are_not(self):
        state = self.state()
        command = "/Applications/Xcode Beta.app/Contents/Developer/usr/bin/xcodebuild --result " + state["run"]
        with patch.object(runner, "CONTROL", Path(state["run"]).parent):
            targets, groups = runner.owned_processes(state, [
                (20, 20, "/Applications/Xcode Beta.app/Contents/Developer/usr/bin/xcodebuild", command),
                (21, 25, "/usr/bin/xcodebuild", command),
                (22, 22, "/usr/bin/python3", "python3 --message " + command),
                (23, 23, "/usr/bin/xcodebuild", "/usr/bin/xcodebuild --result /another/project"),
            ])
            self.assertEqual(targets, {20, 21})
            self.assertEqual(groups, {20})


if __name__ == "__main__":
    unittest.main(verbosity=2)
