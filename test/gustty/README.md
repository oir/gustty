# Gustty macOS tests

These helpers follow [Ghostty's test utility layout](../README.md). App tests
remain in `macos/Tests/` and `macos/GhosttyUITests/`; native builds use
`macos/build.nu`. For installation/build details, see the
[development guide](../../macos/gustty/HACKING.md#local-builds).

Run commands from the repository root. Shell runners also locate the checkout
from their own path, so absolute invocations work from another directory.

## Choose a check

| Task                                                                  | Command                                                                                                   |
| --------------------------------------------------------------------- | --------------------------------------------------------------------------------------------------------- |
| Lightweight checks used by GitHub Actions, without Xcode               | `./test/gustty/test-lightweight.sh`                                                                        |
| Unit tests and provider subprocess checks, without desktop automation | `./test/gustty/test-control.sh`                                                                          |
| Units/subprocesses without desktop automation                         | `./test/gustty/test-control.sh --units-only`                                                             |
| List individual control desktop scenarios                             | `./test/gustty/test-control.sh --list-ui`                                                                |
| One control desktop scenario                                          | `./test/gustty/test-control.sh --ui-only --only-testing SUITE/METHOD`                                    |
| Explicit batch of control desktop scenarios                           | `./test/gustty/test-control.sh --ui-only --all`                                                          |
| Stop the registered control desktop run                               | `./test/gustty/test-control.sh --stop`                                                                   |
| Compile app and test targets without running tests                    | `./test/gustty/test-control.sh --build-only`                                                             |
| Validate a local app build and its recorded metadata                  | `python3 test/gustty/test-app-build.py [--release]`                                                     |
| Check reviewed licenses and source-packaging safeguards              | `python3 macos/gustty/licenses.py` and `python3 test/gustty/test-licenses.py`                           |
| Archive/checkout build metadata, using substitute compilers           | `python3 test/gustty/test-source-build.py`                                                             |
| Atomic installation, interruption and discovery, using disposable app bundles | `python3 test/gustty/test-install.py`                                                          |
| Runner/evidence regressions without Xcode                             | `python3 test/gustty/test-evidence.py`                                                                   |
| Cancellation/timeout regressions without Xcode or desktop access      | `python3 test/gustty/test-ui-runner.py`                                                                  |
| Standalone provider launcher/hook subprocess checks                   | `python3 test/gustty/test-provider-cli.py --binary macos/build/Debug/Gustty.app/Contents/MacOS/gustty` |
| Shell integration without an app/account                              | `python3 test/gustty/test-agent-shell.py`                                                                |
| Separately compiled native utility, without desktop automation | `./test/gustty/test-native-extension.sh` |
| Resource lookup without desktop automation                            | `python3 test/gustty/test-app-resources.py PATH/TO/Gustty.app`                                          |
| Unit baseline, restoration, scrolling and default-policy observation  | `./test/gustty/test-baseline.sh`                                                                         |
| Hands-on scrolling after a passing scrolling stage                    | `./test/gustty/test-baseline.sh --manual-scroll`                                                         |
| Terminal/tab/split/palette smoke test                                 | `./test/gustty/test-visual.sh`                                                                           |
| Terminal quit/relaunch restoration                                    | `./test/gustty/test-visual.sh --restoration`                                                             |
| Multiple native windows and never-restore policy                      | `./test/gustty/test-visual.sh --window-restoration`                                                      |
| Agent quit/relaunch with offline providers                            | `./test/gustty/test-visual.sh --agent-restoration`                                                       |
| Optimized performance measurements                                    | `./test/gustty/test-performance.sh`                                                                      |
| Signed-in Codex lifecycle check                                       | `python3 test/gustty/test-codex-live.py`                                                                 |
| Codex hook metadata diagnostic                                        | `python3 test/gustty/test-codex-hooks.py`                                                                |
| Native status recorder regressions, without accounts                  | `python3 test/gustty/test-native-signals.py`                                                             |
| Signed-in native status investigation, without desktop automation     | `python3 test/gustty/probe-native-signals.py --provider codex`                                            |
| Codex identity supervisor regressions, without accounts                | `python3 test/gustty/test-codex-restoration.py`                                                           |
| Signed-in Codex identity investigation, without desktop automation     | `python3 test/gustty/probe-codex-restoration.py`                                                          |
| Claude identity/profile regressions, without accounts                 | `python3 test/gustty/test-claude-restoration.py`                                                          |
| Signed-in Claude identity investigation, without desktop automation    | `python3 test/gustty/probe-claude-restoration.py`                                                         |
| Live Claude hook/reducer check options, without desktop automation     | `python3 test/gustty/probe-claude-hooks.py --help`                                                        |
| Claude hook probe regression, without an account                      | `python3 test/gustty/test-claude-hook-probe.py --binary PATH --app-revision REV`                            |

The [GitHub Actions workflow](../../.github/workflows/gustty-checks.yml) runs
`test-lightweight.sh` on Ubuntu. You can run the same helper locally with Python
3, Git, Bash, Zsh and Fish installed. It checks Python and shell syntax, shell
integration, and the test runner's evidence and process handling with offline
fixtures. These checks require no Xcode, provider accounts or desktop access.
Nushell-specific shell cases also run when `nu` is installed; they are skipped
on the CI runner. Native builds and app tests remain manual.

Integration-health coverage includes native report/store/privacy tests,
account-free CLI checks using version-only provider substitutes, and shell
context/deduplication/opt-out/customization checks in zsh, bash and fish.
CLI checks also cover missed first reports, a late listener, bounded retry-worker
exit and rejection of nested agent contexts; these checks use private sockets.
The focused desktop scenario is
`GusttyAgentsUITests/testIntegrationHealthRefreshPreservesTerminalAndDoesNotStartAgents`;
it checks the sheet, refresh, provider opt-out and return to the same terminal
without starting an agent. Desktop automation requires separate approval.

Control runs refresh native GhosttyKit/resources and check the shell wrappers
before their selected stages. Their unit stage also runs the launcher/hook
subprocess tests. The baseline accepts `--units-only` and `--ui-only`.
The performance runner accepts `--build-only`; its normal mode measures one idle
terminal, eight idle terminals and terminal output from an isolated optimized
source snapshot. Measurements do not establish regression thresholds by themselves.

## Run and stop individual desktop scenarios

The control runner defaults to units and subprocess checks. `--ui-only` requires
an explicit scenario or `--all`; it never silently starts the entire suite.
Selectors use XCTest's existing suite/method names. For example:

```sh
./test/gustty/test-control.sh --list-ui
./test/gustty/test-control.sh --ui-only \
  --only-testing GusttyForegroundUtilityUITests/testForegroundUtilityFollowsMovesAndEndsWhenPaneCloses
```

Repeat `--only-testing SUITE/METHOD` to run a selected batch in the given order.
Duplicate selections run once. The batch builds once, retains individual results
and a merged result covering exactly that selection, and stops on its first
failure. `--all` continues to validate the complete control plan.

For native window polish, `GusttyWindowsUITests` includes
`testBackgroundWindowCreationPreservesFocusAndAvoidsFullscreen` (background
placement, later focus/fullscreen use and input preservation) and
`testNativeTabRecreationPreservesLayoutAndInput` (ordinary shortcuts, Undo/Redo
and native tab geometry). The tab story also reproduces the zero-width native
tab-bar constraint warnings in local upstream Ghostty. Its layout/input checks
must still pass; those inherited warnings are not suppressed.

The app/tests build once before automation starts. Each selected scenario runs
in its own Xcode invocation, without rebuilding. A scenario has a 120-second
wall-clock limit; override it with `--timeout SECONDS` when needed. The explicit
`--all` batch stops at the first failure or timeout, without starting later tests.

Press Ctrl-C in the launching terminal, or run this from another terminal:

```sh
./test/gustty/test-control.sh --stop
```

The stop command does not need the original terminal or its tool session. It
requests cancellation and terminates the registered run's isolated test app,
XCTest runner and verified subprocess group directly. Unresponsive processes
receive a forced termination after a short grace period. Process matching uses
the run's exact generated paths; the installed app is outside that scope. The
same command can be assigned to a shell-command keyboard shortcut if switching
terminals is impractical. Only one control desktop run can be active at a time.

Cancellation stops automation before exporting artifacts and prints `STOPPED`.
Partial Xcode results remain available for later inspection. Timeout/failure
closes the isolated app before exporting available evidence. Single-scenario
results retain the usual `ui/Tests.xcresult` layout. Batches retain each scenario
under `ui/scenarios/`; successful batches also use `xcresulttool merge` to produce
the standard combined result bundle and validate complete control-plan coverage.

## Desktop isolation and privacy

Desktop checks require a logged-in macOS session and can change focus. Use an
idle desktop. The manual-scroll mode takes no screenshots. Automated scenarios
retain explicit app-window captures and accessibility/CLI evidence; XCUITest may
also retain diagnostic screenshots under its existing privacy limitations.

Control and restoration runs build separate products with fresh app identities,
keeping daily-use preferences, saved windows and app processes separate. Offline
provider fixtures use neither accounts nor personal history. They establish
adapter correctness, not live model compatibility or optimized performance.

[GusttyUITestFixture](../../macos/GhosttyUITests/GusttyUITestFixture.swift)
checks the runner's bundle-ID prefix and actual app identity before use. It owns
private runtime data, a short socket in the UI runner's writable container, and
idempotent teardown registered before setup can fail. End a fixture explicitly
when a helper needs another configuration within the same test. The UI runner's
CLI subprocesses inherit its sandbox, so the ordinary `/tmp/gustty-UID/` endpoint
is not used. Executable provider substitutes are staged by the shell runner;
the UI process writes only fixture data.

Native agent and extension notifications use a recording client in these isolated
control and restoration identities. The notification scenarios retain their
delivery/removal logs and app-window captures without asking for OS permission or
adding fake alerts to Notification Center. They check the top-right toast default
and moving a visible toast between corners on reload while preserving terminal
input. The extension scenario also checks
live keyboard focus, preserves a text-field draft during notification delivery,
returns to its originating view on click, and clears notifications when that
view closes. Unit tests exercise authorization, cancellation, late delivery and
click routing through the shared transport. These checks do not
establish that the installed app has notification permission or that a person's
Focus settings allow banners. After installing, allow Gustty notifications and
check a fresh Needs input request from another window/desktop; clicking should
visit the agent and remove the alert.

## Results and source evidence

Each run prints an artifact path under ignored `macos/build/gustty/`.
Control, baseline, visual and performance runners finish with a
`GUSTTY CHECKS: PASSED/FAILED` footer after exporting evidence; cancelled control
desktop runs say `STOPPED` without waiting for an export. Build-only runs
say `GUSTTY BUILD`. The footer is retained in `result.txt` and `runner.log`, with
counts, failing assertions/build errors and log paths. Failures retain their
nonzero exit code. Export chatter goes to `artifact-export.log` and validation
diagnostics to `validation.log`.

Control, baseline and visual runs save `source.patch` (HEAD to working tree,
including staged changes and binaries), `index.patch`, untracked source in
`source-untracked/`, and a `source.json` hash/mode manifest. Ignored products and
caches are excluded. Source is verified before/after testing; edits during a run
make it incomplete. The performance runner retains its separate source snapshot.

[evidence.py](evidence.py) exports summaries, test trees and attachments, then
compares results against source declarations and the control plan's selected UI
scenarios. Empty/incomplete results, unexpected skips and missing screenshots
fail validation even if Xcode exits zero. The intentionally disabled upstream
benchmark is the sole allowed unit skip. [test-evidence.py](test-evidence.py)
checks these rules using dirty temporary repositories and actual runners with
fake build/export tools, including all visual selection modes.

## Regression sources

Detailed assertions and fixture sequences live in the tests, rather than a
second checklist here. Start with these sources for a focused change:

| Area                                                            | Sources                                                                                                                                                                                                                                              |
| --------------------------------------------------------------- | ---------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| Command coverage and typed routing                              | [control tests](../../macos/Tests/GusttyControlCommandTests.swift), [router tests](../../macos/Tests/GusttyControlRouterTests.swift), [control plan](../../macos/GhosttyControl.xctestplan)                                                          |
| Layout inspection, edits and native closure                     | [control UI](../../macos/GhosttyUITests/GusttyControlUITests.swift), [editing UI](../../macos/GhosttyUITests/GusttyPaneEditingUITests.swift), [closure UI](../../macos/GhosttyUITests/GusttyCloseUITests.swift)                                      |
| Keyboard focus and newer user selections                        | [focus state](../../macos/Tests/GusttyFocusSelectionTests.swift), [native responders](../../macos/Tests/Ghostty/SurfaceViewAppKitTests.swift), [split focus](../../macos/Tests/GusttySplitFocusTests.swift)                                          |
| Agent rows, attention, native tab moves and background creation | [agent UI](../../macos/GhosttyUITests/GusttyAgentsUITests.swift), [window UI](../../macos/GhosttyUITests/GusttyWindowsUITests.swift), [window/tab command tests](../../macos/Tests/GusttyWindowCommandsTests.swift)                                  |
| Provider hooks, appearance and grouping                         | [Codex UI](../../macos/GhosttyUITests/GusttyCodexUITests.swift), [Claude UI](../../macos/GhosttyUITests/GusttyClaudeUITests.swift), [provider fixtures](fixtures)                                                                                    |
| Exact sessions, unused launches and untouched resume selection  | [restoration UI](../../macos/GhosttyUITests/GusttyAgentRestorationUITests.swift), [resume fixture](fixtures/agent-resume.py)                                                                                                                         |
| Foreground utility commands and original shell lifetime         | [foreground units](../../macos/Tests/GusttyForegroundUtilityTests.swift), [foreground UI](../../macos/GhosttyUITests/GusttyForegroundUtilityUITests.swift), [subprocess/PTY tests](test-provider-cli.py)                                             |
| Native agent notifications and in-app routing                   | [notification units](../../macos/Tests/GusttyAgentNotificationTests.swift), [notification UI](../../macos/GhosttyUITests/GusttyNotificationsUITests.swift)                                                                                           |
| Extension notifications, focus and view lifetime                | [extension notification units](../../macos/Tests/GusttyExtensionNotificationTests.swift), [lifecycle units](../../macos/Tests/GusttyExtensionLifecycleTests.swift), [foreground UI](../../macos/GhosttyUITests/GusttyForegroundUtilityUITests.swift) |
| Configuration precedence, theme replay and appearance           | [loader tests](../../macos/Tests/GusttyConfigLoaderTests.swift), [config wrappers](../../macos/Tests/Ghostty/ConfigTests.swift), [appearance tests](../../macos/Tests/GusttyAppearanceTests.swift)                                                   |
| Process launch/exec/fallback and harmless hooks                 | [native helper tests](../../macos/Tests/GusttyProviderCLITests.swift), [subprocess/PTY tests](test-provider-cli.py), [shell tests](test-agent-shell.py)                                                                                              |

The remaining model and native-layout regressions run in the normal unit target.
Read [provider implementation notes](../../macos/gustty/HACKING.md#provider-launchers-and-hooks)
for reducer rationale and [the CLI reference](../../docs/cli.md) for the
public command contract.

## Simulated agents

For a manual sidebar/attention check, use a terminal UUID from `terminals list`.
Inside Gustty:

```sh
"$GUSTTY_CLI" +gustty agents add-fixture TERMINAL_UUID "Codex demo"
"$GUSTTY_CLI" +gustty agents report AGENT_UUID working
"$GUSTTY_CLI" +gustty agents report AGENT_UUID blocked
"$GUSTTY_CLI" +gustty agents report AGENT_UUID done
"$GUSTTY_CLI" +gustty agents report AGENT_UUID unknown
"$GUSTTY_CLI" +gustty agents remove AGENT_UUID
```

Use the returned `agent.id` for reports. Names contain 1–80 characters. A fixture
starts Unknown and retains its state until another report or terminal closure.
Registration/reports/removal preserve focus; a row/toast click or `agents focus`
visits the terminal. Repeated reports are idempotent. Fixtures share the real
attention policy and show a **Simulated** label; `agents report` accepts fixtures
only.

## Custom harness checks

Custom harness coverage runs without an account or desktop automation in
`GusttyCustomAgentTests`, `GusttyAgentStoreTests` and `test-provider-cli.py`.
It checks report ordering, launch-token isolation, status and resume clearing,
literal launch arguments, PID/TTY preservation, failed-exec cleanup and exact
argv/cwd restoration. These checks use a disposable executable and private socket.

`GusttyAgentCommandTests`, the config-loader and terminal-environment tests cover
registration validation, includes, resets, reloads and the per-pane command list.
`test-agent-shell.py` checks registered command wrappers in zsh, bash and fish,
including alias startup order, preservation of functions/built-ins/keywords,
bypasses and literal argument forwarding.
`test-provider-cli.py` also runs those wrappers in private PTYs against the built
CLI, registering a disposable harness and reporting Working/Done. It checks
automatic-launch fallback, nested launches and PATH lookup for custom harnesses,
Codex and Claude without using the desktop or a real agent account.

## Live provider checks

Automated providers are substitutes. After their checks pass, validate an actual
provider separately. The [native status investigation](NATIVE-SIGNALS.md) records
hook-free Codex/Claude reports independently of Gustty's current hook adapters;
it does not establish that those adapters can be removed.
The [Codex identity investigation](CODEX-RESTORATION.md) separately tests the
production file-descriptor lookup and archive model against isolated sessions.
The [Claude identity investigation](CLAUDE-RESTORATION.md) checks the supported
metadata query, profile handling and exact reopen, including the untouched-session
persistence gap. Neither investigation changes the app's current integrations.

### Codex lifecycle

```sh
python3 test/gustty/test-codex-live.py
```

The helper requires a clean checkout and selects a passing isolated control build
with unchanged app/build inputs. Helper/docs-only changes can reuse that app.
It records checkout and app revisions, opens a temporary read-only workspace,
and prints steps for Working, async Needs input, Done and process-exit removal.
Type `codex --sandbox read-only`, review hooks normally, follow those steps, exit
Codex and then Cmd-Q the isolated app. New tabs open ordinary shells.

The helper records status metadata in `macos/build/gustty/codex-live/`, without
screenshots or terminal contents. Codex uses its normal account/history. A pass
requires all three statuses in one run and row removal while the app is open;
it does not establish which question tool ran.

### Agent resumption

With `window-save-state = always` in the rebuilt app, start ordinary Codex and
complete a harmless prompt. Quit with that conversation idle, then reopen the
same app identity. Confirm the conversation/directory return in the same pane
and send a fresh prompt to check tracking. Exit Codex before another quit/relaunch
and confirm it stays closed. Also try an unused `codex` and untouched
`codex resume --last`. These checks validate provider-owned history and hook
trust, which the offline fixture cannot establish. Quit interrupts running work.

### Claude compatibility

The existing tracked launcher and production Swift reducer pass a headless live
check with Claude Code 2.1.329: SessionStart/Ready, Working/Done, an actual
AskUserQuestion, a command approval, reply/batch recovery, correct session UUID
and SessionEnd. Sidebar rendering, toast routing/focus and GUI process-exit
removal are separate checks.

A headless hook capture with Claude Code 2.1.336 covered `/btw` both while idle
and during a main response, followed by another main prompt with a question.
The overlapping side answer emitted `SubagentStop` with the main prompt ID,
without a side-question start hook. Main completion and subsequent prompt/tool
reports retained their expected IDs. The idle side answer used a different
prompt ID. [Side-question regression tests](../../macos/Tests/GusttyClaudeSideQuestionTests.swift)
exercise the production decoder and reducer with these event sequences, plus
main permission waits and failures. This capture does not validate sidebar
rendering or add status support for the side question itself.

To repeat the headless check with a verified built app:

```sh
python3 test/gustty/probe-claude-hooks.py \
  --binary PATH/Gustty.app/Contents/MacOS/gustty \
  --app-revision BUILD_REVISION --expected-sha256 BINARY_SHA256
```

Use the revision/hash from that app's passing build record. The helper verifies
the binary hash and unchanged app inputs, compiles the production reducer, and
runs the shipped `agents run-claude` launcher against a private registry fixture.
Add `--automatic` to exercise `agents auto-claude`, the entry point used by the
shell wrappers. The account-free regression covers both entry points.
It uses Haiku, the current login and a fresh workspace outside the checkout.
Only project settings are loaded for the synthetic run; its project rule asks
for Bash permission. Updates, MCP servers and tools other than Bash/AskUserQuestion
are disabled for the run. Global settings and hook files are untouched; account
usage applies and Claude retains its normal synthetic-session history.

Control it with JSON lines such as `{"phase":"completion","send":"Reply hello"}`
and, after a short delay, `{"key":"enter"}`. Inspect workspace trust before
confirming it. Check Working/Done, leave the question and permission request
waiting before answering, and review the exact bounded command before approval.
`screen` prints a bounded diagnostic in memory; it is not written to the trace.
Exit Claude with `/exit` to observe SessionEnd and process cleanup. Timeout or
`{"stop":true}` also cleans up the owned provider.

Ignored `macos/build/gustty/claude-hooks/run-*` artifacts contain copied sources,
binary provenance, allowlisted decoded hook metadata and resulting states.
No prompts, answers, tool arguments/results or screenshots enter the trace.
**Recorded means recording completion, not all compatibility cases passed**;
curated live coverage is in `claude-hooks/validation.json`. The account-free
regression substitutes a fake Claude while exercising the actual launcher,
decoder and reducer, including privacy filtering and normal-exit cleanup.
The headless probe does not validate the real app's restoration or notification UI,
interruption, arbitrary parallel tools or
automatic plain `claude` launching. The probe's restricted launch options also
disable automatic resumption, as reported by the existing launcher.

To check coexistence with user-defined hooks against installed providers, run:

```sh
python3 -B test/gustty/test-hook-coexistence.py --binary PATH/Gustty.app/Contents/MacOS/gustty
```

This captures the shipped launcher's arguments using fake providers, then passes
those hook definitions to the real provider's settings loader. Codex's
`hooks/list` must retain all Gustty events alongside user and trusted-project
hooks in both TOML and JSON. Claude must run user, project and local SessionStart
hooks alongside Gustty's handler. The check uses disposable settings, no account
credentials and no model requests: Codex only lists definitions, while Claude's
fixture blocks its prompt before inference. Missing providers are reported as
skipped. Validated with Codex 0.172.0 and Claude Code 2.1.332.

These checks cover file-based hooks. Supplying another Codex `-c hooks.EVENT=...`
flag after Gustty's flag replaces that event in the same command-line layer;
use the provider's hook files to add hooks alongside Gustty. Claude's explicit
`--settings` option is already excluded from tracked launches. Normal provider
hook trust and administrative restrictions still apply.

#### Live desktop check

A live desktop check on December 1, 2026 passed with Claude Code 2.1.332
and Haiku in an isolated Gustty build. It used a temporary workspace and
the normal `claude` shell command in zsh, with project-only settings, manual
permissions and only Bash and AskUserQuestion enabled. Xcode UI automation
inspected the actual sidebar and toast controls while the CLI recorded status
and focus changes.

The check covered:

- Automatic tracking and Working, Needs input and Done transitions from real
  questions and a tool permission request for `/bin/sleep 3`.
- Continued typing in another pane while a question or permission request waited,
  with no focus change from the status update or toast.
- Clicking a Needs input toast to return to the correct Claude pane, then
  recovering to Working and Done after answering or approving.
- Quiet completion in the focused pane, a Done toast and unseen marker in a
  background pane, and clearing the marker when visiting the agent.
- Routing Needs input and Done to the native notification client when another
  window was active, and removing superseded and finished-session notifications.
- Removing the row after `/exit` while the original shell still accepted input.

The isolated app recorded native notification requests; this did not test macOS
banner delivery, notification clicks or sounds. The restricted launch options
disabled automatic restoration, so no quit/relaunch restoration was checked.
Simultaneous live Codex/Claude sessions, interruption and arbitrary parallel
tools were also outside this run. Local evidence is in
`macos/build/gustty/claude-live/run-20261201-204845/summary.json`, alongside status
and UI-control metadata and the Xcode result bundle.

To repeat a live desktop check, obtain permission before opening the isolated app.
Launch Claude through Gustty in one pane and keep typing in another. Exercise
a tool permission, `AskUserQuestion`, reply/resumption and completion. Check one
needs-input toast, preserved focus, quiet completion, and row removal on exit
while its shell remains usable. Run Codex alongside it to check provider isolation.
See [Claude setup](../../docs/claude.md)
for launcher requirements and unsupported modes.

## Diagnosing real Codex hooks

```sh
python3 test/gustty/test-codex-hooks.py
```

This uses the live helper's validated app selection. Review definitions with
`/hooks`, then submit a fresh prompt. It records allowlisted event names/IDs,
timestamps and whether input is a structured question reply. Prompts, questions,
answers, tool arguments/results and screenshots are not saved. Hook input is
forwarded to the adapter and the diagnostic returns empty JSON.

The adapter recognizes `request_user_input` and `request_user_input_async`.
Use this trace to distinguish the immediate async acknowledgment from later user
input without saving question/answer text; a lifecycle pass alone cannot do so.
This is diagnostic evidence rather than an overall compatibility pass.

Both Codex helpers accept `--control-run /absolute/path/to/run-DATE-ID` to select
an existing run, including evidence outside the default build directory. Clean
source, passing coverage and isolated-app checks still apply; keep signed app
bundles with their original evidence.
