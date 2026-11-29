#!/bin/bash
set -euo pipefail

if [[ "$#" -gt 1 ]] || [[ "${1:-}" != "" && "${1:-}" != "--restoration" && "${1:-}" != "--window-restoration" && "${1:-}" != "--agent-restoration" ]]; then
    printf 'Usage: %s [--restoration|--window-restoration|--agent-restoration]\n' "$0" >&2
    exit 2
fi

script_dir="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
repo_dir="$(cd -- "$script_dir/../.." && pwd)"
build_dir="$repo_dir/macos/build/gustty"
mkdir -p "$build_dir/visual"
run_dir="$(mktemp -d "$build_dir/visual/run-$(date +%Y%m%d-%H%M%S)-XXXXXX")"
result_bundle="$run_dir/Tests.xcresult"
finish() {
    local status=$?
    trap - EXIT
    set +e
    if ! python3 "$script_dir/summarize-checks.py" "$run_dir" "$status" "" > "$run_dir/result.txt"; then
        printf '\nGUSTTY CHECKS: exit %s (summary unavailable). Logs: %s\n' "$status" "$run_dir" > "$run_dir/result.txt"
    fi
    cat "$run_dir/result.txt" | tee -a "$run_dir/runner.log"
    exit "$status"
}
trap finish EXIT

run_checks() {
python3 "$script_dir/evidence.py" capture "$run_dir"

test_class=GhosttyVisualSmokeTests
minimum_images=4
build_args=(--configuration Debug --action test --ui-tests)
if [[ "${1:-}" == "--restoration" || "${1:-}" == "--window-restoration" || "${1:-}" == "--agent-restoration" ]]; then
    test_class=GhosttyRestorationUITests/testAlwaysRestoresTabsSplitsDirectoriesAndFocusAfterQuit
    if [[ "$1" == "--window-restoration" ]]; then
        test_class=GhosttyRestorationUITests/testNativeWindowsRestoreTabsAndHonorNeverPolicy
        minimum_images=5
    fi
    if [[ "$1" == "--agent-restoration" ]]; then
        test_class=GusttyAgentRestorationUITests
        minimum_images=14
        fixture_dir="$run_dir/products/Debug/GusttyResumeFixtures"
        mkdir -p "$fixture_dir"
        install -m 700 "$script_dir/fixtures/agent-resume.py" "$fixture_dir/codex"
        install -m 700 "$script_dir/fixtures/agent-resume.py" "$fixture_dir/claude"
        python3 "$script_dir/test-agent-shell.py" 2>&1 | tee "$run_dir/shell-tests.log"
        cd "$repo_dir"
        ZIG_GLOBAL_CACHE_DIR="$build_dir/zig-global-cache" zig build -Demit-macos-app=false -Dxcframework-target=native \
            2>&1 | tee "$run_dir/zig-build.log"
    fi
    # AppKit stores saved windows by app identity, separately from our defaults suite.
    # Each run gets its own identity and products; the ordinary Debug app is untouched.
    bundle_id="local.gustty.restorationtests.$(uuidgen | tr '[:upper:]' '[:lower:]')"
    build_args+=(--app-bundle-id "$bundle_id" --products-dir "$run_dir/products")
    printf 'Restoration test app identity: %s\n' "$bundle_id"
fi

printf 'Visual test artifacts: %s\n' "$run_dir"
printf 'This test focuses the Gustty Debug app and types into its isolated fixture.\n'

cd "$repo_dir"
python3 "$script_dir/evidence.py" verify "$run_dir"
set +e
./macos/build.nu "${build_args[@]}" \
    --only-testing "GhosttyUITests/$test_class" \
    --derived-data-path "$build_dir/xcode-ui" \
    --result-bundle-path "$result_bundle" 2>&1 | tee "$run_dir/test.log"
build_statuses=("${PIPESTATUS[@]}")
test_status=${build_statuses[0]}
if [[ "$test_status" -eq 0 ]]; then test_status=${build_statuses[1]}; fi
set -e
printf '%s\n' "$test_status" > "$run_dir/build-exit-code.txt"

# Retain available evidence even if compilation or an assertion fails.
if [[ -d "$result_bundle" ]]; then
    printf 'Exporting results and attachments (details: %s/artifact-export.log)...\n' "$run_dir"
    python3 "$script_dir/evidence.py" export "$run_dir"
fi

printf '\nResults and screenshots: %s\n' "$run_dir"
if [[ "$test_status" -ne 0 ]]; then
    exit "$test_status"
fi

python3 "$script_dir/evidence.py" verify "$run_dir" 2>&1 | tee "$run_dir/validation.log"
python3 "$script_dir/evidence.py" validate "$run_dir" --profile ui --select "$test_class" \
    --label visual --minimum-images "$minimum_images" 2>&1 | tee -a "$run_dir/validation.log"
}

run_checks "$@" 2>&1 | tee "$run_dir/runner.log"
