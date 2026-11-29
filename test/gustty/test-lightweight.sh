#!/bin/bash
set -euo pipefail

repo_dir="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd)"
cd "$repo_dir"

for tool in python3 git bash zsh fish; do
    if ! command -v "$tool" >/dev/null 2>&1; then
        printf 'Missing required tool: %s\n' "$tool" >&2
        exit 1
    fi
done

printf 'Checking Python syntax...\n'
python3 -m compileall -q macos/gustty test/gustty

printf 'Checking shell syntax...\n'
for script in macos/gustty/build.sh macos/gustty/extensions/tasks/build.sh \
    test/gustty/*.sh test/gustty/fixtures/*.sh \
    src/shell-integration/gustty/integration.bash; do
    bash -n "$script"
done
zsh -n src/shell-integration/gustty/integration.zsh
fish --no-execute src/shell-integration/gustty/integration.fish

printf 'Checking agent shell integration...\n'
python3 test/gustty/test-agent-shell.py
printf 'Checking test evidence validation...\n'
python3 test/gustty/test-evidence.py
printf 'Checking license inventory and source packaging...\n'
python3 macos/gustty/licenses.py
python3 test/gustty/test-licenses.py
printf 'Checking the test runner with offline fixtures...\n'
python3 test/gustty/test-ui-runner.py
