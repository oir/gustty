#!/bin/bash
set -euo pipefail

script_dir="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
case "${1:-}" in
    --ui-only|--list-ui|--stop) exec python3 "$script_dir/ui-runner.py" "$@" ;;
esac

# A bare command must not unexpectedly take over the desktop.
mode="${1:---units-only}"
if [[ "$#" -gt 1 ]] || [[ "$mode" != --units-only && "$mode" != --build-only ]]; then
    printf 'Usage: %s [--units-only|--build-only|--list-ui|--stop]\n' "$0" >&2
    printf '       %s --ui-only (--only-testing SUITE/METHOD|--all) [--timeout SECONDS]\n' "$0" >&2
    exit 2
fi
repo_dir="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd)"
build_dir="$repo_dir/macos/build/gustty"
mkdir -p "$build_dir/control"
run_dir="$(mktemp -d "$build_dir/control/run-$(date +%Y%m%d-%H%M%S)-XXXXXX")"

finish() {
    local status=$?
    trap - EXIT
    set +e
    if ! python3 "$repo_dir/test/gustty/summarize-checks.py" "$run_dir" "$status" "$mode" > "$run_dir/result.txt"; then
        printf '\nGustty checks exited %s. Runner log: %s/runner.log\n' "$status" "$run_dir" > "$run_dir/result.txt"
    fi
    cat "$run_dir/result.txt" | tee -a "$run_dir/runner.log"
    exit "$status"
}
trap finish EXIT

run_checks() {
    printf 'Gustty control, windows, and agents artifacts: %s\n' "$run_dir"
    if [[ "$mode" != --units-only && "$mode" != --build-only ]]; then
        printf 'UI tests focus an isolated test app; screenshot privacy limits are unchanged.\n'
    fi
    python3 "$repo_dir/test/gustty/test-evidence.py" 2>&1 | tee "$run_dir/evidence-tests.log"
    python3 "$repo_dir/test/gustty/test-ui-runner.py" 2>&1 | tee "$run_dir/ui-runner-tests.log"
    python3 "$repo_dir/test/gustty/evidence.py" capture "$run_dir"
    printf 'Checking automatic agent shell integration...\n'
    python3 "$repo_dir/test/gustty/test-agent-shell.py" 2>&1 | tee "$run_dir/shell-tests.log"
    printf 'Checking a separately compiled native utility without desktop automation...\n'
    "$repo_dir/test/gustty/test-native-extension.sh" 2>&1 | tee "$run_dir/native-extension.log"
    printf 'Updating GhosttyKit and shell resources...\n'
    cd "$repo_dir"
    ZIG_GLOBAL_CACHE_DIR="$build_dir/zig-global-cache" zig build -Demit-macos-app=false -Dxcframework-target=native \
        2>&1 | tee "$run_dir/zig-build.log"
    local action=test
    if [[ "$mode" == --build-only ]]; then action=build-for-testing; fi
    local stage
    for stage in units ui; do
        if [[ "$stage" == units && "$mode" == --ui-only ]]; then continue; fi
        if [[ "$stage" == ui && "$mode" == --units-only ]]; then continue; fi
        python3 "$repo_dir/test/gustty/evidence.py" verify "$run_dir"
        local stage_dir="$run_dir/$stage"
        mkdir -p "$stage_dir"
        local bundle_id="local.gustty.i1tests.$(uuidgen | tr '[:upper:]' '[:lower:]')"
        local selection=GhosttyTests
        local ui_args=()
        if [[ "$stage" == ui ]]; then
            selection=GhosttyUITests
            ui_args+=(--ui-tests)
            local fixture_dir="$stage_dir/products/Debug/GusttyFixtures"
            mkdir -p "$fixture_dir"
            install -m 700 "$repo_dir/test/gustty/fixtures/codex.sh" "$fixture_dir/codex"
            install -m 700 "$repo_dir/test/gustty/fixtures/claude.py" "$fixture_dir/claude"
            "$repo_dir/macos/gustty/extensions/tasks/build.sh" --output "$fixture_dir/session-tasks.gustty"
        fi
        printf '%s\n' "$bundle_id" > "$stage_dir/bundle-id.txt"
        set +e
        "$repo_dir/macos/build.nu" --scheme GusttyControl --test-plan GhosttyControl \
            --configuration Debug --action "$action" --architecture "$(uname -m)" --disable-code-coverage \
            --only-testing "$selection" --app-bundle-id "$bundle_id" --products-dir "$stage_dir/products" \
            --derived-data-path "$build_dir/xcode-ui" --result-bundle-path "$stage_dir/Tests.xcresult" \
            ${ui_args[@]+"${ui_args[@]}"} 2>&1 | tee "$stage_dir/test.log"
        local build_statuses=("${PIPESTATUS[@]}")
        local status=${build_statuses[0]}
        if [[ "$status" -eq 0 ]]; then status=${build_statuses[1]}; fi
        set -e
        printf '%s\n' "$status" > "$stage_dir/build-exit-code.txt"
        if [[ "$action" == test && -d "$stage_dir/Tests.xcresult" ]]; then
            printf 'Exporting %s results and attachments (details: %s/artifact-export.log)...\n' "$stage" "$stage_dir"
            python3 "$repo_dir/test/gustty/evidence.py" export "$stage_dir"
        fi
        if [[ "$status" -ne 0 ]]; then return "$status"; fi
        python3 "$repo_dir/test/gustty/evidence.py" verify "$run_dir" 2>&1 | tee "$stage_dir/validation.log"
        if [[ "$action" == build-for-testing ]]; then continue; fi
        local profile=units
        if [[ "$stage" == ui ]]; then profile=control-ui; fi
        python3 "$repo_dir/test/gustty/evidence.py" validate "$stage_dir" --label "$stage" --profile "$profile" \
            2>&1 | tee -a "$stage_dir/validation.log"
        if [[ "$stage" == units ]]; then
            printf 'Checking provider launchers and advisory hooks without desktop automation...\n'
            python3 "$repo_dir/test/gustty/test-provider-cli.py" \
                --binary "$stage_dir/products/Debug/Gustty.app/Contents/MacOS/gustty" \
                2>&1 | tee "$stage_dir/provider-cli.log"
        fi
    done
    python3 "$repo_dir/test/gustty/evidence.py" verify "$run_dir"
    printf '\nSelected control, windows, and agents checks completed: %s\n' "$run_dir"
}

run_checks 2>&1 | tee "$run_dir/runner.log"
