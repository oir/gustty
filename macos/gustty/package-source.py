#!/usr/bin/env python3
"""Prepare source archives to accompany a Gustty binary (never publishes them).

Requires Python 3, Git and the pinned Zig. Downloads are explicit: run
fetch-deps.py first and provide a local Sparkle checkout at its pinned revision.
Normal build/install commands do not invoke this release tool.
"""

import argparse
import gzip
import importlib.util
import io
import json
import os
from pathlib import Path
import plistlib
import subprocess
import tarfile
import tempfile

import licenses


REPO = Path(__file__).resolve().parents[2]
require = licenses.require
sha256 = licenses.sha256


def run(args, cwd):
    return subprocess.run(args, cwd=cwd, check=True, capture_output=True).stdout


def clean_revision(repo, app, logs):
    require((repo / ".git").exists(), "Creating a release requires a Git checkout; rebuilding an archive does not.")
    revision = run(["git", "rev-parse", "HEAD"], repo).decode().strip()
    status = run(["git", "status", "--porcelain", "--untracked-files=all"], repo).decode()
    require(not status, "Commit or set aside source changes before pairing a release with its source.")
    require((logs / "revision.txt").read_text().strip() == revision,
            "The app was built from a different revision; rebuild it first.")
    require(not (logs / "source-status.txt").read_text().strip(),
            "The app was built from a dirty checkout; rebuild from the clean release revision.")
    info = plistlib.loads((app / "Contents/Info.plist").read_bytes())
    commit = info.get("GhosttyCommit", "")
    require(len(commit) >= 9 and revision.startswith(commit), "About commit does not match the source revision.")
    require(info.get("CFBundleIdentifier") == "local.gustty.release", "Expected a ReleaseLocal Gustty app.")
    require(info.get("CFBundleExecutable") == "gustty", "Unexpected app executable.")
    require((logs / "build-number.txt").read_text().strip() == info.get("CFBundleVersion"),
            "App build number differs from its validated build logs.")
    licenses.check_bundle(repo / licenses.RESOURCE, app)
    run(["/usr/bin/codesign", "--verify", "--deep", "--strict", str(app)], repo)
    return revision, info


def normalized(info):
    info.uid = info.gid = 0
    info.uname = info.gname = ""
    info.mtime = 0
    info.pax_headers = {}
    info.mode = 0o755 if info.isdir() or info.mode & 0o111 else 0o644
    require(info.isfile() or info.isdir() or info.issym(), "Unsupported archive entry: " + info.name)
    return info


def add_bytes(archive, name, data):
    info = tarfile.TarInfo(name)
    info.size = len(data)
    archive.addfile(normalized(info), io.BytesIO(data))


def add_tree(archive, root, prefix):
    # Never follow package links into a maintainer's home or another checkout.
    for file in sorted(root.rglob("*")):
        if file.is_symlink():
            require(file.resolve().is_relative_to(root.resolve()), "Source symlink escapes package: " + str(file))
            require(not os.path.isabs(os.readlink(file)), "Absolute source symlink: " + str(file))
        archive.add(file, arcname=prefix + "/" + str(file.relative_to(root)),
                    recursive=False, filter=normalized)


def add_git_tree(archive, checkout, revision, prefix, work):
    # git archive exports committed files only, even if a checkout has local edits.
    entries = run(["git", "ls-tree", "-r", revision], checkout).decode().splitlines()
    require(not any(line.startswith("160000 ") for line in entries),
            "Source contains submodules; add their pinned sources before packaging.")
    exported = work / "git-source.tar"
    with exported.open("wb") as output:
        subprocess.run(["git", "archive", "--format=tar", revision], cwd=checkout,
                       stdout=output, check=True)
    with tarfile.open(exported) as source:
        for member in source:
            name = Path(member.name)
            require(not name.is_absolute() and ".." not in name.parts, "Unsafe Git archive path")
            require(member.name != ".git" and not member.name.startswith(".git/"), "Git metadata in source")
            if member.issym():
                target = Path(os.path.normpath(str(name.parent / member.linkname)))
                require(not target.is_absolute() and ".." not in target.parts, "Escaping source symlink")
            data = source.extractfile(member) if member.isfile() else None
            member.name = prefix + "/" + member.name
            archive.addfile(normalized(member), data)
    exported.unlink()


def write_archive(path, populate):
    # Only rename a complete archive into place; never leave a partial release.
    require(not path.exists(), "Refusing to overwrite " + str(path))
    with tempfile.TemporaryDirectory(prefix=".gustty-package-", dir=path.parent) as directory:
        work = Path(directory)
        pending = work / "archive.tar.gz"
        with pending.open("wb") as raw, gzip.GzipFile(fileobj=raw, mode="wb", filename="", mtime=0) as zipped:
            with tarfile.open(fileobj=zipped, mode="w|") as archive:
                populate(archive, work)
        os.replace(pending, path)


def compare_trees(expected, actual):
    def inventory(root):
        result = {}
        for file in root.rglob("*"):
            if file.is_symlink():
                value = ("link", os.readlink(file))
            elif file.is_file():
                value = ("file", sha256(file), bool(file.stat().st_mode & 0o111))
            else:
                continue
            result[str(file.relative_to(root))] = value
        return result
    require(inventory(expected) == inventory(actual),
            f"Build package differs from pinned source: {actual}. Rebuild with a fresh package tree.")


def dependency_bundle(repo, cache, sparkle, output, *, check_build_packages=False):
    packages = json.loads((repo / "deps/packages.json").read_text())
    components = json.loads((repo / licenses.RESOURCE / "manifest.json").read_text())["components"]
    pins = json.loads((repo / licenses.SPM_LOCK).read_text())["pins"]
    require(len(pins) == 1 and pins[0]["identity"] == "sparkle", "Review new Swift dependencies before release.")
    pin = pins[0]
    revision = pin["state"]["revision"]
    require(run(["git", "rev-parse", "HEAD"], sparkle).decode().strip() == revision,
            "Sparkle checkout is not at the pinned revision.")
    require(run(["git", "show", revision + ":LICENSE"], sparkle) ==
            (repo / licenses.RESOURCE / "notices/Sparkle/LICENSE").read_bytes(),
            "Sparkle notice differs from the pinned framework source.")
    # Re-hash imported packages using Zig, not directory names or compressed-file hashes.
    spec = importlib.util.spec_from_file_location("gustty_fetch", repo / "macos/gustty/fetch-deps.py")
    fetch = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(fetch)
    records = []

    def populate(archive, work):
        for number, (package_hash, package) in enumerate(sorted(packages.items()), 1):
            source = cache / "p" / (package_hash + ".tar.gz")
            require(source.is_file() and not source.is_symlink(),
                    f"Missing cached source {package['name']}; run fetch-deps.py --archives.")
            print(f"[{number}/{len(packages)}] Verifying source: {package['name']}", flush=True)
            with tempfile.TemporaryDirectory(prefix="verify-", dir=work) as directory:
                verify = Path(directory)
                fetch.import_archive(source, package_hash, work / "zig-verify-cache", verify)
                tree = verify / "zig-pkg" / package_hash
                require(tree.is_dir(), "Zig did not produce verified source for " + package_hash)
                for component in components:
                    if component["source"].get("zig_hash") != package_hash:
                        continue
                    for notice in component["notices"]:
                        origin = notice["origin"]
                        if "package_path" in origin and "excerpt" not in origin:
                            require((tree / origin["package_path"]).read_bytes() ==
                                    (repo / licenses.RESOURCE / notice["path"]).read_bytes(),
                                    "Notice differs from verified source: " + notice["path"])
                actual = repo / "zig-pkg" / package_hash
                if check_build_packages and actual.exists():
                    compare_trees(tree, actual)
                add_tree(archive, tree, "gustty-dependencies/zig-pkg/" + package_hash)
            records.append({"name": package["name"], "url": package["url"], "zig_hash": package_hash})
        add_git_tree(archive, sparkle, revision, "gustty-dependencies/Sparkle", work)
        inventory = {"schema": 1, "packages_json_sha256": sha256(repo / "deps/packages.json"),
                     "packages": records, "sparkle": pin}
        add_bytes(archive, "gustty-dependencies/sources.json",
                  (json.dumps(inventory, indent=2) + "\n").encode())
        add_bytes(archive, "gustty-dependencies/README.txt", (
            "Matching dependency sources for Gustty.\n\n"
            "Copy zig-pkg into the matching Gustty source directory before building.\n"
            "Sparkle/ contains the pinned framework source. Xcode normally fetches\n"
            "the package at the same pin; an entirely offline Xcode build needs a\n"
            "local package override and its Sparkle framework build.\n"
            "See macos/gustty/RELEASING.md in the matching Gustty source archive\n"
            "for build requirements and modifying/relinking libintl or z2d.\n"
            "This archive includes all packages in deps/packages.json, including\n"
            "platform-specific and build-only sources, not just linked libraries.\n"
        ).encode())
    write_archive(output, populate)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    mode = parser.add_mutually_exclusive_group(required=True)
    mode.add_argument("--app", type=Path, help="pair a validated ReleaseLocal build with clean committed source")
    mode.add_argument("--dependencies-only", action="store_true", help="prepare/check dependency sources without an app")
    parser.add_argument("--sparkle-checkout", type=Path, required=True, help="SPM checkout at Package.resolved's pin")
    parser.add_argument("--cache", type=Path, default=REPO / "macos/build/gustty/zig-global-cache")
    parser.add_argument("--output", type=Path, required=True, help="new output directory; nothing is uploaded")
    args = parser.parse_args()
    try:
        licenses.check()
        required_zig = json.loads((REPO / licenses.RESOURCE / "manifest.json").read_text())
        required_zig = next(c["source"]["version"] for c in required_zig["components"] if c["name"] == "Zig")
        require(run(["zig", "version"], REPO).decode().strip() == required_zig, "Use the reviewed Zig version: " + required_zig)
        revision, info = None, None
        logs = REPO / "macos/build/gustty/logs/ReleaseLocal"
        if args.app:
            revision, info = clean_revision(REPO, args.app.resolve(), logs)
        output = args.output.resolve()
        require(not output.exists(), "Choose a new output directory; existing releases are never overwritten.")
        output.parent.mkdir(parents=True, exist_ok=True)
        # A failed preparation leaves no apparently complete release directory.
        with tempfile.TemporaryDirectory(prefix=".gustty-release-", dir=output.parent) as directory:
            work = Path(directory) / "artifacts"
            work.mkdir()
            deps = work / "gustty-dependencies.tar.gz"
            dependency_bundle(REPO, args.cache.resolve(), args.sparkle_checkout.resolve(), deps,
                              check_build_packages=bool(args.app))
            result = {"schema": 1, "archives": {deps.name: sha256(deps)}}
            if revision:
                source = work / f"gustty-source-{revision}.tar.gz"
                prefix = f"gustty-source-{revision}"
                write_archive(source, lambda archive, temp: add_git_tree(archive, REPO, revision, prefix, temp))
                # Recheck after archiving, so a concurrent edit/build cannot pair mismatched files.
                require(clean_revision(REPO, args.app.resolve(), logs) == (revision, info),
                        "Source or app changed during packaging.")
                result.update(commit=revision, build=info["CFBundleVersion"],
                              executable_sha256=sha256(args.app / "Contents/MacOS/gustty"))
                result["archives"][source.name] = sha256(source)
            (work / "release.json").write_text(json.dumps(result, indent=2) + "\n")
            # work is temporary; create the final directory only when everything passed.
            os.rename(work, output)
        print(f"Prepared source materials: {output}\nNothing was published.")
    except (OSError, ValueError, KeyError, RuntimeError, subprocess.SubprocessError) as error:
        if isinstance(error, subprocess.CalledProcessError) and error.stderr:
            print(error.stderr.decode() if isinstance(error.stderr, bytes) else error.stderr)
        parser.exit(1, f"Source packaging failed: {error}\n")


if __name__ == "__main__":
    main()
