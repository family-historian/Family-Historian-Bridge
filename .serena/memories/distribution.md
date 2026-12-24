# Distribution

State checked 2026-12-14. Re-check live sources before relying on it.

- FH8 is public; #27, #66, #115 are closed. Nothing is blocked on FH8.
- Public GitHub mirror `family-historian/Family-Historian-Bridge`. Forgejo push-mirrors only the
  `release` branch over SSH with a deploy key. Its GitHub releases carry the `.mcpb` and
  `AI_Connector.fh_lua` (`docs/release.md` step 9): the direct-download route (ADR 0035).
- Submitted to Anthropic 2026-11-01 as a Desktop Extension (#132, closed). The directory no
  longer accepts MCPB; a local server needs a plugin bundle, whose local servers don't load in
  Claude app chat.
- #208 on hold (2026-12-15): Claude plugin on hold (option d), agreed with Simon. A Claude plugin's
  server needs Node on the user's PC; the `.mcpb` uses Claude Desktop's built-in Node and works in
  all Desktop conversations, Cowork included. Revisit if Anthropic bundles a runtime, or `.mcpb` loses support. ADR 0052 is proposed/on hold.
- #209: AI Connector installs the `.mcpb` itself (curl.exe + `claude-desktop.exe` alias, or `claude-desktop-msstore.exe` for the Store build, #221; Windows
  Claude registers no `.mcpb` file type, so double-click doesn't work). Rules and sources: `docs/mcp-connectors-directory-submission.md`.
- FH Plugin Store: `family-historian.co.uk/pluginstore`, Author Application process.
