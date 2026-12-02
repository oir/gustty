# Check agent integrations

Choose **Help → Check Focused Pane Integrations…** to open **Pane Integration
Health** for the focused pane. Use the **Pane** selector to check another pane
in the same window. From a terminal, run:

```sh
"$GUSTTY_CLI" +gustty integrations check
```

The report checks provider executables and versions, automatic shell wrappers,
the connection to Gustty, and accepted hooks from tracked sessions. Refresh
after changing your setup. A quiet session or a registered launch still waiting
for activity may show as unconfirmed; that alone doesn't mean it's broken.
Existing aliases, functions and provider opt-outs have separate entries.

Checks do not start agents, send prompts, install hooks globally or change
settings. Version checks run only when requested. See the
[CLI reference](cli.md#integration-health) for report fields and exit status.
