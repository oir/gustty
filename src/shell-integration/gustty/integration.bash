# App-owned diagnostics; sourced only by a Gustty terminal's integration.
function __gustty_report_integrations() {
  [[ -n "$GUSTTY_TERMINAL_ID" && -x "$GUSTTY_CLI" ]] || return 0
  [[ -z "$GUSTTY_AGENT_ID$CODEX_THREAD_ID$CLAUDECODE" ]] || return 0
  local gustty_provider gustty_expected_name gustty_expected gustty_wrapper_state
  for gustty_provider in codex claude; do
    gustty_expected_name="__gustty_${gustty_provider}_wrapper"
    gustty_expected="${!gustty_expected_name}"
    if builtin alias "$gustty_provider" >/dev/null 2>&1; then
      gustty_wrapper_state=alias
    elif ! builtin declare -F "$gustty_provider" >/dev/null; then
      gustty_wrapper_state=missing
    elif [[ -n "$gustty_expected" && "$(builtin declare -f "$gustty_provider")" == "$gustty_expected" ]]; then
      gustty_wrapper_state=active
    else
      gustty_wrapper_state=custom_function
    fi
    if [[ "$gustty_provider" == codex ]]; then
      export GUSTTY_CODEX_WRAPPER="$gustty_wrapper_state"
    else
      export GUSTTY_CLAUDE_WRAPPER="$gustty_wrapper_state"
    fi
  done
  export GUSTTY_INTEGRATION_SHELL=bash
  local gustty_health_key="bash|$PATH|$GUSTTY_CODEX_WRAPPER|$GUSTTY_CLAUDE_WRAPPER|$GUSTTY_DISABLE_CODEX_INTEGRATION|$GUSTTY_DISABLE_CLAUDE_INTEGRATION"
  [[ "$gustty_health_key" != "$__gustty_health_queued_key" ]] || return 0
  __gustty_health_queued_key="$gustty_health_key"
  if [[ -n "$GUSTTY_RESUME_TOKEN" ]]; then
    # Restoration needs the parent context before launching the agent.
    "$GUSTTY_CLI" +gustty integrations report-shell </dev/null >/dev/null 2>&1
  else
    # The worker owns bounded retries. A subshell keeps job notices and $!
    # out of the interactive shell; unchanged prompts queue nothing.
    ("$GUSTTY_CLI" +gustty integrations report-shell --retry </dev/null >/dev/null 2>&1 &) >/dev/null 2>&1
  fi
  return 0
}
