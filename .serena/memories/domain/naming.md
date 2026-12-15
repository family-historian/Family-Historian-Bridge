# Domain naming — product/component names

Three distinct names, deliberately kept apart — don't use interchangeably:
- **Bridge plugin**: the Lua plugin running inside FH (entry: `bridge/AI Connector.fh_lua`
  stub → `bridge/bridgeSession.lua`). Avoid "Plugin" alone or "server" (reserve "server" for
  the MCP server).
- **Family Historian Bridge**: user-facing product name (Claude Desktop extension list,
  Windows Start Menu entry).
- **FH MCP Bridge**: this repo/package's own dev-facing name (also Windows installer's
  `DefaultDirName`, kept stable for in-place upgrades).

Distribution artefacts (Claude side), also kept apart from the Bridge plugin:
- **Claude plugin**: the plugin bundle listed in Anthropic's Claude Directory. Its MCP
  server loads in Cowork and Claude Code, not in Claude app chat.
- **`.mcpb` extension**: the file chat users install by hand from the GitHub releases.

Never write "plugin" alone; say Bridge plugin or Claude plugin.

The Bridge plugin's own FH-dialog `@Title` is "AI Connector" — a fourth, narrower
label, not to be confused with any of the above three.
