#!/usr/bin/env python3
"""Exercise shipped agent shell wrappers without an app, account or model."""

from itertools import product
import json
import os
from pathlib import Path
import shlex
import shutil
import subprocess
import sys
import tempfile
import time
import unittest

REPO = Path(__file__).resolve().parents[2]
SHELLS = {
    "zsh": ("zsh", ["-f", "-i", "-c"], "zsh/ghostty-integration", "_ghostty_deferred_init"),
    "bash": ("bash", ["--noprofile", "--norc", "-i", "-c"], "bash/ghostty.bash", "__ghostty_precmd"),
    "fish": ("fish", ["--no-config", "-i", "-c"], "fish/vendor_conf.d/ghostty-shell-integration.fish", "emit fish_prompt"),
}
SSH_SHELLS = {**SHELLS, "nu": ("nu", ["--no-config-file", "-c"], "nushell/vendor/autoload/ghostty.nu", "")}


class AgentShellTests(unittest.TestCase):
    def run_shell(self, name, *, provider_name="codex", before="", command=None, changes=None, app_binary=None,
                  include_context=False, expected_reports=None):
        command = command or provider_name + " 'two words' '' '--model=a b'"
        executable, flags, source, setup = SSH_SHELLS[name]
        shell = shutil.which(executable)
        if shell is None:
            self.skipTest(f"{name} is not installed")
        with tempfile.TemporaryDirectory(prefix="gustty-shell-") as directory:
            root = Path(directory)
            log = root / "arguments.json"
            cli = root / "Gustty app's CLI"
            provider = root / provider_name
            bin_dir = root / "Terminal app's bundle/Contents/MacOS"
            binaries = [(cli, "wrapper", 23), (provider, "provider", 17)]
            if app_binary:
                bin_dir.mkdir(parents=True)
                binaries.append((bin_dir / "ghostty", "ghostty", 29))
                if app_binary == "gustty":
                    binaries.append((bin_dir / "gustty", "gustty", 31))
            for path, kind, status in binaries:
                path.write_text(
                    f"#!{sys.executable}\nimport json, os, sys, time\n"
                    f"record = {{'kind': {kind!r}, 'arguments': sys.argv[1:]}}\n"
                    "if sys.argv[1:4] == ['+gustty', 'integrations', 'report-shell']:\n"
                    " assert sys.argv[4:] in ([], ['--retry'])\n"
                    " record = {key: os.environ.get(key) for key in ['GUSTTY_INTEGRATION_SHELL', 'GUSTTY_CODEX_WRAPPER', 'GUSTTY_CLAUDE_WRAPPER', 'GUSTTY_DISABLE_CODEX_INTEGRATION', 'GUSTTY_DISABLE_CLAUDE_INTEGRATION', 'PATH']}\n"
                    " record['retry'] = '--retry' in sys.argv\n"
                    " if os.environ.get('GUSTTY_SHELL_BLOCK_REPORT') == '1':\n"
                    "  deadline = time.monotonic() + 2\n"
                    "  while not os.path.exists(os.environ['GUSTTY_SHELL_REPORT_GATE']) and time.monotonic() < deadline: time.sleep(0.01)\n"
                    "  record['promptReturned'] = os.path.exists(os.environ['GUSTTY_SHELL_REPORT_GATE'])\n"
                    " with open(os.environ['GUSTTY_SHELL_CONTEXT_LOG'], 'a') as output: output.write(json.dumps(record) + '\\n')\n"
                    " sys.exit(int(os.environ.get('GUSTTY_SHELL_REPORT_EXIT', '0')))\n"
                    "if sys.argv[1:4] == ['+gustty', 'agents', 'restore']:\n"
                    " assert not os.environ.get('GUSTTY_RESUME_TOKEN'), 'token leaked to child'\n"
                    " if os.environ.get('GUSTTY_SHELL_REQUIRE_HEALTH') == '1':\n"
                    "  assert os.path.exists(os.environ['GUSTTY_SHELL_CONTEXT_LOG']), 'parent context missing before resume'\n"
                    " previous = os.environ['GUSTTY_SHELL_TEST_LOG']\n"
                    " record['attempts'] = (json.load(open(previous))['attempts'] if os.path.exists(previous) else 0) + 1\n"
                    "with open(os.environ['GUSTTY_SHELL_TEST_LOG'], 'w') as output:\n"
                    " json.dump(record, output)\n"
                    f"sys.exit({status})\n"
                )
                path.chmod(0o700)
            environment = dict(os.environ, PATH=str(root) + os.pathsep + os.environ.get("PATH", ""),
                               GUSTTY_CLI=str(cli), GUSTTY_TERMINAL_ID="00000000-0000-4000-8000-000000000001",
                               GUSTTY_DISABLE_CODEX_INTEGRATION="0", GUSTTY_DISABLE_CLAUDE_INTEGRATION="0",
                               GUSTTY_AGENT_COMMANDS="", GUSTTY_DISABLE_CUSTOM_AGENT_INTEGRATION="0",
                               GUSTTY_SHELL_TEST_LOG=str(log),
                               GUSTTY_SHELL_CONTEXT_LOG=str(root / "contexts.jsonl"),
                               GUSTTY_SHELL_REPORT_GATE=str(root / "prompt-returned"),
                               GUSTTY_AGENT_ID="", CODEX_THREAD_ID="", CLAUDECODE="",
                               GUSTTY_RESUME_TOKEN="",
                               GHOSTTY_BIN_DIR=str(bin_dir),
                               GHOSTTY_RESOURCES_DIR=str(REPO / "src"),
                               GHOSTTY_SHELL_FEATURES="", GHOSTTY_BASH_INJECT="", TERM="xterm-256color")
            for key, value in (changes or {}).items():
                if value is None:
                    environment.pop(key, None)
                else:
                    environment[key] = value
            integration = shlex.quote(str(REPO / "src/shell-integration" / source))
            # A prompt parses the command after startup aliases are defined.
            if name == "nu":
                script = f"source {integration}\nuse ghostty ssh\n{command}"
            else:
                script = "\n".join(part for part in (before, f"source {integration}", setup,
                                                    "eval " + shlex.quote(command)) if part)
            result = subprocess.run([shell, *flags, script], env=environment, stdin=subprocess.DEVNULL,
                                    capture_output=True, text=True, timeout=10)
            record = json.loads(log.read_text()) if log.exists() else None
            # Background reporters have null stdio, so process.communicate()
            # intentionally does not wait for them. Keep their fixture alive.
            if expected_reports is None:
                expected_reports = int(name != "nu" and bool(environment.get("GUSTTY_TERMINAL_ID"))
                    and bool(environment.get("GUSTTY_CLI"))
                    and not any(environment.get(key) for key in ("GUSTTY_AGENT_ID", "CODEX_THREAD_ID", "CLAUDECODE")))
            context_log = root / "contexts.jsonl"
            deadline = time.monotonic() + 3
            while True:
                contexts = [json.loads(line) for line in context_log.read_text().splitlines()] if context_log.exists() else []
                if len(contexts) >= expected_reports or time.monotonic() >= deadline:
                    break
                time.sleep(0.01)
            self.assertEqual(len(contexts), expected_reports, (contexts, result.stderr))
            if include_context:
                return result, record, contexts
            return result, record

    def test_registered_custom_commands_preserve_arguments_and_exit_status(self):
        for name in SHELLS:
            for program in ("my-program", "other.agent_v2"):
                with self.subTest(shell=name, program=program):
                    result, record = self.run_shell(name, provider_name=program,
                        changes={"GUSTTY_AGENT_COMMANDS": "my-program:other.agent_v2:my-program"},
                        command=program + " 'two words' '' '$(nope)' 'a; b' --unknown-flag")
                    self.assertEqual(result.returncode, 23, result.stderr)
                    self.assertEqual(record, {"kind": "wrapper", "arguments": [
                        "+gustty", "agents", "auto-custom", "--", program, "two words", "", "$(nope)", "a; b", "--unknown-flag"]})

    def test_custom_wrappers_preserve_functions_and_explicit_bypass_aliases(self):
        for name in SHELLS:
            definitions = (["function my-program; command my-program custom $argv; end", "alias my-program 'command my-program custom'"]
                           if name == "fish" else [
                               'my-program() { command my-program custom "$@"; }',
                               "alias my-program='command my-program custom'"])
            for definition in definitions:
                with self.subTest(shell=name, definition=definition):
                    result, record = self.run_shell(name, provider_name="my-program", before=definition,
                        changes={"GUSTTY_AGENT_COMMANDS": "my-program"})
                    self.assertEqual(result.returncode, 17, result.stderr)
                    self.assertEqual(record["arguments"], ["custom", "two words", "", "--model=a b"])
                    self.assertNotIn("error", result.stderr.lower())

    def test_custom_alias_options_reach_integration_in_either_startup_order(self):
        for name, alias_first in product(("zsh", "bash"), (True, False)):
            with self.subTest(shell=name, alias_first=alias_first):
                alias = "alias my-program='my-program --model example'"
                command = "my-program 'two words' ''"
                # A command entered at the next prompt is parsed after the
                # alias definition, including when integration ran first.
                result, record = self.run_shell(name, provider_name="my-program",
                    before=alias if alias_first else "", command=command if alias_first else alias + "\neval " + shlex.quote(command),
                    changes={"GUSTTY_AGENT_COMMANDS": "my-program"})
                self.assertEqual(result.returncode, 23, result.stderr)
                self.assertEqual(record, {"kind": "wrapper", "arguments": [
                    "+gustty", "agents", "auto-custom", "--", "my-program", "--model", "example", "two words", ""]})

    def test_custom_alias_does_not_hide_an_existing_function_or_builtin(self):
        for name in ("zsh", "bash"):
            with self.subTest(shell=name, kind="function"):
                result, record = self.run_shell(name, provider_name="my-program",
                    before='function my-program { command my-program custom "$@"; }\nalias my-program="my-program --model example"',
                    changes={"GUSTTY_AGENT_COMMANDS": "my-program"})
                self.assertEqual(result.returncode, 17, result.stderr)
                self.assertEqual(record, {"kind": "provider", "arguments": [
                    "custom", "--model", "example", "two words", "", "--model=a b"]})
            with self.subTest(shell=name, kind="builtin"):
                result, record = self.run_shell(name, before="alias echo='echo aliased'",
                    command="echo preserved", changes={"GUSTTY_AGENT_COMMANDS": "echo"})
                self.assertEqual(result.returncode, 0, result.stderr)
                self.assertIn("aliased preserved", result.stdout)
                self.assertIsNone(record)

    def test_custom_registration_leaves_shell_commands_and_stock_functions_intact(self):
        for name in SHELLS:
            names = ["echo", "printf", "if", "for", "command", "source", "time", "cd", "eval", "read",
                     "set", "return", "type", "true", "false", "test", "break", "continue", "while", "builtin"]
            if name == "fish":
                names.append("fish_prompt")
                query = "functions -- " + " ".join(names) + " | string collect"
                before = "type --type cd fish_prompt >/dev/null\nset gustty_test_functions (" + query + ")"
                command = ("set gustty_test_after (" + query + ")\n" +
                           'test "$gustty_test_functions" = "$gustty_test_after"; or exit 81\necho preserved')
            else:
                query = ("builtin declare -f -- " if name == "bash" else "builtin functions -- ") + " ".join(names)
                before = "gustty_test_functions=\"$(" + query + ")\""
                command = ("gustty_test_after=\"$(" + query + ")\"\n" +
                           '[[ "$gustty_test_functions" == "$gustty_test_after" ]] || exit 81\necho preserved')
            with self.subTest(shell=name):
                result, record = self.run_shell(name, before=before, command=command,
                    changes={"GUSTTY_AGENT_COMMANDS": ":".join(names)})
                self.assertEqual(result.returncode, 0, result.stderr)
                self.assertIn("preserved", result.stdout)
                self.assertIsNone(record)

    def test_custom_wrappers_bypass_without_context_or_when_disabled_or_nested(self):
        for name in SHELLS:
            for change in [{"GUSTTY_TERMINAL_ID": None}, {"GUSTTY_CLI": None}, {"GUSTTY_AGENT_COMMANDS": "other-program"},
                           {"GUSTTY_DISABLE_CUSTOM_AGENT_INTEGRATION": "1"}, {"GUSTTY_AGENT_ID": "parent"},
                           {"CODEX_THREAD_ID": "parent"}, {"CLAUDECODE": "1"}]:
                with self.subTest(shell=name, change=change):
                    result, record = self.run_shell(name, provider_name="my-program",
                        changes={"GUSTTY_AGENT_COMMANDS": "my-program", **change})
                    self.assertEqual(result.returncode, 17, result.stderr)
                    self.assertEqual(record["kind"], "provider")

    def test_custom_commands_bypass_with_command_and_fall_back_without_launcher(self):
        for name in SHELLS:
            commands = ["command my-program hello", "command /bin/sh -c 'my-program hello'",
                        ("set -e GUSTTY_CLI\n" if name == "fish" else "unset GUSTTY_CLI\n") + "my-program hello"]
            for command in commands:
                with self.subTest(shell=name, command=command):
                    result, record = self.run_shell(name, provider_name="my-program", command=command,
                        changes={"GUSTTY_AGENT_COMMANDS": "my-program"})
                    self.assertEqual(result.returncode, 17, result.stderr)
                    self.assertEqual(record, {"kind": "provider", "arguments": ["hello"]})

    def test_custom_registration_text_cannot_execute_shell_syntax_or_replace_providers(self):
        for name in SHELLS:
            changes = {"GUSTTY_AGENT_COMMANDS": "codex:claude:gustty:ghostty:bad name:a;echo INJECTED:a$(echo INJECTED):a'quote:../path:\n"}
            with self.subTest(shell=name):
                result, record = self.run_shell(name, changes=changes)
                self.assertEqual(result.returncode, 23, result.stderr)
                self.assertEqual(record["arguments"][2], "auto-codex")
                self.assertNotIn("INJECTED", result.stdout + result.stderr)
                self.assertNotIn("syntax error", result.stderr.lower())

    def test_arguments_paths_and_exit_status(self):
        for name, provider_name in product(SHELLS, ("codex", "claude")):
            with self.subTest(shell=name, provider=provider_name):
                result, record = self.run_shell(name, provider_name=provider_name)
                self.assertEqual(result.returncode, 23, result.stderr)
                self.assertEqual(record, {"kind": "wrapper", "arguments": [
                    "+gustty", "agents", "auto-" + provider_name, "--", "two words", "", "--model=a b"]})

    def test_no_wrapper_outside_gustty_or_when_disabled(self):
        for name, provider_name in product(SHELLS, ("codex", "claude")):
            for changes in ({"GUSTTY_TERMINAL_ID": None}, {"GUSTTY_CLI": None},
                            {"GUSTTY_DISABLE_" + provider_name.upper() + "_INTEGRATION": "1"}):
                with self.subTest(shell=name, provider=provider_name, changes=changes):
                    result, record = self.run_shell(name, provider_name=provider_name, changes=changes)
                    self.assertEqual(result.returncode, 17, result.stderr)
                    self.assertEqual(record["kind"], "provider")
                    self.assertEqual(record["arguments"], ["two words", "", "--model=a b"])

    def test_existing_user_functions_win(self):
        for name, provider_name in product(SHELLS, ("codex", "claude")):
            with self.subTest(shell=name, provider=provider_name):
                definition = (f"function {provider_name}; command {provider_name} custom $argv; end" if name == "fish"
                              else provider_name + "() { command " + provider_name + " custom \"$@\"; }")
                result, record = self.run_shell(name, provider_name=provider_name, before=definition)
                self.assertEqual(result.returncode, 17, result.stderr)
                self.assertEqual(record["arguments"], ["custom", "two words", "", "--model=a b"])

    def test_missing_launcher_falls_back_and_command_bypasses(self):
        for name, provider_name in product(SHELLS, ("codex", "claude")):
            for command in (("set -e GUSTTY_CLI\n" if name == "fish" else "unset GUSTTY_CLI\n") + provider_name + " hello",
                            "command " + provider_name + " hello"):
                with self.subTest(shell=name, provider=provider_name, command=command):
                    result, record = self.run_shell(name, provider_name=provider_name, command=command)
                    self.assertEqual(result.returncode, 17, result.stderr)
                    self.assertEqual(record, {"kind": "provider", "arguments": ["hello"]})

    def test_alias_options_reach_integration(self):
        # Fish aliases are functions, intentionally preserved by the case above.
        for name, provider_name in product(("zsh", "bash"), ("codex", "claude")):
            with self.subTest(shell=name, provider=provider_name):
                result, record = self.run_shell(name, provider_name=provider_name,
                                                before=f"alias {provider_name}='{provider_name} --model example'")
                self.assertEqual(result.returncode, 23, result.stderr)
                self.assertEqual(record["arguments"], ["+gustty", "agents", "auto-" + provider_name, "--",
                                                       "--model", "example", "two words", "", "--model=a b"])

    def test_provider_opt_outs_are_independent(self):
        for name, provider_name in product(SHELLS, ("codex", "claude")):
            other = "CLAUDE" if provider_name == "codex" else "CODEX"
            with self.subTest(shell=name, provider=provider_name):
                result, record = self.run_shell(name, provider_name=provider_name,
                                                changes={"GUSTTY_DISABLE_" + other + "_INTEGRATION": "1"})
                self.assertEqual(result.returncode, 23, result.stderr)
                self.assertEqual(record["arguments"][2], "auto-" + provider_name)

    def test_wrappers_are_not_exported_into_child_scripts(self):
        for name, provider_name in product(SHELLS, ("codex", "claude")):
            with self.subTest(shell=name, provider=provider_name):
                result, record = self.run_shell(name, provider_name=provider_name,
                                                command="command /bin/sh -c '" + provider_name + " hello'")
                self.assertEqual(result.returncode, 17, result.stderr)
                self.assertEqual(record, {"kind": "provider", "arguments": ["hello"]})

    def test_health_observations_detect_overrides_and_only_publish_changes(self):
        for name in SHELLS:
            replacement = ("function claude; command claude PRIVATE_FUNCTION_BODY $argv; end" if name == "fish"
                           else 'claude() { command claude PRIVATE_FUNCTION_BODY "$@"; }')
            command = "\n".join(["__gustty_report_integrations", "__gustty_report_integrations", replacement,
                                  "__gustty_report_integrations", "__gustty_report_integrations"])
            with self.subTest(shell=name):
                result, _, contexts = self.run_shell(name, command=command, include_context=True, expected_reports=2)
                self.assertEqual(result.returncode, 0, result.stderr)
                self.assertEqual(len(contexts), 2, (contexts, result.stderr))
                contexts.sort(key=lambda context: context["GUSTTY_CLAUDE_WRAPPER"])
                self.assertEqual(contexts[0]["GUSTTY_CODEX_WRAPPER"], "active")
                self.assertEqual(contexts[0]["GUSTTY_CLAUDE_WRAPPER"], "active")
                self.assertEqual(contexts[1]["GUSTTY_CLAUDE_WRAPPER"], "custom_function")
                self.assertEqual(contexts[1]["GUSTTY_INTEGRATION_SHELL"], name)
                self.assertNotIn("PRIVATE_FUNCTION_BODY", json.dumps(contexts))

    def test_health_reports_aliases_and_opt_outs_without_replacing_them(self):
        for name in ("zsh", "bash"):
            with self.subTest(shell=name):
                result, _, contexts = self.run_shell(name, before="alias claude='command claude --model example'",
                    command="__gustty_report_integrations", changes={"GUSTTY_DISABLE_CODEX_INTEGRATION": "1"}, include_context=True)
                self.assertEqual(result.returncode, 0, result.stderr)
                self.assertEqual(len(contexts), 1, (contexts, result.stderr))
                self.assertEqual(contexts[0]["GUSTTY_CLAUDE_WRAPPER"], "alias")
                self.assertEqual(contexts[0]["GUSTTY_DISABLE_CODEX_INTEGRATION"], "1")
                self.assertEqual(contexts[0]["GUSTTY_CODEX_WRAPPER"], "missing")

    def test_health_queues_one_retry_worker_and_nested_agents_never_publish(self):
        command = "\n".join(["__gustty_report_integrations"] * 7)
        for name in SHELLS:
            with self.subTest(shell=name, case="retry"):
                result, _, contexts = self.run_shell(name, command=command,
                    changes={"GUSTTY_SHELL_REPORT_EXIT": "7"}, include_context=True)
                self.assertEqual(result.returncode, 0, result.stderr)
                self.assertEqual(len(contexts), 1, (contexts, result.stderr))
                self.assertTrue(contexts[0]["retry"])
            for key in ("GUSTTY_AGENT_ID", "CODEX_THREAD_ID", "CLAUDECODE"):
                with self.subTest(shell=name, nested=key):
                    result, _, contexts = self.run_shell(name, command=command, changes={key: "nested"}, include_context=True)
                    self.assertEqual(result.returncode, 0, result.stderr)
                    self.assertEqual(contexts, [])

    def test_prompt_and_path_changes_do_not_wait_for_health_reports(self):
        for name in SHELLS:
            change_path = 'set -gx PATH /gustty-test-path $PATH' if name == 'fish' else 'export PATH="/gustty-test-path:$PATH"'
            command = '\n'.join([change_path, '__gustty_report_integrations',
                                 'printf ready > "$GUSTTY_SHELL_REPORT_GATE"', 'printf prompt-returned'])
            with self.subTest(shell=name):
                result, _, contexts = self.run_shell(name, command=command,
                    changes={"GUSTTY_SHELL_BLOCK_REPORT": "1"}, include_context=True, expected_reports=2)
                self.assertEqual(result.returncode, 0, result.stderr)
                self.assertTrue(all(context["promptReturned"] and context["retry"] for context in contexts), contexts)
                self.assertEqual(sum(context["PATH"].startswith('/gustty-test-path:') for context in contexts), 1)
                self.assertIn('prompt-returned', result.stdout)
                self.assertNotRegex(result.stdout + result.stderr, r'\[\d+\]|report-shell|Done|disown')

    def test_restored_shell_claims_once_and_survives_failure(self):
        token = "00000000-0000-4000-8000-000000000002"
        commands = {"zsh": "_ghostty_precmd; _ghostty_precmd; test -z \"${GUSTTY_RESUME_TOKEN:-}\"",
                    "bash": "__ghostty_precmd; __ghostty_precmd; test -z \"${GUSTTY_RESUME_TOKEN:-}\"",
                    "fish": "emit fish_prompt; emit fish_prompt; not set -q GUSTTY_RESUME_TOKEN"}
        for name, command in commands.items():
            with self.subTest(shell=name):
                result, record = self.run_shell(name, command=command,
                    changes={"GUSTTY_RESUME_TOKEN": token, "GUSTTY_SHELL_REQUIRE_HEALTH": "1"})
                self.assertEqual(result.returncode, 0, result.stderr)
                self.assertEqual(record, {"kind": "wrapper", "arguments": ["+gustty", "agents", "restore", token], "attempts": 1})

    def test_ssh_uses_current_bundle_executable_and_preserves_arguments(self):
        for name in SSH_SHELLS:
            for binary, status in [("gustty", 31), ("ghostty", 29)]:
                with self.subTest(shell=name, executable=binary):
                    result, record = self.run_shell(name, app_binary=binary,
                                                    command="ssh 'user@host' 'two words' ''",
                                                    changes={"GHOSTTY_SHELL_FEATURES": "ssh-env"})
                    self.assertEqual(result.returncode, status, result.stderr)
                    self.assertEqual(record, {"kind": binary, "arguments": [
                        "+ssh", "--terminfo=false", "--", "user@host", "two words", ""]})


if __name__ == "__main__":
    unittest.main()
