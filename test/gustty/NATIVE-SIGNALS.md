# Native provider status investigation

[probe-native-signals.py](probe-native-signals.py) records a real provider in an
isolated PTY with Gustty hooks disabled. It does not launch Gustty, move desktop
focus, capture screenshots, or change provider configuration. Use it to evaluate
native status before changing an app integration.

## Run a probe

From the repository root, with the provider installed and signed in:

```sh
python3 test/gustty/probe-native-signals.py --provider codex --timeout 900
python3 test/gustty/probe-native-signals.py --provider claude --timeout 900
```

Each invocation creates a fresh temporary workspace. Codex uses a private
`CODEX_HOME`, a read-only sandbox, hooks disabled, and foreground mode. Its auth
file is temporarily linked from the normal home and unlinked during cleanup.
Update checks are disabled in the private home and invocation. Synthetic input
is refused if an update-installation prompt is nevertheless observed; timed
Enter presses must never approve an installer.
The small probes select GPT-6.1-Sol with low reasoning effort. Claude uses the
signed-in account and normal session storage, but disables all hooks and settings
sources for this invocation. A per-invocation rule asks permission for Bash.
Neither probe reads existing conversation history. Model prompts consume normal
account usage, and providers may retain the new synthetic conversations.

The recorder removes inherited Gustty/provider session identity and uses
`TERM_PROGRAM=ghostty`. It answers ordinary terminal capability queries and the
OSC 7501 support query. `--no-status-query-reply` suppresses the latter reply.
This small observer is not a terminal emulator or an app integration test.

Control it with JSON lines on stdin. Long text and Enter should be sent
separately so the provider does not mistake the whole write for pasted text:

```json
{"phase":"completion","send":"Do not use tools. Reply exactly NATIVE_STATUS_READY."}
{"after":0.5,"key":"enter"}
{"screen":true}
```

`after` schedules a command relative to its receipt, avoiding controller latency
in interruption tests. Keys include `enter`, `escape`, `ctrl-c`, `ctrl-z`, `up`,
`down`, and `shift-tab`. `screen` prints an in-memory diagnostic on request;
`snapshot` requests Claude's JSON status. Status is never inferred from screen
text. A phase marker labels observations; it does not assert a test passed.

For an interruption, request a bounded sleep, verify its exact command before
approving any permission request, and schedule Escape while it is running.
Question coverage must verify that the provider actually called the intended
tool. Codex's synchronous question tool needs Plan mode; its asynchronous tool
has different status semantics. Do not count a plain-text question as either.

Use `--job-control` for Ctrl-Z/`fg`: it launches the provider as a foreground job
of an isolated `zsh -d -f -i`. A direct `forkpty` child has an orphaned process
group, which cannot establish ordinary shell suspension behavior. After Ctrl-Z,
check `jobs -l`, then send `fg` and Enter. Quit the provider normally and send
`exit` to the shell. Job cleanup verifies the group still belongs to that PTY
session before signalling it.

Normally quit with `/quit` for Codex or `/exit` for Claude. `{"stop":true}` or
Ctrl-C in the controller ends the recorder and cleans up its owned process
groups. The watchdog also cleans up and returns failure. Use only bounded
synthetic commands, without persistent services or unrelated process groups.

## Evidence and interpretation

Artifacts live under ignored `macos/build/gustty/native-signals/run-*`:

- `probe-source.py` and its SHA-256 capture the recorder used for that run.
- `process.json` identifies the owned PTY/provider processes.
- `signals.jsonl` contains timestamps, phase labels, status, blocking kind,
  provider name and root-versus-child reports. Claude snapshots match only the
  provider PID and canonical test workspace, retaining status fields only.
- `summary.json` records completion, cleanup and observed states. **Recorded
  means the recording completed; it does not mean behavioral parity passed.**

The observer omits OSC titles, messages and child identifiers from its log.
Screen output is bounded and only printed on demand. Provider-owned private
history, including the probe's Codex home, can still contain synthetic prompts
and account metadata; keep artifacts out of Git and review before sharing.

Offline regressions need no account, model or desktop:

```sh
python3 test/gustty/test-native-signals.py
```

They cover chunk boundaries, Unicode/C1 ambiguity, query replies, malformed and
oversized sequences, metadata filtering, environment isolation, process cleanup
guards and a real PTY exit using a substituted provider.

## Findings from November 19, 2026

These are observations of Codex **0.170.0** and Claude Code **2.1.329**, with hooks
disabled, rather than guarantees about other releases. Both emitted native
Idle, Working, Done, Blocked with permission/question kinds, and Clear on normal
exit. Claude required a support-query reply. Its supported `agents --json`
matched interactive Idle/Busy/Waiting and permission/input-needed reasons.

| Case | Codex | Claude Code |
| --- | --- | --- |
| Synchronous question | Blocked/question in Plan mode, Working after answer, then Done | Blocked/question, Working after answer, then Done |
| Asynchronous question | Actual accepted tool call reported Done before the question was answered | Separate async-question tool not tested |
| Escape during a running sleep | Working to Idle | Working/Busy to Idle |
| Ctrl-Z at idle, then `fg` | Clear on suspend, Idle on resume | Shell confirmed suspension, but no new OSC report on suspend/resume; JSON remained Idle |
| Background command after main reply | Done while the command was still running; no child report observed | Child Working/Clear reports; root stayed Working and JSON Busy until background completion |
| One subagent, parent waiting | Root Working to Done; no separate child OSC report observed | Child Working/Clear reports followed by root Done |

The async-question result was repeated after fixing a recorder bug in handling
UTF-8 continuation bytes that resembled C1 OSC. Missing-signal claims from runs
before that correction are not reliable. The original attempts, including a
timeout and a cleanup error, remain in local evidence; successful corrected runs
are listed separately in `macos/build/gustty/native-signals/validation.json`.

These results do **not** justify removing hooks yet. Codex's pending async
question needs a reliable replacement or an explicit product decision; treating
native Done as equivalent would lose Needs input and its notification. Native
status also needs process lifecycle handling, and a Done main turn cannot be
assumed to mean every background activity finished. Authentication/error paths,
arbitrary parallel agent trees and hard crashes were not exercised.

Session names and exact resumable identities require separate validation.
Codex's [status encoder](https://github.com/openai/codex/blob/rust-v0.170.0/codex-rs/tui/src/terminal_program_status.rs)
does not supply the conversation UUID/name; ordinary terminal titles remain a
separate channel. Claude's [documented JSON interface](https://code.claude.com/docs/en/agent-view#list-sessions-as-json)
also supplies identity fields, but quit/relaunch restoration was not part of
this status probe.

The existing parser delivers both OSC reports and support queries to
[the full runtime handler](../../src/termio/stream_handler.zig), which currently
ignores `.program_status`. A future generic bridge must handle negotiation as
well as report delivery. No application or libghostty code changed for this
investigation; the currently working hook integrations remain in place.
