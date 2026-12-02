# Claude Code

> [!IMPORTANT]
> Claude Code support is experimental. See the validation limits below.

## Launch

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
same shell requirements as [Codex](codex.md) apply. For other shells, or
with `shell-integration = none`, use the explicit launcher:

```sh
"$GUSTTY_CLI" +gustty agents run-claude
"$GUSTTY_CLI" +gustty agents run-claude -- --model sonnet
```

## Hooks and validation

The adapter supplies hooks through `--settings` for each launch. Settings files,
authentication and permission review stay unchanged. Inspect the hooks with
`/hooks`; if they're disabled or unavailable, the row stays Unknown. A real model
session needs a subscription or API access. Headless tests with Claude Code
2.1.329 have validated real hook payloads and state transitions. Live sidebar and
notification checks are still pending.

## Untracked commands and opt-outs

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

## Custom builds

For compatible custom builds, `gustty-claude-version-check = false` provides the
same [version-check override](codex.md#custom-builds) independently of Codex. The default
is `true`. After **Reload Configuration**, the override applies to future launches
and restored sessions, and integration health shows compatibility as assumed.

## Status and limitations

Questions, plan approvals and tool permission requests show Needs input.
Working/Blocked becomes Unknown after five minutes without a supported report.
The adapter doesn't track startup, login or trust dialogs, MCP elicitation,
brief-mode questions, background agents or remote sessions.

Claude's own settings control its notifications. Gustty's quiet policy only
affects notifications it creates. For account-based checks, see the
[live-provider test instructions](https://github.com/oir/gustty/blob/main/test/gustty/README.md#live-provider-checks).
