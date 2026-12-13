#!/usr/bin/env bash
# Incremental code-review-graph update (~1 s). Uses uvx, the same build the MCP server runs:
# a separately installed code-review-graph can be older than the graph's schema and fail silently.
# Args: "serena" = PostToolUse on a Serena REPL call, which only needs an update when it edited
# something; no arg = update unconditionally (Edit/Write, Stop).
input=$(cat)
if [ "$1" = "serena" ]; then
  code=$(echo "$input" | jq -r '.tool_input.code // empty')
  echo "$code" | grep -Eq 'edit\.|replace_|insert_(after|before)|rename_symbol|safe_delete|create_text_file|execute_shell_command|write\(' || exit 0
fi
root="${CLAUDE_PROJECT_DIR:-$(git rev-parse --show-toplevel 2>/dev/null)}"
[ -n "$root" ] || exit 0
command -v uvx >/dev/null 2>&1 || exit 0
uvx code-review-graph update --skip-flows --repo "$root" >/dev/null 2>&1 || true
exit 0
