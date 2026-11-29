#!/bin/bash
set -euo pipefail

configuration=Debug
fetch_with_curl=false
install_app=false
zig_args=()
for arg in "$@"; do
    case "$arg" in
        --release) configuration=ReleaseLocal; zig_args=(--release=fast) ;;
        --install) install_app=true ;;
        --fetch-with-curl) fetch_with_curl=true ;;
        --help) printf 'Usage: %s [--release [--install]] [--fetch-with-curl]\n' "$0"; exit 0 ;;
        *) printf 'Usage: %s [--release [--install]] [--fetch-with-curl]\n' "$0" >&2; exit 2 ;;
    esac
done
if [[ "$install_app" == true && "$configuration" != ReleaseLocal ]]; then
    printf '%s\n' '--install requires --release.' >&2
    exit 2
fi

script_dir="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
repo_dir="$(cd -- "$script_dir/../.." && pwd)"
build_dir="$repo_dir/macos/build/gustty"
log_dir="$build_dir/logs/$configuration"
mkdir -p "$log_dir" "$build_dir/zig-global-cache"

finish() {
    local status=$?
    if [[ "$status" -ne 0 ]]; then
        printf '\nGUSTTY BUILD FAILED (exit %s). Logs: %s\n' "$status" "$log_dir" >&2
    fi
}
trap finish EXIT

# Use the same dependency cache from a normal terminal and the coding session.
export ZIG_GLOBAL_CACHE_DIR="$build_dir/zig-global-cache"
cd "$repo_dir"

# A source archive may be unpacked inside another checkout. Keep upstream's
# Git version detection from borrowing that enclosing repository's identity.
export GIT_CEILING_DIRECTORIES="$(dirname -- "$repo_dir")${GIT_CEILING_DIRECTORIES:+:$GIT_CEILING_DIRECTORIES}"

# Revision metadata is optional; compiling and installing do not require .git.
# Accept both ordinary repositories and worktrees, whose .git is a file.
if [[ -e "$repo_dir/.git" ]] &&
    revision=$(git rev-parse HEAD 2>/dev/null) &&
    source_status=$(git status --short 2>/dev/null); then
    printf '%s\n' "$revision" > "$log_dir/revision.txt"
    printf '%s' "$source_status" > "$log_dir/source-status.txt"
else
    printf 'unknown\n' > "$log_dir/revision.txt"
    : > "$log_dir/source-status.txt"
fi

if [[ "$fetch_with_curl" == true ]]; then
    printf 'Fetching pinned dependencies with macOS curl...\n'
    python3 "$script_dir/fetch-deps.py" 2>&1 \
        | tee "$log_dir/deps-fetch.log"
fi

# Build only this Mac's architecture, including the matching optimization mode.
printf 'Building GhosttyKit and resources...\n'
zig build ${zig_args[@]+"${zig_args[@]}"} -Demit-macos-app=false -Dxcframework-target=native 2>&1 \
    | tee "$log_dir/zig-build.log"

# Both local configurations use a separate Gustty identity and ad-hoc signing.
printf 'Building the Gustty %s app...\n' "$configuration"
./macos/build.nu --configuration "$configuration" --action build \
    --architecture "$(uname -m)" --disable-code-coverage 2>&1 \
    | tee "$log_dir/macos-build.log"

app_path="$repo_dir/macos/build/$configuration/Gustty.app"
printf '\nBuilt: %s\nLogs: %s\n' "$app_path" "$log_dir"
if [[ "$install_app" == true ]]; then
    nu --no-config-file "$script_dir/install.nu" "$app_path" 2>&1 | tee "$log_dir/install.log"
fi
