<div class="home-icon">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="assets/gustty.svg">
    <img src="assets/gustty-light.svg" alt="Gustty: three curling gusts inside a terminal screen" width="144" height="144">
  </picture>
</div>

# Gustty for macOS

Gustty is a macOS fork of [Ghostty](https://ghostty.org) with an agent activity sidebar, a local CLI for agents and utility extensions.

> What if [herdr](https://herdr.dev) (or rather, a subset of its features) was directly built on top of Ghostty,
> to provide a much more familiar and native experience to Ghostty users?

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

## Start here

[Build and install](getting-started.md) Gustty, then run `codex` or `claude` in a
terminal. Their activity appears in the sidebar. Click an agent to return to its
pane, or use **Command-Option-A** to visit the next agent needing attention.

Gustty reads your Ghostty configuration first. Put any Gustty-specific changes in
`~/.config/gustty/config`; see [Configuration](configuration.md).

## Guides

| Guide                                                 | What you'll find                                           |
| ----------------------------------------------------- | ---------------------------------------------------------- |
| [Agent sidebar](agents.md)                            | Status, navigation, notifications and appearance.          |
| [Restoration](restoration.md)                         | Reopen windows and supported conversations after quitting. |
| [Configuration reference](configuration-reference.md) | Every Gustty setting, its default and an example.          |
| [Keybindings](keybindings.md)                         | Agent navigation, Back to Terminal and extension actions.  |
| [CLI reference](cli.md)                               | Query and arrange windows, tabs and panes from a terminal. |
| [Custom harnesses](custom-agents.md)                  | Connect your own agent's activity and resume command.      |
| [Native extensions](extensions.md)                    | Build and install custom UI for terminal panes.            |

For the upstream terminal, see [Ghostty's documentation](https://ghostty.org/docs).
Gustty's [development guide](development.md) covers where to find build and test
instructions. Report vulnerabilities through [private reporting](security.md).
