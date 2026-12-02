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

## Build and install

Install **Zig 0.17.1**, **Xcode 26 or later** with the Metal Toolchain, and
[Nushell](https://www.nushell.sh/book/installation.html). Quit Gustty before
installing an update, then run:

```sh
git clone https://github.com/oir/gustty.git
cd gustty
./macos/gustty/build.sh --release --install
```

The app installs to `~/Applications/Gustty.app`. See the
[setup guide](docs/getting-started.md) for toolchain setup, updates and troubleshooting.

## Documentation

Start with the [documentation home](docs/README.md).

- [Configuration](docs/configuration.md), [option reference](docs/configuration-reference.md) and [keybindings](docs/keybindings.md)
- [Agent sidebar](docs/agents.md), [Codex](docs/codex.md), [Claude Code](docs/claude.md) and [custom harnesses](docs/custom-agents.md)
- [Windows and panes](docs/agents.md#windows-tabs-and-panes), [restoration](docs/restoration.md), [utilities](docs/utilities.md) and [extensions](docs/extensions.md)
- [CLI reference](docs/cli.md) and [integration checks](docs/integration-health.md)
- [Development](macos/gustty/HACKING.md) and [tests](test/gustty/README.md)
- [Report a security vulnerability privately](SECURITY.md)

You can still read the original overview in [Ghostty's README](README.ghostty.md).
