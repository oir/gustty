#!/bin/bash
set -euo pipefail

mode="${1:-}"
if [[ "$#" -gt 1 ]] || [[ "$mode" != "" && "$mode" != "--units-only" && "$mode" != "--ui-only" && "$mode" != "--manual-scroll" ]]; then
    printf 'Usage: %s [--units-only|--ui-only|--manual-scroll]\n' "$0" >&2
    exit 2
fi

script_dir="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
repo_dir="$(cd -- "$script_dir/../.." && pwd)"
build_dir="$repo_dir/macos/build/gustty"
mkdir -p "$build_dir/baseline"
run_dir="$(mktemp -d "$build_dir/baseline/run-$(date +%Y%m%d-%H%M%S)-XXXXXX")"
finish() {
    local status=$?
    trap - EXIT
    set +e
    if [[ "$mode" != --manual-scroll || "$status" -ne 0 ]]; then
        if ! python3 "$script_dir/summarize-checks.py" "$run_dir" "$status" "$mode" > "$run_dir/result.txt"; then
            printf '\nGUSTTY CHECKS: exit %s (summary unavailable). Logs: %s\n' "$status" "$run_dir" > "$run_dir/result.txt"
        fi
        cat "$run_dir/result.txt" | tee -a "$run_dir/runner.log"
    fi
    exit "$status"
}
trap finish EXIT

run_checks() {
printf 'Baseline artifacts: %s\n' "$run_dir"
if [[ "$mode" == --manual-scroll ]]; then
    python3 -u - "$build_dir" "$run_dir" <<'PY'
import json
from pathlib import Path
import plistlib
import shlex
import subprocess
import sys

build, run = map(Path, sys.argv[1:])
candidates = sorted((build / "baseline").glob("run-*/scrolling/summary.json"),
                    key=lambda p: p.stat().st_mtime, reverse=True)
app = None
for path in candidates:
    try:
        summary = json.loads(path.read_text())
    except json.JSONDecodeError:
        continue
    candidate = path.parent / "products/Debug/Gustty.app"
    if (summary.get("result") == "Passed" and summary.get("passedTests") == 1
            and summary.get("failedTests") == 0 and summary.get("skippedTests") == 0 and candidate.is_dir()):
        app = candidate
        break
if app is None:
    sys.exit("No successful scrolling stage yet. Run ./test/gustty/test-baseline.sh --ui-only first.")
info = plistlib.loads((app / "Contents/Info.plist").read_bytes())
if not info["CFBundleIdentifier"].startswith("local.gustty.baselinetests.") or info.get("SUEnableAutomaticChecks") is not False:
    sys.exit("Refusing to launch an app without the isolated baseline identity and disabled updates.")
fixture = run / "manual-scroll.sh"
fixture.write_text('''set -eu
printf '\\033[2J\\033[HMANUAL SCROLL START\\n'
row=1
while [ "$row" -le 2000 ]; do
    printf 'SCROLL ROW %04d  Gustty manual scrolling fixture\\n' "$row"
    row=$((row + 1))
done
printf 'MANUAL SCROLL END -- type a line and press Return to check input.\\n'
while IFS= read -r line; do
    printf 'ECHO: %s\\n' "$line"
done
''')
config = run / "manual-scroll.ghostty"
config.write_text(f'''command = /bin/sh {shlex.quote(str(fixture))}
title = Gustty Manual Scrolling
window-save-state = never
confirm-close-surface = false
shell-integration = none
window-width = 100
window-height = 28
font-family = Menlo
font-size = 14
cursor-style-blink = false
keybind = ctrl+shift+u=scroll_to_top
keybind = ctrl+shift+j=scroll_to_bottom
''')
print("Opening the isolated scrolling app. No screenshots are taken by this manual mode.")
print("Scroll with the trackpad/mouse in both directions; try fast scrolling and resizing.")
print("Ctrl-Shift-U jumps to the top; Ctrl-Shift-J returns to the bottom.")
print("Type a line, confirm its ECHO, then quit this test app with Command-Q.")
subprocess.run(["/usr/bin/open", "-W", "-n", "-a", str(app),
                "--env", f"GHOSTTY_CONFIG_PATH={config}"], check=True)
print("Manual session closed. Report whether scrolling, resizing, and input felt responsive; this is not an automated pass.")
PY
    return
fi
printf 'Uses isolated Debug app identities; UI stages focus and capture the test window.\n'
python3 "$script_dir/evidence.py" capture "$run_dir"

run_stage() {
    local name="$1" selection="$2" prefix="$3" expected_images="$4"
    local stage_dir="$run_dir/$name"
    mkdir -p "$stage_dir"
    local bundle_id="local.gustty.$prefix.$(uuidgen | tr '[:upper:]' '[:lower:]')"
    printf '%s\n' "$bundle_id" > "$stage_dir/bundle-id.txt"
    local ui_args=()
    if [[ "$name" != units ]]; then ui_args+=(--ui-tests); fi
    python3 "$script_dir/evidence.py" verify "$run_dir"
    printf '\nRunning %s...\n' "$name"
    set +e
    "$repo_dir/macos/build.nu" \
        --scheme GusttyBaseline --test-plan GhosttyBaseline \
        --configuration Debug --action test --architecture "$(uname -m)" \
        --disable-code-coverage --only-testing "$selection" \
        --app-bundle-id "$bundle_id" --products-dir "$stage_dir/products" \
        --derived-data-path "$build_dir/xcode-ui" \
        --result-bundle-path "$stage_dir/Tests.xcresult" \
        ${ui_args[@]+"${ui_args[@]}"} 2>&1 | tee "$stage_dir/test.log"
    local build_statuses=("${PIPESTATUS[@]}")
    local test_status=${build_statuses[0]}
    if [[ "$test_status" -eq 0 ]]; then test_status=${build_statuses[1]}; fi
    set -e
    printf '%s\n' "$test_status" > "$stage_dir/build-exit-code.txt"
    if [[ -d "$stage_dir/Tests.xcresult" ]]; then
        printf 'Exporting %s results and attachments (details: %s/artifact-export.log)...\n' "$name" "$stage_dir"
        python3 "$script_dir/evidence.py" export "$stage_dir"
    fi
    if [[ "$test_status" -ne 0 ]]; then
        printf '%s failed; inspect %s\n' "$name" "$stage_dir/test.log" >&2
        return "$test_status"
    fi
    python3 "$script_dir/evidence.py" verify "$run_dir" 2>&1 | tee "$stage_dir/validation.log"
    local validation_args=(--profile units)
    if [[ "$name" != units ]]; then
        validation_args=(--profile ui --select "${selection#GhosttyUITests/}" --minimum-images "$expected_images")
    fi
    python3 "$script_dir/evidence.py" validate "$stage_dir" --label "$name" "${validation_args[@]}" \
        2>&1 | tee -a "$stage_dir/validation.log"
    if [[ "$name" == default-policy ]]; then
        python3 - "$stage_dir" <<'PYTHON' 2>&1 | tee -a "$stage_dir/validation.log"
import json
from pathlib import Path
import sys

run = Path(sys.argv[1])
reports = []
for path in (run / "attachments").glob("*.json"):
    value = json.loads(path.read_text())
    if isinstance(value, dict) and value.get("windowSaveState") == "default":
        reports.append(value)
if len(reports) != 1 or reports[0].get("applePersistenceIgnoreStateOverridden") is not False:
    sys.exit("Missing default-policy observation without a restoration override")
(run / "observation.json").write_text(json.dumps(reports[0], indent=2) + "\n")
PYTHON
    fi
}

if [[ "$mode" != --ui-only ]]; then
    # The upstream benchmark suite is disabled and has a developer-specific file;
    # the baseline plan excludes it, and the validator recognizes its reported skip.
    run_stage units GhosttyTests unittests 0
fi
if [[ "$mode" != --units-only ]]; then
    # A fresh identity for each stage prevents the forced-always case from
    # contaminating the observation of this Mac's ordinary default policy.
    run_stage default-policy \
        GhosttyUITests/GhosttyRestorationUITests/testDefaultPolicyQuitRelaunchObservation restorationtests 2
    run_stage scrolling GhosttyUITests/GhosttyScrollingUITests baselinetests 4
    run_stage restoration \
        GhosttyUITests/GhosttyRestorationUITests/testAlwaysRestoresTabsSplitsDirectoriesAndFocusAfterQuit restorationtests 4
    run_stage window-restoration \
        GhosttyUITests/GhosttyRestorationUITests/testNativeWindowsRestoreTabsAndHonorNeverPolicy restorationtests 5
fi
printf '\nSelected baseline checks passed. Review results and screenshots in %s\n' "$run_dir"
if [[ "$mode" != --units-only ]]; then
    printf 'For the hands-on check: ./test/gustty/test-baseline.sh --manual-scroll\n'
fi
}

# A pipe also works in restricted shells that cannot open /dev/fd for process substitution.
run_checks 2>&1 | tee "$run_dir/runner.log"
