#!/usr/bin/env python3
"""Check Gustty's reviewed notices; optionally render or verify an app bundle.

Maintainer/release validation only. Normal builds copy the committed resources
through Xcode and do not run Python or download license files.
"""

import argparse
import hashlib
import json
from pathlib import Path
import sys


REPO = Path(__file__).resolve().parents[2]
RESOURCE = Path("macos/Resources/GusttyLicenses")
SPM_LOCK = Path("macos/Ghostty.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved")


def sha256(path):
    digest = hashlib.sha256()
    with path.open("rb") as stream:
        for block in iter(lambda: stream.read(1024 * 1024), b""):
            digest.update(block)
    return digest.hexdigest()


def require(condition, message):
    if not condition:
        raise RuntimeError(message)


def resource_file(root, relative):
    path = root / relative
    require(not Path(relative).is_absolute() and ".." not in Path(relative).parts,
            f"Invalid notice path: {relative}")
    require(path.is_file() and not path.is_symlink(), f"Missing or symlinked notice: {path}")
    return path


def render(root, manifest):
    parts = [(root / "README.txt").read_text().rstrip(), "\nContents\n--------"]
    for component in manifest["components"]:
        parts.append(component["name"])
    for component in manifest["components"]:
        parts.extend(["\n" + "=" * 76, component["name"], "=" * 76])
        for key, value in component["source"].items():
            parts.append(f"{key}: {value}")
        if component["note"]:
            parts.append("\n" + component["note"])
        for notice in component["notices"]:
            parts.extend(["\n--- " + notice["path"] + " ---\n",
                          resource_file(root, notice["path"]).read_text().rstrip()])
    return "\n".join(parts) + "\n"


def check(repo=REPO, *, write=False, app=None):
    root = repo / RESOURCE
    manifest = json.loads((root / "manifest.json").read_text())
    require(manifest["schema"] == 1, "Unsupported notice manifest schema")
    # Include the file set, so adding a dependency wrapper also requires review.
    expected = {"build.zig", "build.zig.zon", "deps/packages.json",
                "src/font/embedded.zig", str(SPM_LOCK)}
    expected.update(str(p.relative_to(repo)) for p in (repo / "pkg").rglob("build.zig"))
    expected.update(str(p.relative_to(repo)) for p in (repo / "pkg").rglob("build.zig.zon"))
    expected.update(str(p.relative_to(repo)) for p in (repo / "src/build").glob("*.zig"))
    require(set(manifest["reviewed_inputs"]) == expected,
            "Dependency/build input files changed; review the notice inventory.")
    for name, digest in manifest["reviewed_inputs"].items():
        require(sha256(repo / name) == digest,
                f"Licensing review needed after changing {name}; do not just refresh its hash.")
    packages = json.loads((repo / "deps/packages.json").read_text())
    names, files = set(), set()
    for component in manifest["components"]:
        require(component["name"] not in names, "Duplicate component: " + component["name"])
        names.add(component["name"])
        source = component["source"]
        if "zig_hash" in source:
            package = packages.get(source["zig_hash"])
            require(package is not None and package["url"] == source["url"],
                    "Stale dependency source: " + component["name"])
        require(component["notices"], "Component has no notices: " + component["name"])
        for notice in component["notices"]:
            file = resource_file(root, notice["path"])
            require(notice["path"] not in files, "Duplicate notice: " + notice["path"])
            files.add(notice["path"])
            require(sha256(file) == notice["sha256"], "Notice checksum mismatch: " + str(file))
            origin = notice["origin"]
            if "repo_path" in origin and "excerpt" not in origin:
                require(file.read_bytes() == (repo / origin["repo_path"]).read_bytes(),
                        "Notice differs from its source: " + str(file))
    require(files == {str(p.relative_to(root)) for p in (root / "notices").rglob("*") if p.is_file()},
            "Unlisted or missing notice files")
    combined = root / "ThirdPartyNotices.txt"
    text = render(root, manifest)
    if write:
        combined.write_text(text)
    else:
        require(combined.read_text() == text, "Run python3 macos/gustty/licenses.py --render")
    if app is not None:
        check_bundle(root, app)
    return manifest


def check_bundle(root, app):
    bundled = app / "Contents/Resources/GusttyLicenses"
    expected = {str(p.relative_to(root)) for p in root.rglob("*") if p.is_file()}
    actual = {str(p.relative_to(bundled)) for p in bundled.rglob("*") if p.is_file()}
    require(actual == expected, "App license resource set differs from the reviewed bundle")
    for name in sorted(expected):
        require(resource_file(bundled, name).read_bytes() == (root / name).read_bytes(),
                "App contains a stale or altered notice: " + name)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--render", action="store_true", help="regenerate the combined notice after review")
    parser.add_argument("--app", type=Path, help="also compare every notice in a built app")
    args = parser.parse_args()
    try:
        manifest = check(write=args.render, app=args.app)
    except (OSError, ValueError, KeyError, RuntimeError) as error:
        parser.exit(1, f"License validation failed: {error}\n")
    print(f"License validation passed: {len(manifest['components'])} components.")


if __name__ == "__main__":
    main()
