# Claude identity and restoration investigation

This investigation evaluates Claude Code metadata and exact-session restoration
without hooks.
**The supported metadata query works for active identity, but an initial UUID
does not prove that a resumable conversation exists.** This is an investigation;
Gustty's current hook adapter and library are unchanged.

## Findings

Two completed headless recordings used Claude Code **2.1.329**, disabled hooks
and update checks, and fresh workspaces outside the checkout. Fourteen owned
provider processes exercised startup, status, conversation changes and reopening.
The observer queried the documented
[`claude agents --json`](https://code.claude.com/docs/en/agent-view.md#list-sessions-as-json)
interface and retained only rows matching an owned PID and its test directory.
No provider transcripts or private job-state files were read.

| Case | Observed behavior |
| --- | --- |
| Fresh, untouched launch | An interactive row reports a UUID before any model prompt. This alone does not establish durable history. |
| Concurrent sessions in one directory | Each owned PID maps to its own UUID and name. A query under a different, empty configuration profile returns no matching identity. |
| Working and completion | JSON moves between `busy` and `idle`, matching negotiated OSC 7501 activity. JSON `idle` alone cannot distinguish initial Ready from Done. |
| Question and permission requests | JSON reports `waiting` with `input needed` or `permission prompt`, matching native Blocked; activity resumes after the answer or approval. |
| Manual `/status` dialog | JSON reports `waiting` with `dialog open`, without native Blocked. This is not by itself a Needs input notification. |
| `/rename` | The same PID reports the new name and retains its UUID. |
| `/resume` inside a running process | The same PID reports the selected conversation's UUID and name before another model prompt. |
| `/clear` | The same PID reports a new UUID before another model prompt. The requested `/status` view independently confirms it. |
| CLI `--resume UUID --fork-session` | Reports a new fork UUID; reopening that UUID in another process selects the fork. |
| In-process `/branch` | Switches the same PID to a new UUID, independently confirmed through `/status`. `/fork` was not used: it starts background work rather than this conversation-switch operation. |
| `--continue` | Reports the selected conversation's UUID, which can then be archived as an exact resume reference. |
| Exact reopen with newer history present | `--resume SAVED_UUID` selects the saved conversation in a new PID. It does not choose the newer conversation. |
| Missing UUID | Reports no conversation found and exits, without substituting another conversation. |
| Exit | Dead owned PIDs return unknown; the observer does not retain their previous identity. |

UUID changes were checked against known launch selectors and the explicitly
requested `/status` view. That view is a test oracle, not an app proposal to
scrape terminal contents. The CLI selector and conversation-switch semantics
are documented in the [CLI reference](https://code.claude.com/docs/en/cli-reference)
and [commands guide](https://code.claude.com/docs/en/commands.md).

### Untouched sessions need separate handling

An untouched session exited with `/exit` could reopen by its reported UUID.
Closing the PTY of a separate untouched session produced a different result:
the original process exited, and a new `--resume UUID` process reported
**No conversation found with session ID**. A separate fresh launch then worked.
Thus graceful command exit is insufficient evidence for app-quit restoration.

The production [archive model](../../macos/Sources/Features/Gustty/GusttyAgentResume.swift)
was compiled directly. Four exact-session cases round-trip through JSON:
`--continue`, a selected fork, the gracefully exited untouched session and
supported model/permission options. All produce `--resume SAVED_UUID` and preserve
an unset configuration-directory override. A fifth, negative check confirms that
the current model rejects a Claude unused-launch reference; that fallback exists
only for Codex today.

Before migrating, Gustty needs a reliable distinction between durable history
and a known unused launch. Only the latter may restart fresh. A missing
established conversation must never silently become a new one. Supplying
`--session-id` at startup does not itself prove persistence; probe instrumentation
with `--session-id` and `--name` also does not establish support in Gustty's
existing launch-option whitelist.

### Preserve configuration-profile semantics

The currently signed-in profile worked with `CLAUDE_CONFIG_DIR` unset. Explicitly
setting the same effective default directory reported unauthenticated; a fresh
private directory was also unauthenticated. Preserve the original override's
presence and value rather than replacing an unset variable with a guessed path.
Custom strings are forwarded unchanged in the offline checks.

The archive model preserves this distinction, but the current resume launcher
only sets saved non-nil overrides. Migration must also handle stale inherited
overrides when restoring a session whose original override was unset. Multiple
authenticated custom profiles were not live-tested. See the documented
[environment variables](https://code.claude.com/docs/en/env-vars.md).

## Reproduce

From the repository root, with Claude installed and signed in:

```sh
python3 test/gustty/probe-claude-restoration.py --check-auth
python3 test/gustty/probe-claude-restoration.py --timeout 1200
```

The adapter reuses the
[headless Codex restoration controller](CODEX-RESTORATION.md#reproduce).
It uses the current account, Haiku and small synthetic prompts; account usage
applies and Claude retains its normal synthetic-session history. It passes
per-launch settings disabling all hooks, excludes normal setting sources and
MCP servers, and disables updates. It does not install hooks, edit global settings
or copy credentials. Claude itself may record ordinary workspace trust/history.

Start a plain session with the current profile:

```json
{"phase":"fresh","start":"one"}
{"snapshot":true}
```

Wait for startup and inspect any workspace-trust screen before navigating it.
Use `arguments` for selectors such as `["--resume","UUID"]`, `["--continue"]`
or `["--resume","UUID","--fork-session"]`. Labels cannot be reused.
`lookupHome` selects an empty profile for a negative metadata lookup.
`{"terminate":"one"}` closes only that owned PTY and stops its process,
allowing terminal-close behavior to be checked separately from `/exit`.
Finish with `{"stop":true}`. Timeout, controller closure and SIGTERM also clean
up owned processes. A bounded screen diagnostic can expose account information;
prefer metadata snapshots and the UUID-only `readSessionID` control.

Run checks without an account or desktop:

```sh
python3 test/gustty/test-claude-restoration.py
python3 test/gustty/test-codex-restoration.py
python3 test/gustty/test-native-signals.py
```

These cover ownership/privacy filtering, profile preservation, missing or changed
metadata and shared PTY supervision. They do not establish provider behavior by
themselves. The live observer polls for investigation; its launch cost is not an
approved production polling cadence or performance baseline.

## Evidence and limits

Ignored recordings live under `macos/build/gustty/claude-native-restoration/`:
copied sources/hashes, compiler output, owned PIDs, metadata and summaries.
`validation.json` separates accepted coverage, expected negative cases and earlier
incomplete attempts. Both accepted recordings cleaned up all their processes;
scoped verification also found no processes from the incomplete attempts.
**Recorded describes a completed recording, not restoration parity.**

No Gustty quit/relaunch desktop test or hook-free app integration ran. Older
Claude versions, authenticated custom profiles, cross-project `/cd` changes and
detached/background-session discovery are not covered by this investigation.
The separate [native status](NATIVE-SIGNALS.md) and [Codex identity](CODEX-RESTORATION.md)
gaps, plus unused Claude launch/profile handling, remain migration requirements.
