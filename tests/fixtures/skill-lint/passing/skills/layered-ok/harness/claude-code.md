# Claude Code harness notes

## Hooks and monitoring

Wire `PreToolUse` and `PostToolUse` validation hooks through the plugin rather than duplicating them in user settings, and invoke bundled helpers from `${CLAUDE_SKILL_DIR}`.
Use the `Monitor` tool when watching long-running background checks and `AskUserQuestion` for interactive confirmations.
