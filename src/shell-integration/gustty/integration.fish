# App-owned diagnostics; sourced only by a Gustty terminal's integration.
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
