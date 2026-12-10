# Custom agent harnesses

Gustty can track a foreground executable that reports its own activity. A custom
harness gets the same sidebar row, focus actions, completion tracking and
notification preferences as the built-in agents. It can also provide a command
for reopening its conversation after Gustty quits.

This is an **experimental, versioned Gustty protocol**. Its status vocabulary
follows [OSC 7501](https://www.superlogical.com/rex/docs/build/program-status),
and its explicit resume command follows the approach of
[OSC 7577](https://www.superlogical.com/rex/docs/build/program-resume). It is not
an implementation of either escape sequence. We intend to retire this transport
in favor of those protocols once upstream Ghostty exposes the required macOS
integration and it covers these workflows. We will document the replacement and
migration before removing this interface; there is no scheduled removal date.
Keeping the reporter separate from the harness's activity logic will make that
change easier. Codex and Claude Code continue to use their existing adapters.

## Launch a harness

Register the executable name in your [Gustty configuration](configuration.md):

```ini
gustty-agent-command = my-harness
```

Reload Configuration, then open a new terminal. With zsh, bash or fish shell
integration enabled, you can launch the harness normally:

```sh
my-harness --model YOUR_MODEL
```

The name must resolve to an executable on PATH. Gustty uses it as the app
identifier and display name, and forwards all arguments unchanged. Registration
sets up launching; the harness still needs to [report its activity](#report-activity).
Repeat the setting to register more programs. See
[`gustty-agent-command`](configuration-reference.md#gustty-agent-command) for
name rules and resetting the list.

Existing shell functions and built-in commands take precedence. In zsh and bash,
an alias such as `alias my-harness='my-harness --model x'` keeps its added options
and still uses the tracked wrapper. Fish aliases are functions, so they are left
unchanged and are not wrapped.

Gustty does not classify a custom command's arguments: foreground `--help` and
`--version` invocations are tracked too, until the process exits.
Use `command my-harness`, an explicit executable path, or `env my-harness` to
bypass automatic tracking. `GUSTTY_DISABLE_CUSTOM_AGENT_INTEGRATION=1` disables
automatic tracking for all registered commands. Noninteractive launches without
a foreground terminal and launches inside an existing agent session also pass
through. If Gustty cannot register the agent, it prints a diagnostic and starts
the program normally.

### Explicit launches

To choose a different identifier or display name, use the launcher directly in
an otherwise idle Gustty terminal. This also works without shell integration:

```sh
"$GUSTTY_CLI" +gustty agents run --app my-harness --name "My Harness" -- my-harness
```

`--app` is a stable identifier of 1–64 lowercase ASCII letters, digits, dots,
underscores or hyphens. `--name` is an optional display name of 1–80 characters;
it defaults to the identifier. Put the executable and all its arguments after
`--`. The executable can be on PATH or given as a path. Gustty preserves the
arguments, foreground terminal, process ID and exit status. It does not install
hooks or inspect the program's output.

Each pane supports one tracked agent. Launch the long-running harness itself, or
a wrapper that uses `exec` to start it. A wrapper that starts a detached child
and exits ends tracking. When the tracked process exits, Gustty removes its row
and saved resume command. Custom agents use a generic terminal icon.

## Report activity

The launcher supplies these environment variables to the harness:

| Variable                  | Meaning                                                        |
| ------------------------- | -------------------------------------------------------------- |
| `GUSTTY_AGENT_PROTOCOL`   | Supported custom protocol version, currently `1`.              |
| `GUSTTY_AGENT_ID`         | Identity of this tracked launch.                               |
| `GUSTTY_AGENT_TOKEN`      | Reporting token for this launch.                               |
| `GUSTTY_AGENT_EXECUTABLE` | Absolute executable path; use it as the first resume argument. |
| `GUSTTY_CLI`              | Bundled CLI executable.                                        |
| `GUSTTY_SOCKET`           | Socket for the app that owns this terminal.                    |

Check for `GUSTTY_AGENT_PROTOCOL=1` before enabling the integration. Send one
UTF-8 JSON object on stdin, then close stdin:

```sh
printf '%s\n' '{"version":1,"sequence":1,"state":"working","msg":"Reading project"}' |
  "$GUSTTY_CLI" +gustty agents report-custom
```

The helper takes the identity and token from its environment. It returns JSON on
stdout and exits zero if accepted, nonzero if rejected or unavailable. Without
`GUSTTY_AGENT_PROTOCOL`, it is a silent no-op. Reports have a 64 KiB input limit
and a half-second socket deadline. Treat reporting failures as advisory: they
must not prevent the harness from running or affect a permission decision.

Use one increasing positive integer `sequence` per launch, shared by status and
resume reports (maximum 9,007,199,254,740,991). Assign it when an event occurs,
before sending it. A late or repeated sequence is rejected. Serialize updates
through the harness's reporter so worker completion order cannot overwrite newer
activity. A restored launch gets a fresh identity and token and starts its
sequence again at 1.

| Field      | Meaning                                                                              |
| ---------- | ------------------------------------------------------------------------------------ |
| `version`  | Required; `1`.                                                                       |
| `sequence` | Required; increasing integer for this launch.                                        |
| `state`    | `idle`, `working`, `blocked`, `done`, `error`, or `clear`.                           |
| `msg`      | Optional activity text, 1–512 characters, with no control characters or line breaks. |
| `kind`     | Optional reason for `blocked`: `permission`, `question`, or `auth`.                  |
| `progress` | Optional integer from 0 to 100, for `working` or `blocked`.                          |
| `resume`   | Optional resume-command update, described below.                                     |

A report must contain `state`, `resume`, or both. Each status report replaces the
previous message, kind and progress; omitted fields are cleared. A resume-only
report leaves status unchanged. Unknown fields are ignored; invalid versions,
field values and resume commands reject the entire report.

Use `idle` when ready for a new request, `working` during activity, and `done`
when a turn finishes. Visiting a Done row moves it into Idle as with the built-in
agents. `error` creates an Error row that participates in attention navigation
and uses the Needs input notification and sound preferences.

Use `blocked` for both synchronous permission prompts and asynchronous questions:

```json
{
  "version": 1,
  "sequence": 2,
  "state": "blocked",
  "kind": "question",
  "msg": "Which branch should I use?"
}
```

Leave it blocked until the question is answered or cancelled, then report the
new state. Returning from an asynchronous question tool does not by itself mean
the question has been answered. These reports describe activity only: Gustty
does not approve tools or carry answers. Keep that interaction in the terminal.

Reports remain current while the process lives; there is no heartbeat or idle
timeout. `state: "clear"` resets status to Unknown and removes its activity text.
It keeps the agent registration and any saved resume command. A clear status
cannot include `msg`, `kind`, or `progress`.

## Report a resume command

After creating or selecting a conversation, send its exact reopening command:

```json
{
  "version": 1,
  "sequence": 3,
  "resume": {
    "argv": ["/absolute/path/to/my-harness", "resume", "exact-conversation-id"],
    "cwd": "/absolute/path/to/project"
  }
}
```

Set `argv[0]` to `GUSTTY_AGENT_EXECUTABLE`. The command must use that same
executable. Include any arguments needed to reopen this particular conversation;
avoid a moving target such as `resume --last`. Gustty stores the array and
working directory literally and never evaluates them as shell code. Spaces,
quotes and empty arguments retain their meaning.

There may be at most 256 arguments, at most 8 KiB per argument and at most
32 KiB total including argument terminators. NUL is forbidden. The working
directory must be an absolute path of at most 4096 UTF-8 bytes without control
characters. Gustty does not save environment variables, authentication tokens,
prompts, scrollback or reporting credentials. Do not put secrets in saved
arguments.

When the app restores windows, the pane starts its usual shell and loads its
startup configuration. Gustty then changes to the saved directory and launches
the saved command with fresh reporting credentials. The harness must reopen its
conversation ready for input, without automatically resending a prompt or
continuing interrupted work. Until its first status report, the row says
Restored. If the executable or directory is unavailable, the pane remains a
shell with an error message. Existing [window restoration settings](restoration.md)
still control whether windows reopen.

Omitting `resume` retains the saved command. Clear it explicitly when a
conversation ends or when switching to a session that cannot be resumed:

```json
{ "version": 1, "sequence": 4, "resume": { "clear": true } }
```

Changing status does not clear restoration. Send a new resume command when the
selected conversation changes. Gustty avoids restoring duplicate commands with
the same app ID, argument array and working directory in multiple panes.

## A reporter inside a harness

This Python example is for a harness author; Gustty itself does not require
Python for this integration. Call `report` from the harness's event loop:

```python
import json
import os
import subprocess

sequence = 0

def report(**fields):
    global sequence
    if os.environ.get("GUSTTY_AGENT_PROTOCOL") != "1":
        return
    sequence += 1
    try:
        subprocess.run(
            [os.environ["GUSTTY_CLI"], "+gustty", "agents", "report-custom"],
            input=json.dumps({"version": 1, "sequence": sequence, **fields}),
            text=True, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
            timeout=1, check=False,
        )
    except (OSError, subprocess.TimeoutExpired):
        pass

report(state="working", msg="Running tests")
report(resume={
    "argv": [os.environ["GUSTTY_AGENT_EXECUTABLE"], "resume", conversation_id],
    "cwd": os.getcwd(),
})
```

The token separates launches; it is not a security boundary against another
program running as the same user. Only run harnesses you trust with your terminal.
Remove the reporting variables from restricted child/tool environments so those
children cannot impersonate the parent reporter. Keep credentials with the
trusted reporter when forwarding activity from workers.
