# Agent sidebar

Each row shows the agent's pane or session title, provider icon, current folder
and status. Clicking a row takes you to that agent's terminal pane.

Hover over a row to see the full title, provider, directory, tab title and status.
These details stay in the tooltip even if you hide icons or folders, or choose
provider labels.

## Windows, tabs and panes

The sidebar shows agents from every tab in its window. Tabs keep their native
dragging, detaching, merging and fullscreen behavior, including the tab bar at
the top of the screen. When you move a tab, its agents move with it and keep
running and reporting activity. Quick Terminal doesn't appear in the agent
overview.

The [CLI reference](cli.md#windows-and-tabs) covers querying and creating windows
and tabs. Its [layout commands](cli.md#layout-inspection-and-editing) can resize,
move and swap panes without sending input to their terminals.

## Status and ordering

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

## Row appearance

If the title is just a generic provider or shell name, Gustty uses the registered
name. It also removes repeated folder suffixes. Titles update when you rename a
session, including in background panes. When a temporary permission title such as
`[ ! ] Action Required` appears, Gustty shows the last useful session name, which
it remembers for the current app session. Labels come from terminal metadata;
Gustty doesn't generate summaries or scan repositories for them.

The sidebar uses the terminal theme's background and foreground colors, with
muted text for secondary labels. Status indicators and labels use the theme's
ANSI palette: blue (`palette 4`) for Working and its spinner, yellow/amber
(`palette 3`) for Needs input, and green (`palette 2`) for Done indicators.
All of these colors update when you switch themes or reload the configuration.

A thin bar on the left marks the pane with keyboard focus, using the theme's
foreground color. It follows both mouse and keyboard navigation, regardless of
agent status. The bar disappears when focus leaves agent terminals and dims when
the window is inactive. Row backgrounds are shaded only while you hover or press.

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

## Status indicators

`gustty-agent-status-display` chooses a right-side icon, text label or both:

| State                       | Icon                                                                            |
| --------------------------- | ------------------------------------------------------------------------------- |
| Working                     | Synchronized blue spinners; static circular arrows with macOS **Reduce Motion** |
| Needs input / Blocked       | Amber exclamation mark                                                          |
| Done / Idle                 | Checkmark, muted for Idle in priority mode                                      |
| Explicit Idle (custom)      | Neutral circle                                                                  |
| Error (custom)              | Amber cross in a circle                                                         |
| Interrupted                 | Neutral pause symbol                                                            |
| Restored                    | Neutral bookmark in a circle                                                    |
| Unknown / waiting for hooks | Question mark                                                                   |

Icons mode hides status text, but keeps it available in tooltips and VoiceOver.
Text modes use specific labels such as **Needs input** instead of the generic
**Blocked**. A green dot beside the name marks a completion you haven't visited
in `text` mode or with `fixed` sorting. Fixed sorting keeps the green checkmark
and Done label after a visit, so the dot distinguishes unvisited completions.
With `priority` sorting, `icons` and `both` show the checkmark without a separate
dot; visiting the agent moves it to Idle and mutes the checkmark.
Rows keep their height when the folder is hidden or unknown.
**Simulated** identifies agents created by test fixtures.

## Navigation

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

See [Gustty keybindings](keybindings.md#focus-the-next-or-previous-agent) for details.

Use **Window → Focus Next Agent Needing Attention** (**Command-Option-A**) to
visit a Needs input agent or an unseen Done result in the current window. This
action follows the sidebar's configured order, includes collapsed groups, skips
the focused pane and wraps around. Visiting Done marks the completion as seen.
A Needs input agent stays in the cycle until it resumes. If no other agent needs
attention, focus and terminal input stay unchanged. Customize the
shortcut with [`gustty-keybind`](keybindings.md#focus-the-next-agent-needing-attention).

## Notifications

When an agent finishes outside the focused terminal, Gustty shows an alert,
plays Tink by default, and marks the completion as unseen in the sidebar.
Visiting that terminal marks it as seen; hovering or looking at an adjacent split
doesn't. Starting new work also clears an older unseen completion.
Set `gustty-agent-notify-done = off` to keep only the sidebar indicator.

Where an enabled alert appears depends on where the agent is:

| Agent location                                                       | Alert                     |
| -------------------------------------------------------------------- | ------------------------- |
| Focused terminal in the active Gustty window                         | No popup                  |
| Another terminal in the active Gustty window                         | In-app toast              |
| Another window or desktop, a minimized window, or Gustty is inactive | Native macOS notification |

Native alerts show the session name and folder.

In-app toasts appear at the top right by default. Set
[`gustty-notification-position = bottom-right`](configuration-reference.md#gustty-notification-position)
to move them to the bottom right. The setting also applies to extension toasts.

`gustty-agent-notify-needs-input` defaults to `persistent`, and
`gustty-agent-notify-done` defaults to `temporary`. Both accept these values:

| Value        | Behavior                                                                                       |
| ------------ | ---------------------------------------------------------------------------------------------- |
| `temporary`  | Shows an in-app toast for eight seconds.                                                       |
| `persistent` | Keeps the toast until you visit the agent, dismiss it, its status changes, or it exits.        |
| `off`        | Suppresses the event's in-app and native notifications and sounds, keeping sidebar indicators. |

Native notification timing follows macOS settings; `temporary` and `persistent`
don't override the system notification style.

While hooks report a known agent state, Gustty suppresses duplicate terminal
notifications. If hooks are missing or their state becomes unknown or stale,
the provider's terminal notifications can pass through. This fallback
requires both agent notification policies to be enabled: terminal alerts don't
identify which event they describe, so they cannot honor separate opt-outs.
Untracked terminals and simulated agent rows keep Ghostty's terminal notification behavior.

Repeated status reports and returning to a window won't replay an alert. An
agent can notify again when it next enters Blocked or Done. With concurrent Codex
conversations, a newly blocked conversation can also notify while the row is
already showing Needs input. Focusing the agent,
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

## Sounds

`gustty-agent-sound-needs-input` defaults to `default`, and
`gustty-agent-sound-done` defaults to `tink`. Both accept these values:

| Value     | Sound                        |
| --------- | ---------------------------- |
| `default` | The macOS notification sound |
| `tink`    | The system's Tink sound      |
| `off`     | Silent                       |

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
