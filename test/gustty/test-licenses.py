#!/usr/bin/env python3
"""Offline regression checks for notice drift and release-source packaging."""

import importlib.util
import json
from pathlib import Path
import plistlib
import shutil
import subprocess
import sys
import tarfile
import tempfile
import unittest
from unittest.mock import patch


REPO = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(REPO / "macos/gustty"))
import licenses  # noqa: E402

spec = importlib.util.spec_from_file_location("package_source", REPO / "macos/gustty/package-source.py")
packaging = importlib.util.module_from_spec(spec)
spec.loader.exec_module(packaging)


class NoticeTests(unittest.TestCase):
    def setUp(self):
        self.temporary = tempfile.TemporaryDirectory(prefix="gustty-notices-test-")
        self.addCleanup(self.temporary.cleanup)
        self.repo = Path(self.temporary.name) / "source"
        self.root = self.repo / licenses.RESOURCE
        shutil.copytree(REPO / licenses.RESOURCE, self.root)
        self.manifest = json.loads((self.root / "manifest.json").read_text())
        paths = set(self.manifest["reviewed_inputs"])
        for component in self.manifest["components"]:
            for notice in component["notices"]:
                if "repo_path" in notice["origin"]:
                    paths.add(notice["origin"]["repo_path"])
        for name in paths:
            target = self.repo / name
            target.parent.mkdir(parents=True, exist_ok=True)
            shutil.copyfile(REPO / name, target)

    def test_reviewed_source_passes_without_git_or_dependency_cache(self):
        licenses.check(self.repo)

    def test_changed_pin_requires_review(self):
        with (self.repo / "build.zig.zon").open("a") as stream:
            stream.write("\n// new dependency\n")
        with self.assertRaisesRegex(RuntimeError, "review needed"):
            licenses.check(self.repo)

    def test_added_wrapper_requires_review(self):
        path = self.repo / "pkg/new-library/build.zig.zon"
        path.parent.mkdir(parents=True)
        path.write_text(".{}\n")
        with self.assertRaisesRegex(RuntimeError, "input files changed"):
            licenses.check(self.repo)

    def test_notice_tampering_is_rejected(self):
        (self.root / "notices/Ghostty/LICENSE").write_text("missing copyright\n")
        with self.assertRaisesRegex(RuntimeError, "checksum mismatch"):
            licenses.check(self.repo)

    def test_root_license_change_cannot_leave_stale_copy(self):
        (self.repo / "LICENSE").write_text("new copyright\n")
        with self.assertRaisesRegex(RuntimeError, "differs from its source"):
            licenses.check(self.repo)

    def test_missing_or_stale_combined_notice_is_rejected(self):
        (self.root / "ThirdPartyNotices.txt").write_text("old notices\n")
        with self.assertRaisesRegex(RuntimeError, "--render"):
            licenses.check(self.repo)

    def test_app_resource_comparison_catches_missing_and_stale_notices(self):
        app = self.repo / "Gustty.app"
        bundled = app / "Contents/Resources/GusttyLicenses"
        shutil.copytree(self.root, bundled)
        licenses.check(self.repo, app=app)
        target = bundled / "notices/Ghostty/LICENSE"
        original = target.read_bytes()
        target.write_bytes(original + b"changed")
        with self.assertRaisesRegex(RuntimeError, "stale or altered"):
            licenses.check(self.repo, app=app)
        target.unlink()
        with self.assertRaisesRegex(RuntimeError, "resource set differs"):
            licenses.check(self.repo, app=app)

    def test_notice_paths_cannot_escape_resource_directory(self):
        self.manifest["components"][0]["notices"][0]["path"] = "../LICENSE"
        (self.root / "manifest.json").write_text(json.dumps(self.manifest))
        with self.assertRaisesRegex(RuntimeError, "Invalid notice path"):
            licenses.check(self.repo)


class SourceTests(unittest.TestCase):
    def setUp(self):
        self.temporary = tempfile.TemporaryDirectory(prefix="gustty-source-test-")
        self.addCleanup(self.temporary.cleanup)
        self.base = Path(self.temporary.name)
        self.repo = self.base / "repo"
        self.repo.mkdir()

    def git(self, *args):
        return subprocess.check_output(["git", "-c", "core.hooksPath=/dev/null",
                                        "-c", "commit.gpgsign=false",
                                        "-c", "user.name=Source Test", "-c", "user.email=test@example.invalid",
                                        *args], cwd=self.repo, stderr=subprocess.DEVNULL)

    def init_repo(self):
        self.git("init", "--quiet")
        (self.repo / "source.txt").write_text("committed source\n")
        (self.repo / ".gitignore").write_text("private.txt\n")
        self.git("add", "source.txt", ".gitignore")
        self.git("commit", "--quiet", "-m", "fixture")
        return self.git("rev-parse", "HEAD").decode().strip()

    def test_git_export_contains_committed_source_only_and_is_reproducible(self):
        revision = self.init_repo()
        (self.repo / "private.txt").write_text("private ignored data")
        (self.repo / "untracked.txt").write_text("private untracked data")
        (self.repo / "source.txt").write_text("uncommitted edit")
        first, second = self.base / "one.tgz", self.base / "two.tgz"
        for archive in (first, second):
            packaging.write_archive(archive, lambda tar, work:
                                    packaging.add_git_tree(tar, self.repo, revision, "source", work))
        self.assertEqual(first.read_bytes(), second.read_bytes())
        with tarfile.open(first) as archive:
            self.assertEqual(set(archive.getnames()), {"source/source.txt", "source/.gitignore"})
            self.assertEqual(archive.extractfile("source/source.txt").read(), b"committed source\n")
        with self.assertRaisesRegex(RuntimeError, "overwrite"):
            packaging.write_archive(first, lambda *_: None)

    def test_failed_export_leaves_no_partial_archive(self):
        archive = self.base / "failed.tgz"
        def fail(tar, _):
            packaging.add_bytes(tar, "source/partial", b"partial")
            raise RuntimeError("failed verification")
        with self.assertRaisesRegex(RuntimeError, "failed verification"):
            packaging.write_archive(archive, fail)
        self.assertFalse(archive.exists())
        self.assertEqual(list(self.base.iterdir()), [self.repo])

    def test_package_symlink_cannot_include_outside_files(self):
        private = self.base / "private"
        private.write_text("private")
        (self.repo / "link").symlink_to(private)
        with self.assertRaisesRegex(RuntimeError, "escapes package"):
            packaging.write_archive(self.base / "bad.tgz", lambda tar, _:
                                    packaging.add_tree(tar, self.repo, "source"))

    def test_modified_cached_source_is_rejected(self):
        actual = self.base / "actual"
        actual.mkdir()
        (self.repo / "library.c").write_text("original")
        (actual / "library.c").write_text("original")
        packaging.compare_trees(self.repo, actual)
        (actual / "library.c").write_text("changed")
        with self.assertRaisesRegex(RuntimeError, "differs from pinned source"):
            packaging.compare_trees(self.repo, actual)

    def test_release_rejects_dirty_or_mismatched_app_sources(self):
        revision = self.init_repo()
        logs = self.base / "logs"
        logs.mkdir()
        (logs / "revision.txt").write_text(revision)
        (logs / "source-status.txt").write_text("")
        (logs / "build-number.txt").write_text("20260101.010101")
        app = self.base / "Gustty.app"
        (app / "Contents").mkdir(parents=True)
        info = {"GhosttyCommit": revision[:9], "CFBundleIdentifier": "local.gustty.release",
                "CFBundleExecutable": "gustty", "CFBundleVersion": "20260101.010101"}
        (app / "Contents/Info.plist").write_bytes(plistlib.dumps(info))
        original_run = packaging.run
        def run(command, cwd):
            return b"" if command[0] == "/usr/bin/codesign" else original_run(command, cwd)
        # Signature and resource checks are exercised against a real app by test-app-build.py.
        with patch.object(packaging, "run", side_effect=run), patch.object(licenses, "check_bundle"):
            self.assertEqual(packaging.clean_revision(self.repo, app, logs), (revision, info))
            (logs / "source-status.txt").write_text(" M source.txt")
            with self.assertRaisesRegex(RuntimeError, "dirty checkout"):
                packaging.clean_revision(self.repo, app, logs)
            (logs / "source-status.txt").write_text("")
            (logs / "revision.txt").write_text("0" * 40)
            with self.assertRaisesRegex(RuntimeError, "different revision"):
                packaging.clean_revision(self.repo, app, logs)
            (logs / "revision.txt").write_text(revision)
            info["CFBundleVersion"] = "20260102.010101"
            (app / "Contents/Info.plist").write_bytes(plistlib.dumps(info))
            with self.assertRaisesRegex(RuntimeError, "build number differs"):
                packaging.clean_revision(self.repo, app, logs)
            (self.repo / "untracked.txt").write_text("new source")
            with self.assertRaisesRegex(RuntimeError, "Commit or set aside"):
                packaging.clean_revision(self.repo, app, logs)


if __name__ == "__main__":
    unittest.main()
