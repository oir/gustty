# Build and install

## Requirements

Install these tools before building:

- Zig **0.17.1**, matching `minimum_zig_version` in [build.zig.zon](https://github.com/oir/gustty/blob/main/build.zig.zon).
- Full **Xcode 26 or later**, including the macOS SDK and Metal Toolchain.
  The standalone Command Line Tools are not enough. Open Xcode once to finish
  setup and accept its license.
- [Nushell](https://www.nushell.sh/book/installation.html), with `nu` on your
  `PATH`. The build is tested with Nushell 0.117.0.

Check that `xcode-select -p` points inside your Xcode app. If it points to
`/Library/Developer/CommandLineTools`, select Xcode instead:

```sh
sudo xcode-select --switch /Applications/Xcode.app/Contents/Developer
```

Install the Metal compiler if `xcrun metal --version` reports it missing:

```sh
xcodebuild -downloadComponent MetalToolchain
```

## Build the app

Clone the repository, then build and install the optimized app. Quit an existing
Gustty instance before running the install step:

```sh
git clone https://github.com/oir/gustty.git
cd gustty
./macos/gustty/build.sh --release --install
```

You can also unpack a source archive and run the build command from its root.
The first build needs internet access to download pinned dependencies.

The installer replaces `~/Applications/Gustty.app`, registers it with Spotlight
and Finder, and leaves it closed. You don't need administrator access, and your
configuration files stay unchanged. Search for **Gustty** in Spotlight once
indexing finishes.

To build without installing, omit `--install`. Quit any running release copy
before launching the build directly; the two copies share an app identity:

```sh
./macos/gustty/build.sh --release
open -a "$PWD/macos/build/ReleaseLocal/Gustty.app"
```

## Updates and build details

The release uses the app identity `local.gustty.release`, separate from installed
Ghostty and `Gustty[DEBUG]`. Updates keep that identity, your saved windows and
preferences. In-app update checks are disabled. To update, get the latest source
and rerun the build-and-install command above. Build logs are in
`macos/build/gustty/logs/ReleaseLocal/`. If Zig fails to download dependencies
because of a TLS error, add `--fetch-with-curl`. The helper checks downloaded
packages against pinned Zig hashes. See the [development guide](https://github.com/oir/gustty/blob/main/macos/gustty/HACKING.md#local-builds)
for toolchain requirements and Debug builds.

When `~/Applications/Gustty.app` is installed, release builds restore its
macOS registration after Xcode finishes. That keeps app discovery and notification
clicks pointing to the installed app. Building alone does not install the new copy
or close running copies.

Building and installing require Zig, Xcode and Nushell, but not Python. You can
build from a source folder without `.git`, including a downloaded source archive.
The optional `--fetch-with-curl` helper requires `python3`, as does the separate
[build validation command](https://github.com/oir/gustty/blob/main/macos/gustty/HACKING.md#build-validation).

For builds made with the build helpers, **Gustty → About Gustty** shows a
**Commit** hash you can select and copy. A `-dirty` suffix means the checkout had
uncommitted changes; `unknown` means the build couldn't determine the Git revision.

## App icon

Gustty's icon has three curling gusts inside an inset terminal screen, with
three window buttons in the corner. Set `gustty-app-icon = light` for the cream
version.
The editable artwork is in [macos/gustty/branding](https://github.com/oir/gustty/tree/main/macos/gustty/branding), and
[Developing Gustty](https://github.com/oir/gustty/blob/main/macos/gustty/HACKING.md) explains how to regenerate the
images. You can also supply your own image with `macos-icon = custom` and
`macos-custom-icon`.

## Spotlight and app discovery

To keep test and development copies out of Spotlight, add this checkout's
`macos/build` directory to **System Settings → Spotlight → Search Privacy**,
along with any older build directories you keep. The installed copy in
`~/Applications` stays searchable. This uses Apple's
[folder exclusion setting](https://support.apple.com/guide/mac-help/mchl1bb43b84/mac)
and leaves build files, logs and screenshots in place.

To clean existing generated-app registrations without rebuilding or quitting:

```sh
nu --no-config-file macos/gustty/app_registration.nu
```

Use `--list` to see which paths it would affect, or
`--extra-build-root /path/to/older/output` to include an older build directory.
The helper unregisters generated `local.gustty.*` bundles and refreshes the
installed app's registration. It skips symlinks and installed copies. Spotlight
can rediscover build copies unless you also exclude their folders.
