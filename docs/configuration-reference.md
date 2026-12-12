# Option reference

These are the settings added by Gustty. For file locations, precedence and
reloading, see [Configuration](configuration.md). Fonts, terminal colors and
other inherited options are documented in
[Ghostty's reference](https://ghostty.org/docs/config/reference).

Each setting below can be changed with **Reload Configuration**
(**Command-Shift-comma**). Provider version checks affect future launches and
restored sessions; they don't change an agent that's already running.
Registered agent commands take effect in newly opened terminals after reloading.

## `gustty-agent-command`

**Default:** none · **Repeatable**

Registers an executable on PATH for automatic custom-agent tracking in zsh,
bash and fish. After reloading the configuration and opening a new terminal,
`my-harness ...` uses Gustty's custom launcher. Existing shells keep their
previous registrations until you reopen them.

```ini
gustty-agent-command = my-harness
gustty-agent-command = another-harness
```

Each value is a command name, without paths or arguments: 1–64 lowercase ASCII
letters, digits, dots, underscores or hyphens, starting with a letter. `codex`,
`claude`, `gustty` and `ghostty` are reserved. Existing functions and built-ins
take precedence. zsh/bash aliases that add options to the same command still use
its tracked wrapper; Fish aliases are functions and are left unchanged.
Up to 64 distinct names can be registered; duplicates are ignored. An empty
value clears the accumulated list:

```ini
gustty-agent-command =
```

The command name becomes the custom agent's identifier and display name. The
program still needs to implement the [custom harness protocol](custom-agents.md).
That guide also covers explicit launches, bypasses and the integration opt-out.

## `gustty-agent-icon`

**Default:** `color` · **Values:** `color`, `mono`, `none`

Controls provider icons in the agent sidebar.

- `color` uses LobeHub's supplied color artwork.
- `mono` uses LobeHub's monochrome variants in the sidebar's text color.
- `none` hides the provider icons.

```ini
gustty-agent-icon = mono
```

Gustty is independent of OpenAI and Anthropic. The icons identify supported
providers and do not imply affiliation or endorsement. See the
[provider icon notices](https://github.com/oir/gustty/blob/main/macos/Sources/Features/Gustty/ProviderIconNotices.txt)
for attribution and license terms. Custom harnesses use a generic terminal icon.

## `gustty-agent-label`

**Default:** `title` · **Values:** `title`, `provider`

Chooses the main label in each agent row. `title` uses the pane or session title;
`provider` uses the provider name or the registered custom harness name.
Full details remain available in the row's tooltip.

```ini
gustty-agent-label = provider
```

See [agent titles](agents.md) for how generic and temporary titles are handled.

## `gustty-agent-sort`

**Default:** `priority` · **Values:** `priority`, `fixed`

`priority` groups agents by status, with agents needing attention first. Groups
can be collapsed. `fixed` shows agents in registration order without groups.

```ini
gustty-agent-sort = fixed
```

Sorting doesn't change CLI order or agent state. Next/previous agent navigation
always follows registration order; attention navigation follows the displayed
order. See [status and ordering](agents.md#status-and-ordering).

## `gustty-agent-status-display`

**Default:** `icons` · **Values:** `icons`, `text`, `both`

Shows a status icon, a text label, or both at the right of an agent row. Icons
mode keeps status text in tooltips and VoiceOver. The unseen-completion dot
beside the name appears in `text` mode and in all display modes with `fixed`
sorting. With `priority` sorting, `icons` and `both` use the checkmark without a
separate dot; it becomes muted when you visit the agent.

```ini
gustty-agent-status-display = both
```

See [status indicators](agents.md#status-indicators) for each state and its icon.

## `gustty-agent-density`

**Default:** `comfortable` · **Values:** `comfortable`, `tight`, `compact`

Controls row spacing without changing font sizes.

- `comfortable` uses the default two-line layout.
- `tight` keeps two lines with less vertical padding and smaller gaps.
- `compact` puts the title and folder on one line, followed by the configured
  status text or icon.

```ini
gustty-agent-density = compact
```

All modes keep full details in tooltips. The folder still follows
[`gustty-agent-show-folder`](#gustty-agent-show-folder).

## `gustty-agent-show-folder`

**Default:** `true` · **Values:** `true`, `false`

Shows the agent's current folder in its sidebar row. Hiding it leaves the folder
available in the tooltip. Rows retain their height when the folder is hidden or
unknown.

```ini
gustty-agent-show-folder = false
```

## `gustty-sidebar-width`

**Default:** `180` · **Range:** `120`–`600` points

Sets the width of the agent sidebar. Fractional values are supported. A wider
sidebar reveals more of long titles and folders.

```ini
gustty-sidebar-width = 240
```

## `gustty-app-icon`

**Default:** `system` · **Values:** `system`, `light`

`system` uses Gustty's layered icon and follows the macOS icon style you chose:
Default, Dark, Clear or Tinted. `light` uses the cream-screen alternative, a fixed
picture that looks the same in every style.

```ini
gustty-app-icon = light
```

To supply your own image, use the inherited custom-icon options:

```ini
macos-icon = custom
macos-custom-icon = /path/to/your/icon.icns
```

The default custom path is `~/.config/gustty/Gustty.icns`. A custom image takes
precedence while its file can be read. It is drawn as supplied; use standard
macOS icon margins, an 824-pixel tile on a 1024-pixel canvas, to match the size
of other icons.

Ghostty's built-in alternate icons and `custom-style` use Gustty's icon instead.
The inherited icon frame and color settings have no effect in Gustty.

## `gustty-notification-position`

**Default:** `top-right` · **Values:** `top-right`, `bottom-right`

Places in-app notification toasts in the selected corner of the window. Applies
to both agent and extension notifications. The top-right default keeps toasts
away from the bottom of the terminal, where you usually type.

```ini
gustty-notification-position = bottom-right
```

**Reload Configuration** moves visible toasts without replaying notifications or
resetting their timers. This setting doesn't change native macOS notifications.

## `gustty-agent-notify-needs-input`

**Default:** `persistent` · **Values:** `temporary`, `persistent`, `off`

Controls alerts when an agent needs input. Custom harness errors use this policy
too. In the active window, an unfocused agent gets an in-app toast:

- `temporary` shows the toast for eight seconds.
- `persistent` keeps it until you visit or dismiss it, its status changes, or
  the agent exits.
- `off` suppresses this event's popups and sounds, keeping sidebar indicators.

```ini
gustty-agent-notify-needs-input = temporary
```

Events in other windows or while Gustty is inactive use macOS notifications.
macOS controls their timing and style; `persistent` doesn't override that.
The focused agent gets no popup. See [notification behavior](agents.md#notifications).

## `gustty-agent-notify-done`

**Default:** `temporary` · **Values:** `temporary`, `persistent`, `off`

Controls alerts when an agent finishes a turn. The values have the same meaning
as [`gustty-agent-notify-needs-input`](#gustty-agent-notify-needs-input).
Turning this off keeps the sidebar's completion indicators.

```ini
gustty-agent-notify-done = off
```

Changing the policy doesn't replay old completions. Visiting the agent marks
its completion as seen; dismissing a notification does not.

## `gustty-agent-sound-needs-input`

**Default:** `default` · **Values:** `default`, `tink`, `off`

Chooses the sound for Needs input alerts and custom harness errors. `default`
uses the macOS notification sound, `tink` uses the system's Tink sound, and `off`
keeps alerts silent.

```ini
gustty-agent-sound-needs-input = off
```

Sound requires notification permission and **Play sound for notifications** in
macOS settings. A notification policy of `off` stays silent regardless of this
setting. See [sounds](agents.md#sounds) for system and Focus behavior.

## `gustty-agent-sound-done`

**Default:** `tink` · **Values:** `default`, `tink`, `off`

Chooses the sound for completion alerts. The values and macOS requirements are
the same as [`gustty-agent-sound-needs-input`](#gustty-agent-sound-needs-input).

```ini
gustty-agent-sound-done = off
```

The Done notification policy must be `temporary` or `persistent` for sound to
play. Changing a sound preference doesn't change that policy.

## `gustty-extension-notify`

**Default:** `temporary` · **Values:** `temporary`, `persistent`, `off`

Controls notifications sent by [native extensions](extensions.md#notifications-and-focus).
In the active window, Gustty shows an in-app toast:

| Value        | Behavior                                                          |
| ------------ | ----------------------------------------------------------------- |
| `temporary`  | Shows the toast for eight seconds.                                |
| `persistent` | Keeps it until dismissed, replaced, or the extension view closes. |
| `off`        | Suppresses extension notifications and their sounds.              |

```ini
gustty-extension-notify = persistent
```

Clicking a notification focuses its extension and dismisses the notification.
Extensions can also dismiss their own notifications. A focused extension may
still send a notification; its author can check focus before sending one.

Other windows and an inactive Gustty use macOS notifications, whose timing and
style are controlled by macOS. Reloading configuration doesn't replay old
notifications. Switching to `temporary` uses each toast's original deadline.
This setting doesn't affect agent alerts.

## `gustty-extension-sound`

**Default:** `off` · **Values:** `default`, `tink`, `off`

Chooses the sound for extension notifications. `default` uses the macOS
notification sound, `tink` uses the system's Tink sound, and `off` stays silent.

```ini
gustty-extension-sound = tink
```

Sound requires notification permission and **Play sound for notifications** in
macOS settings. It is suppressed when `gustty-extension-notify = off`. Changing
the preference doesn't add sound to notifications already sent.

## `gustty-codex-version-check`

**Default:** `true` · **Values:** `true`, `false`

Checks the Codex executable's version before a tracked launch. Set this to
`false` only for a compatible custom build whose version banner Gustty cannot
recognize. It skips the version probe for automatic and explicit tracked
launches, including restoration.

```ini
gustty-codex-version-check = false
```

After reloading, integration health shows compatibility as assumed. Skipping
the check doesn't add missing hooks or launch options, and doesn't change
provider permissions. An incompatible CLI may fail to start or track correctly.
See [Codex setup](codex.md).

## `gustty-claude-version-check`

**Default:** `true` · **Values:** `true`, `false`

Checks Claude Code's version before a tracked launch. `false` provides the same
override as [`gustty-codex-version-check`](#gustty-codex-version-check),
independently for Claude Code. It affects future launches and restored sessions
after a configuration reload.

```ini
gustty-claude-version-check = false
```

See [Claude Code setup](claude.md) for requirements and current limitations.

## `gustty-keybind`

**Default:** `super+alt+a=focus_next_attention` · **Format:** `SHORTCUT=ACTION`

Assigns shortcuts to Gustty actions. Repeat the setting for additional shortcuts.
Use ordinary `keybind` for inherited Ghostty actions.

```ini
gustty-keybind = super+alt+j=focus_next_agent
gustty-keybind = super+alt+k=focus_previous_agent
gustty-keybind = super+shift+enter=back_to_terminal
```

Adding a shortcut doesn't remove an existing default. See
[keybindings](keybindings.md) for actions, scope, conflicts, `unbind`, and resets.
