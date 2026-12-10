# App-owned wrappers and diagnostics; sourced only by a Gustty terminal's integration.
__gustty_install_agent_commands() {
    builtin emulate -L zsh -o no_aliases
    [[ -n $GUSTTY_TERMINAL_ID && -x $GUSTTY_CLI && $GUSTTY_DISABLE_CUSTOM_AGENT_INTEGRATION != 1 ]] || return 0
    [[ -z $GUSTTY_AGENT_ID$CODEX_THREAD_ID$CLAUDECODE && ${#GUSTTY_AGENT_COMMANDS} -le 4160 ]] || return 0
    builtin local gustty_command gustty_kind
    for gustty_command in ${(s.:.)GUSTTY_AGENT_COMMANDS}; do
        [[ $gustty_command == [a-z]* && $gustty_command != *[^a-z0-9._-]* && ${#gustty_command} -le 64 ]] || continue
        case $gustty_command in codex|claude|gustty|ghostty) continue ;; esac
        # Aliases can add options to the wrapper. Look through them so an
        # underlying user function, builtin or keyword still takes precedence.
        gustty_kind=$(builtin whence -wa -- "$gustty_command") || builtin true
        case $gustty_kind in *': function'*|*': builtin'*|*': reserved'*) continue ;; esac
        # The command name is validated above; the rest of the body is fixed.
        functions[$gustty_command]='
            if [[ -x $GUSTTY_CLI ]]; then
                "$GUSTTY_CLI" +gustty agents auto-custom -- '"$gustty_command"' "$@"
            else
                builtin command '"$gustty_command"' "$@"
            fi
        '
    done
    return 0
}
__gustty_install_agent_commands
builtin unfunction __gustty_install_agent_commands

__gustty_report_integrations() {
    builtin emulate -L zsh -o no_aliases
    [[ -n $GUSTTY_TERMINAL_ID && -x $GUSTTY_CLI ]] || return 0
    [[ -z $GUSTTY_AGENT_ID$CODEX_THREAD_ID$CLAUDECODE ]] || return 0
    builtin local gustty_provider gustty_expected gustty_wrapper_state
    for gustty_provider in codex claude; do
        if [[ $gustty_provider == codex ]]; then
            gustty_expected=$__gustty_codex_wrapper
        else
            gustty_expected=$__gustty_claude_wrapper
        fi
        if (( $+aliases[$gustty_provider] )); then
            gustty_wrapper_state=alias
        elif (( ! $+functions[$gustty_provider] )); then
            gustty_wrapper_state=missing
        elif [[ -n $gustty_expected && ${functions[$gustty_provider]} == "$gustty_expected" ]]; then
            gustty_wrapper_state=active
        else
            gustty_wrapper_state=custom_function
        fi
        if [[ $gustty_provider == codex ]]; then
            builtin export GUSTTY_CODEX_WRAPPER=$gustty_wrapper_state
        else
            builtin export GUSTTY_CLAUDE_WRAPPER=$gustty_wrapper_state
        fi
    done
    builtin export GUSTTY_INTEGRATION_SHELL=zsh
    builtin local gustty_health_key="zsh|$PATH|$GUSTTY_CODEX_WRAPPER|$GUSTTY_CLAUDE_WRAPPER|$GUSTTY_DISABLE_CODEX_INTEGRATION|$GUSTTY_DISABLE_CLAUDE_INTEGRATION"
    [[ $gustty_health_key != $__gustty_health_queued_key ]] || return 0
    builtin typeset -g __gustty_health_queued_key=$gustty_health_key
    if [[ -n $GUSTTY_RESUME_TOKEN ]]; then
        # Restoration needs the parent context before launching the agent.
        "$GUSTTY_CLI" +gustty integrations report-shell </dev/null >/dev/null 2>&1
    else
        # The worker owns bounded retries. A subshell keeps job notices and $!
        # out of the interactive shell; unchanged prompts queue nothing.
        ("$GUSTTY_CLI" +gustty integrations report-shell --retry </dev/null >/dev/null 2>&1 &!) >/dev/null 2>&1
    fi
    return 0
}
