# Antigravity CLI harness notes

## Sandbox commands

Invoke verification scripts through `run_command` with `BypassSandbox: false` first, switching to `BypassSandbox: true` only when external network access is genuinely required.
Use `ask_question` when presenting structured multi-choice release decisions inside `agy`.
