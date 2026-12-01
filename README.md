# Gustty for macOS

Gustty is a macOS fork of [Ghostty](https://ghostty.org) with an agent activity sidebar, a local CLI for agents and utility extensions.

> What if [herdr](https://herdr.dev) (or rather, a subset of its features) was directly built on top of Ghostty,
to provide a much more familiar and native experience to Ghostty users?

Gustty explores this question.

> [!CAUTION]
> Highly experimental. Heavily vibe coded. No guarantees. Anything can break at any time.
> **Use at your own risk.**

- macOS support only.
- No separate daemon. Gustty doesn't keep agents running after you quit.
  Optional restoration reopens supported conversations after relaunch.
- Non-goal: Remote access to agents. Gustty is a terminal, not a server.
- Non-goal: Spaces. Gustty keeps Ghostty layout: Windows, tabs, and panes.
- libghostty remains unchanged, Gustty's changes reside in the application layer.

You can still read the original overview in [Ghostty's README](README.ghostty.md).

- [Build and install](#local-build-for-daily-use)
- [Configuration](#configuration) and [restoration](#restoration)
- [Agent overview](#agent-overview), [Codex](#codex-sessions) and [Claude Code](#claude-code-sessions-experimental)
- [Custom agent harnesses](macos/gustty/CUSTOM-AGENTS.md)
- [Native windows](#native-windows-and-tabs), [utilities](#utilities) and [CLI reference](macos/gustty/CLI.md)
- [Development](macos/gustty/HACKING.md) and [tests](test/gustty/README.md)
- [Report a security vulnerability privately](SECURITY.md)

## Local build for daily use

Install these tools before building:

- Zig **0.17.1**, matching `minimum_zig_version` in [build.zig.zon](build.zig.zon).
- Full **Xcode 26 or later**, including the macOS SDK and Metal Toolchain.
  The standalone Command Line Tools are not enough. Open Xcode once to finish
  setup and accept its license.
- [Nushell](https://www.nushell.sh/book/installation.html), with `nu` on your
  `PATH`. The build is tested with Nushell 0.117.0.

Check that `xcode-select -p` points inside your Xcode app. If it points to
`/Library/Developer/CommandLineTools`, select Xcode instead:

```sh
sudo xcode-select --switch /Applications/Xcode.app/Contents/Developer
```

Install the Metal compiler if `xcrun metal --version` reports it missing:

```sh
xcodebuild -downloadComponent MetalToolchain
```

Clone the repository, then build and install the optimized app. Quit an existing
Gustty instance before running the install step:

```sh
git clone https://github.com/oir/gustty.git
cd gustty
./macos/gustty/build.sh --release --install
```

You can also unpack a source archive and run the build command from its root.
The first build needs internet access to download pinned dependencies.

The installer replaces `~/Applications/Gustty.app`, registers it with Spotlight
and Finder, and leaves it closed. You don't need administrator access, and your
configuration files stay unchanged. Search for **Gustty** in Spotlight once
indexing finishes.

To build without installing, omit `--install`. Quit any running release copy
before launching the build directly; the two copies share an app identity:

```sh
./macos/gustty/build.sh --release
open -a "$PWD/macos/build/ReleaseLocal/Gustty.app"
```

The release uses the app identity `local.gustty.release`, separate from installed
Ghostty and `Gustty[DEBUG]`. Updates keep that identity, your saved windows and
preferences. In-app update checks are disabled. To update, get the latest source
and rerun the build-and-install command above. Build logs are in
`macos/build/gustty/logs/ReleaseLocal/`. If Zig fails to download dependencies
because of a TLS error, add `--fetch-with-curl`. The helper checks downloaded
packages against pinned Zig hashes. See the [development guide](macos/gustty/HACKING.md#local-builds)
for toolchain requirements and Debug builds.

When `~/Applications/Gustty.app` is installed, release builds restore its
macOS registration after Xcode finishes. That keeps app discovery and notification
clicks pointing to the installed app. Building alone does not install the new copy
or close running copies.

Building and installing require Zig, Xcode and Nushell, but not Python. You can
build from a source folder without `.git`, including a downloaded source archive.
The optional `--fetch-with-curl` helper requires `python3`, as does the separate
[build validation command](macos/gustty/HACKING.md#build-validation).

For builds made with the build helpers, **Gustty → About Gustty** shows a
**Commit** hash you can select and copy. A `-dirty` suffix means the checkout had
uncommitted changes; `unknown` means the build couldn't determine the Git revision.

Gustty's icon has three curling gusts inside an inset terminal screen, with
three window buttons in the corner. Set `gustty-app-icon = light` for the cream
version.
The editable artwork is in [macos/gustty/branding](macos/gustty/branding), and
[Developing Gustty](macos/gustty/HACKING.md) explains how to regenerate the
images. You can also supply your own image with `macos-icon = custom` and
`macos-custom-icon`.

To keep test and development copies out of Spotlight, add this checkout's
`macos/build` directory to **System Settings → Spotlight → Search Privacy**,
along with any older build directories you keep. The installed copy in
`~/Applications` stays searchable. This uses Apple's
[folder exclusion setting](https://support.apple.com/guide/mac-help/mchl1bb43b84/mac)
and leaves build files, logs and screenshots in place.

To clean existing generated-app registrations without rebuilding or quitting:

```sh
nu --no-config-file macos/gustty/app_registration.nu
```

Use `--list` to see which paths it would affect, or
`--extra-build-root /path/to/older/output` to include an older build directory.
The helper unregisters generated `local.gustty.*` bundles and refreshes the
installed app's registration. It skips symlinks and installed copies. Spotlight
can rediscover build copies unless you also exclude their folders.

## Configuration

Gustty loads your Ghostty configuration and its included files first, then reads
`$XDG_CONFIG_HOME/gustty/config` (normally `~/.config/gustty/config`) if it exists.
The Gustty file can be as short as:

```ini
window-save-state = always
```

Single-value settings override the values inherited from Ghostty. Repeated
settings work as they do in Ghostty: different keybindings coexist, a later
binding for the same shortcut replaces the earlier one, and lists follow their
usual append/reset rules. Included files keep their order, relative paths and
diagnostics. Gustty finishes loading all Ghostty includes before reading its own
config. Explicit launch arguments apply next, followed by any files those
arguments name. `--config-default-files=false` skips both personal config layers.

**Preferences…** (Command-comma) opens the Gustty override file, creating it with
only comments if needed. Launching the app alone does not create it.
**Reload Configuration** (Command-Shift-comma) reloads both layers. Deleting an
override restores its inherited value. Some settings still require a restart.

Gustty's default icon (`gustty-app-icon = system`) follows the macOS icon style
you have chosen: Default, Dark, Clear or Tinted. The `light` alternative is a
fixed picture and looks the same in every style, as does a custom image.
The former value `flat` remains an alias for `system`.
To supply an image instead, set
`macos-icon = custom` and `macos-custom-icon = /path/to/your/icon.icns`; the
default custom path is `~/.config/gustty/Gustty.icns`. A custom image takes
precedence while its file can be read. It is drawn as it is, so give it the
standard macOS icon margins, an 824-pixel tile on a 1024-pixel canvas, to match
the size of other icons. Ghostty's built-in alternate icons and
`custom-style` use Gustty's icon instead. The inherited icon frame and color
settings have no effect in Gustty.

Gustty adds these settings:

| Setting                          | Default      | Values                                                            |
| -------------------------------- | ------------ | ----------------------------------------------------------------- |
| `gustty-agent-icon`              | `color`      | `color`, `mono`, `none`                                           |
| `gustty-agent-label`             | `title`      | `title` for pane/session titles; `provider` for the provider or custom harness name |
| `gustty-agent-sort`              | `priority`   | `fixed` registration order, `priority` collapsible status sections   |
| `gustty-agent-status-display`    | `icons`      | `icons`, `text`, `both`                                             |
| `gustty-agent-density`           | `comfortable` | `comfortable`, `tight`, `compact`                                 |
| `gustty-agent-show-folder`       | `true`       | `true`, `false`                                                   |
| `gustty-sidebar-width`           | `180`        | 120–600 points, including fractional values                        |
| `gustty-app-icon`                | `system`     | `system`, `light` (cream screen)                                  |
| `gustty-agent-notify-needs-input` | `persistent` | `temporary`, `persistent`, `off`                                    |
| `gustty-agent-notify-done`        | `temporary`  | `temporary`, `persistent`, `off`                                    |
| `gustty-agent-sound-needs-input`  | `default`    | `default`, `tink`, `off`                                           |
| `gustty-agent-sound-done`         | `tink`       | `default`, `tink`, `off`                                           |
| `gustty-codex-version-check`      | `true`       | `true`, `false`                                                    |
| `gustty-claude-version-check`     | `true`       | `true`, `false`                                                    |

Provider icons use LobeHub's supplied color artwork by default. Set
`gustty-agent-icon = mono` to use LobeHub's monochrome variants in the sidebar's
text color, or `none` to hide them. Gustty is an independent project; the icons
identify the supported providers and do not imply affiliation with or endorsement
by OpenAI or Anthropic.
See the [provider icon notices](macos/Sources/Features/Gustty/ProviderIconNotices.txt)
for attribution and license terms.

For example:

```ini
gustty-agent-icon = color
gustty-agent-label = provider
gustty-sidebar-width = 240
```

Reload the configuration to apply these settings without restarting terminals or
agents. Version-check settings apply to future tracked launches and restored
sessions; running agents are unaffected. An empty value resets a setting to its
default. Removing an override restores the earlier value or default. Invalid
values appear in the configuration error window, and Gustty keeps the last valid
value. Unknown keys also produce errors.

These options belong in the config file; they aren't command-line flags. Library
CLI actions such as `+show-config` use Ghostty's config loading, so they omit
Gustty's overrides and added settings. The old `gustty-agent-working-indicator`
key is no longer accepted. Use `gustty-agent-status-display = icons`, `text` or
`both` instead; replace the old `spinner` value with `icons`.

Use [`gustty-keybind`](macos/gustty/KEYBINDINGS.md) to customize shortcuts for Gustty actions
with Ghostty's `SHORTCUT=ACTION` syntax. Ordinary Ghostty actions keep `keybind`.

## Restoration

`window-save-state` is an inherited Ghostty option:

| Value     | Behavior                                                                                                              |
| --------- | --------------------------------------------------------------------------------------------------------------------- |
| `always`  | Restore native windows, tab membership/order and selection, terminal splits, directories and focus after normal quit. |
| `default` | Follow macOS policy; an ordinary quit need not restore windows.                                                       |
| `never`   | Start fresh even when saved state exists.                                                                             |

To restore windows when launching from Spotlight, put `window-save-state = always`
in your Ghostty config or Gustty's override file. Spotlight doesn't reuse
command-line settings from an earlier launch. Debug and ReleaseLocal keep
separate saved state.

Restored terminals start fresh shells, then reopen supported tracked Codex and
Claude conversations in their original panes. A Codex session can reopen even if
you never sent its first prompt. An untouched `codex resume --last` restores the
conversation it selected, even if a newer conversation now exists.
Exited agents stay closed. Quitting interrupts running work. Gustty doesn't
resend prompts, resume ordinary programs or restore scrollback.

[Custom harnesses](macos/gustty/CUSTOM-AGENTS.md#report-a-resume-command) can opt in
by reporting an exact resume command and working directory.

Native extensions can opt into [per-pane UI restoration](macos/gustty/extensions/README.md#optional-window-restoration).
Gustty reopens approved extensions over the restored shells with their saved
state, such as unfinished drafts. Back to Terminal reveals the new shell. If an
extension is missing or unapproved, you can still use the terminal. The sample
extension restores each pane's draft, but its task list lasts only for the session.

| Saved activity         | Initial restored status                     |
| ---------------------- | ------------------------------------------- |
| Done                   | Done, without a new unseen-completion badge |
| Working or Needs input | Interrupted, in neutral gray                |
| Unknown or unavailable | Restored, with a neutral gray bookmark icon |

New activity updates these states as usual. Restoration doesn't trigger an
attention toast. The provider keeps the conversation history. Gustty saves
conversation references and supported launch settings. It doesn't copy provider
transcripts or authentication files. Custom harness resume commands and their
working directories are saved exactly as supplied. Harness authors must keep
secrets out of saved arguments.

Saved launch options, including explicit approval and sandbox settings, are
printed and reused when an agent reopens. These come from its original launch
command. Gustty doesn't turn approvals made during a session into launch flags;
the provider manages those decisions and any remembered command rules.

Resuming a conversation requires Ghostty's zsh, bash or fish integration and the
provider executable on the restored shell's PATH. New tabs and splits still open
ordinary shells. If a directory, executable or conversation history is missing,
Gustty shows an error in the pane and leaves you with a usable shell. It won't
reopen the same conversation in two panes. A failed session reference may stay
saved until a new tracked agent replaces it.

Unsupported or custom launch options disable automatic resumption and show a
message, though tracking can continue. Gustty doesn't replay prompts, picker,
continue or fork actions, or worktree creation. Claude's compatibility with real
sessions remains experimental.

Native utility tabs remain session-only. Terminals covered by foreground
utilities can still be restored. Extensions can also restore their saved UI
state as described above.

## Native windows and tabs

The sidebar shows agents from every tab in its window. **Command-T** or
**File → New Tab** opens a tab, **Command-N** opens another window, and
**Command-D** splits a terminal. Tabs keep their native dragging, detaching,
merging and fullscreen behavior, including the tab bar at the top of the screen.
When you move a tab, its agents move with it and keep running and reporting
activity. Quick Terminal doesn't appear in the agent overview.

## Agent overview

The sidebar uses the terminal theme's background and foreground colors, with
muted text for secondary labels. Status indicators and labels use the theme's
ANSI palette: blue (`palette 4`) for Working and its spinner, yellow/amber
(`palette 3`) for Needs input, and green (`palette 2`) for Done and its
unseen-completion dot. All of these colors update when you switch themes or
reload the configuration.

Each row shows the agent's pane or session title, provider icon, current folder
and status. If the title is just a generic provider or shell name, Gustty uses
the registered name. It also removes repeated folder suffixes. Titles update
when you rename a session, including in background panes. When a temporary
permission title such as `[ ! ] Action Required` appears, Gustty shows the last
useful session name, which it remembers for the current app session. Labels come
from terminal metadata; Gustty doesn't generate summaries or scan repositories
for them.

Hover over a row to see the full title, provider, directory, tab title and status.
These details stay in the tooltip even if you hide icons or folders, or choose
provider labels. Clicking a row takes you to that agent's terminal pane.

A thin bar on the left marks the pane with keyboard focus, using the theme's
foreground color. It follows both mouse and keyboard navigation, regardless of
agent status. The bar disappears when focus leaves agent terminals and dims when
the window is inactive. Row backgrounds are shaded only while you hover or press.

By default, `gustty-agent-sort = priority` groups rows into **Needs input**,
**Done**, **Working**, **Idle**, then **Other**. Sections with agents show counts
and can be collapsed. Done contains completions you haven't visited yet. Visiting
one moves it to Idle. Other contains unknown, restored, interrupted and stale
states.

Custom harnesses can also report an **Error**, grouped after Needs input, or an
explicit **Idle** state. Errors use the Needs input notification preferences.

An agent always enters its new group at the top, including when you visit a Done
agent and it moves to Idle. Repeated reports or visits within the same group
don't reorder it. Collapsed sections stay collapsed across that window's tabs
and config reloads. Both the arrival order and collapse choices reset when you quit.

Set `gustty-agent-sort = fixed` and reload to show all agents in registration
order without sections. An empty value restores priority grouping. Sorting the
sidebar doesn't change CLI order, provider state or focus. Navigation to agents
needing attention follows the displayed section order; general next/previous
navigation always follows registration order.

`gustty-agent-density` controls row spacing without changing font sizes:

- `comfortable` is the default two-line layout.
- `tight` keeps two lines with less vertical padding and smaller gaps.
- `compact` puts the title and folder on one line, separated by a dot, followed
  by the configured status text and/or icon. The folder follows
  `gustty-agent-show-folder`. Narrow rows truncate at the end; widening the panel
  reveals more of the title and folder.

All three modes keep full details in tooltips and work with your icon, label,
status and ordering settings. Use Reload Configuration to apply density changes
to open windows. An empty value restores `comfortable`.

`gustty-agent-status-display` chooses a right-side icon, text label or both:

| State                       | Icon                                                              |
| --------------------------- | ----------------------------------------------------------------- |
| Working                     | Synchronized blue spinners; static circular arrows with macOS **Reduce Motion** |
| Needs input / Blocked       | Amber exclamation mark                                            |
| Done / Idle                 | Checkmark, muted for Idle in priority mode                        |
| Explicit Idle (custom)      | Neutral circle                                                   |
| Error (custom)              | Amber cross in a circle                                          |
| Interrupted                 | Neutral pause symbol                                              |
| Restored                    | Neutral bookmark in a circle                                      |
| Unknown / waiting for hooks | Question mark                                                     |

Icons mode hides status text, but keeps it available in tooltips and VoiceOver.
Text modes use specific labels such as **Needs input** instead of the generic
**Blocked**. The green dot beside the name means there's a completion you haven't
visited. Rows keep their height when the folder is hidden or unknown.
**Simulated** identifies agents created by test fixtures.

### Agent navigation and attention

Use **Window → Focus Next Agent** or **Focus Previous Agent** to cycle through
all agent panes in the current window. They follow registration order across
tabs, so status changes and sidebar sorting won't interrupt the cycle. Both
include collapsed groups, skip the focused pane and wrap around. From a pane
without an agent, next starts at the first agent and previous at the last.
Neither action has a default shortcut. You can bind them like this:

```ini
gustty-keybind = super+alt+j=focus_next_agent
gustty-keybind = super+alt+k=focus_previous_agent
```

See [Gustty keybindings](macos/gustty/KEYBINDINGS.md#focus-the-next-or-previous-agent) for details.

Use **Window → Focus Next Agent Needing Attention** (**Command-Option-A**) to
visit a Needs input agent or an unseen Done result in the current window. This
action follows the sidebar's configured order, includes collapsed groups, skips
the focused pane and wraps around. Visiting Done clears its green dot. A Needs
input agent stays in the cycle until it resumes. If no other agent needs
attention, focus and terminal input stay unchanged. Customize the
shortcut with [`gustty-keybind`](macos/gustty/KEYBINDINGS.md#focus-the-next-agent-needing-attention).

When an agent finishes outside the focused terminal, Gustty shows an alert,
plays Tink by default, and adds a green dot. Visiting that terminal clears the
dot; hovering or looking at an adjacent split doesn't. Starting new work also
clears an older completion badge. Set `gustty-agent-notify-done = off` to keep
only the sidebar indicator.

Enabled events elsewhere in the active Gustty window show an in-app toast.
Events in other windows or desktops, minimized windows, or while Gustty is
inactive use native macOS notifications. The focused agent gets no popup. Native
alerts show the session name and folder.

`gustty-agent-notify-needs-input` defaults to `persistent`, and
`gustty-agent-notify-done` defaults to `temporary`. With `temporary`, an in-app
toast lasts eight seconds. With `persistent`, it stays until you visit the agent,
dismiss it, its status changes, or it exits. Set either policy to `off` to
suppress that event's in-app and native notifications while keeping its sidebar
indicators. While hooks report a known agent state, Gustty suppresses duplicate
terminal notifications. If hooks are missing or their state becomes unknown or
stale, the provider's terminal notifications can pass through. This fallback
requires both agent notification policies to be enabled: terminal alerts don't
identify which event they describe, so they cannot honor separate opt-outs.
Untracked terminals and simulated agent rows keep Ghostty's terminal notification behavior.
Native notification timing follows macOS settings; `temporary` and `persistent`
don't override the system notification style.

Repeated status reports and returning to a window won't replay an alert. An
agent can notify again when it next enters Blocked or Done. Focusing the agent,
a status change or agent exit clears its notification. Dismissing an alert
doesn't change the agent's status or unseen-completion indicator. Each window
shows up to three in-app toasts at a time, with older persistent alerts queued.
Reloading settings doesn't replay old events. Disabling an event clears its
existing alerts; changing its in-app duration policy keeps the original deadline.

An alert only takes you to the agent when you click it. Gustty asks for
notification permission on the first system notification or sound request.
Delivery follows macOS Notifications and Focus settings, including banners and
Notification Center. If you deny permission, you can still see status in the
sidebar. Agent alerts don't add Dock badges.

`gustty-agent-sound-needs-input` defaults to `default`, and
`gustty-agent-sound-done` defaults to `tink`. Choose `default` for the macOS
notification sound, `tink` for its named Tink sound, or `off` for silence.
Gustty uses the Tink sound installed with macOS; it doesn't copy or redistribute
the audio file. These choices apply to native notifications and in-app toasts.
A toast requests sound through the system without adding a native banner or
Notification Center entry.

Sounds require macOS notification permission and **Play sound for notifications**
to be enabled for Gustty. Native delivery also follows Focus and system sound
settings. A denied or muted sound leaves the in-app toast visible. Events with
their notification policy set to `off` stay silent even if their sound is set to
`default` or `tink`. Reloading can mute pending audio, but won't play sounds for
older events.

The default settings use different sounds for Needs input and Done:

```ini
gustty-agent-sound-needs-input = default
gustty-agent-sound-done = tink
```

Set `gustty-agent-sound-needs-input = off` to silence Needs input alerts.
Set `gustty-agent-sound-done = off` to silence Done alerts.

The Done sound requires `gustty-agent-notify-done` to be `temporary` or
`persistent`. Changing a sound preference doesn't change the notification policy.

## Check agent integrations

Choose **Help → Check Focused Pane Integrations…** to open **Pane Integration
Health** for the focused pane. Use the **Pane** selector to check another pane
in the same window. From a terminal, run:

```sh
"$GUSTTY_CLI" +gustty integrations check
```

The report checks provider executables and versions, automatic shell wrappers,
the connection to Gustty, and accepted hooks from tracked sessions. Refresh
after changing your setup. A quiet session or a registered launch still waiting
for activity may show as unconfirmed; that alone doesn't mean it's broken.
Existing aliases, functions and provider opt-outs have separate entries.

Checks do not start agents, send prompts, install hooks globally or change
settings. Version checks run only when requested. See the
[CLI reference](macos/gustty/CLI.md#integration-health) for report fields and exit status.

## Codex sessions

Run Codex as usual in a Gustty zsh, bash or fish terminal:

```sh
codex
codex --model YOUR_MODEL
codex resume --last
```

Automatic tracking requires Ghostty shell integration and `codex-cli 0.167.1` or
newer on PATH. Gustty expects `codex-cli X.Y.Z` from `codex --version`, allowing
whitespace around it. It doesn't try to extract an upstream version from custom
banners. Compatible custom builds can use the version-check override below,
provided they support the upstream hook and launch options.

Gustty leaves shell startup files and global Codex settings unchanged. Existing
custom `codex` functions take priority; zsh/bash aliases that expand to `codex`
can use the integration. Ghostty's shell-integration requirements still apply,
including a recent Bash for automatic injection. For other shells, or with
`shell-integration = none`, use the explicit launcher:

```sh
"$GUSTTY_CLI" +gustty agents run-codex
"$GUSTTY_CLI" +gustty agents run-codex -- --model YOUR_MODEL
```

Gustty supplies status hooks for each tracked launch. When asked, review new or
changed hooks with Codex's `/hooks`, then send a fresh prompt. Until a hook runs,
the row shows Unknown / Waiting for hooks. Startup trust and login flows without
hooks aren't tracked. Running a development build from a different path may
require another review. Gustty doesn't enable disabled hooks or approve tools.

Help and version requests, administrative commands, `exec`/`review`, remote
sessions, unknown options, redirected or background invocations, and calls from
nested agents pass through without registering an agent. If the provider version
or listener prevents automatic tracking, Codex runs normally with a short
notice. Arguments and exit status stay unchanged. Use `command codex ...`, an
absolute executable path or `env codex ...` to bypass the shell function. Set
`GUSTTY_DISABLE_CODEX_INTEGRATION=1` to disable automatic tracking.

If a compatible custom build has an unrecognizable version banner, set
`gustty-codex-version-check = false` in the Gustty config and use **Reload
Configuration** before launching again. This skips the version probe for
automatic and explicit tracked launches, including restoration. Integration
health then shows **Compatibility assumed by configuration**. The default is
`true`. Skipping the check doesn't add missing features or change provider
permissions. An incompatible CLI may reject Gustty's launch options, or its
status, notifications and restoration may not work fully. Without the version
check, Gustty can't use a version failure to fall back to an untracked launch;
provider startup errors return you to the shell.

Questions and tool approval requests show Needs input. Async questions stay
blocked until you reply or send a new prompt that supersedes them. After five
minutes without a supported report, Working/Blocked becomes Unknown / No recent
report. This can happen during a long operation that's still running normally.
A valid report updates the status again. Done means the provider reported that
the turn finished. Exiting Codex removes its row while the shell can stay open;
`agents remove` only detaches tracking.

## Claude Code sessions (experimental)

Run Claude Code as usual in a Gustty zsh, bash or fish terminal:

```sh
claude
claude --continue
claude --resume SESSION_ID
```

Automatic tracking requires Ghostty shell integration and Claude Code **2.1.323
or newer** on PATH. Gustty supplies hooks for each launch and leaves shell
startup files and global settings unchanged. Existing `claude` functions take
priority; zsh/bash aliases that expand to `claude` can use the integration. The
same shell requirements as [Codex](#codex-sessions) apply. For other shells, or
with `shell-integration = none`, use the explicit launcher:

```sh
"$GUSTTY_CLI" +gustty agents run-claude
"$GUSTTY_CLI" +gustty agents run-claude -- --model sonnet
```

The adapter supplies hooks through `--settings` for each launch. Settings files,
authentication and permission review stay unchanged. Inspect the hooks with
`/hooks`; if they're disabled or unavailable, the row stays Unknown. A real model
session needs a subscription or API access. Headless tests with Claude Code
2.1.329 have validated real hook payloads and state transitions. Live sidebar and
notification checks are still pending.

Administrative commands, help and version requests, redirected or background
invocations, calls from nested agents, unknown options and unsupported modes
pass through without registering an agent. This includes print, bare, safe, brief
and remote/background modes, plus explicit `--settings`. If the provider version
or Gustty connection prevents tracking, Claude runs normally with a short
notice. Arguments and exit status stay unchanged. Use `command claude ...`, an
absolute executable path or `env claude ...` to bypass the shell function. Set
`GUSTTY_DISABLE_CLAUDE_INTEGRATION=1` to disable automatic tracking independently
of Codex. The explicit launcher reserves `--settings` and rejects unsupported
modes.

For compatible custom builds, `gustty-claude-version-check = false` provides the
same [version-check override](#codex-sessions) independently of Codex. The default
is `true`. After **Reload Configuration**, the override applies to future launches
and restored sessions, and integration health shows compatibility as assumed.

Questions, plan approvals and tool permission requests show Needs input.
Working/Blocked becomes Unknown after five minutes without a supported report.
The adapter doesn't track startup, login or trust dialogs, MCP elicitation,
brief-mode questions, background agents or remote sessions.

Claude's own settings control its notifications. Gustty's quiet policy only
affects notifications it creates. For account-based checks, see the
[live-provider test instructions](test/gustty/README.md#live-provider-checks).

## Custom agent harnesses (experimental)

Launch your own foreground harness with:

```sh
"$GUSTTY_CLI" +gustty agents run --app my-harness --name "My Harness" -- my-harness
```

The harness reports status, activity text and optional progress through the
bundled CLI. It can supply an exact command for restoring its conversation.
See the [custom harness guide](macos/gustty/CUSTOM-AGENTS.md) for the versioned
JSON contract, examples and the intended migration to upstream OSC support.

## Utilities

Agenda and Tasks are built-in native utilities that use system fonts. Create a
terminal split, then open either utility in that pane:

```sh
"$GUSTTY_CLI" +gustty utility tasks
"$GUSTTY_CLI" +gustty utility agenda
```

The command waits while the utility covers the terminal. **Back to Terminal**
returns to the same shell, directory and scrollback. The utility stays attached
when you switch tabs, resize or move the pane. **Command-T** opens a shell tab,
**Command-D** adds a terminal split, and **Command-W** closes the pane. On
relaunch, terminal restoration follows Ghostty's settings. The utility command
doesn't reopen automatically.

Optional sidebar shortcuts create utilities directly, without a shell beneath
them. ReleaseLocal hides these shortcuts by default. To show them, quit the app
and launch with:

```sh
GUSTTY_SHOW_UTILITIES=1 macos/build/ReleaseLocal/Gustty.app/Contents/MacOS/gustty
```

Debug shows the shortcuts by default; `GUSTTY_SHOW_UTILITIES=0` hides them.
You can still create utilities through the CLI with the shortcuts hidden.

Choose **Agenda** or **Tasks** to open a utility tab, or the adjacent split button
to add one beside the focused pane. Drag dividers to resize panes, double-click
to make them equal, and use utility headers to split, zoom or close. Native split
and navigation actions also work from utilities. A utility can stay open after
you close the other panes.

Agenda shows fictional, read-only **Sample data**. Use Previous/next day or Today
to navigate, and click an event to see its notes. Panes share events, but each
keeps its own date and selection. Agenda doesn't access calendar accounts or
support editing or sync.

Tasks shares its list and completion states across panes and windows. The list
survives closing every task pane, but quitting Gustty clears it. Each pane keeps
its own unsubmitted draft until you close it. Tasks doesn't yet support saving
the list between sessions, due dates, deletion, title editing or assignments.

Tabs created through the direct sidebar/CLI utility commands aren't restored.
Creating or removing these utilities can't be undone. You can undo resizing,
moving and swapping panes while the tab contains the same panes. Adding or
removing a pane clears that mixed tab's layout-edit history.

You can also install [native extensions](macos/gustty/extensions/README.md) to add
custom UI to terminal panes. The guide includes a sample SwiftUI Tasks extension.
Use **Gustty > Install Extension…** to approve and copy a bundle, then open it
with `utility NAME` using its filename without `.gustty`. Run `utility list` to
see built-ins and installed extensions. If you've already loaded an extension,
restart Gustty to use an updated version of its native code.

## Local CLI

Inside Gustty, use its bundled executable through `GUSTTY_CLI`:

```sh
"$GUSTTY_CLI" +gustty terminals list
"$GUSTTY_CLI" +gustty agents list
"$GUSTTY_CLI" +gustty tabs layout TAB_UUID
"$GUSTTY_CLI" +gustty panes split-terminal PANE_UUID right --no-focus
```

The CLI requires a running Gustty app. Layout and data commands return JSON;
foreground `utility` commands wait until the utility closes. Queries leave focus
where it is, and explicit focus commands take you to their target. Creating a
window, tab or pane selects the new content. Use `--no-focus` to keep focus where
it is when creating terminal splits, tabs or windows. Invalid IDs or IDs for
closed panes never target another pane. Closing through the CLI uses the same
process confirmation dialogs as closing through the app.

The [CLI reference](macos/gustty/CLI.md) covers all commands, layout JSON, IDs,
endpoint selection and exit codes. See the [development guide](macos/gustty/HACKING.md)
for implementation and build details, and the [test guide](test/gustty/README.md)
for validation.
