# Utilities

## Open over a terminal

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

## Standalone utility panes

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

## Agenda

Agenda shows fictional, read-only **Sample data**. Use Previous/next day or Today
to navigate, and click an event to see its notes. Panes share events, but each
keeps its own date and selection. Agenda doesn't access calendar accounts or
support editing or sync.

## Tasks

Tasks shares its list and completion states across panes and windows. The list
survives closing every task pane, but quitting Gustty clears it. Each pane keeps
its own unsubmitted draft until you close it. Tasks doesn't yet support saving
the list between sessions, due dates, deletion, title editing or assignments.

## Restoration and layout undo

Tabs created through the direct sidebar/CLI utility commands aren't restored.
Creating or removing these utilities can't be undone. You can undo resizing,
moving and swapping panes while the tab contains the same panes. Adding or
removing a pane clears that mixed tab's layout-edit history.

## Native extensions

You can also install [native extensions](extensions.md) to add
custom UI to terminal panes. The guide includes a sample SwiftUI Tasks extension.
Use **Gustty > Install Extension…** to approve and copy a bundle, then open it
with `utility NAME` using its filename without `.gustty`. Run `utility list` to
see built-ins and installed extensions. If you've already loaded an extension,
restart Gustty to use an updated version of its native code.
