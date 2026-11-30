# Gustty CLI reference

Run these commands inside a Gustty terminal using `"$GUSTTY_CLI" +gustty`.
From another terminal, use the running app's executable instead, for example
`macos/build/Debug/Gustty.app/Contents/MacOS/gustty +gustty`. There is no
separately installed `gustty` command. App operations require a running app;
the CLI does not launch one. Integration health can still diagnose local
executables when the app is unavailable.

Queries preserve focus. Explicit focus commands activate their target.
Window/tab/pane creation selects the new content unless `--no-focus` is supported.
Invalid, unknown or closed IDs return errors and never fall back to the current
pane. The CLI does not inject terminal input or quit the app.

For setup and provider launch requirements, see the [usage guide](../../README.md).

## Integration health

```sh
"$GUSTTY_CLI" +gustty integrations check
```

Returns `integrationHealth` with `checkedAt`, `connection`, an optional terminal
`snapshot`, and `providers` for Codex and Claude Code. Each provider includes
its executable/version when known, `checks` and accepted `hooks` metadata.
Check states are `passed`, `attention`, `unknown` or `disabled`; messages and
optional guidance explain the result. A missing optional provider does not fail
the command. Exit zero and `ok: true` mean a report was produced, even when
some checks need attention. Invalid arguments exit 2.

Shell checks use the terminal's last observation of PATH, wrapper presence and
exported opt-outs. Existing aliases/functions remain unconfirmed because their
forwarding behavior is not inspected. Agent subprocesses use the app's saved
parent-shell observation when available and never overwrite it. Opening a new
integrated terminal refreshes the observation after an app upgrade.
Relative PATH entries use the terminal's reported working directory; when it
is unknown, executable checks stay unconfirmed rather than using the app's
directory. Running the CLI check directly in that terminal supplies its cwd.

Hook checks only credit accepted events from a current tracked launch. Restored
status alone is insufficient; no session, a registered launch awaiting hooks,
and reports older than five minutes remain `unknown`. A long operation can be
quiet without indicating failure. Run an agent normally and inspect its `/hooks`
if requested; the diagnostic never sends a prompt on your behalf.

**Help → Check Focused Pane Integrations…** presents the same checks
for the focused pane. The dialog's **Pane** selector lets you inspect another
pane in that window. Refresh runs only `--version`
subprocesses and reads app observations. It preserves tasks, layout, attention
and settings. `integrations report-shell` is a private shell-resource command,
not an installer or hook-repair operation.

## Terminals

```sh
"$GUSTTY_CLI" +gustty terminals list
"$GUSTTY_CLI" +gustty terminals inspect TERMINAL_UUID
"$GUSTTY_CLI" +gustty terminals focus TERMINAL_UUID
```

Terminal records contain `id`, `tabID`, `windowID` when applicable, `title`,
`tabTitle`, reported `workingDirectory` when known, and `isFocused`. A terminal's
ID is its Ghostty surface UUID. IDs remain stable while the surface/controller
lives, including native moves; supported restoration retains tab and terminal
IDs. A closed terminal is removed even if Undo retains its surface.

`focus` selects the requested native tab and pane and activates the app. Success
means that pane received focus.

## Windows and tabs

```sh
"$GUSTTY_CLI" +gustty windows list
"$GUSTTY_CLI" +gustty windows inspect WINDOW_UUID
"$GUSTTY_CLI" +gustty windows create --directory "$PWD"
"$GUSTTY_CLI" +gustty windows create --directory "$PWD" --no-focus
"$GUSTTY_CLI" +gustty windows focus WINDOW_UUID
"$GUSTTY_CLI" +gustty tabs list
"$GUSTTY_CLI" +gustty tabs list WINDOW_UUID
"$GUSTTY_CLI" +gustty tabs inspect TAB_UUID
"$GUSTTY_CLI" +gustty tabs create WINDOW_UUID --directory "$PWD"
"$GUSTTY_CLI" +gustty tabs create WINDOW_UUID --directory "$PWD" --no-focus
"$GUSTTY_CLI" +gustty tabs focus TAB_UUID
```

`windows list` returns `windows` with `id`, `title`, ordered `tabIDs`,
`selectedTabID`, `isKey`, `isMinimized` and `isFullscreen`. `tabs list` without a
window UUID lists all tabs; each has `id`, `windowID`, `title` and `isSelected`.
Window IDs identify live native tab groups and can change when groups are
recreated or the app restarts. Quick Terminal is outside this hierarchy and has
no `windowID`.

Creation selects the new content by default; focusing selects the requested
window/tab and deminimizes it if needed. Concurrent window mutations return
`busy`; queries remain available.
`windows create` and `tabs create` accept an optional existing absolute
`--directory`; otherwise new tabs use Ghostty's usual directory behavior.

`windows create ... --no-focus` creates a regular background window without
activating the app or changing the current key window, tab, pane or input. It
does not inherit fullscreen or apply the `fullscreen` setting, since entering
fullscreen can switch macOS desktops. Existing minimized windows stay minimized.
The response identifies the new `window` and `tabID`; the tab is selected within
its own window, while `window.isKey` is false. Use `windows focus` or `tabs focus`
to visit it later. This also works when the running app has no windows.
From native fullscreen, the new window waits on the regular desktop without
covering the fullscreen content. Visiting it or leaving fullscreen restores
its normal fullscreen behavior.

`tabs create ... --no-focus` adds a terminal tab without selecting it, activating
the app or bringing its window forward. It preserves the current input, utility
draft and pane zoom, including when targeting another window. The response's
`tabID` identifies the new tab; use `tabs focus` to visit it later. `--directory`
and `--no-focus` may appear in either order. This requires native tabs; a titlebar
or fullscreen mode that cannot host tabs returns `create_failed` instead of
creating a separate window. Utility creation still focuses its new content.

## Panes and splits

```sh
"$GUSTTY_CLI" +gustty panes list
"$GUSTTY_CLI" +gustty panes inspect PANE_UUID
"$GUSTTY_CLI" +gustty panes focus PANE_UUID
"$GUSTTY_CLI" +gustty panes add-agenda WINDOW_UUID
"$GUSTTY_CLI" +gustty panes add-tasks WINDOW_UUID
"$GUSTTY_CLI" +gustty panes split-agenda PANE_UUID right
"$GUSTTY_CLI" +gustty panes split-tasks PANE_UUID right
"$GUSTTY_CLI" +gustty panes split-terminal PANE_UUID down
"$GUSTTY_CLI" +gustty panes split-terminal PANE_UUID right --no-focus
"$GUSTTY_CLI" +gustty panes zoom PANE_UUID
"$GUSTTY_CLI" +gustty panes equalize PANE_UUID
```

`panes list` includes `terminal`, `agenda` and `tasks` records with pane, tab and
window IDs. Terminal pane IDs equal the terminal IDs. `focus` selects the pane
and its window, revealing it if another pane is zoomed. `add-agenda` and
`add-tasks` create a utility tab in the specified window.

Splits require an explicit target and one of `left`, `right`, `up` or `down`.
The new pane receives focus by default. `split-terminal ... --no-focus` creates
the terminal without activating its window/tab or selecting the new pane. It
preserves pending input and zoom; the new pane may be hidden by zoom until
visited. This also works beside a utility in a mixed tab. The response identifies
the created pane. Utility splits do not accept `--no-focus`.

`zoom` toggles the addressed pane's zoom; `equalize` equalizes its tab.

## Layout inspection and editing

```sh
"$GUSTTY_CLI" +gustty tabs layout TAB_UUID
"$GUSTTY_CLI" +gustty panes resize PANE_UUID right 80
"$GUSTTY_CLI" +gustty panes swap PANE_UUID OTHER_PANE_UUID
"$GUSTTY_CLI" +gustty panes move PANE_UUID TARGET_PANE_UUID down
```

`tabs layout` returns a `layout` containing the native `tab` record and recursive
`root`. A split has `kind: "split"`, `direction: "left-right"` or `"top-bottom"`,
a `ratio` giving the first child's share, and two ordered `children`. A leaf has
`kind: "pane"` and a `pane` record with its ID, content kind, title, reported
working directory when available, and registered `agentIDs`. Proportions describe
the tree rather than pixel bounds. The query does not read terminal output or
capture the screen.

`selectedPaneID` is the tab's remembered selection; `focusedPaneID` exists only
when a pane has keyboard focus in the active app. `zoomedPaneIDs` lists the
leaves shown by zoom, or is empty when unzoomed. `root` always includes panes
hidden by zoom. Background tabs/windows can be queried without selecting them.
Unknown or closed tab IDs return `tab_not_found`.

`resize` moves the nearest ancestor divider in the requested direction, using
the same amount units and 10–90% limits as Ghostty's `resize_split` action.
The amount is an integer from 1 to 65535. Left/up decrease the first child's
share; right/down increase it. This describes divider movement, which does not
always enlarge the addressed pane. A missing divider returns `layout_edit_failed`.
Resizing exits zoom, matching the native action.

`swap` exchanges two leaves without changing the split structure or ratios.
Both panes must be in the same tab; cross-tab swaps return `different_tabs`.
`move` removes the source and inserts it beside the target in the requested
direction, including across native tabs and windows. Processes, pane/agent IDs,
and utility data stay attached to their original panes. Move/swap within a tab
retain the zoomed leaf.

Within a tab, all three edits preserve keyboard focus and support Undo/Redo,
including in background tabs. Success returns the updated `layout`. A
`focus_preservation_failed` error includes the changed layout; inspect it before
retrying a mutation. A newer user selection or focus command takes precedence
over preserving the previous input.

Cross-tab moves follow the moved pane if it currently has keyboard focus,
including a utility's text field. Otherwise the active input/tab/window stays
selected; moving between background or minimized windows does not activate them.
The destination keeps its zoom unless following the moved pane requires revealing
it. An emptied source tab/window closes without terminating the moved process.
Success returns the destination's `layout`; inspect the source tab separately
if it still exists. Native dialogs in either window return `busy`.

Cross-tab moves are not undoable yet. They clear the two affected tabs' layout
Undo/Redo history, so old snapshots cannot reclaim the transferred pane; other
tabs retain their history. This also removes those tabs' old creation/closure
undo entries. Same-tab edits remain undoable.

In mixed tabs, adding, closing or transferring a pane clears that tab's
layout-edit Undo/Redo history. Other tabs retain their history. Adding the first
utility clears terminal-only split history, which cannot represent utilities.
Utility creation/removal cannot be undone; ordinary terminal-only tabs keep
Ghostty's existing split Undo/Redo behavior.

## Closing panes, tabs and windows

```sh
"$GUSTTY_CLI" +gustty panes close PANE_UUID
"$GUSTTY_CLI" +gustty tabs close TAB_UUID
"$GUSTTY_CLI" +gustty windows close WINDOW_UUID
```

`panes close` closes one leaf, including its tab/window if it was the last pane.
`tabs close` closes one native tab; `windows close` includes every tab in that
native window. Ghostty's `confirm-close-surface` policy applies.

Without a needed confirmation, the response has `closeStatus: "closed"`.
Otherwise it returns `closeStatus: "confirmation_pending"` while a native dialog
waits for the person. In that case `ok: true` means the request was accepted;
closure has not completed. The CLI does not wait for a human decision and has
no force flag. Repeated closes in that window return `busy` until the dialog is
resolved. Cancel leaves the target open; native window review may close some
tabs before cancellation. Use list/inspect afterward to check which IDs remain.

## Agents

```sh
"$GUSTTY_CLI" +gustty agents list
"$GUSTTY_CLI" +gustty agents inspect AGENT_UUID
"$GUSTTY_CLI" +gustty agents focus AGENT_UUID
"$GUSTTY_CLI" +gustty agents remove AGENT_UUID
"$GUSTTY_CLI" +gustty agents run-codex -- --model YOUR_MODEL
"$GUSTTY_CLI" +gustty agents run-claude -- --model sonnet
"$GUSTTY_CLI" +gustty agents run --app my-harness --name "My Harness" -- my-harness
"$GUSTTY_CLI" +gustty agents report-custom < REPORT.json
```

`agents list` is app-wide, even though each sidebar shows its own window's agents.
There is at most one entry per terminal in a regular window; Quick Terminal is
excluded. An agent's `id` is distinct from its `terminalID`. Agent JSON includes
`id`, `terminalID`, `tabID`, `windowID`, `name`, `source`, `status`, optional
`statusDetail`, and `hasUnseenCompletion`.

Queries and removal preserve focus. `agents focus` visits the agent's terminal.
Removing an entry leaves its process and terminal running. Closing the terminal
removes the entry; later reports to that agent ID fail. Restored provider
sessions get new agent entries with the [saved status summary](../../README.md#restoration).

The launchers require a Gustty terminal. See [Codex sessions](../../README.md#codex-sessions)
and [Claude Code sessions](../../README.md#claude-code-sessions-experimental) for
requirements, supported invocation modes and hook review. `agents add-fixture`
and `agents report` are for [simulated agents](../../test/gustty/README.md#simulated-agents);
real entries are managed by provider events or custom harness reports.

`agents run` tracks a custom foreground executable without adding provider hooks.
`agents report-custom` reads one versioned JSON report from stdin and obtains its
agent identity and reporting token from the inherited environment. Its socket
deadline is half a second. It exits zero on success, one on failure, and is a
silent no-op outside a custom launch. See the [custom harness contract](CUSTOM-AGENTS.md)
for status fields, progress, exact-session restoration, and migration plans.
Custom entries have `source: "custom"` and use their supplied name as the label.

## Foreground utilities

In a Gustty terminal, run:

```sh
"$GUSTTY_CLI" +gustty utility tasks
"$GUSTTY_CLI" +gustty utility agenda
```

The native utility fills the current pane while the command waits. **Back to
Terminal** ends the command with status `0` and reveals the original shell,
directory and scrollback. The same action is available in **Window → Back to
Terminal**, with a configurable `gustty-keybind = super+shift+enter=back_to_terminal`
shortcut. The utility command requires an interactive foreground terminal;
redirected input/output and background jobs return a usage error. Diagnostics
go to stderr; successful foreground commands produce no JSON.

The pane keeps its terminal UUID. `panes list`, `panes inspect` and `tabs layout`
report the visible utility kind; `terminals list` still reports the underlying
terminal. `panes focus` visits the utility, while `terminals focus` ends it and
reveals the terminal. Existing Agenda/Tasks data commands also work with these
panes. `panes close` and **Command-W** close the entire pane, including its shell.

Native tab switches, splits, zoom, resize and pane moves preserve the utility.
The utility ends if its waiting command exits. There is no separate runtime;
quitting Gustty ends it, and terminal restoration does not replay the utility
command. Use the direct `panes add-*`/`split-*` commands for a utility without an
underlying terminal.

Install native extensions through **Gustty > Install Extension…**, then launch
with `utility NAME`, where NAME is the bundle filename without `.gustty`.
`utility list` returns built-ins and installed names/kinds without loading code
or changing focus. Installation approval is required for each bundle version;
the CLI and control socket cannot approve extensions or load arbitrary paths.
`gustty-extension = NAME=PATH` and `utility --extension PATH` were removed;
remove old config entries and install the bundles through the app menu.

Inspect an approved native extension without loading its code:

```sh
"$GUSTTY_CLI" +gustty utility inspect session-tasks
"$GUSTTY_CLI" +gustty utility inspect session-tasks --load
```

The `extensionInfo` object reports installed and loaded versions, SDK version,
fingerprints, `restartRequired`, and any already-loaded actions with their IDs,
titles and `keybindingAction` selectors. `--load` discovers the runtime catalog
before opening a pane. It explicitly loads approved native code, without making
a view or changing focus. With an installed update pending, it reports the old
loaded catalog and requires restarting to load the replacement. Missing action
data means no catalog is loaded; an empty array means no configurable actions.
No terminal UUID or TTY is required. Errors use JSON and exit status 1; native
load failures also include `extensionInfo.loadError`. See
[inspection details](extensions/README.md#inspecting-versions-and-actions).

## Agenda

```sh
"$GUSTTY_CLI" +gustty agenda list
"$GUSTTY_CLI" +gustty agenda list YYYY-MM-DD
"$GUSTTY_CLI" +gustty agenda inspect AGENDA_PANE_UUID
"$GUSTTY_CLI" +gustty agenda date AGENDA_PANE_UUID YYYY-MM-DD
"$GUSTTY_CLI" +gustty agenda open AGENDA_PANE_UUID EVENT_UUID
```

`list` returns shared events for a date, using sample Today by default. `inspect`
returns a pane's date, events and optional `selectedEventID`. Both preserve focus.
`date` changes only that pane's day and clears selection when the day changes,
without revealing its tab or taking focus. `open` selects the event, navigates
to its date, and focuses the pane/window. Invalid dates, IDs and closed panes
leave selection and focus unchanged. Dates must be Gregorian `YYYY-MM-DD` values.

Responses include `sampleData: true`, `timeZone`, `today`, `date`, and events
with stable UUIDs, local `startTime`/`endTime` in `HH:mm`, titles, locations and
notes. The catalog anchors Today and its local time zone on first use in each
app session, with events on that day and adjacent days. Other dates are empty.
New panes start with their own date and selection.

## Tasks

```sh
"$GUSTTY_CLI" +gustty tasks list
"$GUSTTY_CLI" +gustty tasks add "Review the changes"
"$GUSTTY_CLI" +gustty tasks complete TASK_UUID
"$GUSTTY_CLI" +gustty tasks reopen TASK_UUID
```

All four commands preserve focus, including pending terminal input and task-field
drafts. They work without an open task pane. `list` returns `tasks`; mutations
return `task`, with `id`, `title` and `isComplete`. Completion/reopening are
idempotent. Titles are trimmed and must contain 1–200 characters without control
characters; the session is limited to 1,000 tasks. Invalid titles, unknown IDs
and malformed arguments leave the list unchanged. Task data is shared across
panes/windows and clears when Gustty quits.

## Endpoint and errors

The default socket is `/tmp/gustty-UID/BUNDLE_IDENTIFIER.sock`; for example,
the ordinary Debug app uses `local.gustty.debug.sock`. The CLI uses its own
executable's bundle identity unless `GUSTTY_SOCKET` selects the calling terminal's
endpoint; `--socket` overrides it for a CLI invocation. To launch an app with a
custom listener, set `GUSTTY_APP_SOCKET`:

```sh
open -n -a "$PWD/macos/build/Debug/Gustty.app" \
  --env "GUSTTY_APP_SOCKET=/tmp/gustty-$(id -u)/experiment.sock"
macos/build/Debug/Gustty.app/Contents/MacOS/gustty +gustty \
  --socket "/tmp/gustty-$(id -u)/experiment.sock" terminals list
```

The app consumes `GUSTTY_APP_SOCKET` at startup and exports its selected endpoint
as `GUSTTY_SOCKET` to its terminals. Starting another app from one of those
terminals uses the new app's bundle identity; it does not try to bind the
parent app's listener. Give each simultaneous copy of the same bundle identity
a different explicit listener path.

If the default directory is unavailable or unsafe, the app and CLI use a stable
socket path inside macOS's private per-user temporary directory. Explicit
`GUSTTY_APP_SOCKET` paths never fall back. The app exports the chosen path to
its terminals as usual; **Check Focused Pane Integrations…** shows any fallback
or listener startup error.

Use a short path in a private directory. The parent must be owned by the current
user with mode `0700`, the socket uses `0600`, and the endpoint must fit macOS's
104-byte Unix socket address. Other processes running as the same user can use
this interface.

Listener errors are logged without preventing terminal use.
`GUSTTY_DISABLE_CONTROL=1` disables the listener. Distribution `Release` builds
do not start it. Quitting the app stops it; there is no separate daemon.

Layout and data responses are JSON on stdout with `version: 1`, `ok`,
command-specific fields, or an `error` object with `code` and `message`.
Window/tab creation can succeed even if moving or preserving keyboard focus
fails. Such a response has `ok: false` and `focus_failed`, but still includes
the created `tabID` and available window, tab and utility-pane details. Inspect
those IDs instead of repeating the creation command.
Busy listeners return `server_busy` before dispatching the command. The CLI
retries those responses within its original timeout; it does not replay commands
after a connection failure or a lost response.
Foreground `utility` commands instead wait for closure and write errors to stderr.

| Exit code | Meaning                      |
| --------- | ---------------------------- |
| `0`       | Success                      |
| `1`       | App error                    |
| `2`       | Invalid command syntax       |
| `3`       | Connection or protocol error |

For the socket implementation and internal provider commands, see the
[development guide](HACKING.md#local-control).
