# Notices and source for Gustty releases

Every app build includes [GusttyLicenses](../Resources/GusttyLicenses).
Xcode copies this directory during its Resources phase, before code signing.
**About Gustty → Licenses** opens the combined notices. Build and install do
not run Python or fetch licenses.

Binary releases also need matching source materials. The commands below prepare
local artifacts; they do not publish a release or change repository visibility.
Artwork and provider-mark decisions are separate from these software notices.

## Review notices when dependencies change

The [manifest](../Resources/GusttyLicenses/manifest.json) records the reviewed
dependency pins, notice origins and checksums. It covers the standard macOS app,
plus some optional components and source-tree font fixtures. The dependency
archive deliberately contains the larger set in `deps/packages.json`, including
build-only and Linux packages.

```sh
python3 macos/gustty/licenses.py
```

This check runs in the lightweight test suite. A change to dependency pins or
their build definitions requires review. Check for changed licenses, new
subcomponents and notices missing from generated archives; do not simply update
the input hashes to silence the check. Copy the upstream notice bytes into
`notices/`, update their provenance and hashes in `manifest.json`, then run:

```sh
python3 macos/gustty/licenses.py --render
```

The original files are preserved separately from the combined document. Do not
rewrite their legal text. The current inventory includes libintl's LGPL 2.1,
z2d's MPL/Cairo/Pixman notices, the FreeType License, font notices, Sparkle's
embedded-component notices, and GPLv3 for the Kitty-derived shell scripts.

## Prepare a binary and its sources

Use the Zig version in `build.zig.zon`, Xcode with its macOS SDK, and Nushell as
described in [Developing Gustty](HACKING.md#local-builds). Source packaging and
validation additionally use Python 3.9 or newer and Git.

1. Commit the release changes and build from that clean revision:

   ```sh
   ./macos/gustty/build.sh --release
   python3 test/gustty/test-app-build.py --release
   ```

2. Ensure the dependency cache has all archives from `deps/packages.json`.
   A normal macOS build may fetch only a subset. If archives are missing, use
   the existing fetch helper (this step needs network access):

   ```sh
   python3 macos/gustty/fetch-deps.py --archives
   ```

   `--archives` fills missing compressed archives even when the corresponding
   package has already been unpacked into `zig-pkg`.

3. Locate the Sparkle checkout used by Xcode under
   `~/Library/Developer/Xcode/DerivedData/Ghostty-*/SourcePackages/checkouts/Sparkle`.
   Its HEAD must match `Package.resolved`. Prepare the artifacts, choosing a
   new output directory:

   ```sh
   python3 macos/gustty/package-source.py \
     --app macos/build/ReleaseLocal/Gustty.app \
     --sparkle-checkout /path/to/SourcePackages/checkouts/Sparkle \
     --output macos/build/gustty/release-sources
   ```

   Use `--cache` if your archives are elsewhere. By default, the tool uses the
   build helper's normal cache.
   `--dependencies-only` in place of `--app ...` prepares dependency sources
   without requiring a clean app build, which is useful for checking upgrades.

4. Keep these files beside the corresponding app ZIP or DMG:

   - `gustty-source-<full-commit>.tar.gz`: committed Gustty source and build
     scripts, without `.git`, untracked files or build products.
   - `gustty-dependencies.tar.gz`: hash-verified dependency source trees,
     the pinned Sparkle source, and a machine-readable source inventory.
   - `release.json`: commit, app build number, executable checksum and archive
     checksums. Keep it with the app it describes; don't reuse it for a rebuild.

Before publishing, extract both archives into a fresh directory and follow the
rebuild instructions below. Publish the source downloads with the binary, not
only links to mutable upstream repositories. Keep the matching artifacts
available for recipients of that binary.

## Rebuild from the supplied source

Extract the source and dependency archives into the same directory. Copy
`gustty-dependencies/zig-pkg` into the extracted `gustty-source-<commit>`
directory, then run from that source directory:

```sh
./macos/gustty/build.sh --release
```

The supplied Zig package trees avoid downloading those sources. Xcode may still
need to fetch its pinned Sparkle package; the corresponding framework source is
also included at `gustty-dependencies/Sparkle`. A completely offline Xcode build
requires a local package override and a Sparkle framework built according to
that project's instructions. Xcode, Apple's SDK, Zig and Nushell are toolchain
prerequisites and are not redistributed in these archives.

Rebuilding does not require `.git`, Python, or the distributor's signing key.
The app is ad-hoc signed; About reports `unknown` for the commit when no Git
metadata is present. The source archive's name and `release.json` identify its
origin. You can run the rebuilt app directly, or install it with the usual
`--release --install` option. Avoid running two release-identity copies at once.

## Modify libintl and relink Gustty

Gustty links libintl statically. The supplied gettext source and the full
application source allow rebuilding the app with a modified library.

1. Find the `gettext` entry in `gustty-dependencies/sources.json`. Copy its
   `zig-pkg/<zig_hash>` directory to `rebuild/gettext` inside the Gustty source
   tree. Work on this copy rather than changing a hash-named cache entry.
2. Edit the library under `rebuild/gettext/gettext-runtime/intl` as needed.
3. In `pkg/libintl/build.zig.zon`, replace the `gettext` dependency's `url` and
   `hash` fields with `.path = "../../rebuild/gettext"`. Keep the other fields
   and dependencies. The macOS build adaptations are in `pkg/libintl/build.zig`,
   `config.h` and `libintl.h`; these are included in the application source.
4. Run `./macos/gustty/build.sh --release`. It rebuilds GhosttyKit with the
   local library, then relinks and ad-hoc signs Gustty.

For z2d, copy its pinned tree to `rebuild/z2d` and replace the root
`build.zig.zon` z2d `url`/`hash` fields with `.path = "rebuild/z2d"`, then build
the same way. No Gustty patch to libghostty is needed for the standard build.

The maintainer license check intentionally reports a changed dependency after
these edits. It does not prevent normal builds. If distributing your modified
binary, review its notices and provide the modified corresponding sources too.
