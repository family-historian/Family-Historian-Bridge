# Distribution

State checked 2026-12-14. Re-check live sources before relying on it.

- FH8 is public; #27, #66, #115 are closed. Nothing is blocked on FH8.
- Public GitHub mirror `family-historian/Family-Historian-Bridge`. Forgejo push-mirrors only the
  `release` branch over SSH with a deploy key. Its GitHub releases carry the `.mcpb` and
  `AI_Connector.fh_lua` (`docs/release.md` step 9): the direct-download route (ADR 0035).
- Submitted to Anthropic 2026-11-01 as a Desktop Extension (#132, closed). The directory no
  longer accepts MCPB; a local server needs a plugin bundle, whose local servers don't load in
  Claude app chat.
- Decided 2026-12-15 (#208): list a Claude plugin (Cowork, Claude Code) alongside the `.mcpb`
  extension for chat; Simon submits, author Calico Pie. Help corpus and data: ADR 0052.
  Work items: #208 body. Rules and sources: `docs/mcp-connectors-directory-submission.md`.
- FH Plugin Store: `family-historian.co.uk/pluginstore`, Author Application process.
