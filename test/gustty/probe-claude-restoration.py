#!/usr/bin/env python3
"""Observe hook-free Claude identity/status and exact-session reopening.

Uses the headless Codex restoration controller and Claude's supported
agents --json interface.
Starts only fresh synthetic workspaces; normal account authentication is reused.
No desktop automation, global hooks/settings edits, or transcript inspection.
"""

import hashlib
import importlib.util
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import uuid


spec = importlib.util.spec_from_file_location("identity_controller", Path(__file__).with_name("probe-codex-restoration.py"))
controller = importlib.util.module_from_spec(spec)
spec.loader.exec_module(controller)


def selected_row(rows, pid, work, alive):
    """Filter ownership before retaining any provider-supplied fields."""
    matches = [r for r in rows if isinstance(r, dict) and r.get("pid") == pid
               and isinstance(r.get("cwd"), str) and Path(r["cwd"]).resolve() == work]
    value = {"pid": pid, "alive": alive, "sessionID": None, "matches": len(matches)}
    if not alive or len(matches) != 1:
        return value
    row = matches[0]
    try:
        value["sessionID"] = str(uuid.UUID(row["sessionId"]))
    except (KeyError, ValueError, TypeError, AttributeError):
        pass
    for key in ("kind", "status", "waitingFor", "name"):
        field = row.get(key)
        if isinstance(field, str) and len(field) <= 256:
            value[key] = field
    return value


class ClaudeProvider:
    name = "claude"
    description = __doc__
    output_name = "claude-native-restoration"
    metadata_source = "claude-json"
    session_pattern = r"(?i)session\s*(?:id)?\s*:\s*([0-9a-f-]{36})"

    def __init__(self):
        self.primary_environment = os.environ.get("CLAUDE_CONFIG_DIR")
        self.primary = Path(os.environ.get("CLAUDE_CONFIG_DIR", str(Path.home() / ".claude"))).resolve()

    def capture_source(self, run):
        source = Path(__file__)
        target = run / "sources" / source.name
        shutil.copyfile(source, target)
        path = run / "source.json"
        manifest = json.loads(path.read_text())
        manifest[source.name] = hashlib.sha256(target.read_bytes()).hexdigest()
        path.write_text(json.dumps(manifest, indent=2) + "\n")

    def home_for(self, label, run):
        if label in ("primary", "explicit"):
            return self.primary
        directory = run / ("home-" + label)
        directory.mkdir(mode=0o700, exist_ok=True)
        return directory

    def environment(self, home, explicit=False):
        env = controller.native.environment()
        env.update(DISABLE_UPDATES="1", DISABLE_AUTOUPDATER="1", CLAUDE_CODE_AUTO_CONNECT_IDE="false")
        if home == self.primary and self.primary_environment is not None:
            env["CLAUDE_CONFIG_DIR"] = self.primary_environment
        elif home != self.primary or explicit:
            env["CLAUDE_CONFIG_DIR"] = str(home)
        return env

    def arguments(self, forwarded):
        settings = {"disableAllHooks": True, "permissions": {"ask": ["Bash"]}}
        return ["--setting-sources", "", "--settings", json.dumps(settings), "--permission-mode", "manual",
                "--model", "haiku", "--strict-mcp-config", "--tools", "Bash,AskUserQuestion"] + forwarded

    def observe(self, binary, selected, other_home, work):
        grouped = {}
        alive = {}

        def profile(session):
            return (other_home or session["home"], other_home is None and session.get("homeLabel") == "explicit")

        for _, session in selected:
            try:
                os.kill(session["pid"], 0)
                alive[session["pid"]] = True
            except ProcessLookupError:
                alive[session["pid"]] = False
            if not alive[session["pid"]]:
                continue
            key = profile(session)
            if key not in grouped:
                result = subprocess.run([binary, "agents", "--json"], env=self.environment(key[0], explicit=key[1]),
                                        capture_output=True, text=True, check=True, timeout=5)
                data = json.loads(result.stdout)
                if not isinstance(data, list):
                    raise ValueError("Claude agents --json did not return an array")
                grouped[key] = data
        observations = []
        for _, session in selected:
            rows = grouped.get(profile(session), [])
            value = selected_row(rows, session["pid"], work, alive[session["pid"]])
            observations.append(value)
        return observations


def check_auth():
    provider = ClaudeProvider()
    binary = shutil.which("claude")
    if not binary:
        raise RuntimeError("Claude is not on PATH")
    with tempfile.TemporaryDirectory(prefix="gustty-claude-profile-") as folder:
        for label, home in (("current", provider.primary), ("explicit", provider.primary), ("private", Path(folder))):
            result = subprocess.run([binary, "auth", "status"], env=provider.environment(home, explicit=label == "explicit"),
                                    capture_output=True, text=True, timeout=10)
            data = json.loads(result.stdout)
            print(json.dumps({"profile": label, "exit": result.returncode,
                              "authMethod": data.get("authMethod"), "loggedIn": data.get("loggedIn")}))
    return 0


if __name__ == "__main__":
    sys.exit(check_auth() if sys.argv[1:] == ["--check-auth"] else controller.main(ClaudeProvider()))
