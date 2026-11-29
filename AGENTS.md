# Agent Development Guide

A file for [guiding coding agents](https://agents.md/).

For Gustty build and test instructions, see
[Developing Gustty](macos/gustty/HACKING.md). The commands below also cover
upstream Ghostty components.

## Gustty architecture boundary

- Keep Gustty features in the macOS application and its supporting resources,
  build/test tooling, and documentation. Use the existing libghostty interfaces
  for terminal surfaces, configuration, input, and actions.
- Keep libghostty's implementation and public C/Zig interfaces unchanged from
  the selected upstream revision.
  This includes the library used by GhosttyKit, not just libghostty-vt: terminal
  emulation, rendering, fonts, and PTY/I/O remain upstream. Provider-specific
  interpretation and Gustty UI behavior belong in the application.
- Keep the current provider-hook integrations. The hook-free migration and
  proposed OSC 7501 bridge are deferred by the user's November 20, 2026 decision;
  the earlier conditional library exception no longer applies. Retain the
  investigation findings for a possible future revisit.
- Application-side Swift wrappers in `macos/Sources/Ghostty/` can change.
  Shell scripts under `src/shell-integration/` are application resources, not
  compiled library code. Keep Gustty additions there conditional on the app's
  per-terminal environment. Prefer app-owned resources for new integrations.
- Do not patch shared Zig library build code or dependency manifests to implement
  a Gustty feature. Local app build settings and wrappers may select upstream
  build options. Upstream updates may advance the library and its dependencies
  together; the goal is no library delta, not a permanent pin or byte-identical
  binaries across build modes and version metadata.
- For any library change, explain the limitation and alternatives and revisit
  this boundary with the user before implementing it.

## Commands

- **Build:** `zig build`
  - If you're on macOS and don't need to build the macOS app, use
    `-Demit-macos-app=false` to skip building the app bundle and speed up
    compilation.
- **Test (Zig):** `zig build test`
  - Prefer to run targeted tests with `-Dtest-filter` because the full
    test suite is slow to run.
- **Test filter (Zig)**: `zig build test -Dtest-filter=<test name>`
- **Formatting (Zig)**: `zig fmt .`
- **Formatting (Swift)**: `swiftlint lint --strict --fix`
- **Formatting (other)**: `prettier -w .`

## libghostty-vt

- Build: `zig build -Demit-lib-vt`
- Build WASM: `zig build -Demit-lib-vt -Dtarget=wasm32-freestanding -Doptimize=ReleaseSmall`
- Test: `zig build test-lib-vt -Dtest-filter=<filter>`
  - Prefer this when the change is in a libghostty-vt file
- Test on FreeBSD (in a QEMU VM): see `.github/scripts/freebsd-vm/vm.sh help`
- All C enums in `include/ghostty/vt/` must have a `_MAX_VALUE = GHOSTTY_ENUM_MAX_VALUE`
  sentinel as the last entry to force int enum sizing (pre-C23 portability).

## Directory Structure

- Shared Zig core: `src/`
- macOS app: `macos/`
- GTK (Linux and FreeBSD) app: `src/apprt/gtk`
