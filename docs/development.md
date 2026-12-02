# Development

Gustty's application code lives in the macOS app. Terminal emulation, rendering,
fonts and PTY handling remain in upstream libghostty.

## Build and test the app

Start with the [user setup guide](getting-started.md) for a daily-use build.
The repository's [development guide](https://github.com/oir/gustty/blob/main/macos/gustty/HACKING.md)
covers Debug builds, source layout and implementation boundaries.

The [test guide](https://github.com/oir/gustty/blob/main/test/gustty/README.md)
documents unit tests, native extension checks and desktop automation. Desktop
tests interact with the Mac's UI; follow the test guide before running them.
Native builds and desktop tests run manually. The
[automation guide](https://github.com/oir/gustty/blob/main/.github/AUTOMATION.md)
describes the lightweight checks that run on GitHub.
