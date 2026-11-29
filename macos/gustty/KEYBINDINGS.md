# Gustty keybindings

Use `keybind` for Ghostty actions and `gustty-keybind` for actions added by
Gustty. Both go in `~/.config/gustty/config` and use `SHORTCUT=ACTION` syntax.
Gustty uses Ghostty's key and modifier parser, including `ctrl`, `shift`, `alt`
(`opt`), `super` (`cmd`), named physical keys and function keys.

## Focus the next or previous agent

Use **Window → Focus Next Agent** or **Focus Previous Agent** to cycle through
agent panes regardless of status. The actions are `focus_next_agent` and
`focus_previous_agent`; neither has a default shortcut. For example, bind
Command-Option-J and Command-Option-K:

```ini
gustty-keybind = super+alt+j=focus_next_agent
gustty-keybind = super+alt+k=focus_previous_agent
```

Both use **fixed registration order** across tabs in the current native window,
regardless of `gustty-agent-sort`. Activity and completion acknowledgments may
rearrange the sidebar, but do not change the traversal order. Collapsed sections
are included, the focused pane is skipped, and both directions wrap around.
From a shell or utility pane without an agent, next visits the first agent and
previous visits the last. With no other agent to visit, the shortcut is consumed
without moving focus or sending terminal input. Visiting an unseen Done result
acknowledges it as usual.

Use **Reload Configuration** (Command-Shift-comma) to apply changes. The Window
menu shows the configured shortcut.

## Focus the next agent needing attention

The action is `focus_next_attention`, bound to `super+alt+a` by default. To
replace that shortcut with Control-J:

```ini
gustty-keybind = super+alt+a=unbind
gustty-keybind = ctrl+j=focus_next_attention
```

Use **Reload Configuration** (Command-Shift-comma) to apply changes. The Window
menu's shortcut hint updates too. Agents and terminals keep running.

This action visits the next Needs input agent or unseen Done result in the
current native window, using the sidebar's configured order. It includes
collapsed sections, skips the current pane and wraps around. A visit acknowledges
Done; Needs input remains eligible until the agent resumes. With no eligible
agent, the shortcut is consumed without moving focus or sending terminal input.

## Back to Terminal

Use **Window → Back to Terminal** to dismiss the focused foreground utility and
reveal its shell. This works for built-in utilities and native extensions,
including restored extensions. It preserves the terminal pane and its shell;
any waiting utility command finishes with status `0`, as with the toolbar button.

The action is `back_to_terminal`, with no default shortcut. For example:

```ini
gustty-keybind = super+shift+enter=back_to_terminal
```

Reload configuration to apply it; the Window menu shows the configured shortcut.
It applies only while a foreground utility has focus, including its text editor
or toolbar. In a normal terminal or a standalone utility pane with no underlying
terminal, the shortcut falls through normally. The handled press, repeats and
release cannot leak into the revealed shell. Like the toolbar button, this asks
before discarding changes reported by an extension. Cancel keeps it open. The
host does not save drafts; an extension can provide its own save-and-return
action using the [context callback](extensions/README.md#returning-to-the-terminal).

## Extension actions

An extension can declare actions with stable IDs and readable titles. Its
user documentation lists those IDs; the sample declares `add_task` (Add Task).
Assign shortcuts with the installed launch name and action ID:

```ini
gustty-keybind = super+shift+n=extension:session-tasks:add_task
```

Reload configuration to apply the binding. It submits the draft in the **focused
session-tasks pane**. Another copy's draft stays untouched. No extension shortcuts
are assigned by default. Renaming the installed bundle requires updating the name
in the binding.

The binding only runs when the matching extension's view has keyboard focus and
it declares that action. In a shell, a different extension, or an older version
without that action, the shortcut falls through normally. Bindings never install,
load or open extensions. Once a declared action is selected, its key press and
release are consumed even if it has nothing to do or its input fails validation;
the extension handles feedback in its UI.

## Repeated entries and resets

Different shortcuts for the same action coexist. The last assignment to the same
shortcut wins, including assignments to different actions and modifier aliases. Adding a shortcut does not
remove its default; use `unbind` to remove a particular shortcut. For example:

```ini
gustty-keybind = ctrl+j=focus_next_attention
gustty-keybind = ctrl+f1=focus_next_attention
```

Clear all Gustty shortcuts, then define your own:

```ini
gustty-keybind = clear
gustty-keybind = ctrl+j=focus_next_attention
```

An empty `gustty-keybind =` resets Gustty shortcuts to defaults. Neither reset
changes ordinary Ghostty bindings. Included files and config layers apply in
their normal order; invalid entries report their source location and preserve
previous valid bindings. Removing an override reveals the inherited/default
bindings on reload.

## Scope and conflicts

Gustty bindings work in ordinary Gustty windows, including utility panes.
They yield to an active Ghostty key sequence or key table and do not operate
while a modal dialog, attached sheet or tab overview is open.

An applicable Gustty binding takes precedence if the same shortcut also has an
ordinary Ghostty binding. Extension bindings only apply in the focused matching
extension view. Unbind it from `gustty-keybind` to let the ordinary binding
handle that shortcut again.

This first version supports single-key shortcuts with optional modifiers.
Sequence/table declarations, catch-all bindings and the `all:`, `global:`,
`unconsumed:` and `performable:` flags are not supported for Gustty actions;
unsupported entries produce configuration errors. Ordinary Ghostty `keybind`
entries retain their existing capabilities.
