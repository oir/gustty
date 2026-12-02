# Configuration

Gustty loads your Ghostty configuration and its included files first, then reads
`$XDG_CONFIG_HOME/gustty/config` (normally `~/.config/gustty/config`) if it exists.
You can keep your terminal theme, fonts and usual shortcuts in your Ghostty config
and put Gustty's overrides in this file.

## Open and reload the config

**Preferences…** (**Command-comma**) opens the Gustty override file, creating it
with only comments if needed. Launching the app alone does not create it.

For example:

```ini
# Reopen windows and supported conversations after quitting.
window-save-state = always

# Gustty's agent sidebar.
gustty-agent-icon = mono
gustty-agent-label = provider
gustty-sidebar-width = 240
```

Use **Reload Configuration** (**Command-Shift-comma**) to reload both layers.
Gustty's appearance and notification settings apply without restarting terminals
or agents. Some inherited Ghostty settings still require a restart.

See the [option reference](configuration-reference.md) for Gustty's settings,
[keybindings](keybindings.md) for shortcuts, and
[restoration](restoration.md) for what `window-save-state` restores.

## Precedence and included files

Single-value settings override the values inherited from Ghostty. Repeated
settings work as they do in Ghostty: different keybindings coexist, a later
binding for the same shortcut replaces the earlier one, and lists follow their
usual append/reset rules.

Included files keep their order, relative paths and diagnostics. Gustty finishes
loading all Ghostty includes before reading its own config. Explicit launch
arguments apply next, followed by any files those arguments name.
`--config-default-files=false` skips both personal config layers.

Deleting a Gustty override restores its inherited value on reload. For Gustty's
single-value settings, an empty value resets the setting to its default:

```ini
gustty-sidebar-width =
```

Invalid values appear in the configuration error window, and Gustty keeps the
last valid value. Unknown keys also produce errors. Keybindings have their own
[clear and reset rules](keybindings.md#repeated-entries-and-resets).

## Inherited terminal options

Ghostty documents terminal settings such as `font-family`, `theme`, `palette`
and `keybind` in its [configuration reference](https://ghostty.org/docs/config/reference).
Gustty's option reference covers its additions and differences, including
[app icon behavior](configuration-reference.md#gustty-app-icon).

> [!NOTE]
> Gustty's added options belong in the config file; they aren't command-line
> flags. Library CLI actions such as `+show-config` use Ghostty's config loading,
> so they omit Gustty's overrides and added settings.
