# Codex identity and restoration investigation

This investigation evaluates exact-session Codex restoration without provider
hooks. The result is a compatibility finding, not a new app integration:
**writable rollout metadata is not a reliable continuous source of the active
Codex conversation.** The current startup fallback and working hook adapters
remain unchanged.

## Findings

The completed live recording used Codex **0.171.0**, hooks disabled and
`--no-daemon`, with two private homes and a fresh temporary workspace. It compared
the actual production
[file-descriptor lookup](../../macos/Sources/Features/Gustty/GusttyCodexSessionMetadata.swift)
against the session UUID displayed by Codex's own `/status`. The observer read
file metadata and the requested status view, never transcript files or a
directory's newest session.

| Case | Observed behavior |
| --- | --- |
| Fresh, untouched launch | `/status` has an ephemeral UUID; no durable rollout exists and lookup returns unknown. |
| First prompt | The writable rollout appears and lookup matches the displayed UUID. |
| Concurrent sessions in one directory | Different PIDs correctly map to their own UUIDs, despite newer sessions in the same home. |
| Explicit resume and `resume --last` | Untouched resumed conversations expose the selected UUID; new processes reopen the expected history without hooks. |
| Startup resume picker | Unknown until selection; lookup matches the chosen conversation afterward, including a selected fork. |
| `/resume` inside a running process | Old and newly selected rollouts remain open together; lookup returns unknown. |
| `/new` after resuming history | The displayed UUID changes immediately, while lookup initially returns the **old** UUID. The stale result was still observed roughly thirty seconds later. It subsequently became unknown; after a prompt persisted the new conversation, lookup matched it. |
| CLI fork | A new UUID is persisted and lookup matches the fork, rather than the source conversation. |
| `/fork` inside a running process | A new displayed UUID with multiple retained rollouts; lookup remained unknown until the process exited more than two minutes later. |
| Custom `CODEX_HOME` | Correct home/PID yields the matching UUID, including after explicit reopen; querying the other home yields unknown. |
| Saved exact UUID with newer history present | Reopens that UUID in a new PID, rather than choosing a newer conversation. |
| Missing UUID | Codex reports no saved session and exits; no other conversation is substituted. |
| Exit and unused relaunch | Exited PIDs return unknown. A reopened unused launch remains a fresh, unpersisted conversation, with a new ephemeral provider UUID. |

An unambiguous open file can therefore be stale. Waiting for eventual writer
cleanup, selecting the highest descriptor, retaining the last match, matching a
title, or choosing a directory's latest file does not establish current identity.
In particular, an immediate quit after `/new` could otherwise restore the wrong
conversation.

The production [archive model](../../macos/Sources/Features/Gustty/GusttyAgentResume.swift)
was also compiled directly and exercised without a UI. Exact and unused-launch
references round-trip through JSON. An archived `resume --last` selection produces
`resume SAVED_UUID`, and an unused launch retains its launch reference without
inventing a durable conversation ID. The saved UUID and custom home both reopen
successfully in new provider processes.

This establishes the provider/identity/archive behavior. It does not establish
hook-free Gustty quit/relaunch end to end: that integration was not implemented,
and no desktop automation ran. Unknown identity must preserve ordinary shell
restoration; it must never be filled with an unrelated or stale conversation.

## Reproduce

From the repository root, with Codex installed and signed in:

```sh
python3 test/gustty/probe-codex-restoration.py --timeout 1200
```

The helper compiles copies of the production lookup and archive types with
[a small CLI fixture](fixtures/codex-session-metadata.swift). It creates private
homes and an outside-checkout workspace, disables hooks and update checks, and
uses GPT-6.1-Sol with low reasoning effort for small synthetic prompts. Account
usage applies; providers may retain their normal synthetic-session history. Auth
links are temporary and removed during cleanup. The normal config is untouched.

Control it with JSON lines. Every start label identifies a new owned PID:

```json
{"phase":"fresh","start":"one"}
{"target":"one","send":"Do not use tools. Reply exactly CODEX_RESTORATION_READY."}
{"after":0.5,"target":"one","key":"enter"}
{"snapshot":true,"inventory":true}
```

Wait for startup before sending a prompt. `after` is relative to command receipt.
Use `arguments` for selectors such as `["resume","UUID"]`, `["resume","--last"]`,
`["resume"]` or `["fork","UUID"]`; `home` selects another private home by label.
`lookupHome` performs a negative lookup using another private home. `expect`
checks selected metadata fields and fails the recording on mismatch.

For independent ground truth, clear the in-memory diagnostic, request `/status`,
then extract only its UUID:

```json
{"target":"one","clearScreen":true,"send":"/status"}
{"after":0.5,"target":"one","key":"enter"}
{"after":2,"target":"one","readSessionID":true}
```

This is an explicit investigation step, not a proposed app technique for scraping
the terminal. `screen` prints a bounded in-memory diagnostic and may expose
account information; prefer `readSessionID`. No screen text is written to the
metadata log. An updater prompt blocks further synthetic input rather than
accepting its default choice.

Quit each provider with `/quit` and Enter, then send `{"stop":true}` to finish.
The timeout, controller closure or SIGTERM also cleans up owned processes. Never
reuse this helper with real conversations or persistent services.

## Evidence and limits

Ignored artifacts live under `macos/build/gustty/codex-native-restoration/run-*`:
copied source/hashes, compiler output, owned PIDs, status/identity observations,
private provider homes and a completion summary. **Recorded only describes the
recording's completion, not restoration parity.** Curated live coverage and prior
attempts are in `macos/build/gustty/codex-native-restoration/validation.json`.

Earlier partial or failed attempts remain separate from accepted coverage. The
corrected live recording completed with all twelve provider processes exited and
auth links removed. Update checks are disabled and updater input is guarded in
both native investigation helpers.

Run supervisor regressions without an account or desktop:

```sh
python3 test/gustty/test-codex-restoration.py
```

They use a fake provider with real writable files and the production Swift
lookup. They verify PID/home isolation, failed-exec ownership, updater input
rejection and cleanup. The fake provider does not invoke a package manager.

All live identity conclusions require `--no-daemon`, which Gustty's existing
launcher already enforces. Shared-daemon/remote PID mapping, migrated/paginated
history storage, older versions and native UI restoration are not established.
Rollout names/open-writer behavior are private provider implementation details.
A supported provider identity event or query is needed before retiring hooks;
the [pending-question gap in native status reports](NATIVE-SIGNALS.md) remains a
separate dependency.
