#!/usr/bin/env python3
"""Exercise the Codex restoration supervisor with fake providers and the real Swift lookup."""

import json
import os
from pathlib import Path
import select
import subprocess
import sys
import tempfile
import time
import unittest


class CodexRestorationProbeTests(unittest.TestCase):
    def test_pid_isolation_failed_exec_and_update_input_guard(self):
        helper = Path(__file__).with_name("probe-codex-restoration.py").resolve()
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            binary = root / "bin/codex"
            binary.parent.mkdir()
            body = "#!" + sys.executable + "\n" + r'''
import os, sys, time, tty
from pathlib import Path
if '--version' in sys.argv:
    print('codex-cli fixture')
    sys.exit(0)
home = Path(os.environ['CODEX_HOME'])
if 'resume' in sys.argv:
    identity = sys.argv[sys.argv.index('resume') + 1]
    rollout = home / 'sessions' / ('rollout-' + identity + '.jsonl')
    rollout.parent.mkdir(exist_ok=True)
    writer = rollout.open('a')
if '--fixture-update' in sys.argv:
    tty.setraw(0)
    os.write(1, b'Update now (runs `brew upgrade --cask codex`)\r\n')
os.write(1, b'\x1b]7501;state=idle:app=fixture\x07')
if '--fixture-update' in sys.argv:
    (home / 'input-delivered').write_bytes(os.read(0, 1024))
time.sleep(60)
'''
            binary.write_text(body)
            binary.chmod(0o700)
            home = root / "normal-home"
            home.mkdir()
            (home / "auth.json").write_text("fixture only")
            env = dict(os.environ, CODEX_HOME=str(home),
                       PATH=str(binary.parent) + os.pathsep + os.environ.get("PATH", ""))
            process = subprocess.Popen([sys.executable, str(helper), "--timeout", "60"], env=env,
                                       stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE)
            records, pending = [], bytearray()

            def send(value):
                process.stdin.write((json.dumps(value) + "\n").encode())
                process.stdin.flush()

            def until(predicate):
                deadline = time.monotonic() + 40
                while not predicate(records):
                    if time.monotonic() > deadline:
                        self.fail("Timed out awaiting probe metadata")
                    ready, _, _ = select.select([process.stdout], [], [], 0.1)
                    if not ready:
                        continue
                    chunk = os.read(process.stdout.fileno(), 65536)
                    if not chunk:
                        self.fail("Probe ended before expected metadata: " + process.stderr.read().decode())
                    pending.extend(chunk)
                    while b"\n" in pending:
                        line, _, rest = pending.partition(b"\n")
                        pending[:] = rest
                        records.append(json.loads(line))

            def observed(target, identity):
                return lambda rows: any(r.get("target") == target and r.get("source") == "production-metadata"
                                        and r.get("sessionID") == identity and r.get("alive") for r in rows)

            try:
                until(lambda rows: any(r.get("ready") for r in rows))
                run = Path(next(r["artifacts"] for r in records if "artifacts" in r))
                first = "01234567-89ab-4cde-8fab-0123456789ab"
                second = "11234567-89ab-4cde-8fab-0123456789ab"
                send({"start": "one", "arguments": ["resume", first]})
                until(observed("one", first))
                send({"start": "two", "arguments": ["resume", second]})
                until(observed("two", second))
                send({"target": "one", "lookupHome": "wrong"})
                until(lambda rows: any(r.get("lookupHome") == "wrong" and r.get("sessionID") is None for r in rows))

                binary.write_text("#!/missing-interpreter-for-codex-restoration-fixture\n")
                send({"start": "broken"})
                until(lambda rows: any(r.get("source") == "exit" and r.get("target") == "broken" for r in rows))
                self.assertFalse((run / "summary.json").exists(), "Failed child exec ran parent cleanup")
                self.assertTrue(Path(json.loads((run / "workspace.json").read_text())["path"]).exists())
                self.assertTrue((run / "home-primary/auth.json").is_symlink())

                binary.write_text(body)
                send({"start": "updater", "arguments": ["--fixture-update"]})
                until(lambda rows: any(r.get("source") == "osc7501" and r.get("target") == "updater" for r in rows))
                send({"target": "updater", "key": "enter"})
                process.wait(timeout=10)
                self.assertNotEqual(process.returncode, 0)
                summary = json.loads((run / "summary.json").read_text())
                self.assertEqual(summary["result"], "Incomplete")
                self.assertIn("update prompt", summary["error"])
                self.assertTrue(summary["processesCleaned"])
                self.assertFalse((run / "home-primary/input-delivered").exists())
                self.assertFalse(any(p.is_symlink() for p in run.glob("home-*/auth.json")))
                self.assertEqual((home / "auth.json").read_text(), "fixture only")
            finally:
                if process.poll() is None:
                    process.terminate()
                    try:
                        process.wait(timeout=8)
                    except subprocess.TimeoutExpired:
                        process.kill()
                        process.wait()
                process.stdin.close()
                process.stdout.close()
                process.stderr.close()


if __name__ == "__main__":
    unittest.main()
