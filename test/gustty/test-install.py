#!/usr/bin/env python3
"""Exercise Nushell installation with disposable signed bundles and mocked app discovery."""

import json
import os
from pathlib import Path
import plistlib
import shutil
import signal
import subprocess
import tempfile
import time
import unittest


REPO = Path(__file__).resolve().parents[2]
NU = shutil.which("nu")
LSREGISTER = "/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"


def literal(value):
    return json.dumps(str(value), ensure_ascii=False)


def executable(path, contents):
    path.write_text(contents)
    path.chmod(0o755)


class InstallerTests(unittest.TestCase):
    def setUp(self):
        temporary = tempfile.TemporaryDirectory(prefix="gustty-install-test-")
        self.addCleanup(temporary.cleanup)
        self.root = Path(temporary.name)
        self.repo = self.root / "repo"
        self.helpers = self.repo / "macos/gustty"
        self.helpers.mkdir(parents=True)
        self.tools = self.root / "tools"
        self.tools.mkdir()
        self.source = self.repo / "macos/build/ReleaseLocal/Gustty.app"
        self.destination = self.root / "Applications with spaces/Gustty.app"
        self.calls = self.root / "discovery-calls"
        self.environment = dict(os.environ, PATH=str(self.tools) + os.pathsep + os.environ["PATH"],
                                GUSTTY_INSTALL_TEST_ROOT=str(self.root), GUSTTY_INSTALL_TEST_CASE="")
        # Only replace native command paths and the default destination in private
        # copies. File operations/signature validation use real macOS tools. The
        # user's running app and Launch Services/Spotlight are never changed.
        replacements = {
            "/usr/bin/osascript": str(self.tools / "osascript"),
            "/usr/bin/ditto": str(self.tools / "ditto"),
            LSREGISTER: str(self.tools / "lsregister"),
            "/usr/bin/mdimport": str(self.tools / "mdimport"),
            "$env.HOME | path join Applications Gustty.app": literal(self.destination),
        }
        for name in ("install.nu", "app_registration.nu"):
            contents = (REPO / "macos/gustty" / name).read_text()
            for old, new in replacements.items():
                contents = contents.replace(old, new)
            (self.helpers / name).write_text(contents)
        executable(self.tools / "osascript", '''#!/bin/sh
case "$4" in
    *NSRunningApplication*)
        counter="$GUSTTY_INSTALL_TEST_ROOT/check-count"
        count=0
        if [ -f "$counter" ]; then read -r count < "$counter"; fi
        count=$((count + 1))
        printf '%s\\n' "$count" > "$counter"
        case "$GUSTTY_INSTALL_TEST_CASE" in
            running) printf '1\\n'; exit 0 ;;
            starts_during_copy) if [ "$count" -gt 1 ]; then printf '1\\n'; exit 0; fi ;;
        esac
        printf '0\\n'
        exit 0
        ;;
esac
case "$4" in
    *renamex_np*)
        case "$GUSTTY_INSTALL_TEST_CASE" in
            replacement_fail) printf 'simulated swap failure\\n' >&2; exit 9 ;;
            destination_race) mkdir "$7"; printf 'occupied' > "$7/race-marker" ;;
            killed_before)
                touch "$GUSTTY_INSTALL_TEST_ROOT/publish-ready"
                while :; do sleep 0.05; done
                ;;
        esac
        /usr/bin/osascript "$@" || exit "$?"
        if [ "$GUSTTY_INSTALL_TEST_CASE" = killed_after ]; then
            touch "$GUSTTY_INSTALL_TEST_ROOT/publish-ready"
            while :; do sleep 0.05; done
        fi
        exit 0
        ;;
esac
exec /usr/bin/osascript "$@"
''')
        executable(self.tools / "ditto", '''#!/bin/sh
if [ "$GUSTTY_INSTALL_TEST_CASE" = copy_fail ]; then exit 7; fi
exec /usr/bin/ditto "$@"
''')
        for name in ("lsregister", "mdimport"):
            executable(self.tools / name, '''#!/bin/sh
printf '%s %s %s\\n' "$0" "$1" "$2" >> "$GUSTTY_INSTALL_TEST_ROOT/discovery-calls"
case "$GUSTTY_INSTALL_TEST_CASE" in
    absent) printf 'Launch Services: -10814\\n'; exit 1 ;;
    discovery_fail) printf 'simulated discovery failure\\n' >&2; exit 8 ;;
esac
''')
        for name in ("python", "python3"):
            executable(self.tools / name, '''#!/bin/sh
printf 'unexpected Python invocation\\n' >> "$GUSTTY_INSTALL_TEST_ROOT/python-called"
exit 99
''')

    def app(self, path, marker="new", identity="local.gustty.release"):
        binary = path / "Contents/MacOS/fixture"
        binary.parent.mkdir(parents=True)
        # Copy bytes only; Apple's system-file flags cannot be applied to a fixture.
        shutil.copyfile("/usr/bin/true", binary)
        binary.chmod(0o755)
        resources = path / "Contents/Resources"
        resources.mkdir()
        (resources / marker).write_text(marker)
        (path / "Contents/Info.plist").write_bytes(plistlib.dumps(dict(
            CFBundleIdentifier=identity, CFBundleExecutable="fixture", CFBundleName="Fixture",
            CFBundlePackageType="APPL", CFBundleVersion="1")))
        subprocess.run(["/usr/bin/codesign", "--force", "--sign", "-", str(path)],
                       check=True, capture_output=True, text=True)
        return path

    def nu(self, expression, scenario=""):
        result = subprocess.run([NU, "--no-config-file", "-c", expression], cwd=self.root,
                                env=dict(self.environment, GUSTTY_INSTALL_TEST_CASE=scenario),
                                capture_output=True, text=True, timeout=30)
        self.assertFalse((self.root / "python-called").exists())
        return result

    def install(self, scenario="", source=None):
        return self.nu(f'use {literal(self.helpers / "install.nu")} [install-app]; '
                       f'install-app {literal(source or self.source)} {literal(self.destination)}', scenario)

    def registrations(self, expression, scenario=""):
        return self.nu(f'use {literal(self.helpers / "app_registration.nu")} *; {expression}', scenario)

    def assert_old_intact(self):
        self.assertTrue((self.destination / "Contents/Resources/old").is_file())
        self.assertEqual(list(self.destination.parent.glob(".gustty-install-*")), [])

    def test_fresh_install_then_upgrade_removes_obsolete_resources(self):
        self.app(self.source)
        result = self.install()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertTrue((self.destination / "Contents/Resources/new").is_file())
        shutil.rmtree(self.source)
        self.app(self.source, "newer")
        result = self.install()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertTrue((self.destination / "Contents/Resources/newer").is_file())
        self.assertFalse((self.destination / "Contents/Resources/new").exists())
        self.assertEqual(list(self.destination.parent.glob(".gustty-install-*")), [])

    def test_running_app_copy_failure_and_late_launch_leave_old_installation(self):
        self.app(self.source)
        self.app(self.destination, "old")
        for scenario in ("running", "copy_fail", "starts_during_copy"):
            with self.subTest(scenario=scenario):
                (self.root / "check-count").unlink(missing_ok=True)
                result = self.install(scenario)
                self.assertNotEqual(result.returncode, 0, result.stdout)
                self.assert_old_intact()

    def test_invalid_signature_is_rejected_before_replacement(self):
        self.app(self.source)
        self.app(self.destination, "old")
        (self.source / "Contents/Resources/new").write_text("tampered")
        result = self.install()
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("codesign", result.stderr)
        self.assert_old_intact()

    def test_replacement_failure_leaves_previous_bundle_in_place(self):
        self.app(self.source)
        self.app(self.destination, "old")
        result = self.install("replacement_fail")
        self.assertNotEqual(result.returncode, 0)
        self.assert_old_intact()

    def test_killed_installer_keeps_a_complete_app_at_the_installed_path(self):
        self.app(self.source)
        self.app(self.destination, "old")
        for scenario, expected in (("killed_before", "old"), ("killed_after", "new")):
            with self.subTest(scenario=scenario):
                ready = self.root / "publish-ready"
                ready.unlink(missing_ok=True)
                expression = (f'use {literal(self.helpers / "install.nu")} [install-app]; '
                              f'install-app {literal(self.source)} {literal(self.destination)}')
                process = subprocess.Popen([NU, "--no-config-file", "-c", expression], cwd=self.root,
                                           env=dict(self.environment, GUSTTY_INSTALL_TEST_CASE=scenario),
                                           stdout=subprocess.PIPE, stderr=subprocess.PIPE, start_new_session=True)
                try:
                    deadline = time.monotonic() + 15
                    while not ready.exists() and process.poll() is None and time.monotonic() < deadline:
                        time.sleep(0.02)
                    self.assertTrue(ready.exists(), "Installer did not reach the publication boundary")
                finally:
                    # Only kill this test's new process group, including its
                    # paused command wrapper; no installed app is launched.
                    if process.poll() is None:
                        os.killpg(process.pid, signal.SIGKILL)
                    process.communicate(timeout=5)
                self.assertTrue((self.destination / f"Contents/Resources/{expected}").is_file())
                subprocess.run(["/usr/bin/codesign", "--verify", "--deep", "--strict", str(self.destination)],
                               check=True, capture_output=True)
        # A later install succeeds without needing to recover a missing app.
        result = self.install()
        self.assertEqual(result.returncode, 0, result.stderr)

    def test_new_destination_is_not_overwritten_or_used_as_a_parent(self):
        self.app(self.source)
        result = self.install("destination_race")
        self.assertNotEqual(result.returncode, 0)
        self.assertTrue((self.destination / "race-marker").is_file())
        self.assertFalse((self.destination / "Gustty.app").exists())
        self.assertEqual(list(self.destination.parent.glob(".gustty-install-*")), [])

    def test_refuses_to_replace_an_unrelated_app(self):
        self.app(self.source)
        self.app(self.destination, "old", identity="com.mitchellh.ghostty")
        result = self.install()
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("Expected a Gustty release bundle", result.stderr)
        self.assert_old_intact()

    def test_rejects_wrong_identity_same_path_and_source_symlink(self):
        self.app(self.source, identity="com.mitchellh.ghostty")
        self.app(self.destination, "old")
        result = self.install()
        self.assertIn("Expected a Gustty release bundle", result.stderr)
        result = self.install(source=self.destination)
        self.assertIn("must be different", result.stderr)
        link = self.root / "Linked.app"
        link.symlink_to(self.destination)
        result = self.install(source=link)
        self.assertIn("symbolic link", result.stderr)
        self.assert_old_intact()

    def test_rejects_existing_and_dangling_destination_symlinks(self):
        self.app(self.source)
        self.destination.parent.mkdir(parents=True)
        for target in (self.source, self.root / "missing.app"):
            with self.subTest(target=target):
                self.destination.symlink_to(target)
                result = self.install()
                self.assertNotEqual(result.returncode, 0)
                self.assertTrue(self.destination.is_symlink())
                self.destination.unlink()

    def test_discovery_skips_symlinks_nested_bundles_foreign_and_installed_apps(self):
        root = self.root / "build copies"
        expected = self.app(root / ".hidden/Gustty.app")
        self.app(expected / "Contents/Helpers/Nested.app")
        self.app(root / "Foreign.app", identity="com.mitchellh.ghostty")
        outside = self.app(self.root / "outside/Gustty.app")
        (root / "linked.app").symlink_to(outside)
        (root / "linked-directory").symlink_to(outside.parent)
        root_link = self.root / "root-link"
        root_link.symlink_to(root)
        self.app(self.destination)
        result = self.registrations(f'development-apps [{literal(root)} {literal(root)} '
                                    f'{literal(root_link)} {literal(self.destination.parent)}] | to json')
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(json.loads(result.stdout), [str(expected.resolve())])

    def test_unregister_handles_absent_entries_and_reports_other_failures(self):
        self.app(self.source)
        expression = f'unregister-builds [{literal(self.source.parent)}]'
        for scenario in ("", "absent", "discovery_fail"):
            with self.subTest(scenario=scenario):
                result = self.registrations(expression, scenario)
                self.assertEqual(result.returncode == 0, scenario != "discovery_fail", result.stderr)
                self.assertTrue(self.source.is_dir())
        self.assertEqual(len(self.calls.read_text().splitlines()), 3)

    def test_registration_errors_are_reported_without_removing_installed_app(self):
        self.app(self.destination)
        result = self.registrations(f'register-installed-app {literal(self.destination)} | to json',
                                    "discovery_fail")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIs(json.loads(result.stdout), False)
        self.assertEqual(len(self.calls.read_text().splitlines()), 2)
        self.assertTrue(self.destination.is_dir())

    def build(self, configuration="ReleaseLocal", *, status=0, action="build"):
        # Exercise the actual build wrapper and post-build registration with a
        # disposable Xcode substitute. No real desktop registrations are changed.
        compiler = self.tools / "xcodebuild"
        executable(compiler, f'#!/bin/sh\nprintf "%s\\n" "$@"\nexit {status}\n')
        wrapper = (REPO / "macos/build.nu").read_text().replace(
            "        xcodebuild\n", f"        {literal(compiler)}\n")
        path = self.repo / "macos/build.nu"
        path.write_text(wrapper)
        return subprocess.run([NU, "--no-config-file", str(path), "--configuration", configuration,
                               "--action", action], cwd=self.root, env=self.environment,
                              capture_output=True, text=True, timeout=30)

    def test_build_restores_installed_registration_without_installing(self):
        self.app(self.source)
        self.app(self.repo / "macos/build/Release/Gustty.app")
        self.app(self.destination, "old")
        for configuration, action in (("ReleaseLocal", "build"), ("ReleaseLocal", "build-for-testing"),
                                      ("Release", "build"), ("Release", "build-for-testing")):
            with self.subTest(configuration=configuration, action=action):
                source = self.repo / "macos/build" / configuration / "Gustty.app"
                self.calls.unlink(missing_ok=True)
                result = self.build(configuration, action=action)
                self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
                self.assertIn("Kept installed Gustty registered", result.stdout)
                calls = self.calls.read_text().splitlines()
                self.assertEqual(len(calls), 3)
                self.assertTrue(calls[0].endswith(f"lsregister -u {source}"))
                self.assertTrue(calls[1].endswith(f"lsregister -f {self.destination}"))
                self.assertTrue(calls[2].endswith(f"mdimport -i {self.destination}"))
                self.assert_old_intact()
                self.assertTrue((source / "Contents/Resources/new").is_file())

    def test_build_without_installed_copy_keeps_standalone_registration(self):
        self.app(self.source)
        result = self.build()
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertFalse(self.calls.exists())

    def test_build_recreates_only_legacy_products_and_preserves_neighboring_files(self):
        self.app(self.destination, "old")
        plugin = self.source.parent / "DockTilePlugin.plugin"
        neighbors = [self.repo / "macos/build/gustty/logs/keep.log",
                     self.repo / "macos/build/Debug/keep.txt",
                     self.source.parent / "keep.txt"]
        for path in neighbors:
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_text("keep")
        app_icon = "Gustty.app/Contents/Resources/Ghostty.icns"
        embedded_catalog = "Gustty.app/Contents/PlugIns/DockTilePlugin.plugin/Contents/Resources/Assets.car"
        plugin_catalog = "DockTilePlugin.plugin/Contents/Resources/Assets.car"
        for legacy, action, rebuild in ((None, "build", False), (app_icon, "build", True),
                                        (embedded_catalog, "build-for-testing", True),
                                        (plugin_catalog, "archive", True), (app_icon, "test", True),
                                        (app_icon, "test-without-building", False),
                                        (app_icon, "clean", False)):
            with self.subTest(legacy=legacy, action=action):
                for product in (self.source, plugin):
                    if product.exists():
                        shutil.rmtree(product)
                    self.app(product)
                if legacy:
                    stale = self.source.parent / legacy
                    stale.parent.mkdir(parents=True, exist_ok=True)
                    stale.write_bytes(b"old artwork")
                result = self.build(action=action)
                self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
                self.assertEqual(self.source.exists(), not rebuild)
                self.assertEqual(plugin.exists(), not rebuild)
                self.assertEqual(result.stdout.splitlines().count("clean"), int(action == "clean"))
                for path in neighbors:
                    self.assertEqual(path.read_text(), "keep")
                self.assert_old_intact()

    def test_build_does_not_change_registration_for_other_identities(self):
        self.app(self.destination, "old")
        for configuration, identity in (("Debug", "local.gustty.debug"),
                                        ("Release", "local.gustty.isolated.fixture"),
                                        ("ReleaseLocal", "local.gustty.i1tests.fixture")):
            with self.subTest(configuration=configuration):
                self.app(self.repo / "macos/build" / configuration / "Gustty.app", identity=identity)
                result = self.build(configuration)
                self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
                self.assertFalse(self.calls.exists())

    def test_build_failure_keeps_exit_status_and_skips_registration(self):
        self.app(self.source)
        self.app(self.destination, "old")
        result = self.build(status=7)
        self.assertEqual(result.returncode, 7, result.stdout + result.stderr)
        self.assertFalse(self.calls.exists())
        self.assert_old_intact()

    def test_post_build_registration_failure_does_not_fail_compilation(self):
        self.app(self.source)
        self.app(self.destination, "old")
        self.environment["GUSTTY_INSTALL_TEST_CASE"] = "discovery_fail"
        result = self.build()
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertIn("Could not preserve installed app discovery", result.stderr)
        self.assert_old_intact()

    def test_preserve_registration_ignores_installed_path_and_symlinks(self):
        self.app(self.destination, "old")
        link = self.root / "Link.app"
        link.symlink_to(self.destination)
        for path in (self.destination, link):
            result = self.registrations(f'preserve-installed-registration {literal(path)}')
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertFalse(self.calls.exists())

    def test_list_accepts_repeated_extra_roots_without_registration(self):
        first = self.app(self.root / "one/A.app")
        second = self.app(self.root / "two/B.app")
        command = [NU, "--no-config-file", str(self.helpers / "app_registration.nu")]
        result = subprocess.run(command + ["--list", "--extra-build-root", str(first.parent),
                                "--extra-build-root", str(second.parent)], cwd=self.root,
                                env=self.environment, capture_output=True, text=True, timeout=30)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(result.stdout.splitlines(), sorted([str(first.resolve()), str(second.resolve())]))
        self.assertFalse(self.calls.exists())

    def test_archive_build_install_wiring_runs_without_python_or_git(self):
        self.app(self.source)
        self.app(self.destination, "old")
        shutil.copy2(REPO / "macos/gustty/build.sh", self.helpers / "build.sh")
        executable(self.tools / "git", "#!/bin/sh\nexit 127\n")
        executable(self.tools / "zig", "#!/bin/sh\nexit 0\n")
        # The build fixture accepts the real wrapper's flags without invoking Xcode.
        executable(self.repo / "macos/build.nu", "#!/usr/bin/env nu\ndef --wrapped main [...args: string] { }\n")
        result = subprocess.run(["/bin/bash", str(self.helpers / "build.sh"), "--release", "--install"],
                                cwd=self.root, env=self.environment, capture_output=True, text=True, timeout=30)
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertIn("Installed:", result.stdout)
        logs = self.repo / "macos/build/gustty/logs/ReleaseLocal"
        self.assertEqual((logs / "revision.txt").read_text(), "unknown\n")
        self.assertEqual((logs / "source-status.txt").read_text(), "")
        self.assertFalse((self.root / "python-called").exists())
        self.assertTrue((self.destination / "Contents/Resources/new").is_file())
        self.assertFalse((self.destination / "Contents/Resources/old").exists())

    def test_invalid_registration_arguments_have_no_side_effects(self):
        command = [NU, "--no-config-file", str(self.helpers / "app_registration.nu")]
        for args in (["--extra-build-root"], ["--extra-build-root", "--list"], ["--unknown"]):
            with self.subTest(args=args):
                result = subprocess.run(command + args, cwd=self.root, env=self.environment,
                                        capture_output=True, text=True, timeout=30)
                self.assertEqual(result.returncode, 2, result.stdout + result.stderr)
        result = subprocess.run(command + ["--help"], cwd=self.root, env=self.environment,
                                capture_output=True, text=True, timeout=30)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertFalse(self.calls.exists())


if __name__ == "__main__":
    if NU is None:
        raise SystemExit("Nushell is required for installer checks")
    unittest.main()
