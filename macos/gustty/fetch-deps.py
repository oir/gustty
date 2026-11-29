#!/usr/bin/env python3
"""Populate Zig's cache using macOS curl and Ghostty's pinned package hashes."""

import argparse
import json
import os
from pathlib import Path
import re
import subprocess
import sys
import tempfile
from urllib.parse import urlsplit


def import_archive(archive, expected_hash, cache_dir, work_dir):
    # Zig hashes the package contents, which is different from hashing the
    # compressed download. Do not use the Nix hashes in packages.json here.
    # Zig 0.17.1's fetch without --save can recompress an extra archive root.
    # Import into a throwaway project so its local package storage is enabled;
    # this also creates the correctly normalized global-cache archive.
    work_dir = Path(work_dir)
    (work_dir / "build.zig").write_text('pub fn build(_: *@import("std").Build) void {}\n')
    manifest = work_dir / "build.zig.zon"
    manifest.write_text(
        '.{ .name = .fetch_shim, .version = "0.0.0", '
        '.fingerprint = 0x5d559c7454d9543b, .paths = .{""}, .dependencies = .{} }\n'
    )
    subprocess.run(
        [
            "zig", "fetch", "--save=download",
            "--pkg-dir", str(work_dir / "zig-pkg"),
            "--cache-dir", str(work_dir / ".zig-cache"), str(archive),
        ],
        cwd=work_dir,
        env={**os.environ, "ZIG_GLOBAL_CACHE_DIR": str(cache_dir)},
        capture_output=True,
        text=True,
        check=True,
    )
    hashes = re.findall(r'\.hash\s*=\s*"([^"]+)"', manifest.read_text())
    if hashes != [expected_hash]:
        raise RuntimeError(
            f"Package hash mismatch: expected {expected_hash}, got {hashes}. "
            "Stopping before the build."
        )


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--only", help="Fetch only packages with this name (for diagnosis).")
    parser.add_argument("--archives", action="store_true",
                        help="ensure compressed source archives exist, even for unpacked packages")
    args = parser.parse_args()
    repo = Path(__file__).resolve().parents[2]
    build_dir = repo / "macos/build/gustty"
    cache_dir = Path(os.environ.get("ZIG_GLOBAL_CACHE_DIR", build_dir / "zig-global-cache")).resolve()
    packages = json.loads((repo / "deps/packages.json").read_text())
    if args.only:
        packages = {h: p for h, p in packages.items() if p["name"] == args.only}
        if not packages:
            parser.error(f"No pinned package named {args.only!r}")

    build_dir.mkdir(parents=True, exist_ok=True)
    cache_dir.mkdir(parents=True, exist_ok=True)
    for index, (expected_hash, package) in enumerate(packages.items(), 1):
        name = package["name"]
        # Zig 0.17 keeps compressed packages globally and unpacks them in
        # zig-pkg when building. Reuse packages already fetched by Zig.
        if (cache_dir / "p" / f"{expected_hash}.tar.gz").is_file() or (
            repo / "zig-pkg" / expected_hash
        ).is_dir() and not args.archives:
            print(f"[{index}/{len(packages)}] Cached: {name}", flush=True)
            continue

        url = package["url"]
        parsed = urlsplit(url)
        if parsed.scheme != "https" or not parsed.netloc:
            raise RuntimeError(f"Expected an HTTPS dependency URL: {url}")
        print(f"[{index}/{len(packages)}] Fetching with curl: {name}", flush=True)
        with tempfile.TemporaryDirectory(prefix="ghostty-fetch-", dir=build_dir) as work:
            archive = Path(work) / Path(parsed.path).name
            # --disable ignores .curlrc; HTTPS verification stays enabled,
            # including on redirects. A failed download never reaches Zig.
            subprocess.run(
                [
                    "/usr/bin/curl", "--disable", "--fail", "--location",
                    "--silent", "--show-error", "--proto", "=https",
                    "--proto-redir", "=https", "--retry", "2",
                    "--connect-timeout", "15", "--max-time", "300",
                    "--output", str(archive), url,
                ],
                check=True,
            )
            import_archive(archive, expected_hash, cache_dir, work)
            print(f"  Verified Zig package hash: {expected_hash}", flush=True)


if __name__ == "__main__":
    try:
        main()
    except subprocess.CalledProcessError as error:
        if error.stderr:
            print(error.stderr, file=sys.stderr)
        print(f"Dependency fetch failed (exit {error.returncode}); build not started.", file=sys.stderr)
        sys.exit(1)
    except (OSError, ValueError, RuntimeError) as error:
        print(f"Dependency fetch failed: {error}", file=sys.stderr)
        sys.exit(1)
