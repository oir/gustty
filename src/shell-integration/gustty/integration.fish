# App-owned wrappers and diagnostics; sourced only by a Gustty terminal's integration.
function __gustty_install_agent_commands
    if not test -n "$GUSTTY_TERMINAL_ID"; or not test -x "$GUSTTY_CLI"; or test "$GUSTTY_DISABLE_CUSTOM_AGENT_INTEGRATION" = 1
        return
    end
    if test -n "$GUSTTY_AGENT_ID$CODEX_THREAD_ID$CLAUDECODE"; or test (string length -- "$GUSTTY_AGENT_COMMANDS") -gt 4160
        return
    end
    for gustty_command in (string split : -- "$GUSTTY_AGENT_COMMANDS")
        string match --quiet --regex '^[a-z][a-z0-9._-]{0,63}$' -- "$gustty_command"; or continue
        # Fish keywords are not all reported by `type`, and cannot be functions.
        contains -- "$gustty_command" codex claude gustty ghostty and argparse begin break builtin case command continue else end eval exec for function if not or read return set status string switch test time while; and continue
        set -l gustty_kind (type --type -- "$gustty_command" 2>/dev/null)
        if test (count $gustty_kind) -gt 0; and test "$gustty_kind" != file
            continue
        end
        function $gustty_command --inherit-variable gustty_command
            if test -x "$GUSTTY_CLI"
                "$GUSTTY_CLI" +gustty agents auto-custom -- $gustty_command $argv
            else
                command $gustty_command $argv
            end
        end
    end
end
__gustty_install_agent_commands
functions --erase __gustty_install_agent_commands

function __gustty_report_integrations --on-event fish_prompt
    set -l gustty_previous_status $status
    if not test -n "$GUSTTY_TERMINAL_ID"; or not test -x "$GUSTTY_CLI"
        return $gustty_previous_status
    end
    if test -n "$GUSTTY_AGENT_ID$CODEX_THREAD_ID$CLAUDECODE"
        return $gustty_previous_status
    end
    for gustty_provider in codex claude
        set -l gustty_expected
        if test "$gustty_provider" = codex
            set gustty_expected "$__gustty_codex_wrapper"
        else
            set gustty_expected "$__gustty_claude_wrapper"
        end
        set -l gustty_wrapper_state custom_function
        if not functions -q $gustty_provider
            set gustty_wrapper_state missing
        else if test -n "$gustty_expected"; and test (functions $gustty_provider | string collect) = "$gustty_expected"
            set gustty_wrapper_state active
        end
        if test "$gustty_provider" = codex
            set -gx GUSTTY_CODEX_WRAPPER $gustty_wrapper_state
        else
            set -gx GUSTTY_CLAUDE_WRAPPER $gustty_wrapper_state
        end
    end
    set -gx GUSTTY_INTEGRATION_SHELL fish
    set -l gustty_health_key "fish|"(string join : -- $PATH)"|$GUSTTY_CODEX_WRAPPER|$GUSTTY_CLAUDE_WRAPPER|$GUSTTY_DISABLE_CODEX_INTEGRATION|$GUSTTY_DISABLE_CLAUDE_INTEGRATION"
    if test "$gustty_health_key" = "$__gustty_health_queued_key"
        return $gustty_previous_status
    end
    set -g __gustty_health_queued_key "$gustty_health_key"
    if test -n "$GUSTTY_RESUME_TOKEN"
        # Restoration needs the parent context before launching the agent.
        "$GUSTTY_CLI" +gustty integrations report-shell </dev/null >/dev/null 2>&1
    else
        # The worker owns bounded retries; unchanged prompts queue nothing.
        begin
            "$GUSTTY_CLI" +gustty integrations report-shell --retry </dev/null >/dev/null 2>&1 &
            disown $last_pid
        end >/dev/null 2>&1
    end
    return $gustty_previous_status
end
