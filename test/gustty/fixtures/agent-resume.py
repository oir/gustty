#!/usr/bin/python3
"""Offline, interactive Codex/Claude substitute for quit/relaunch tests."""

import json
import os
from pathlib import Path
import subprocess
import sys
import uuid

provider = Path(sys.argv[0]).name
args = sys.argv[1:]
if args == ["--version"]:
    print("codex-cli 0.167.1" if provider == "codex" else "2.1.323 (Claude Code)")
    sys.exit(0)

if provider == "codex":
    assert args.pop(0) == "--no-daemon"
    while args[:1] == ["-c"] and args[1].startswith("hooks."):
        del args[:2]
else:
    assert args.pop(0) == "--settings"
    hooks = json.loads(args.pop(0))["hooks"]

session = ("01234567-89ab-4cde-8fab-0123456789ab" if provider == "codex"
           else "11234567-89ab-4cde-8fab-0123456789ab")
phase = os.environ["GUSTTY_RESUME_FIXTURE_PHASE"]
selection = os.environ.get("GUSTTY_RESUME_FIXTURE_SELECTION") == "1"
unused = args[:2] == ["--model", "unstarted"]
expected = ["--model", "unstarted" if unused else "fixture"]
history = Path(os.environ["GUSTTY_RESUME_FIXTURE"]) / "unused-session.json"
if unused:
    assert provider == "codex"
    # Empty launches get no persisted history. Only a prompt creates a
    # resumable reference, so passing `resume ID` earlier must fail this fixture.
    session = (json.loads(history.read_text())["session"] if phase == "conversation"
               else str(uuid.uuid5(uuid.NAMESPACE_URL, os.environ["GUSTTY_TERMINAL_ID"] + phase)))
if (unused and phase == "conversation") or (not unused and phase != "before"):
    expected += ["resume" if provider == "codex" else "--resume", session]
if selection:
    assert provider == "codex"
    session = "21234567-89ab-4cde-8fab-0123456789ab"
    expected = ["resume", "--last"] if phase == "before" else ["resume", session]
    sessions = Path(os.environ["CODEX_HOME"]) / "sessions/2026/11/15"
    sessions.mkdir(parents=True, exist_ok=True)
    # Like real Codex, retain the selected rollout's writable descriptor while
    # waiting for a prompt. No hook or transcript parsing supplies the identity.
    rollout = (sessions / f"rollout-2026-11-15T12-00-00-{session}.jsonl").open("ab")
assert args == expected, f"Unexpected provider arguments: {args!r}"
assert not os.environ.get("GUSTTY_RESUME_TOKEN"), "Startup token leaked to provider"
record = dict(phase=phase, provider=provider, arguments=args, session=session, pid=os.getpid(),
              terminal=os.environ["GUSTTY_TERMINAL_ID"], directory=os.getcwd())
with open(Path(os.environ["GUSTTY_RESUME_FIXTURE"]) / "launches.jsonl", "a") as output:
    output.write(json.dumps(record) + "\n")


def report(name, **extra):
    payload = dict(hook_event_name=name, session_id=session, cwd=os.getcwd(),
                   turn_id="turn-1", prompt_id="prompt-1", **extra)
    if provider == "codex":
        command = [os.environ["GUSTTY_CLI"], "+gustty", "agents", "codex-hook"]
        result = subprocess.run(command, input=json.dumps(payload).encode(), capture_output=True, timeout=5)
    else:
        command = hooks[name][0]["hooks"][0]["command"]
        result = subprocess.run(command, shell=True, input=json.dumps(payload).encode(), capture_output=True, timeout=5)
    assert result.returncode == 0 and json.loads(result.stdout) == {}, result.stderr


# Real Codex may resume without a startup report. Claude covers the other path.
if not selection and ((unused and phase == "after") or (not unused and (phase == "before" or provider == "claude"))):
    report("SessionStart")
print(f"AGENT READY: {provider} {phase} {session}", flush=True)
for line in sys.stdin:
    if line.strip() == "done":
        if unused:
            history.write_text(json.dumps(dict(session=session)))
        report("UserPromptSubmit")
        report("Stop")
        print("AGENT DONE", flush=True)
    elif line.strip() == "question":
        report("UserPromptSubmit")
        report("PermissionRequest")
        print("AGENT WAITING", flush=True)
    elif line.strip() == "exit":
        # Deliberately omit SessionEnd to check process-exit invalidation too.
        sys.exit(0)
