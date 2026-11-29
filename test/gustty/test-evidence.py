#!/usr/bin/env python3
"""Offline regressions for source evidence, result validation, and runner failures."""

import importlib.util
import json
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest
from unittest.mock import patch

import evidence


HERE = Path(__file__).resolve().parent
spec = importlib.util.spec_from_file_location("summarize_checks", HERE / "summarize-checks.py")
summary_module = importlib.util.module_from_spec(spec)
spec.loader.exec_module(summary_module)


def write(path, data, executable=False):
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_bytes(data if isinstance(data, bytes) else data.encode())
    if executable:
        path.chmod(0o755)


def commit(repo):
    evidence.git(repo, "add", ".")
    evidence.git(repo, "-c", "user.name=Fixture", "-c", "user.email=fixture@example.invalid",
                 "-c", "commit.gpgsign=false", "-c", "core.hooksPath=/dev/null", "commit", "-qm", "Fixture")


class EvidenceTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory(prefix="gustty-evidence-")
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name)
        self.repo, self.run = self.root / "repo", self.root / "run"
        self.repo.mkdir()
        evidence.git(self.repo, "init", "-q")
        write(self.repo / ".gitignore", "macos/build/\nignored/\n")
        write(self.repo / "macos/Tests/FixtureTests.swift", "struct FixtureTests { @Test func works() {} }\n")
        write(self.repo / "macos/GhosttyUITests/FixtureUITests.swift", "class FixtureUITests { func testWorks() {} }\n")
        write(self.repo / "macos/GhosttyControl.xctestplan", json.dumps({"testTargets": [
            {"target": {"name": "GhosttyUITests"}, "selectedTests": ["FixtureUITests"]}]}))
        commit(self.repo)

    def results(self, identifiers=("FixtureTests/works()",), skipped=()):
        self.run.mkdir(exist_ok=True)
        tests = [{"nodeType": "Test Case", "nodeIdentifier": name, "result": "Passed"} for name in identifiers]
        tests += [{"nodeType": "Test Case", "nodeIdentifier": name.split("/")[-2] + "/" + name.split("/")[-1],
                   "nodeIdentifierURL": name, "result": "Skipped"} for name in skipped]
        write(self.run / "summary.json", json.dumps({"result": "Passed", "passedTests": len(identifiers),
                                                    "failedTests": 0, "skippedTests": len(skipped)}))
        write(self.run / "tests.json", json.dumps({"testNodes": tests}))
        manifest = []
        for index, identifier in enumerate(identifiers):
            images = [f"{index}-{number}.png" for number in range(4)]
            for name in images:
                write(self.run / "attachments" / name, b"fixture screenshot")
            manifest.append({"testIdentifier": identifier, "attachments": [{"exportedFileName": n} for n in images]})
        write(self.run / "attachments/manifest.json", json.dumps(manifest))

    def validate(self, profile="units", **kwargs):
        return evidence.validate_results(self.run, profile, self.repo, **kwargs)

    def test_dirty_tree_can_be_reconstructed_with_binary_modes_symlinks_and_untracked_files(self):
        write(self.repo / "staged.txt", "original\n")
        write(self.repo / "removed.txt", "remove me\n")
        write(self.repo / "executable", "exit 0\n")
        commit(self.repo)
        write(self.repo / "staged.txt", "staged\n")
        write(self.repo / "new.bin", b"\0staged\xff")
        evidence.git(self.repo, "add", ".")
        write(self.repo / "staged.txt", "staged\nthen unstaged\n")
        write(self.repo / "new.bin", b"\0actual working bytes\xfe")
        (self.repo / "removed.txt").unlink()
        (self.repo / "executable").chmod(0o755)
        write(self.repo / "untracked dir/quote's\nname.bin", b"\0untracked\xff", executable=True)
        (self.repo / "external-link").symlink_to(self.root / "outside-repo")
        write(self.repo / "ignored/private", "not source\n")
        evidence.capture_source(self.repo, self.run)
        evidence.verify_source(self.repo, self.run)
        self.assertIn(b"then unstaged", (self.run / "source.patch").read_bytes())
        self.assertIn(b"+staged", (self.run / "index.patch").read_bytes())
        self.assertFalse((self.run / "source-untracked/ignored").exists())
        restored = self.root / "restored"
        evidence.git(self.root, "clone", "-q", "--no-local", str(self.repo), str(restored))
        evidence.git(restored, "apply", "--binary", str(self.run / "source.patch"))
        shutil.copytree(self.run / "source-untracked", restored, symlinks=True, dirs_exist_ok=True)
        self.assertEqual(evidence.source_state(self.repo)["files"], evidence.source_state(restored)["files"])
        self.assertEqual(os.readlink(restored / "external-link"), str(self.root / "outside-repo"))

    def test_verify_rejects_edits_even_when_status_text_is_unchanged(self):
        source = self.repo / "macos/Tests/FixtureTests.swift"
        source.write_text(source.read_text() + "// first edit\n")
        evidence.capture_source(self.repo, self.run)
        before = evidence.git(self.repo, "status", "--short")
        source.write_text(source.read_text() + "// second edit\n")
        self.assertEqual(before, evidence.git(self.repo, "status", "--short"))
        with self.assertRaisesRegex(ValueError, "Source changed"):
            evidence.verify_source(self.repo, self.run)

    def test_verify_accepts_ignored_outputs_but_rejects_new_source_and_staging_changes(self):
        evidence.capture_source(self.repo, self.run)
        write(self.repo / "macos/build/output", "generated")
        evidence.verify_source(self.repo, self.run)
        write(self.repo / "new.swift", "// source")
        with self.assertRaises(ValueError):
            evidence.verify_source(self.repo, self.run)
        evidence.capture_source(self.repo, self.root / "second")
        evidence.git(self.repo, "add", "new.swift")
        with self.assertRaises(ValueError):
            evidence.verify_source(self.repo, self.root / "second")

    def test_only_the_exact_disabled_benchmark_may_skip(self):
        self.results(skipped=[evidence.BENCHMARK])
        self.assertIn("1 passed, 1 skipped", self.validate())
        self.results(skipped=[evidence.BENCHMARK.replace("GhosttyTests", "WrongTarget")])
        with self.assertRaisesRegex(ValueError, "Unexpected skipped"):
            self.validate()
        self.results(identifiers=(), skipped=[evidence.BENCHMARK])
        with self.assertRaisesRegex(ValueError, "Incomplete"):
            self.validate()

    def test_new_unit_cases_are_required_without_updating_a_runner_list(self):
        self.results()
        self.validate()
        write(self.repo / "macos/Tests/AddedTests.swift", "struct AddedTests { @Test func works() {} }")
        with self.assertRaisesRegex(ValueError, "missing=.*AddedTests/works"):
            self.validate()
        self.results(identifiers=("FixtureTests/works()", "AddedTests/works()"))
        self.validate()
        write(self.repo / "macos/Tests/AddedTests.swift", "struct AddedTests { @Test func works() {} @Test func added() {} }")
        with self.assertRaisesRegex(ValueError, "missing=.*AddedTests/added"):
            self.validate()

    def test_inconsistent_failed_empty_and_duplicate_results_are_rejected(self):
        for change in [{"passedTests": 2}, {"failedTests": 1}, {"skippedTests": 1}, {"result": "Failed"}]:
            with self.subTest(change=change):
                self.results()
                summary = json.loads((self.run / "summary.json").read_text()) | change
                write(self.run / "summary.json", json.dumps(summary))
                with self.assertRaises(ValueError):
                    self.validate()
        self.results(identifiers=())
        with self.assertRaises(ValueError):
            self.validate()
        self.results(identifiers=("FixtureTests/works()", "FixtureTests/works()"))
        with self.assertRaisesRegex(ValueError, "Duplicate"):
            self.validate()
        self.results()
        write(self.run / "tests.json", json.dumps({"nodeType": "Test Case", "result": "Failed"}))
        with self.assertRaises(ValueError):
            self.validate()

    def test_plan_and_source_determine_every_required_ui_scenario(self):
        self.results(identifiers=("FixtureUITests/testWorks()",))
        self.validate("control-ui")
        write(self.repo / "macos/GhosttyUITests/FixtureUITests.swift",
              "class FixtureUITests { func testWorks() {} func testAdded() {} }")
        with self.assertRaisesRegex(ValueError, "missing=.*testAdded"):
            self.validate("control-ui")
        self.results(identifiers=("FixtureUITests/testWorks()", "FixtureUITests/testAdded()"))
        self.validate("control-ui")
        self.validate("ui", selections=["FixtureUITests"], minimum_images=8)
        with self.assertRaisesRegex(ValueError, "No XCTest methods"):
            self.validate("ui", selections=["FixtureUITests/testTypo"])

    def test_all_skipped_ui_with_green_build_exit_is_rejected(self):
        self.results(identifiers=(), skipped=["test://com.apple.xcode/Ghostty/GhosttyUITests/FixtureUITests/testWorks()"])
        write(self.run / "build-exit-code.txt", "0\n")
        with self.assertRaisesRegex(ValueError, "Incomplete"):
            self.validate("control-ui")

    def test_screenshots_must_belong_to_each_scenario_and_exist(self):
        self.results(identifiers=("FixtureUITests/testWorks()",))
        (self.run / "attachments/0-0.png").unlink()
        with self.assertRaisesRegex(ValueError, "Missing retained screenshots"):
            self.validate("control-ui")
        self.results(identifiers=("FixtureUITests/testWorks()",))
        manifest = json.loads((self.run / "attachments/manifest.json").read_text())
        manifest[0]["testIdentifier"] = "OtherUITests/testUnrelated()"
        write(self.run / "attachments/manifest.json", json.dumps(manifest))
        with self.assertRaises(ValueError):
            self.validate("control-ui")

    def test_export_attempts_every_artifact_even_after_an_export_failure(self):
        (self.run / "Tests.xcresult").mkdir(parents=True)
        with patch("evidence.subprocess.run") as call:
            call.return_value.returncode = 1
            evidence.export_results(self.run)
        self.assertEqual(call.call_count, 3)
        self.assertIn("summary", call.call_args_list[0].args[0])
        self.assertIn("tests", call.call_args_list[1].args[0])
        self.assertIn("attachments", call.call_args_list[2].args[0])


class RunnerTests(unittest.TestCase):
    """Run the actual shell runner with offline build/export tools, never an app."""
    setUp = EvidenceTests.setUp

    def setup_runner(self):
        for name in ("test-control.sh", "test-visual.sh", "evidence.py", "summarize-checks.py", "ui-runner.py"):
            write(self.repo / "test/gustty" / name, (HERE / name).read_bytes())
        for name in ("test-evidence.py", "test-ui-runner.py", "test-agent-shell.py", "test-provider-cli.py"):
            write(self.repo / "test/gustty" / name, "print('Offline runner fixture')\n")
        write(self.repo / "test/gustty/test-native-extension.sh", "#!/bin/sh\nexit 0\n", executable=True)
        write(self.repo / "macos/gustty/extensions/tasks/build.sh", "#!/bin/sh\nexit 0\n", executable=True)
        for name in ("codex.sh", "claude.py", "agent-resume.py"):
            write(self.repo / "test/gustty/fixtures" / name, "fixture\n")
        for suite, methods in {
            "GhosttyVisualSmokeTests": ["testSmoke"],
            "GhosttyRestorationUITests": ["testAlwaysRestoresTabsSplitsDirectoriesAndFocusAfterQuit",
                                          "testNativeWindowsRestoreTabsAndHonorNeverPolicy"],
            "GusttyAgentRestorationUITests": ["testExact", "testUnused", "testSelected"],
        }.items():
            write(self.repo / f"macos/GhosttyUITests/{suite}.swift",
                  f"class {suite} {{ " + " ".join(f"func {name}() {{}}" for name in methods) + " }")
        write(self.repo / "tools/zig", "#!/bin/sh\nexit 0\n", executable=True)
        write(self.repo / "tools/uuidgen", "#!/bin/sh\necho 12345678-abcd-4321-abcd-123456789012\n", executable=True)
        write(self.repo / "tools/ps", '''#!/usr/bin/env python3
import json, os, sys
from pathlib import Path
p = Path('macos/build/offline-processes.json')
for pid, group, command in json.loads(p.read_text()) if p.exists() else []:
    try: os.kill(pid, 0)
    except ProcessLookupError: continue
    if 'pid=,comm=' in sys.argv:
        build = str(Path('macos/build.nu').resolve())
        print(pid, build if command.startswith(build + ' ') else command)
    else:
        print(pid, group, command)
''', executable=True)
        write(self.repo / "macos/build.nu", '''#!/usr/bin/env python3
import json, os, re, signal, subprocess, sys, time
from pathlib import Path
args = sys.argv[1:]
Path('macos/build/offline-build-arguments.json').write_text(json.dumps(args))
with Path('macos/build/offline-build-calls.jsonl').open('a') as output:
    print(json.dumps(args), file=output)
mode = os.environ['GUSTTY_EVIDENCE_CASE']
if mode == 'build-failure':
    print('error: offline build fixture failed')
    sys.exit(65)
if mode == 'source-change':
    Path('macos/Tests/FixtureTests.swift').write_text('// changed during build')
if args[args.index('--action') + 1] == 'build-for-testing':
    sys.exit(0)
if mode == 'hang':
    products = Path(args[args.index('--products-dir') + 1])
    app = products/'Debug/Gustty.app/Contents/MacOS/gustty'
    app.parent.mkdir(parents=True, exist_ok=True)
    app.write_text('import signal, sys, time; from pathlib import Path; signal.signal(signal.SIGTERM, signal.SIG_IGN); Path(sys.argv[1]).touch(); time.sleep(120)')
    ready = Path('macos/build/offline-app-ready').resolve()
    process = subprocess.Popen([sys.executable, str(app), str(ready)], start_new_session=True)
    Path('macos/build/offline-processes.json').write_text(json.dumps([
        [os.getpid(), os.getpgid(0), str(Path(__file__).resolve()) + ' ' + ' '.join(args)],
        [process.pid, process.pid, str(app)]]))
    signal.signal(signal.SIGTERM, signal.SIG_IGN)
    time.sleep(120)
bundle = Path(args[args.index('--result-bundle-path') + 1])
bundle.mkdir(parents=True)
ui = '--ui-tests' in args
selection = args[args.index('--only-testing') + 1]
if ui and selection != 'GhosttyUITests':
    suite, _, method = selection.removeprefix('GhosttyUITests/').partition('/')
    source = Path(f'macos/GhosttyUITests/{suite}.swift').read_text()
    methods = re.findall(r'func (test\w+)\(', source)
    identifiers = [f'{suite}/{name}()' for name in methods if not method or name == method]
else:
    identifiers = ['FixtureUITests/testWorks()' if ui else 'FixtureTests/works()']
skipped = ui and mode == 'skip'
failed = mode == 'test-failure'
(bundle/'summary.json').write_text(json.dumps(dict(result='Failed' if failed else 'Passed',
    passedTests=0 if skipped or failed else len(identifiers), failedTests=len(identifiers) if failed else 0,
    skippedTests=len(identifiers) if skipped else 0)))
(bundle/'tests.json').write_text(json.dumps(dict(testNodes=[dict(nodeType='Test Case', nodeIdentifier=identifier,
    result='Failed' if failed else ('Skipped' if skipped else 'Passed')) for identifier in identifiers])))
(bundle/'attachments').mkdir()
manifest = []
for index, identifier in enumerate(identifiers):
    images = [f'{index}-{i}.png' for i in range(5)] if ui else []
    for name in images: (bundle/'attachments'/name).write_text('offline PNG fixture')
    manifest.append(dict(testIdentifier=identifier, attachments=[dict(exportedFileName=n) for n in images]))
(bundle/'attachments/manifest.json').write_text(json.dumps(manifest))
if failed: sys.exit(65)
''', executable=True)
        write(self.repo / "tools/xcrun", '''#!/usr/bin/env python3
import json, shutil, sys
from pathlib import Path
args = sys.argv[1:]
if args[1] == 'merge':
    destination = Path(args[args.index('--output-path') + 1])
    destination.mkdir()
    tests, manifest = [], []
    (destination/'attachments').mkdir()
    for index, name in enumerate(args[args.index('--output-path') + 2:]):
        source = Path(name)
        tests += json.loads((source/'tests.json').read_text())['testNodes']
        for test in json.loads((source/'attachments/manifest.json').read_text()):
            for attachment in test['attachments']:
                old = attachment['exportedFileName']
                new = str(index) + '-' + old
                shutil.copy2(source/'attachments'/old, destination/'attachments'/new)
                attachment['exportedFileName'] = new
            manifest.append(test)
    (destination/'tests.json').write_text(json.dumps(dict(testNodes=tests)))
    (destination/'summary.json').write_text(json.dumps(dict(result='Passed', passedTests=len(tests), failedTests=0, skippedTests=0)))
    (destination/'attachments/manifest.json').write_text(json.dumps(manifest))
    sys.exit(0)
bundle = Path(args[args.index('--path') + 1])
if args[1] == 'get':
    print((bundle / (args[3] + '.json')).read_text())
else:
    shutil.copytree(bundle/'attachments', args[args.index('--output-path') + 1])
''', executable=True)
        commit(self.repo)

    def test_runner_preserves_exit_codes_and_prints_failures_after_export(self):
        self.setup_runner()
        for case, mode, expected in [("pass", "", 0), ("pass", "--units-only", 0),
                                     ("pass", "--build-only", 0), ("skip", "--ui-only", 1),
                                     ("build-failure", "--ui-only", 65), ("source-change", "--ui-only", 1)]:
            with self.subTest(case=case, mode=mode):
                environment = dict(os.environ, GUSTTY_EVIDENCE_CASE=case,
                                   PATH=str(self.repo / "tools") + os.pathsep + os.environ["PATH"])
                command = ["bash", "test/gustty/test-control.sh"] + ([mode] if mode else [])
                if mode == "--ui-only":
                    command += ["--only-testing", "FixtureUITests/testWorks"]
                result = subprocess.run(command, cwd=self.repo, env=environment, capture_output=True, text=True, timeout=30)
                self.assertEqual(result.returncode, expected, result.stdout + result.stderr)
                title = "BUILD" if mode == "--build-only" else "CHECKS"
                footer = f"GUSTTY {title}: {'PASSED' if expected == 0 else 'FAILED'} (exit {expected})"
                self.assertIn(footer, result.stdout)
                self.assertTrue(result.stdout.rstrip().splitlines()[-1].startswith("Artifacts:"))
                if expected:
                    self.assertNotIn(f"GUSTTY {title}: PASSED", result.stdout)
                    diagnostic = {"skip": "Evidence: Incomplete", "source-change": "Evidence: Source changed",
                                  "build-failure": "error: offline build fixture failed"}[case]
                    self.assertIn(diagnostic, result.stdout.split(footer)[-1])
                # Keep the next subcase's baseline tree unchanged.
                evidence.git(self.repo, "restore", "macos/Tests/FixtureTests.swift")

    def test_visual_modes_forward_selection_and_isolated_identity(self):
        self.setup_runner()
        for mode, selection in [
            ("", "GhosttyVisualSmokeTests"),
            ("--restoration", "GhosttyRestorationUITests/testAlwaysRestoresTabsSplitsDirectoriesAndFocusAfterQuit"),
            ("--window-restoration", "GhosttyRestorationUITests/testNativeWindowsRestoreTabsAndHonorNeverPolicy"),
            ("--agent-restoration", "GusttyAgentRestorationUITests"),
        ]:
            with self.subTest(mode=mode):
                environment = dict(os.environ, GUSTTY_EVIDENCE_CASE="pass",
                                   PATH=str(self.repo / "tools") + os.pathsep + os.environ["PATH"])
                command = ["bash", "test/gustty/test-visual.sh"] + ([mode] if mode else [])
                result = subprocess.run(command, cwd=self.repo, env=environment, capture_output=True, text=True, timeout=30)
                self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
                self.assertIn("GUSTTY CHECKS: PASSED", result.stdout)
                arguments = json.loads((self.repo / "macos/build/offline-build-arguments.json").read_text())
                self.assertEqual(arguments[arguments.index("--only-testing") + 1], "GhosttyUITests/" + selection)
                if mode:
                    self.assertTrue(arguments[arguments.index("--app-bundle-id") + 1].startswith("local.gustty.restorationtests."))


if __name__ == "__main__":
    unittest.main(verbosity=2)
