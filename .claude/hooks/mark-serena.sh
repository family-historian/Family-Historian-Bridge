#!/usr/bin/env bash
# PostToolUse (mcp__serena__*): records that Serena has been used in this session, which
# require-serena.py checks before allowing targeted code reads.
sid=$(jq -r '.session_id // empty')
[ -n "$sid" ] && touch "${TMPDIR:-/tmp}/fh-serena-active-$sid"
exit 0
