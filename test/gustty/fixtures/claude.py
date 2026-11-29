#!/usr/bin/python3
"""Offline provider substitute; invoke the hook commands supplied by Gustty."""

import json
import os
from pathlib import Path
import subprocess
import sys
import time

if sys.argv[1:] == ["--version"]:
    print("2.1.323 (Claude Code)")
    sys.exit(0)

args = sys.argv[1:]
assert args[:1] == ["--settings"], "Missing per-invocation hook settings"
settings = json.loads(args[1])
assert set(settings) == {"hooks"}, "The launcher must not change permissions or authentication"
assert args[2:] == ["--model", "fixture"], "Provider arguments were not preserved"
root = Path(os.environ["GUSTTY_CLAUDE_FIXTURE"])
print("CLAUDE TEST DOUBLE: started", flush=True)
number = 1
while not (root / "exit").exists():
    path = root / f"{number}.json"
    if path.exists():
        payload = path.read_bytes()
        event = json.loads(payload)
        entries = settings["hooks"][event["hook_event_name"]]
        for entry in entries:
            if entry.get("matcher") == "^permission_prompt$" and event.get("notification_type") != "permission_prompt":
                continue
            for hook in entry["hooks"]:
                assert hook["type"] == "command"
                result = subprocess.run(hook["command"], shell=True, input=payload,
                                        capture_output=True, timeout=hook["timeout"])
                assert result.returncode == 0 and json.loads(result.stdout) == {}, "Status hook changed provider behavior"
        print(f"CLAUDE TEST DOUBLE: handled {number}", flush=True)
        number += 1
    time.sleep(0.05)
# No SessionEnd: cleanup must follow the actual provider process exiting.
sys.exit(7)
