#!/bin/bash
set -euo pipefail

script_dir="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
repo_dir="$(cd -- "$script_dir/../../../.." && pwd)"
output="$repo_dir/macos/build/gustty/extensions/session-tasks.gustty"
sdk_header="$script_dir/../GusttyUtilityExtension.h"
while [[ "$#" -gt 0 ]]; do
    case "$1" in
        --output|--sdk)
            if [[ "$#" -lt 2 ]]; then printf 'Missing value for %s\n' "$1" >&2; exit 2; fi
            if [[ "$1" == --output ]]; then output="$2"; else sdk_header="$2"; fi
            shift 2 ;;
        *) printf 'Usage: %s [--output BUNDLE_PATH] [--sdk HEADER_PATH]\n' "$0" >&2; exit 2 ;;
    esac
done

mkdir -p "$(dirname -- "$output")"
staging="$(mktemp -d "$(dirname -- "$output")/.native-utility-XXXXXX")"
trap 'rm -rf -- "$staging"' EXIT
bundle="$staging/session-tasks.gustty"
mkdir -p "$bundle/Contents/MacOS" "$(dirname -- "$output")/module-cache"
python3 - "$bundle" "$output" <<'PY'
from pathlib import Path
import plistlib
import sys

path = Path(sys.argv[1]) / "Contents/Info.plist"
output = Path(sys.argv[2])
if output.is_symlink():
    sys.exit("Refusing to replace a symlink")
if output.exists():
    old = plistlib.loads((output / "Contents/Info.plist").read_bytes())
    if old.get("CFBundleIdentifier") != "example.gustty.session-tasks":
        sys.exit("The output already belongs to another bundle")
info = {"CFBundleIdentifier": "example.gustty.session-tasks",
        "CFBundleName": "Extension Tasks", "CFBundleExecutable": "GusttySessionTasks",
        "CFBundlePackageType": "BNDL", "CFBundleShortVersionString": "1.0.0", "CFBundleVersion": "1",
        "NSPrincipalClass": "GusttySessionTasks.TasksExtension", "GusttyUtilityAPIVersion": 3}
path.write_bytes(plistlib.dumps(info))
PY

xcrun swiftc -swift-version 5 -O -parse-as-library -emit-library \
    -module-name GusttySessionTasks -target "$(uname -m)-apple-macos13.0" \
    -Xlinker -install_name -Xlinker @rpath/GusttySessionTasks \
    -module-cache-path "$(dirname -- "$output")/module-cache" \
    -import-objc-header "$sdk_header" \
    "$script_dir/TasksExtension.swift" "$script_dir/TasksView.swift" \
    -o "$bundle/Contents/MacOS/GusttySessionTasks"
codesign --force --sign - --timestamp=none "$bundle"
codesign --verify --strict "$bundle"
python3 - "$bundle" "$output" "$staging" <<'PY'
from pathlib import Path
import sys

bundle, output, staging = map(Path, sys.argv[1:])
previous = staging / "previous.gustty"
if output.exists():
    output.rename(previous)
try:
    bundle.rename(output)
except OSError:
    if previous.exists():
        previous.rename(output)
    raise
PY
printf 'Built independent utility: %s\n' "$output"
