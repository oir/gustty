# Native extensions

Native extensions add custom UI to Gustty terminal panes. Each extension is
compiled separately and installed as a `.gustty` bundle.

Gustty ships without built-in utilities. This guide starts with `session-tasks`,
the sample Swift/SwiftUI task list you can build and install separately, then
covers how to write your own extension.

The extension API is experimental, so compatibility across SDK versions isn't
guaranteed.

## Build and open the sample Tasks extension

First, [build and install Gustty](getting-started.md).
The sample's build script also requires `python3` to prepare its bundle; this is
separate from building Gustty itself. It uses Xcode's Swift compiler and macOS SDK.
Then build the sample Tasks extension from the repository root:

```sh
./macos/gustty/extensions/tasks/build.sh
```

The script builds `macos/build/gustty/extensions/session-tasks.gustty` for your
Mac's architecture and signs it with an ad-hoc signature. Only install extensions
you trust: their code runs inside Gustty with the app's privileges and can crash
the app. In Gustty, choose
**Gustty > Install Extension…**, select the bundle and approve the installation.
Gustty copies it into
`~/Library/Application Support/Gustty/Extensions/session-tasks.gustty`.
Open it from a Gustty terminal:

```sh
"$GUSTTY_CLI" +gustty utility session-tasks
```

The Tasks extension covers the terminal while the command waits. Back to Terminal
returns to the same shell and scrollback. The utility stays attached when you
split or move panes. Open it in another pane to share the task list; each pane
keeps its own draft. The list survives closing every copy, but clears when
Gustty quits. With window restoration enabled, open extension panes and their
unfinished drafts return after relaunch. The shared task list does not.

## Installation, names and updates

The filename determines the launch name: `my-notes.gustty` opens with `utility
my-notes`. Use 1–64 lowercase letters, digits, underscores or hyphens, starting
with a letter. `list`, `inspect` and `invoke` are reserved.
The bundle chooses its visible pane title separately.

```sh
"$GUSTTY_CLI" +gustty utility list
"$GUSTTY_CLI" +gustty utility session-tasks
```

`utility list` shows installed extensions without loading their
code. You don't need a config entry or a reload.

Gustty makes a copy before asking you to approve installation. Cancelling
discards the copy. Approval records a fingerprint of the full bundle, including
resources. Copying a bundle into the installation folder yourself doesn't approve
it. The loader checks approval and rejects changed or unapproved bundles, even
for requests sent directly to the control socket. CLI commands cannot install
or approve code.

On launch, Gustty removes staging copies abandoned by interrupted installations.
It leaves an installation in progress alone. If an update leaves a previous
extension copy behind for recovery, Gustty keeps it and shows its location.

To update an extension, rebuild your source bundle and use **Install Extension…**
again. Editing the source doesn't change the installed copy. Open panes keep
their loaded code and state, so restart Gustty to use an update if the extension
has already loaded. Gustty rejects the same identifier installed under another
name to avoid duplicate native module identities.

To remove an extension, quit Gustty and delete its `.gustty` directory from the
Extensions folder. There is no full extension manager or separate trust policy
for development builds yet.

Installed extensions and `ExtensionApprovals.json` live in Gustty's Application
Support directory. Gustty trusts unrestricted programs running as your user and
native extensions you've explicitly approved. Layout-control requests can't
install or approve native code, but these user-owned files are still writable by
programs with unrestricted filesystem access. A program that can rewrite both an
extension and its approval record can defeat the fingerprint check. If an agent
should have only layout access, its filesystem permissions must also prevent
writes to these files. Approving an extension means trusting its behavior;
approval doesn't sandbox the code.

Gustty's approval doesn't override macOS security checks. Installation keeps
quarantine metadata, so macOS can still block a downloaded bundle. The local
build above needs no quarantine removal or changes to system security settings.

## Inspecting versions and actions

```sh
"$GUSTTY_CLI" +gustty utility inspect session-tasks
"$GUSTTY_CLI" +gustty utility inspect session-tasks --load
```

Inspection returns a JSON response containing `extensionInfo`:

- `installed`: the approved copy's name, identifier, SDK `apiVersion`, bundle
  fingerprint, and optional `version` / `build` labels.
- `loaded`: metadata captured when the code loaded into this Gustty process.
  Omitted if it has never loaded. Closing every extension pane doesn't unload it.
- `restartRequired`: whether the installed copy differs from the loaded code.
  Fingerprints cover code and resources, so Gustty can detect an update even if
  you rebuild without changing the version label.
- `actions`: the loaded action catalog, with each action's `id`, `title`, and
  `keybindingAction` (for example `extension:session-tasks:add_task`). An empty
  array means the loaded extension has no configurable actions. An omitted field
  means no usable catalog has loaded yet.
- `loadError`: an error from native loading or the SDK handshake, if either
  failed. Inspection includes the error and returns exit status 1.

By default, inspection checks approval and reads metadata without executing
native code. Add `--load` to load an approved extension and read its action
catalog. This creates no pane and invokes no action. Both commands work without
an interactive terminal and leave focus unchanged. Once loaded, the module stays
in memory until Gustty quits, so applying a later update requires a restart.

If an update is pending, `--load` still reports the loaded catalog and sets
`restartRequired`. It won't load the replacement into the same process. Restart
Gustty, then inspect with `--load` to read the new catalog. A failed handshake
also leaves native code loaded, so a corrected bundle needs a restart. Missing,
incompatible, unapproved or tampered installations return an error and don't
expose a stale catalog.

Bind an action you've discovered to a shortcut of your choice:

```ini
gustty-keybind = super+shift+n=extension:session-tasks:add_task
```

Use Reload Configuration to apply the binding. Inspection doesn't assign shortcuts.

## UI and CLI

Find the extension's pane UUID using `panes list`, then invoke its commands:

```sh
"$GUSTTY_CLI" +gustty panes list
"$GUSTTY_CLI" +gustty utility invoke PANE_UUID '{"action":"list"}'
"$GUSTTY_CLI" +gustty utility invoke PANE_UUID '{"action":"add","title":"Review changes"}'
"$GUSTTY_CLI" +gustty utility invoke PANE_UUID '{"action":"set-complete","id":"TASK_UUID","complete":true}'
```

Invocation returns the extension's JSON result. Transport or loading errors
produce a nonzero exit status. The extension defines errors from its own commands;
the sample returns `{"ok":false,"error":"..."}`. Commands don't activate the
pane.

## Writing an extension

[GusttyUtilityExtension.h](https://github.com/oir/gustty/blob/main/macos/gustty/extensions/GusttyUtilityExtension.h) defines the complete
experimental version 3 interface. A bundle provides an Objective-C-compatible
principal class and returns an AppKit `NSView`. The sample wraps its SwiftUI
views in `NSHostingView`, keeping SwiftUI types inside the bundle. Context
callbacks let the host track focus without taking a text field's editor away.

The sample keeps its own model, views and JSON commands. It doesn't import
Gustty's Swift module or use libghostty.

The bundle's `Contents/Info.plist` declares its identifier, executable,
`NSPrincipalClass` and `GusttyUtilityAPIVersion = 3`. The principal class reports
the same version and identifier, plus a title and an SF Symbol name. Installation
reads metadata without executing code. Opening an approved extension loads its
code. Bundles must contain only regular files and directories, with no symbolic
links. Gustty limits each bundle to 128 MiB and 4,096 entries.

Use the optional `CFBundleShortVersionString` and `CFBundleVersion` strings for
the inspection command's `version` and `build` labels. Each must be nonblank,
at most 100 UTF-8 bytes, and free of control characters. They describe your
extension's release independently of `GusttyUtilityAPIVersion`. They don't need
to be semantic versions. If you omit them, Gustty won't infer them from the SDK.

Version 3 is required. Adopt `GusttyUtilityExtensionV3`, `GusttyUtilityContextV3`
and `GusttyThemeV3`, and report `apiVersion = 3`. Gustty checks the manifest's SDK
version before loading executable code. Your extension's restoration schema has
its own version, independent of the SDK.

Define JSON commands using the same model as your UI, and implement
`handleCommand(_ request: Data, in view: NSView) -> Data`. Gustty passes the target
pane's view, even if it's restored or unfocused. Use that view for drafts and
selection; shared data can stay in the module. Calls run on the main actor, so
schedule slow work and network requests asynchronously. Request objects are
limited to 2 KiB and result objects to 256 KiB, leaving room for escaping in the
control protocol.

To start your own extension, copy `tasks/` to your own source directory
and build with the published header and an explicit output path:

```sh
./my-tasks/build.sh --sdk /path/to/GusttyUtilityExtension.h --output /path/to/session-tasks.gustty
```

Building requires a compatible Swift compiler and macOS SDK. You don't need to
rebuild Gustty. For a new utility, choose a unique module name, bundle identifier
and principal class. Users of a precompiled bundle don't need the compiler.
The interface is experimental, so published plugins cannot rely on compatibility
across SDK releases.

## Terminal context

Both `makeView` methods receive a context with:

- `paneID: UUID`: the underlying terminal's ID, matching `PANE_UUID` in the CLI
  and `GUSTTY_TERMINAL_ID` in its shell. It stays the same when focus changes,
  you move the pane to another tab or window, or the pane restores after relaunch.
  The utility session token is separate and changes each time the utility reopens
  or restores.
- `initialWorkingDirectory: String?`: the terminal's last known directory when
  the extension view is created. If the shell hasn't reported a directory yet,
  Gustty can use an explicit launch directory, including one saved for
  restoration. If the directory is unknown, the value is `nil`. Gustty never
  substitutes its own application process's working directory.

These values are available when you construct the view and stay unchanged for
its lifetime. They describe the underlying terminal, even when another pane has
focus. Each newly opened or restored view gets a new snapshot; there is no
callback for later directory changes. If users can choose a project in your
extension, save that choice in its restoration state and use the initial
directory only as a default. Check that the directory still exists before using it.

For a subprocess, set `Process.currentDirectoryURL` on that process instead of
changing the working directory of Gustty's shared application process:

```swift
if let directory = context.initialWorkingDirectory {
    process.currentDirectoryURL = URL(fileURLWithPath: directory, isDirectory: true)
}
```

The sample exposes these fields through its per-view `get-context` command:

```sh
"$GUSTTY_CLI" +gustty utility invoke PANE_UUID '{"action":"get-context"}'
```

The response includes `ok`, `paneID` and the live `isFocused` value, plus
`initialWorkingDirectory` if known.
The command omits an unknown directory; the SDK's optional property returns `nil`.

## Notifications and focus

An extension can send a notification through its view's context, on the main actor:

```swift
let accepted = context.notify?(title: "Export complete", message: "Saved 12 items.") ?? false
```

Gustty shows a toast when the view belongs to the active window, including another
tab in that window. Other windows and an inactive Gustty use macOS notifications.
Both show the extension's name. Sending a notification doesn't move focus;
clicking it returns to the originating extension view and preserves its draft.

Notifications are allowed while the extension is focused. To stay quiet then,
read the live `context.isFocused` property when the event occurs:

```swift
if context.isFocused != true {
    _ = context.notify?(title: "Export complete", message: "Saved 12 items.")
}
```

`isFocused` checks keyboard focus in the active app's key window, including text
fields and their editors. It is false for background tabs, other windows, an
inactive Gustty, and closed or unmounted views. These context additions are
optional in SDK V3: older hosts return `nil` for `isFocused` and don't implement
the notification methods.

Each view has one outstanding notification; sending another replaces it. Call
`context.dismissNotification?()` when the event is resolved. Closing the view
also clears it. Visiting a view alone doesn't dismiss its notification, so a
confirmation can remain visible while you work. Notifications are not restored
after relaunch.

Call `notify` after `makeView` returns and the view has been mounted. Supply plain
text: a nonblank title of at most 120 characters and a message of at most 1000.
Unicode control characters (category `Cc`) are rejected, except line endings
(`LF`, `CR` or `CRLF`) and tabs in the message. Emoji joiners and text formatting
marks are allowed.
The return value is `false` for invalid input, a closed or unmounted view, or
disabled notifications. `true` means accepted; macOS permission and Focus settings
still determine whether a native alert or sound is delivered.

Extension toasts default to the top right, last eight seconds and have no sound.
Their [position](configuration-reference.md#gustty-notification-position) is shared
with agent toasts. Users can configure
[`gustty-extension-notify`](configuration-reference.md#gustty-extension-notify)
and [`gustty-extension-sound`](configuration-reference.md#gustty-extension-sound)
independently of agent alerts.

The sample extension provides commands to try the API:

```sh
"$GUSTTY_CLI" +gustty utility invoke PANE_UUID '{"action":"notify","title":"Export complete","message":"Saved 12 items."}'
"$GUSTTY_CLI" +gustty utility invoke PANE_UUID '{"action":"dismiss-notification"}'
```

Its `notify` response includes `accepted`; `get-context` reports the current focus.

## Theme colors

`context.theme` provides the resolved terminal theme when either `makeView`
method runs. It has `background` and `foreground` colors as `NSColor`, plus a
256-entry `palette` in ANSI/xterm order. The sidebar uses the same palette:
blue is index 4, yellow/amber is 3, green is 2, and red is 1. In SwiftUI:

```swift
let background = Color(nsColor: context.theme.background)
let text = Color(nsColor: context.theme.foreground)
let green = Color(nsColor: context.theme.palette[2])
```

Theme snapshots are immutable. To update an open view after Reload Configuration
or an automatic light/dark theme change, implement this optional callback:

```swift
func themeDidChange(_ theme: any GusttyThemeV3, in view: NSView) {
    (view as? MyHostingView)?.rootView.theme = theme
}
```

The context has the new snapshot by the time this callback runs. Gustty passes
the exact view returned by `makeView`, including restored and unfocused views.
It skips the callback if the resolved colors haven't changed. Update the existing
view to keep its drafts, selection and keyboard focus. As with other extension
callbacks, this runs on the main actor and must return promptly. Use whichever
colors you need; the host doesn't recolor your controls automatically.

These colors come from the configured theme. The background is opaque; the API
doesn't include window transparency or temporary color overrides from terminal
escape sequences. The sample uses the background, foreground, blue, green and
red. It lowers the foreground's opacity for secondary text and row fills. The
host's Back to Terminal toolbar uses the configured background and foreground too.

## Optional configurable actions

Implement both of these optional members to let users bind your actions through
Gustty's normal keybinding configuration:

```swift
let actions = [["id": "add_task", "title": "Add Task"]]

func performAction(_ action: String, in view: NSView) {
    // Use this particular view's draft/selection, not a global "current view".
}
```

Gustty reads the catalog once when the module loads. Declare at most 128
actions. IDs must start with a letter and use 1–64 lowercase letters, digits,
underscores or hyphens. Titles must be nonblank, at most 100 characters, and free
of control characters. Invalid entries or duplicate IDs prevent loading. Keep
IDs stable between releases and document them for users. Titles describe the
actions, but don't create menu items or assign default shortcuts.

To bind the sample's action, add this to `~/.config/gustty/config`:

```ini
gustty-keybind = super+shift+n=extension:session-tasks:add_task
```

Use **Reload Configuration** to apply changes. The name `session-tasks` comes
from the installed filename, just as it does in the utility CLI. The host only
dispatches declared IDs to the focused pane running that extension, passing the
exact view returned by `makeView`. The sample submits that view's draft using
the same model operation as its Add button. Other panes keep their drafts.
Actions also work in restored panes.

Handle validation and feedback in the extension. The host consumes a recognized
shortcut even when the action can't do anything, so the keystroke won't reach the
shell underneath. Calls run on the main actor and must return promptly; schedule
slow work asynchronously. Missing extensions, missing actions and unfocused
views don't claim the shortcut. A binding never loads code.

If you omit either optional member, the extension opens without configurable
actions. No libghostty API changes or extension default shortcuts are required.
See [keybinding scope, overrides and resets](keybindings.md).

## Returning to the terminal

Gustty's **Window → Back to Terminal** action works with every foreground
extension. You don't need to declare an extension action for it. Users can bind
one shortcut for all utilities:

```ini
gustty-keybind = super+shift+enter=back_to_terminal
```

Your own buttons or actions can call the optional `context.backToTerminal?()`
callback. Keep the context supplied to each view and use it for that view's
actions. A shared current-view variable could address the wrong pane. The sample
declares `add_task_and_return` and calls the callback only after successfully
adding that view's draft:

```swift
if view.draft.addTask(to: model) {
    view.context.backToTerminal?()
}
```

```ini
gustty-keybind = super+shift+r=extension:session-tasks:add_task_and_return
```

The callback dismisses that view's foreground session and returns focus to the
terminal, keeping the shell alive. It also works after restoration, when there's
no waiting CLI process. Calls before presentation, repeated calls and calls from
an already dismissed view do nothing. An old context can't dismiss a newer
session in the same pane.

The callback runs on the main actor. If the extension reports unsaved changes,
Gustty offers **Cancel** or **Discard Changes**. Cancel keeps the view and any
waiting CLI command open. To return without that prompt, save and clear the
dirty state before calling the callback.

## Unsaved changes and cleanup

These optional callbacks receive the view being checked or closed:

```swift
func hasUnsavedChanges(in view: NSView) -> Bool {
    (view as? MyHostingView)?.hasUnsavedChanges ?? false
}

func viewWillClose(_ view: NSView) {
    (view as? MyHostingView)?.cancelTasksAndObservers()
}
```

`hasUnsavedChanges(in:)` runs synchronously on the main actor. Return promptly
without saving, performing I/O or showing another dialog. Gustty checks it when
the user chooses Back to Terminal, closes a native pane, tab or window, or quits
the app normally, even if process-close confirmation is disabled. Gustty offers
to cancel or discard changes. The extension handles saving and reports any save
errors. If you omit this method, Gustty treats the view as having no unsaved
changes.

`viewWillClose(_:)` runs once when a view's session ends. This includes normal
quit, removal of its terminal and exit of its waiting CLI process when the view
has no unsaved changes. Cancel that view's tasks, timers and observers here.
Cancelling a close, switching focus or
moving a pane or tab doesn't call it. Keep restoration state available: AppKit
may still ask for a final snapshot during quit. After cleanup, callbacks to the
host through that context do nothing, and the host stops sending commands,
actions and theme changes to the view.

If the waiting CLI process exits while a view has unsaved changes, Gustty keeps
the view open. Back to Terminal still offers to cancel or discard changes.
The extension can't prevent teardown when its terminal exits.
A crash or force-quit may skip cleanup and the final snapshot, so save
durable data in the extension's own storage. Native bundles stay loaded until
the app exits.

`terminals focus` dismisses the utility covering the terminal. If the view has
unsaved changes, it returns `unsaved_extension_changes` instead. Save in the
extension or use Back to Terminal to confirm discarding. `panes focus` visits
the extension without dismissing it, so unsaved changes don't prevent it.

The sample treats a nonempty draft as unsaved. Its `get-draft` and `set-draft`
commands read and change the addressed pane's draft:

```sh
"$GUSTTY_CLI" +gustty utility invoke PANE_UUID '{"action":"set-draft","draft":"Review this"}'
"$GUSTTY_CLI" +gustty utility invoke PANE_UUID '{"action":"get-draft"}'
```

## Optional window restoration

Implement both optional methods in `GusttyUtilityExtensionV3` to opt in:

```swift
func restorationState(for view: NSView) -> Data?
func makeView(context: any GusttyUtilityContextV3, restorationState: Data) -> NSView
```

Return a UTF-8 JSON object of at most 64 KiB for that view, such as
`{"version":1,"draft":"Review changes"}`. Include a schema version your extension
understands. Validate incoming fields and migrate older schemas where possible.
If the state is invalid or unsupported, start with a fresh view. Return `nil` to
leave a pane out of restoration. An extension that omits either method still
opens normally, but won't restore.

When state that should be saved changes, call the optional
`context.restorationStateDidChange?()` callback. Gustty marks the terminal's
native restoration archive as needing an update, then asks for the latest
snapshot when AppKit saves it. These callbacks run on the main actor. Return
promptly, without disk or network I/O. The sample shows this with a separate
draft in each hosting view. You choose the restoration schema version; it doesn't
need to match SDK version 3.

Gustty saves the installed launch name, bundle identifier and per-pane snapshot
with the terminal's state. Ghostty's window and split restoration puts the pane
back in place. Restoration follows `window-save-state`; `never` disables it.

On relaunch, Gustty checks the current installation's approval and fingerprint
again and verifies the saved identifier before loading code. An approved update
with the same name and identifier may receive state saved by an older version.
If an extension is missing, changed, unapproved or incompatible, the restored
shell stays usable. Gustty ignores malformed or oversized snapshots. Restoration
never installs or approves an extension.

The original waiting CLI process ends when Gustty quits. After restoration,
the terminal owns the extension's session. Back to Terminal dismisses it and
reveals the new shell. Pane focus, close and extension commands still work.

Snapshots save window UI state on a best-effort basis. Don't use them as durable
storage or a secret store. Keep shared documents, tasks and other persistent data
in the extension's own storage. Copying a shared model into every pane's snapshot
would let restored panes overwrite it with competing copies, so keep shared data
out of those snapshots. The host runs extensions in its own process and can't
contain their crashes or blocked callbacks.

## Lifetime and limitations

Bundles load on demand and stay in memory until the app exits. Reopening one
reuses its module and data. Rebuilding a loaded bundle doesn't replace the
running code; install the update and restart Gustty. Closing a pane removes
its view but doesn't unload native code. Gustty doesn't provide live
code reload, automatic updates, shared-data persistence or a stable third-party SDK.

Native extensions run inside Gustty's process with its privileges. An extension
crash can crash the app. Gustty reports loading errors and malformed JSON
results, but doesn't isolate extension code in a separate process.

The standalone regression probe compiles the sample from a copied source folder
and links the production loader without the app module. It checks loading,
shared data, per-view restoration and actions, commands, installation approval,
identity checks and tampering detection without opening windows. The probe
removes the original build before loading the installed copy:

```sh
./test/gustty/test-native-extension.sh
```

The control unit runner includes that probe. You can also select the desktop
scenario `GusttyForegroundUtilityUITests/testCompiledNativeExtensionSharesUIAndCLIStateAndKeepsShell`.
It needs explicit desktop-automation permission, like the other UI scenarios.

`GusttyForegroundUtilityUITests/testCompiledNativeExtensionInstallationRequiresApproval`
checks installation, cancellation and launch from the copied bundle.
`GusttyForegroundUtilityUITests/testCompiledNativeExtensionRestoresIndependentDraftsOverNewShells`
checks distinct drafts across restarts, subsequent edits, Back to Terminal,
dismissal persistence and fallback after removing an installation.
These desktop scenarios use a private installation directory in the test fixture.
They select the bundle staged by the outer runner directly, because copying
executable fixtures from inside sandboxed XCTest adds quarantine metadata.

`GusttyForegroundUtilityUITests/testCompiledNativeExtensionActionsUseFocusedDraftAndReloadBindings`
checks configured actions, independent drafts, missing/unknown targets, runtime
keybinding reload and ordinary terminal fallback.
