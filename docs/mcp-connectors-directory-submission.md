---
type: document
subtype: summary
ai_generated: true
tags: [mcp, claude-desktop, plugins, anthropic]
source: https://claude.com/docs/plugins/submit
checked: 2026-12-14
---

# Getting FH MCP Bridge into the Claude Directory

Anthropic's rules here are changing. Re-check the source pages before acting on this.

## What changed

The directory no longer accepts local MCP servers packaged as desktop extensions (MCPB), and
existing desktop extension listings are deprecated. A local server is listed only inside a
**plugin bundle**. ([MCPB docs](https://claude.com/docs/connectors/building/mcpb))

## Where a local server runs

([Platform support](https://claude.com/docs/plugins/platform-support))

| Install route | Claude app chat | Cowork (on the user's computer) | Claude Code |
|---|---|---|---|
| Plugin from the directory | Ignored | Loads | Loads |
| `.mcpb` installed by hand | Loads | | |

A hand install is Settings > Desktop app > Extensions > Advanced settings > Install Extension, or the AI
Connector's **Check for updates...** button (#209). Double-click doesn't work on Windows:
Claude Desktop's MSIX package registers no `.mcpb` file type. Chat users need that route. Confirmed 2026-12-15: with the
`.mcpb` installed by hand, an ordinary chat in Claude Desktop listed the Bridge tools and got a
reply from the server. The platform-support table's "Ignored" for `.mcpb` in chat applies to a
server declared inside a Claude plugin. It already exists: each
release on the public `family-historian/Family-Historian-Bridge` GitHub repo carries the `.mcpb`.

## Submitting a plugin

([Submit](https://claude.com/docs/plugins/submit),
[checklist](https://claude.com/docs/plugins/pre-submission-checklist),
[publish](https://claude.com/docs/directory/publish))

- Portal: claude.ai/directory/manage > **Submit new** > **Plugin bundle**.
- Any paid plan; on Team and Enterprise an Owner submits.
- GitHub repo, which may stay private while validating and submitting but must be public
  before the listing goes live.

### Required

- `.claude-plugin/plugin.json` (`name`; `description`, `author`, `version` warn if missing)
- README of at least 40 words
- `LICENSE` file, or `license` in `plugin.json`
- Data handling answers in the portal

### Local server rules

- Declare with `command` and `args` (e.g. `node ${CLAUDE_PLUGIN_ROOT}/server.js`), not a
  `.mcpb`/`.dxt` reference, shell or `npm run`.
- `npx`/`uvx` must pin an exact version, and is still held for a reviewer.
- Held for a reviewer: binary files, non-image/font files over 256 KiB, more than 512 files.
  `server/data/fh-help-corpus.jsonl` is about 3 MB.
- No symlinks, submodules or Git LFS pointers.

## Review

Automated validation and a security scan, then a person reviews a new listing. Ten
submissions per 24 hours. Each decision can be appealed once.

## Earlier submissions

- Sent through the old Claude Console form: withdraw it there, then resubmit in the portal.
  With no **Withdraw** button, email directory@anthropic.com.
- The docs don't say what happens to a pending desktop extension submission.
