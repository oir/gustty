#!/usr/bin/env python3
"""Check archive/checkout build metadata with substitute Zig and Xcode commands."""

import json
import os
from pathlib import Path
import runpy
import shlex
import shutil
import subprocess
import tempfile
import unittest


REPO = Path(__file__).resolve().parents[2]
GIT = shutil.which("git")
NU = shutil.which("nu")
CHECK_COMMIT = runpy.run_path(str(REPO / "test/gustty/test-app-build.py"))["check_commit"]


def executable(path, text):
    path.write_text(text)
    path.chmod(0o755)


class SourceBuildTests(unittest.TestCase):
    def setUp(self):
        temporary = tempfile.TemporaryDirectory(prefix="gustty-source-build-")
        self.addCleanup(temporary.cleanup)
        self.root = Path(temporary.name).resolve()
        self.repo = self.root / "source with spaces"
        self.tools = self.root / "tools"
        self.tools.mkdir()
        (self.repo / "macos/gustty").mkdir(parents=True)
        shutil.copy2(REPO / "macos/gustty/build.sh", self.repo / "macos/gustty/build.sh")
        shutil.copy2(REPO / "macos/gustty/app_registration.nu", self.repo / "macos/gustty/app_registration.nu")
        # Run the actual Nushell argument/metadata path, substituting only Xcode.
        script = (REPO / "macos/build.nu").read_text().replace(
            "        xcodebuild\n", f"        {json.dumps(str(self.tools / 'xcodebuild'))}\n")
        executable(self.repo / "macos/build.nu", script)
        executable(self.tools / "xcodebuild", '#!/bin/sh\nprintf "%s\\n" "$@"\n')
        # Observe the same Git discovery boundary used by upstream's core build.
        executable(self.tools / "zig", '#!/bin/sh\ngit rev-parse --show-toplevel 2>/dev/null > '
                   + shlex.quote(str(self.root / "core-git-root")) + '\nexit 0\n')
        for command in ("dirname", "mkdir", "tee", "uname", "env", "nu", "git"):
            (self.tools / command).symlink_to(shutil.which(command))
        self.environment = dict(os.environ, PATH=str(self.tools))
        for key in ("GIT_DIR", "GIT_WORK_TREE", "GIT_INDEX_FILE", "GIT_CEILING_DIRECTORIES"):
            self.environment.pop(key, None)

    def git(self, *args, cwd=None):
        return subprocess.check_output([GIT, *args], cwd=cwd or self.repo,
                                       env=self.environment, text=True).strip()

    def initialize(self, directory):
        self.git("init", "-q", str(directory))
        self.git("add", ".", cwd=directory)
        self.git("-c", "user.name=Build Test", "-c", "user.email=build-test@example.invalid",
                 "-c", "commit.gpgsign=false", "commit", "-qm", "fixture", cwd=directory)

    def build(self, commit):
        result = subprocess.run(["/bin/bash", str(self.repo / "macos/gustty/build.sh"), "--release"],
                                cwd=self.root, env=self.environment, capture_output=True, text=True, timeout=30)
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertIn("GUSTTY_BUILD_COMMIT=" + commit + "\n", result.stdout)
        logs = self.repo / "macos/build/gustty/logs/ReleaseLocal"
        CHECK_COMMIT(commit, (logs / "revision.txt").read_text().strip(),
                     bool((logs / "source-status.txt").read_text().strip()))
        return logs

    def test_archive_without_git_executable(self):
        (self.tools / "git").unlink()
        self.build("unknown")

    def test_archive_inside_repository_does_not_borrow_parent_revision(self):
        self.initialize(self.root)
        self.build("unknown")
        self.assertEqual((self.root / "core-git-root").read_text(), "")

    def test_clean_and_dirty_checkout_keep_commit_and_suffix(self):
        (self.repo / ".gitignore").write_text("macos/build/\n")
        self.initialize(self.repo)
        revision = self.git("rev-parse", "--short=9", "HEAD")
        self.build(revision)
        self.assertEqual((self.root / "core-git-root").read_text().strip(), str(self.repo))
        (self.repo / "uncommitted.txt").write_text("edit")
        self.build(revision + "-dirty")

    def test_worktree_git_file_keeps_commit(self):
        (self.repo / ".gitignore").write_text("macos/build/\n")
        self.initialize(self.repo)
        revision = self.git("rev-parse", "--short=9", "HEAD")
        worktree = self.root / "worktree"
        self.git("worktree", "add", "--quiet", "--detach", str(worktree))
        self.repo = worktree
        self.assertTrue((self.repo / ".git").is_file())
        self.build(revision)

    def test_checkout_with_unavailable_git_uses_unknown(self):
        (self.repo / ".gitignore").write_text("macos/build/\n")
        self.initialize(self.repo)
        (self.tools / "git").unlink()
        self.build("unknown")

    def test_compilation_failure_still_fails_the_wrapper(self):
        executable(self.tools / "xcodebuild", "#!/bin/sh\nexit 23\n")
        result = subprocess.run(["/bin/bash", str(self.repo / "macos/gustty/build.sh")],
                                cwd=self.root, env=self.environment, capture_output=True, text=True, timeout=30)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("GUSTTY BUILD FAILED", result.stderr)

    def test_portable_validator_accepts_unique_abbreviations_and_rejects_mismatches(self):
        revision = "0123456789abcdef" * 2 + "01234567"
        for commit, dirty in [(revision[:9], False), (revision[:12], False), (revision[:9] + "-dirty", True)]:
            CHECK_COMMIT(commit, revision, dirty)
        for commit, recorded, dirty in [
            ("unknown", revision, False), (revision[:9], "unknown", False),
            ("deadbeef0", revision, False), (revision[:8], revision, False),
            (revision[:9] + "-dirty", revision, False), (revision[:9], revision, True),
            (revision[:9], "not-a-revision", False),
        ]:
            with self.subTest(commit=commit, recorded=recorded, dirty=dirty), self.assertRaises(RuntimeError):
                CHECK_COMMIT(commit, recorded, dirty)


if __name__ == "__main__":
    if GIT is None or NU is None:
        raise SystemExit("Git and Nushell are required for the source-build regression fixtures")
    unittest.main()
