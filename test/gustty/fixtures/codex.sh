#!/bin/sh
# Deterministic provider substitute for GusttyCodexUITests. Stage this from the
# test runner before Xcode starts; executable files written by the sandboxed UI
# runner acquire quarantine flags and cannot be launched directly.
if [ "${1:-}" = --version ]; then printf 'codex-cli 0.167.1\n'; exit 0; fi
printf 'CODEX TEST DOUBLE: started\n'
i=1
while [ ! -f "$GUSTTY_CODEX_FIXTURE/exit" ]; do
    if [ -f "$GUSTTY_CODEX_FIXTURE/$i.json" ]; then
        "$GUSTTY_CLI" +gustty agents codex-hook < "$GUSTTY_CODEX_FIXTURE/$i.json" > /dev/null
        printf 'CODEX TEST DOUBLE: handled %s\n' "$i"
        i=$((i + 1))
    fi
    /bin/sleep 0.05
done
# Deliberately omit SessionEnd: the app must observe process exit.
exit 7
