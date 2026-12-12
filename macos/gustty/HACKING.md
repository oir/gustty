# Developing Gustty

Gustty's application code lives in the existing macOS targets. Use this guide
for Gustty builds and development. The preserved upstream
[Developing Ghostty](../../HACKING.md) guide covers shared toolchain requirements
and technical conventions; its contribution policies apply to Ghostty.
For installation and configuration, see the
[usage guide](../../README.md); for test commands and live-provider checks, see the
[test guide](../../test/gustty/README.md).

## Architecture boundary

Keep libghostty's implementation and interfaces unchanged from the selected
upstream revision. Keep provider interpretation and Gustty behavior in Swift.
The hook-free investigation found status and restoration gaps; migration and the
proposed OSC 7501 bridge are deferred. Current provider hooks remain supported.

[Custom harnesses](../../docs/custom-agents.md) use a versioned local reporting interface.
`GusttyCustomAgent` defines status and resume data independently of the CLI/socket
transport. `agents run` replaces its launcher with the harness, and the store
watches that PID. Reports are scoped to a launch token and sequence; saved
commands share the existing single-use restoration queue and shell startup path.
The intended replacement is OSC 7501/7577 once upstream exposes the necessary
application support and equivalent behavior. No libghostty bridge is added here.

Other UI, agent tracking, utility and CLI features use the existing interfaces.
Swift wrappers under `macos/Sources/Ghostty/` are application code; Codex wrappers
under `src/shell-integration/` are shipped shell resources. The full boundary is in
[AGENTS.md](../../AGENTS.md#gustty-architecture-boundary).

AppKit owns windows, native tab groups, tab transfers and fullscreen. Gustty
adds panes and per-window sidebars without introducing a separate spaces layer.
Agent identity/state remains shared across windows so native tab moves keep
tracking intact.

One adjustment keeps native tab dragging working. After a resize settles, the
hidden tabs of a group take the visible tab's frame (`GusttyTabGroupFrames`).
AppKit resizes a hidden tab only when it is next shown, and macOS 27.2.1 ends a
tab drag when the tab bar moves to a sibling tab of a different size.

For baseline comparisons, `GUSTTY_DISABLE_SIDEBAR=1` hides the sidebar and toast
overlay without disabling tracking or CLI control.

Sidebar provider icons use LobeHub's supplied artwork. The color assets came
through Herdr's icon catalog; the mono assets come directly from the pinned
LobeHub revision recorded in the notices. Preserve their shapes and proportions.
`gustty-agent-icon` accepts `color` (the default), `mono`, or `none`. Color keeps
the supplied colors and Codex tile/gradient. Mono uses template images that
follow the sidebar's theme text color. Provider attribution ships in
[ProviderIconNotices.txt](../Sources/Features/Gustty/ProviderIconNotices.txt) and
the combined app notices.

## Local builds

Install the [build prerequisites](../../docs/getting-started.md)
first: the pinned Zig version, full Xcode with its SDK and Metal Toolchain, and
Nushell. The build and install commands do not require Python.

Run from the repository root:

```sh
./macos/gustty/build.sh
./macos/gustty/build.sh --release
# Optional fallback for Zig dependency-download TLS failures:
./macos/gustty/build.sh --fetch-with-curl
```

The helper builds native GhosttyKit/resources with Zig, then the app through
`macos/build.nu`. Debug is the default. `--release` selects a fast Zig core,
`ReleaseLocal` Swift optimization and disabled coverage. Switching modes refreshes
the shared framework; use the helper so the core and app match. The curl fallback
checks each package against its pinned Zig hash without modifying manifests or
disabling TLS verification.

| Configuration | Bundle ID               | Output                                             |
| ------------- | ----------------------- | -------------------------------------------------- |
| Debug         | `local.gustty.debug`   | `macos/build/Debug/Gustty.app` (`Gustty[DEBUG]`) |
| ReleaseLocal  | `local.gustty.release` | `macos/build/ReleaseLocal/Gustty.app` (`Gustty`) |
| Release       | `local.gustty.release` | `macos/build/Release/Gustty.app` (`Gustty`) |

All configurations use ad-hoc signing, disabled in-app updates and the
`Contents/MacOS/gustty` executable. The target and Swift module retain upstream
names. `Release` now has the same Gustty app settings and feature flag as
`ReleaseLocal`; the build/install helper continues to use `ReleaseLocal`.

Gustty does not ship a Sparkle feed or signing key, so it never creates or starts
an updater. The update menu and command-palette entry are hidden, and
`check_for_updates` returns unsupported. Saved Sparkle preferences and the
`auto-update` / `auto-update-channel` settings cannot enable updates. Update by
refreshing the source and rerunning the build/install helper.

`macos/build.nu` stamps all three configurations with a UTC build number
(`YYYYMMDD.HHMMSS`) before Xcode processes and signs the bundle. It changes on
rebuilds even when the commit is unchanged, so macOS can distinguish updated
bundles instead of repeatedly seeing build `1`. Reused build numbers can leave
Notification Center displaying an old icon. About Gustty shows this number
alongside the commit.

Every configuration selects the layered `Gustty.icon` document, which Xcode
compiles into the asset catalog and from which it also generates `Gustty.icns`
for earlier macOS versions. macOS draws that icon itself, in the user's icon
style, so the app leaves its Dock tile alone unless another icon is chosen.
The [branding](branding) folder keeps the editable SVG layers in `Gustty.icon`
and its cream counterpart, `GusttyLight.icon`. Each has separate wind, dots,
screen and rim layers. Icon Composer lists foreground layers first. The paths
use a shared coordinate system so Apple's SVG renderer preserves their clipping.
Specular highlights are off to keep bright outlines from aliasing around the
curves. The system document also supplies glass and translucency settings for
the monochrome appearances used by Clear and Tinted.

After editing the layers, run `swift macos/gustty/branding/generate.swift`.
It flattens them into `Gustty.svg` and `Gustty-light.svg`, regenerates the app's
fallback and alternative images, and updates the inherited platforms' images.
The light option is rendered with Icon Composer on the standard 824-of-1024
pixel grid. Icon Composer's command-line tool is needed only when regenerating
artwork; builds use the checked-in assets.

`gustty-app-icon = system` leaves the bundle icon under macOS's control; `flat`
is accepted as an alias. `light` selects the cream image from the
app's asset catalog. The app and Dock plugin do not bundle Ghostty's original,
alternate or color-customization artwork.
The Dock plugin reads its containing app's preferences,
including isolated test identities, loads that image from the containing app,
and otherwise resets to the Gustty bundle icon. Saved built-in Ghostty styles
are discarded. User-supplied images still work through `macos-icon = custom` and
`macos-custom-icon` and take precedence while the file can be read; the default
path is `~/.config/gustty/Gustty.icns`. The unchanged upstream config parser
accepts Ghostty's other styles, but the Swift app maps them to its default icon
and ignores the frame/ghost/screen color options.
When old build products contain `Ghostty.icns` or a Dock-plugin asset catalog,
`macos/build.nu` recreates only that configuration's app and Dock-plugin products
before rebuilding. Other products, logs and test evidence are retained. This
removes stale artwork before signing; subsequent builds stay incremental.

The build helper compiles and packages the app without running validation or
requiring Python. Logs are in `macos/build/gustty/logs/CONFIGURATION/`.
Building and installing also work from source archives without `.git`; About
Gustty reports commit `unknown` in that case. Checkouts and Git worktrees retain
their commit and dirty-state information. An archive inside another repository
does not use that enclosing repository's revision.
The optional `--fetch-with-curl` fallback requires `python3`.
`--release --install` uses the [Nushell installer](install.nu), which checks the
bundle identity and signature before replacing an installed copy. It stages a
fresh copy on the destination volume and atomically swaps it with the installed
app. An interrupted upgrade leaves either the complete old app or the complete
new app at the installed path. Fresh installs use an exclusive rename, so a
destination that appears during installation is not overwritten. Filesystems
that cannot perform these operations fail without falling back to a two-step
replacement. A killed installer may leave a hidden `.gustty-install-*` staging
directory beside the app; remove it after confirming the installed app is usable.
Normal completion removes staging, including the old bundle after an upgrade;
registration cleanup also runs in Nushell. Neither operation requires Python.

Xcode registers macOS build products with Launch Services. After a successful
Release or ReleaseLocal `build` or `build-for-testing`, `macos/build.nu` unregisters that
output and refreshes `~/Applications/Gustty.app` if both have the normal release
identity. Otherwise a newer build can receive notification clicks meant for the
running installed app, restore duplicate windows, and fail to find its agent.
Debug, isolated test identities and absent installations are unaffected.
Registration failures warn without hiding build failures or
discarding successful builds. Explicitly launching a build can register it again;
quit other release copies first, or use Debug for side-by-side development.

### Build validation

Run the separate [build validator](../../test/gustty/test-app-build.py) after a
build when checking changes or preparing a release:

```sh
python3 test/gustty/test-app-build.py            # Debug
python3 test/gustty/test-app-build.py --release  # ReleaseLocal
```

This requires Python 3 and the app and logs from `macos/gustty/build.sh` for the
selected configuration. It does not rebuild, install or open windows. It checks
the signature, bundle name/identity/icon, executable process name, resource
lookup, disabled updates, About commit and build number. It inspects every
compiled asset catalog in the app and nested plugins for inherited Ghostty
artwork. Release validation also
checks the optimized core and absence of coverage sections. The commit check
uses the revision/status recorded at build time without requiring Git, so later
checkout changes or removal of `.git` do not invalidate an existing build.
Results are saved alongside the build logs;
any failure returns a nonzero exit code.

The validator also compares every bundled license resource with the reviewed
source copy. [Notices and release sources](RELEASING.md) explains how to update
that inventory and prepare matching source archives for binary distribution.
These are separate release checks; normal builds and installs do not need
Python for them.

Gustty selects its bundled resources before initializing the core, replacing an
inherited `GHOSTTY_RESOURCES_DIR` so a launch from another Ghostty/Gustty uses
this build's shell resources. [test-app-resources.py](../../test/gustty/test-app-resources.py)
checks the executable's process name and unset, foreign and missing resource
paths without opening windows. This also covers the optimized core's
environment-first lookup.

## Configuration boundary

[GusttyConfigLoader](../Sources/Features/Gustty/GusttyConfigLoader.swift)
orders inherited Ghostty configuration before the optional Gustty override.
[GusttyConfig](../Sources/Features/Gustty/GusttyConfig.swift) handles app-owned
keys around the upstream parser, preserving include paths, diagnostics and
configuration cloning. Public precedence/reset behavior is documented once in
[Configuration](../../docs/configuration.md).

`GHOSTTY_CONFIG_PATH` is an explicit isolated launch configuration: it bypasses
both personal layers. Use it for fixtures rather than changing personal files.
Library CLI actions such as `+show-config` retain upstream loading and do not
show the Gustty overlay or app-specific keys.

`GusttyKeybindings` compiles app-action triggers with the public libghostty
configuration API, mapping each private single-entry matcher to `ignore`.
Native-parsed trigger identities resolve aliases and overrides. Matching queries
preserve upstream physical-key, produced-text, then unshifted-codepoint priority
across actions; regression tests cover collisions. The local
event monitor dispatches matching Gustty actions before terminal input; active
Ghostty sequences/tables retain control. Immutable compiled snapshots travel
with configuration clones. Handled key releases are consumed across focus and
modifier changes. The library's action enum and interfaces stay intact.
`focus_next_agent` and `focus_previous_agent` use fixed registration order;
activity and completion acknowledgments never reorder general traversal.
`focus_next_attention` keeps the configured sidebar order and attention filter.
The agent store tracks status-group arrivals separately from registration order:
each new arrival leads its priority section, including Done-to-Idle acknowledgment.
Same-group reports and repeated visits do not promote rows. This presentation
history is shared across tabs and pruned when agents are removed; it is not
serialized in the CLI protocol or restoration state.
All three stay within the current native window and include collapsed groups.
They use the normal agent-focus path and share the in-flight guard;
successful visits acknowledge completions as row clicks do. Menu hints resolve
each action's own last configured trigger. General traversal has no default
shortcut.
See [Gustty keybindings](../../docs/keybindings.md) for supported syntax and scope.

`back_to_terminal` routes only to the focused foreground utility, including its
toolbar and native field editor. The menu, toolbar button and optional extension
context callback share the session's token-checked dismissal closure. Stale
contexts cannot dismiss a replacement session; restoration installs the same
callback without depending on a CLI waiter. Handled key repeats and releases
remain consumed after the utility disappears. No default shortcut is assigned.

`GusttyTheme` copies the resolved foreground, background and all 256 palette
entries through the existing config API. Surface derived configs retain this
immutable snapshot; the sidebar's status colors use the same palette reader.
Foreground sessions supply the snapshot before constructing an extension view.
Surface config changes update the session, context and existing view through
the optional `themeDidChange(_:in:)` callback, including when unfocused. Equal
color snapshots are suppressed, and no new per-pane theme settings are added.
The SDK crosses only Objective-C/AppKit protocols and values, not SwiftUI or
app-module types. See [extension theme colors](../../docs/extensions.md#theme-colors).

## Agent notifications

[GusttyAgentStore](../Sources/Features/Gustty/GusttyAgentStore.swift) chooses
one alert channel on entry into an enabled Blocked or Done status, or when another
Codex conversation newly needs input while the row is already Blocked. The app-owned
[notification settings](../Sources/Features/Gustty/GusttyAgentNotificationSettings.swift)
are applied on startup/global reload through AppDelegate. Needs input defaults
to persistent; Done defaults to temporary. Native window-group identity, app
activation and active desktop membership distinguish the current window from
background targets. Actual terminal focus suppresses both channels. Changing
windows does not re-route or replay an already reported transition.

In-app events retain their status and original eight-second deadline. Persistent
policies ignore that deadline; only temporary events schedule expiry. Reload
filters disabled events without generating new ones, and switching back to
temporary uses the original deadline. The view displays at most three toasts per
native window while retaining older persistent events until acknowledged.

The shared toast overlay observes `gusttyConfiguration.appearance` and places
agent and extension toasts according to `gustty-notification-position`
(`top-right` by default, or `bottom-right`). Reloading moves the existing stack;
it doesn't recreate notification state or reset expiry. The overlay adds no
hit area outside its cards, so the terminal remains interactive. An aligned
overlay keeps the stack anchored to the selected corner even when the stack is
taller than the window.

[GusttyNotifications](../Sources/Features/Gustty/GusttyNotifications.swift)
owns native request tokens, coalesces concurrent permission requests and removes
pending/delivered notifications on focus, resolution, dismissal or exit. It
rechecks state after authorization and asynchronous delivery; a late callback
can remove only its own request. AppDelegate routes this category's clicks to
the existing agent-focus operation. Its foreground delegate returns banner/list
options for background-window alerts, plus sound only when requested. An in-app
toast's audio request contains only the selected `UNNotificationSound` and routing
metadata: no alert text or badge. Its delegate returns only `.sound`, keeping
the toast as the sole visible notification. Toast dismissal/expiry cancels an
undelivered cue. Sound permission upgrades serialize after an existing alert-only
request; further events share the combined authorization task.
The application wrapper suppresses OSC desktop notifications while a real agent
has accepted hooks and a known state, evaluating expiry before each delivery.
Missing, unknown or expired hook state allows the provider's terminal alerts
through. If either agent notification policy is off, OSC alerts remain suppressed
for that run because they carry no event category and could bypass the opt-out.
Fixture rows never suppress OSC alerts. Untracked terminals and Ghostty's
command-finish notifications keep their existing behavior.

[GusttyExtensionNotifications](../Sources/Features/Gustty/GusttyExtensionNotifications.swift)
uses the same native delivery transport with a separate category and preferences.
The optional V3 context methods send and dismiss one notification per mounted
view. Notifications carry the transient utility session ID, and callbacks retain
the session weakly. Closing or replacing a view invalidates its callbacks and
clears pending/delivered requests. Clicks use `focusUtility`, preserving the view
and unsaved changes; they never reveal the underlying terminal. Extension toasts
share the overlay with agent toasts, with at most three visible from each source.
Focus does not suppress or acknowledge extension notifications. The context's
live `isFocused` query uses the existing key-window/first-responder check, including
field editors, so extensions can decide whether a focused view needs an alert.
The SDK and sample commands are documented in the
[extension guide](../../docs/extensions.md#notifications-and-focus).

The native client requests alert permission, adding sound permission only for
events configured to use sound. Native alerts send session title, folder
basename and “Needs input” or “Done”; it includes no tool/prompt text or full directory.
Both enabled policies use native system timing; only off suppresses native delivery.
Sound preferences accept default, tink or off; Needs input defaults to the system
notification sound and Done to Tink. Tink is requested by its macOS system name;
no Apple audio file is copied into the build or repository. Muting
on reload updates pending native content and removes pending sound-only requests;
enabling sound never adds audio to earlier events. Both routes use the system
notification service, so notification/sound permissions and native sound controls
apply without bundling an audio file or playing a separate AppKit beep.
Isolated control/restoration app identities use a recording client instead of
the system center, with an optional private `GUSTTY_TEST_NOTIFICATION_LOG` for
desktop assertions. Ordinary installed builds always use the system client.

## Local control

The `+gustty` entry point runs before GUI/libghostty initialization.
[GusttyCLI](../Sources/Features/Gustty/GusttyCLI.swift) parses CLI arguments;
[GusttyControlValidation](../Sources/Features/Gustty/GusttyControlValidation.swift)
validates wire requests into typed commands, and
[GusttyControlRouter](../Sources/Features/Gustty/GusttyControlRouter.swift)
dispatches them to application stores and native handlers.

The socket exchanges one newline-terminated JSON request/response per connection,
with bounded messages, I/O timeouts, eight active handlers and at most 32 client
readers. Both peers check UID. Excess requests receive `server_busy` before
dispatch; clients retry that response within their original deadline. Connection
failures and lost responses are never replayed automatically. A held lock prevents
replacing a live endpoint; stale sockets are
removed only after taking the lock. Socket I/O uses background queues and app
state stays on the main actor. User-facing endpoints and errors are in the
[CLI reference](../../docs/cli.md#endpoint-and-errors).

If the default `/tmp/gustty-<uid>` directory is unavailable or unsafe, endpoint
selection uses macOS's private per-user temporary directory. A digest of the
bundle ID keeps the fallback socket name short and stable. Explicit listener
overrides never fall back. Selection precedes the app's environment snapshot, so
new shells inherit the selected endpoint. The integration health sheet reports
the fallback or the startup error if local control is unavailable.

`panes.split-terminal-no-focus`, `tabs.create-no-focus` and
`windows.create-no-focus` are distinct wire
commands, so an older app rejects them instead of ignoring a new optional field
and taking focus. Use typed
operations for UI actions as well as CLI dispatch; keep optional wire fields at
the validation boundary.

Foreground `utility` commands leave the original terminal surface and PTY in
place. [GusttyForegroundUtilityStore](../Sources/Features/Gustty/GusttyForegroundUtilityStore.swift)
watches the waiting CLI process and owns a token-scoped native utility session.
A native hosting view inside that surface fills its scrollback viewport and
follows the existing surface through native tab/pane transfers. The pane registry
reports the visible utility under the same UUID while the terminal registry
retains the underlying shell. Explicit terminal focus dismisses a clean utility
and rejects one reporting unsaved changes;
pane focus visits its native content. Opt-in native extensions save a bounded
per-view JSON snapshot plus installed name/identifier in the existing surface
archive. The optional V3 methods and state-changed callback are documented in
[the extension contract](../../docs/extensions.md#optional-window-restoration).
Extensions without restoration callbacks do not save foreground UI state.

After the restored controller loads its window, each surface consumes its saved
extension record once. Loading rechecks installation approval and expected bundle
identity before executing code; unavailable or invalid records leave the shell.
Restored sessions receive a new token and no process monitor, since their original
CLI waiters have exited. State changes, presentation and dismissal invalidate the
terminal's native restorable state. Shared durable data remains extension-owned.

SDK version 3 rejects incompatible manifests before code loading and uses
`handleCommand(_:in:)` to pass the exact pane view. Optional
`hasUnsavedChanges(in:)` participates in native close and quit confirmation as
well as Back to Terminal. Cancellation preserves the session; accepted dismissal
and forced terminal exit deliver `viewWillClose(_:)` once. If the waiting CLI
exits, clean utilities close; extensions with unsaved changes stay mounted and
retain their normal Back to Terminal confirmation. Quit delivers
cleanup without removing views or invalidating their final restoration snapshots.
Moving a terminal does not end its extension session. See
[unsaved changes and cleanup](../../docs/extensions.md#unsaved-changes-and-cleanup).

Each V3 context also captures the terminal UUID and initial working directory
before view creation, including restoration. The directory comes from that
surface's last report or explicit launch configuration; an empty report remains
unknown. Restored surfaces retain their saved launch directory across further
archives even when the new shell has not reported a directory. Focus, transfers
and later shell directory changes do not mutate an existing extension context.
See [terminal context](../../docs/extensions.md#terminal-context).

Extension installation writes the new approval record in private staging and
sets its permissions to `0600` before replacing the live bundle. Publishing that
record with an atomic rename is the final fallible step. If publication fails,
the installer restores the previous bundle while its approval remains unchanged.
Removing the old backup after a successful install is best-effort cleanup.

`utility inspect NAME` revalidates installation approval without loading code.
The explicit `--load` variant obtains the runtime action catalog without creating
a view. Loader metadata is captured when code becomes resident, independently
of the current disk bundle and its cached Foundation `Bundle` object. Comparing
fingerprints diagnoses pending updates even when version labels are unchanged;
inspection never swaps resident code. Failed handshakes retain their diagnostic
and are not retried in the same process. The catalog includes keybinding action
selectors and belongs to the loaded version. This adds no SDK requirements.

The foreground client sends short `utility.open-named` and `utility.status` requests,
polling at 200 ms while active. A failed status request gets up to three socket
attempts, with 200 ms between attempts; open requests are never retried.
It never holds one of the socket server's handler slots for the utility's
lifetime. A unique token protects a newer run from stale status/exit callbacks.
Terminal removal releases the native UI. All of this stays in the macOS application, using the existing
libghostty surface unchanged.

Background tabs use the native insertion path without selecting the new window,
calling `showWindow`, deminimizing the parent or scheduling app activation. The
shared focus capture can repair input reattachment after a tab-bar layout change;
newer user selections supersede it, and it never activates a window. Undo/Redo
retains the creation command's focus policy. Unsupported native tab targets fail
without falling back to a new window or opening an alert.

Background windows share the normal configured/saved geometry setup, then use
`orderBack` with tabbing and fullscreen temporarily disallowed on that window.
AppKit can otherwise promote it to fullscreen during ordering, even without
making it key. The original per-window behaviors are restored before returning.
They skip fullscreen inheritance,
configured fullscreen and the deferred activating presentation. This keeps window
creation separate from native tab creation and avoids switching desktops. Normal
presentation and Undo/Redo keep their existing behavior; Redo retains the
background creation policy when requested.
Native fullscreen layering can still display the new non-key window over the
fullscreen content; improving that visual ordering is a separate follow-up.

## Provider launchers and hooks

[GusttyProviderCLI](../Sources/Features/Gustty/GusttyProviderCLI.swift) shares
executable lookup, bounded version probing, shell quoting, PID/TTY-preserving
`exec`, failed-exec cleanup, bounded hook input and advisory socket reporting.
Codex and Claude keep their own argument policies, hook schemas and reducers.
Codex uses `--no-daemon` so the app can monitor the foreground provider PID.

Codex launch and health checks share `GusttyCodexCLI.versionString`. It accepts
only a complete native `codex-cli X.Y.Z` response with whitespace tolerance,
normalizes the three numeric components, and retains only that canonical text.
Custom banners, extra lines, decorated versions and version suffixes are not
interpreted. The minimum stays 0.167.1; a custom build still needs the upstream
hook/launch interfaces.

`gustty-codex-version-check` and `gustty-claude-version-check` default to true.
Launchers query the running app's `integrations.snapshot` for these settings
before probing, so Reload Configuration applies to existing shells and future
restores. Older, unavailable or malformed responses keep checks enabled. Setting
false skips that provider's version subprocess; health reports compatibility as
assumed rather than verified. Provider argument restrictions and permissions
still apply.

No app-server or diagnostic command is started to infer compatibility. The
[app-server initialization response](https://learn.chatgpt.com/docs/app-server#initialization)
provides a user-agent string rather than a dedicated version field. An isolated
Codex 0.171.0 probe of `codex app-server daemon version` returned no JSON when
its daemon socket was absent, so it cannot replace the pre-launch probe for
daemon-free sessions. Package metadata depends on installation layout, while
`doctor --json` runs broader diagnostics. Custom builds can use the explicit
override instead of relying on these alternatives or vendor-label heuristics.

The app's zsh/bash/fish resources wrap ordinary `codex` and `claude` commands
only in Gustty terminals, preserving existing user functions and completions.
Internal `agents auto-codex` / `agents auto-claude` entry points require a
foreground TTY and an eligible interactive invocation. They pass administrative,
noninteractive, nested and unknown-option invocations through without a version
probe or registration. Claude also passes explicit `--settings` through.
Independent `GUSTTY_DISABLE_CODEX_INTEGRATION` and
`GUSTTY_DISABLE_CLAUDE_INTEGRATION` opt-outs disable automatic tracking.
Tracking failure starts the original CLI normally; failed exec unregisters the
attempt before fallback. Explicit launchers continue to report errors directly.

`gustty-agent-command` adds custom executable names to the same shell integration.
The app exports the effective, bounded list as `GUSTTY_AGENT_COMMANDS` for each
new terminal, replacing inherited registrations even when the new list is empty.
Reloading affects newly created panes; existing shells keep their snapshot.
`gustty/integration.{zsh,bash,fish}` validates each name before defining a function,
preserves existing functions and built-ins, and calls the internal
`agents auto-custom -- COMMAND ...` entry point. zsh/bash lookup checks past
aliases for those protected commands, allowing aliases that only add options
to reach the wrapper regardless of startup order. Fish aliases remain functions
and are not wrapped. The launcher checks the exact registration, foreground TTY,
absence of an enclosing agent and the
`GUSTTY_DISABLE_CUSTOM_AGENT_INTEGRATION` opt-out before using the existing custom
registration/reporting contract. It forwards arguments without provider-specific
classification or hooks. Failed registration falls back to the executable;
`command NAME`, paths and `env NAME` bypass the shell function.

Each terminal receives `GUSTTY_TERMINAL_ID`, `GUSTTY_SOCKET` and `GUSTTY_CLI`.
Launchers register without selecting a pane; process exit removes the row even
without a SessionEnd hook. Internal `agents codex-hook` / `agents claude-hook`
entry points decode only allowlisted lifecycle metadata before crossing the
socket. They do not retain prompts, tool arguments/results or assistant text.
Socket reporting waits at most half a second; every advisory hook returns empty
JSON without approving, denying, answering or continuing provider work.

### On-demand integration health

`GusttyIntegrationHealth` builds the shared CLI/UI report. The UI performs
version subprocesses off the main actor. Only `--version` is invoked, with
closed stdin, a five-second timeout and a minimal PATH/HOME/update-disabled
environment. Only recognized bounded version strings are retained; unexpected
provider output is discarded. Diagnostics never test hooks by sending a model
prompt or installing global configuration.
Relative PATH entries require a known terminal cwd and never resolve against
the host application's cwd.

App-owned `src/shell-integration/gustty/integration.*` helpers observe wrapper
presence, exported provider opt-outs and PATH at shell prompts. They retain
their own wrapper definitions only in shell memory for comparison; definitions,
aliases, prompts and credentials are never sent to the app. The private
`integrations.report-shell` worker runs in the background when the context
changes. Unchanged prompts start no process. Nested agent shells skip
publication. Reports retain only the allowlisted typed context in memory,
scoped to a live terminal and discarded when that terminal closes.
Cleanup is deferred across a registry update, matching agent tracking, so a
temporary native pane detach/reattach retains the observation.

The worker tries at most six times with 100 ms socket deadlines and backoff,
then exits. This lets an idle first prompt recover if the listener or terminal
registry is still starting. Compatibility/configuration errors are not retried.
Every attempt retains the original observation time, so an older retry cannot
overwrite a newer report. Restoration makes one foreground attempt before
launching the saved agent, preserving its parent-shell context; on failure it
starts the same bounded background worker. Normal prompts never wait for socket
I/O. The explicit integration check can refresh the observation if all attempts
failed; otherwise the next context change queues a fresh worker.

The agent store records event name and local receipt time only after a provider
event passes its existing reducer. Rejected events and restored status cannot
confirm hook delivery. `integrations.snapshot` and the health sheet query those
observations without acknowledging attention, moving focus or changing layout.
No health data is added to restoration archives. Existing resource installation
copies the new helpers; libghostty and shared Zig build code are unchanged.

### Codex reducer

The adapter maps these [documented Codex hooks](https://learn.chatgpt.com/docs/hooks)
to a state for each conversation within the tracked launch:

| Hook                                                                             | Status                                          |
| -------------------------------------------------------------------------------- | ----------------------------------------------- |
| UserPromptSubmit                                                                 | Working; clears pending input/approval waits    |
| PreModelRequest                                                                  | Working unless an input question is pending     |
| PermissionRequest, PreToolUse for request_user_input or request_user_input_async | Blocked / Needs input                           |
| PostToolUse for a synchronous question                                           | Working once other pending waits clear          |
| Stop                                                                             | Done unless an async question still needs input |
| Interrupt, failed/cancelled model request                                        | Unknown with an explanation                     |
| SessionEnd                                                                       | End this conversation; keep the launch tracked  |

An async question returns an acknowledgment immediately, so its PostToolUse does not clear Blocked. Background tools, model requests, and Stop also preserve that pending-input status. The next UserPromptSubmit clears it: a reply or a superseding instruction resumes Working, including within the same turn. This is an aggregate attention state; multiple async questions are not individually tracked, and the adapter does not parse or retain question/answer text.

An approval remains Blocked until the next model request, since Codex's approval hook has no tool-call ID to match against parallel completions. Reports carry session/turn identity and an emission time. Independent tool reports can arrive out of order; each tool's latest report and the boundaries that resolve waits prevent older reports from reopening answered questions or approvals. A delayed async question can still mark a completed turn Blocked, because Stop does not answer it. Reports from earlier turns, duplicates, unsupported events, and reports older than 30 seconds are ignored. Nested launches and subagent events are excluded. Startup trust/login dialogs and provider flows without hooks remain Unknown.

[GusttyCodexRunState](../Sources/Features/Gustty/GusttyCodexRunState.swift) combines
these states into one row per launch. Recent Needs input reports take priority
over Working. Hook ordering, pending waits and expiry remain local to each
conversation. A side turn's Stop or SessionEnd cannot end the main turn.
Selecting another main with a non-fork SessionStart supersedes unanswered
questions from the previous main's already-ended turn. Recent running turns
continue contributing. Failed/cancelled model requests stop counting as running
work without erasing other pending input; a newer PreModelRequest or prompt can
reactivate work, but a delayed pre-request hook cannot undo a later failure.
Once no work or waits remain, a side completion can override an earlier main
interrupt. A failed/cancelled request in the current main remains visible ahead
of side completions until the main retries, receives a new prompt, ends its turn,
or is replaced. Its failure does not count as ongoing work.
A side completion's time must be newer than the main's latest report or
selection; a later compaction hook doesn't make an old Done report new again.

Codex can unsubscribe a side chat without SessionEnd, so the row doesn't count
open chat panes or infer which one is displayed. After five minutes without a
supported report, secondary conversations stop contributing to the summary.
This is an inactivity policy, not confirmation that a side chat closed. The
main's own expired work still shows Unknown. Inactive side states are kept when
space permits so accepted reports for the same turn can reactivate them.
Tracking is bounded to 64 conversations; closed and superseded identities stay
through the hook freshness window, and expired secondary states are reclaimable.

The store compares the sets of conversations reporting Needs input before and
after each accepted hook. A newly blocked conversation can notify even when the
row was already blocked; duplicate reports, polling and falling back to an older
wait cannot. Focus, dismissal and notification preferences still apply. Timer
cleanup updates the row silently, without a completion toast or unseen badge.

[GusttyCodexConversationMetadata](../Sources/Features/Gustty/GusttyCodexConversationMetadata.swift)
distinguishes saved side chats from ordinary forks for restoration. The hook
adapter classifies only SessionStart and UserPromptSubmit. A null
`transcript_path` identifies an otherwise unclassified conversation as ephemeral;
it cannot downgrade a verified persistent or side classification. With a rollout
path, the adapter reads at most 512 KiB of the first
`session_meta` record under that launch's Codex home. It validates the file and
session UUID, decoding only `id`, `thread_source` and `attached_thread`. Only the
resulting classification crosses the socket; paths, instructions and transcript
contents are not retained. Missing or unfamiliar metadata leaves an additional
fork unclassified and preserves an already observed or restored main conversation.
Symlinked `sessions` and `archived_sessions` roots are supported; individual files
resolving outside those roots remain excluded. The size limit excludes the newline.

Each conversation's Working/Blocked expires after five minutes without a supported event, checked
by the store every five seconds. The reducer's identity/time checks and the
source tests are the reference for event ordering.

### Claude reducer

The adapter maps these [documented hooks](https://code.claude.com/docs/en/hooks):

| Event                                                        | Reported state                                                         |
| ------------------------------------------------------------ | ---------------------------------------------------------------------- |
| `SessionStart`                                               | Bind identity; Ready until a prompt is reported.                       |
| `UserPromptSubmit`                                           | Working for the new `prompt_id`.                                       |
| `PreToolUse` for `AskUserQuestion` or `ExitPlanMode`         | Needs input until that call resolves.                                  |
| `PermissionRequest`, `Notification` with `permission_prompt` | Needs input.                                                           |
| `PostToolUse`, `PostToolUseFailure`                          | Resolve a matching question; interrupted failures report Unknown.      |
| `PostToolBatch`                                              | Working after all tools and permission decisions in the batch resolve. |
| `Stop`                                                       | Done if no input remains pending.                                      |
| `StopFailure`, `SessionEnd`                                  | Unknown; actual process exit removes the row.                          |

Permission reports may lack a tool-call ID, so an individual parallel tool result never clears a permission wait. The batch boundary does. Subagent events, unrelated sessions, previous prompt IDs, duplicate prompts, and stale reports cannot overwrite the main run. `/clear` can bind its new session in the same process. A fresh tool start after Stop can indicate another Stop hook continued the prompt and returns the row to Working.

Claude `/btw` remains outside the main reducer. In Claude Code 2.1.336 it emits
`SubagentStop` without a corresponding `UserPromptSubmit` or `SubagentStart`.
An overlapping side answer shares the main prompt ID; an idle side answer can
have a different one. Main hooks retain their identity after the side answer.
The [hook reference](https://code.claude.com/docs/en/hooks#subagentstop) also
documents `SubagentStop` for internal features such as prompt suggestions, with
an empty `agent_type` or the session's `--agent` name. Neither identifies `/btw`
reliably. Keep these events out of main status, notifications and restoration;
reporting side-question activity needs a distinguishable start/end lifecycle.

Only allowlisted lifecycle metadata crosses the socket. Hooks return empty JSON and never approve, deny, answer, or continue a request. Missing prompt identity leaves the report unconfirmed. Working/Blocked expires to Unknown after five minutes without a supported report. Interruptions without a hook cannot be detected immediately. Startup/login/trust dialogs, MCP elicitation dialogs, brief-mode questions, background agents, and remote sessions are outside the initial scope.

## Agent resumption

[GusttyAgentResume](../Sources/Features/Gustty/GusttyAgentResume.swift) stores a
provider-owned conversation reference, not a prompt. The archive contains the
provider, session UUID (or app-owned unused-launch UUID), cwd, supported launch
options, last known activity and optional `CODEX_HOME` / `CLAUDE_CONFIG_DIR`.
An empty `CODEX_HOME` uses `HOME/.codex`, falling back to the account home when
`HOME` is unset or empty. A custom `HOME/.codex` is captured as the Codex
configuration directory so hooks, discovery and restoration use the same home.
Transcripts, credentials and the whole environment are not archived.

An unused interactive Codex launch can be saved before its first hook if it has
no prompt, history selector or worktree action. A startup report alone retains
that behavior; accepted user activity switches to exact-session resumption.
For untouched resume/picker selections,
[GusttyCodexSessionMetadata](../Sources/Features/Gustty/GusttyCodexSessionMetadata.swift)
identifies the tracked process's open writable rollout within that launch's
Codex home. It checks file metadata, without reading transcripts or choosing the
newest file. Ambiguous/unavailable metadata keeps discovery polling until a main
hook or successful seeding; side hooks leave discovery running. Seeding preserves
existing conversation state and rejects known side/ephemeral identities. Later
main hooks and session-end reports remain authoritative.

The run reducer keeps the main resume target separate from aggregate status.
Side-chat events cannot change its history UUID, working directory or saved
activity, and ending a side chat cannot clear it. Ordinary main-conversation
changes still update the target. If later metadata disqualifies a tentative main
selection, the previous eligible main and its saved reference are restored.
Ephemeral conversations cannot be resumed.

The restored summary survives startup and repeated saves of the same session.
New activity replaces it; turn IDs and pending questions/approvals are never
restored. Report expiry does not erase the saved activity. Old archives without
status metadata still decode, and a different conversation clears the old
summary. Initial restored states create neither attention toasts nor unseen
completion badges. Their user-facing labels are in [Restoration](../../docs/restoration.md).

A one-shot startup request is consumed by the integrated zsh/bash/fish after its
startup files. Claims prevent two panes reopening the same conversation. A failed
startup reference may remain saved until another tracked agent replaces it;
a provider that starts and exits clears its reference.

Capture retains supported scalar launch options and normalizes relative paths.
Prompts, picker/continue/fork actions and worktree creation are not replayed;
hooks report the actual worktree directory. Unknown options disable resumption
with a message instead of silently changing launch intent. The allowlist in
`GusttyAgentResume.Context.capture` is authoritative, including supported Codex
`-c` keys. Saved options are printed before relaunch. Codex `--sandbox`,
`--ask-for-approval`, `--approve-for-me`, `-c sandbox_mode=…` and
`-c approval_policy=…`, and Claude `--permission-mode` are retained, including
permissive values. Arbitrary config and unsupported flags such as
`--dangerously-bypass-approvals-and-sandbox` disable automatic resumption.
Gustty captures these options from the original launch command. Individual
approvals and remembered command rules remain provider-owned; Gustty never turns
them into launch flags. The provider also reads its current configuration, so the
printed options are CLI overrides, not a report of its effective permissions.

[GusttyWindowRestoration](../Sources/Features/Gustty/GusttyWindowRestoration.swift)
adds a stable tab ID to the native terminal archive. AppKit restores the native
windows and tab groups.

## Tests and evidence

Use the [test guide](../../test/gustty/README.md) for runnable checks, fixture
isolation, source snapshots and manual provider validation. Detailed regression
assertions live beside the Swift tests and provider fixtures. Keep local run
results and iteration notes out of these guides.

## Documentation site

The site uses [Docsify 5](https://docsify.js.org/) and plain Markdown in `docs/`.
The pages are also readable directly on GitHub. Edit the guide itself rather
than maintaining a second copy in the root README. Add new pages to
`docs/_sidebar.md` so navigation and search can find them.

To preview from the repository root, use any static HTTP server. For example,
if you have Python 3 installed:

```sh
python3 -m http.server 3000 --bind 127.0.0.1 --directory docs
```

Open `http://127.0.0.1:3000`. Opening `docs/index.html` directly as a `file://` URL
doesn't let Docsify fetch the Markdown pages. The preview needs internet access
for the pinned Docsify, copy-button and syntax-highlighting assets on jsDelivr.
The site has no compilation step.

`docs/assets/site.css` defines the light and dark palettes. `docs/assets/site.js`
holds Docsify's configuration. Keep dependencies pinned in `docs/index.html`;
when updating them, update their integrity hashes too. Check navigation, a direct
option link, search, copy buttons, mobile layout and both color schemes in the
browser.

The site icons are copies of `macos/gustty/branding/Gustty.svg` and
`Gustty-light.svg`. Refresh the copies under `docs/assets/` when the app artwork
changes.

### Publish with GitHub Pages

When the site is ready to publish, push its source to `main`. In the repository's
**Settings → Pages**, choose **Deploy from a branch**, then **main** and **/docs**.
The project URL will be `https://oir.github.io/gustty/`.

Keep `docs/.nojekyll` so Pages serves files such as `_sidebar.md`. Docsify uses
hash routes, which work under the project's `/gustty/` path and on a local server
without URL rewrite rules. Publishing does not build the macOS app.
