#!/bin/bash
set -euo pipefail

if [[ "$#" -gt 1 ]] || [[ "${1:-}" != "" && "${1:-}" != "--build-only" ]]; then
    printf 'Usage: %s [--build-only]\n' "$0" >&2
    exit 2
fi

script_dir="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
repo_dir="$(cd -- "$script_dir/../.." && pwd)"
build_dir="$repo_dir/macos/build/gustty"
mkdir -p "$build_dir/performance" "$build_dir/zig-global-cache"
run_dir="$(mktemp -d "$build_dir/performance/run-$(date +%Y%m%d-%H%M%S)-XXXXXX")"
# Capture validation/export failures too, not only the individual build pipelines.
exec > >(tee "$run_dir/runner.log") 2>&1
finish() {
    local status=$?
    trap - EXIT
    set +e
    if ! python3 "$script_dir/summarize-checks.py" "$run_dir" "$status" "${mode:-}" > "$run_dir/result.txt"; then
        printf '\nGUSTTY CHECKS: exit %s (summary unavailable). Logs: %s\n' "$status" "$run_dir" > "$run_dir/result.txt"
    fi
    cat "$run_dir/result.txt"
    exit "$status"
}
mode="${1:-}"
trap finish EXIT
source_dir="$run_dir/source"
bundle_id="local.gustty.performance.$(uuidgen | tr '[:upper:]' '[:lower:]')"
result_bundle="$run_dir/Tests.xcresult"

printf 'Performance artifacts: %s\n' "$run_dir"
printf 'Builds an isolated optimized app; the default mode then runs desktop measurements.\n'

# Preserve the exact working source (including uncommitted files), without replacing
# the ordinary Debug GhosttyKit or app. Keep the snapshot with the measurements.
mkdir -p "$source_dir"
rsync -a --exclude=.git --exclude=__pycache__ --exclude=.zig-cache --exclude=zig-out --exclude=zig-pkg \
    --exclude=macos/build --exclude=macos/GhosttyKit.xcframework \
    "$repo_dir/" "$source_dir/"
# Zig 0.17 may have only unpacked per-project packages after its archive cache
# is cleared. Clone those pinned inputs too, so the snapshot can build offline.
if [[ -d "$repo_dir/zig-pkg" ]]; then
    if ! cp -cR "$repo_dir/zig-pkg" "$source_dir/zig-pkg" 2> "$run_dir/package-clone.log"; then
        mkdir -p "$source_dir/zig-pkg"
        rsync -a "$repo_dir/zig-pkg/" "$source_dir/zig-pkg/"
    fi
fi
git -C "$repo_dir" rev-parse HEAD > "$run_dir/revision.txt"
git -C "$repo_dir" status --short > "$run_dir/source-status.txt"
git -C "$repo_dir" diff --binary HEAD > "$run_dir/source.patch"
cp "$script_dir/test-performance.sh" "$script_dir/summarize-performance.py" "$run_dir/"
zig version > "$run_dir/zig-version.txt"
xcodebuild -version > "$run_dir/xcode-version.txt"
sw_vers > "$run_dir/macos-version.txt"
sysctl -n hw.model > "$run_dir/hardware-model.txt" 2> "$run_dir/hardware-model-error.txt" \
    || printf 'unavailable\n' > "$run_dir/hardware-model.txt"
pmset -g batt > "$run_dir/power.txt" 2> "$run_dir/power-error.txt" \
    || printf 'unavailable\n' > "$run_dir/power.txt"
printf '%s\n' "$bundle_id" > "$run_dir/bundle-id.txt"

export ZIG_GLOBAL_CACHE_DIR="$build_dir/zig-global-cache"
cd "$source_dir"
# Zig 0.17 calls the mode "fast"; --release=fast selects it explicitly.
zig build --release=fast -Demit-macos-app=false -Dxcframework-target=native \
    2>&1 | tee "$run_dir/zig-build.log"

# Reuse downloaded Swift packages, keeping performance products and object files separate.
perf_derived="$build_dir/xcode-performance"
if [[ ! -d "$perf_derived/SourcePackages" && -d "$build_dir/xcode-ui/SourcePackages" ]]; then
    mkdir -p "$perf_derived"
    ditto "$build_dir/xcode-ui/SourcePackages" "$perf_derived/SourcePackages"
fi
build_args=(--scheme GusttyPerformance --configuration ReleaseLocal --ui-tests
    --test-plan GhosttyPerformance --architecture "$(uname -m)" --disable-code-coverage
    --only-testing GhosttyUITests/GhosttyPerformanceUITests
    --derived-data-path "$perf_derived" --products-dir "$run_dir/products"
    --app-bundle-id "$bundle_id")
./macos/build.nu "${build_args[@]}" --action build-for-testing \
    2>&1 | tee "$run_dir/xcode-build.log"

app_path="$run_dir/products/ReleaseLocal/Gustty.app"
codesign --verify --deep --strict "$app_path"
"$app_path/Contents/MacOS/gustty" +version > "$run_dir/app-version.txt" 2>&1
python3 - "$app_path" "$bundle_id" "$run_dir" <<'PY'
import plistlib
from pathlib import Path
import re
import sys

app, identity, run = Path(sys.argv[1]), sys.argv[2], Path(sys.argv[3])
info = plistlib.loads((app / 'Contents/Info.plist').read_bytes())
assert info['CFBundleIdentifier'] == identity
assert info.get('SUEnableAutomaticChecks') is False
version = (run / 'app-version.txt').read_text()
assert re.search(r'(?:mode|optimize)\s*:\s*\.?(?:fast|ReleaseFast)\b', version, re.I), version
print('Verified isolated identity, disabled updates, signature, and optimized Zig core.')
PY

if [[ "${1:-}" == "--build-only" ]]; then
    printf '\nOptimized build ready: %s\nNo desktop measurements were run.\n' "$app_path"
    exit 0
fi

printf '\nAllowing the build to settle for 15 seconds. Keep the Mac on power and avoid other heavy work.\n'
sleep 15
printf 'Running serial desktop measurements (about two minutes plus setup).\n'
set +e
./macos/build.nu "${build_args[@]}" --action test-without-building \
    --result-bundle-path "$result_bundle" 2>&1 | tee "$run_dir/test.log"
test_status=${PIPESTATUS[0]}
set -e

if [[ -d "$result_bundle" ]]; then
    printf 'Exporting results and attachments (details: %s/artifact-export.log)...\n' "$run_dir"
    xcrun xcresulttool get test-results summary --path "$result_bundle" > "$run_dir/summary.json" 2>> "$run_dir/artifact-export.log" || true
    xcrun xcresulttool get test-results metrics --path "$result_bundle" > "$run_dir/metrics.json" 2>> "$run_dir/artifact-export.log" || true
    xcrun xcresulttool export metrics --path "$result_bundle" --output-path "$run_dir/metrics-csv" >> "$run_dir/artifact-export.log" 2>&1 || true
    xcrun xcresulttool export attachments --path "$result_bundle" --output-path "$run_dir/attachments" >> "$run_dir/artifact-export.log" 2>&1 || true
fi
printf '\nPerformance results: %s\n' "$run_dir"
if [[ "$test_status" -ne 0 ]]; then
    exit "$test_status"
fi
python3 "$script_dir/summarize-performance.py" "$run_dir" 2>&1 | tee "$run_dir/validation.log"
