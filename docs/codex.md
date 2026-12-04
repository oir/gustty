# Codex

## Launch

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

## Hooks

Gustty supplies status hooks for each tracked launch. When asked, review new or
changed hooks with Codex's `/hooks`, then send a fresh prompt. Until a hook runs,
the row shows Unknown / Waiting for hooks. Startup trust and login flows without
hooks aren't tracked. Running a development build from a different path may
require another review. Gustty doesn't enable disabled hooks or approve tools.

## Untracked commands and opt-outs

Help and version requests, administrative commands, `exec`/`review`, remote
sessions, unknown options, redirected or background invocations, and calls from
nested agents pass through without registering an agent. If the provider version
or listener prevents automatic tracking, Codex runs normally with a short
notice. Arguments and exit status stay unchanged. Use `command codex ...`, an
absolute executable path or `env codex ...` to bypass the shell function. Set
`GUSTTY_DISABLE_CODEX_INTEGRATION=1` to disable automatic tracking.

## Custom builds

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

## Status and limitations

Each Codex launch has one sidebar row, including conversations opened with
`/btw`. Each conversation keeps its own status: recent Needs input reports take
priority over Working, and a completed side turn doesn't mark the row Done while
another conversation has recent work or a pending question. A new request for
input from another conversation can raise an alert even if the row already says
Needs input. Closing the side chat leaves
the main conversation's tracking intact. Codex's hooks don't report which chat
pane you're viewing or reliably report when a side pane closes.

A side turn can show Done after an earlier interruption in the main conversation.
If the main request failed, its failure remains visible once other work settles,
until the main retries, receives a new prompt, ends its turn, or is replaced.
Later main activity takes precedence over older side completions, so opening or
resuming a main conversation doesn't replay a side chat's old completion alert.

Questions and tool approval requests show Needs input. Async questions stay
blocked until you reply, send a superseding prompt, or their reports expire.
Switching the main conversation with `/new`, `/clear` or `/resume` supersedes
unanswered questions from its previous, already-ended turn. Recent background
work still contributes to the row. A failed model request stops counting as
running work; a retry can start it again.

After five minutes without a supported report, Working/Blocked becomes Unknown
/ No recent report. An expired main conversation still shows Unknown. Expired
side or previous-main conversations stop overriding the main's status, so a
closed side chat cannot mask future completions indefinitely. This timeout can
also affect a side chat that's still open or working quietly; a fresh accepted
report can reactivate its tracking. Timeout cleanup creates no completion alert
or unseen-completion badge. Exiting Codex removes its row while the shell can
stay open; `agents remove` only detaches tracking.
