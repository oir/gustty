# Restoration

## Enable restoration

`window-save-state` is an inherited Ghostty option:

| Value     | Behavior                                                                                                              |
| --------- | --------------------------------------------------------------------------------------------------------------------- |
| `always`  | Restore native windows, tab membership/order and selection, terminal splits, directories and focus after normal quit. |
| `default` | Follow macOS policy; an ordinary quit need not restore windows.                                                       |
| `never`   | Start fresh even when saved state exists.                                                                             |

To restore windows when launching from Spotlight, put `window-save-state = always`
in your Ghostty config or Gustty's override file. Spotlight doesn't reuse
command-line settings from an earlier launch. Debug and ReleaseLocal keep
separate saved state.

## Conversations and extensions

Restored terminals start fresh shells, then reopen supported tracked Codex and
Claude conversations in their original panes. A Codex session can reopen even if
you never sent its first prompt. An untouched `codex resume --last` restores the
conversation it selected, even if a newer conversation now exists.
Exited agents stay closed. Quitting interrupts running work. Gustty doesn't
resend prompts, resume ordinary programs or restore scrollback.

Codex side chats opened with `/btw` keep the main conversation as Gustty's resume
target. Choosing a different main conversation with `/new`, `/resume` or an
ordinary `/fork` updates that target when its hooks report the selection. Gustty
doesn't reopen side chats separately; Codex manages any saved side-chat history.
If a fork's metadata is unavailable, Gustty keeps the current main as the resume
target until it can distinguish an ordinary fork from a side chat.

[Custom harnesses](custom-agents.md#report-a-resume-command) can opt in
by reporting an exact resume command and working directory.

Native extensions can opt into [per-pane UI restoration](extensions.md#optional-window-restoration).
Gustty reopens approved extensions over the restored shells with their saved
state, such as unfinished drafts. Back to Terminal reveals the new shell. If an
extension is missing or unapproved, you can still use the terminal. The sample
extension restores each pane's draft, but its task list lasts only for the session.

## Restored status

| Saved activity         | Initial restored status                     |
| ---------------------- | ------------------------------------------- |
| Done                   | Done, without a new unseen-completion badge |
| Working or Needs input | Interrupted, in neutral gray                |
| Unknown or unavailable | Restored, with a neutral gray bookmark icon |

New activity updates these states as usual. Restoration doesn't trigger an
attention toast. The provider keeps the conversation history. Gustty saves
conversation references and supported launch settings. It doesn't copy provider
transcripts or authentication files. Custom harness resume commands and their
working directories are saved exactly as supplied. Harness authors must keep
secrets out of saved arguments.

## Launch settings

Saved launch options, including explicit approval and sandbox settings, are
printed and reused when an agent reopens. These come from its original launch
command. Gustty doesn't turn approvals made during a session into launch flags;
the provider manages those decisions and any remembered command rules.

## Requirements and failures

Resuming a conversation requires Ghostty's zsh, bash or fish integration and the
provider executable on the restored shell's PATH. New tabs and splits still open
ordinary shells. If a directory, executable or conversation history is missing,
Gustty shows an error in the pane and leaves you with a usable shell. It won't
reopen the same conversation in two panes. A failed session reference may stay
saved until a new tracked agent replaces it.

Unsupported or custom launch options disable automatic resumption and show a
message, though tracking can continue. Gustty doesn't replay prompts, picker,
continue or fork actions, or worktree creation. Claude's compatibility with real
sessions remains experimental.

Terminals covered by foreground utilities can still be restored. Extensions
can also restore their saved UI state as described above.
