#!/bin/bash
set -euo pipefail

repo_dir="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd)"
build_dir="$repo_dir/macos/build/gustty/extensions"
mkdir -p "$build_dir"
run_dir="$(mktemp -d "$build_dir/check-XXXXXX")"
mkdir -p "$run_dir/source"
cp "$repo_dir/macos/gustty/extensions/tasks/"* "$run_dir/source/"
cp "$repo_dir/macos/gustty/extensions/GusttyUtilityExtension.h" "$run_dir/sdk.h"
# Build from a user-owned-style source folder with only the published header.
# The module has no dependency on Gustty's sources or executable.
"$run_dir/source/build.sh" --sdk "$run_dir/sdk.h" --output "$run_dir/session-tasks.gustty"
xcrun swiftc -swift-version 5 -O -parse-as-library \
    -module-cache-path "$build_dir/module-cache" \
    -import-objc-header "$repo_dir/macos/gustty/extensions/GusttyUtilityExtension.h" \
    "$repo_dir/macos/Sources/Features/Gustty/GusttyNativeExtension.swift" \
    "$repo_dir/macos/Sources/Features/Gustty/GusttyExtensionBundle.swift" \
    "$repo_dir/macos/Sources/Features/Gustty/GusttyExtensionInstallation.swift" \
    "$repo_dir/test/gustty/fixtures/native-extension-probe.swift" -o "$run_dir/probe"
"$run_dir/probe" "$run_dir/session-tasks.gustty"
printf 'Native extension check artifacts: %s\n' "$run_dir"
