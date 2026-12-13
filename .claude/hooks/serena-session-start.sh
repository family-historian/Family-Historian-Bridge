#!/usr/bin/env bash
# SessionStart: hooks cannot call MCP tools, so inject the instruction to start Serena instead.
cat >/dev/null
msg='This project requires Serena for all code exploration and edits (CLAUDE.md). Before any other work: load the Serena tools with ToolSearch ("select:mcp__serena__initial_instructions,mcp__serena__serena_repl"), call initial_instructions, and use serena_repl (lsp.find_symbol, lsp.get_symbols_overview, lsp.find_referencing_symbols, fs.search_for_pattern, edit.*). The Grep tool, Glob tool, recursive grep/rg/find, whole-file Reads of code and the Edit/Write tools on code are blocked by hooks. The code-review-graph is updated automatically after edits; call its MCP tools (callers_of, impact radius) before refactors.'
jq -n --arg m "$msg" '{hookSpecificOutput:{hookEventName:"SessionStart",additionalContext:$m}}'
