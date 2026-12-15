# Privacy Policy

**Data collection:** FH MCP Bridge collects nothing itself. It has no accounts, no
telemetry, and no analytics. It doesn't sell, share, or transmit your genealogy data to
Anthropic, to us, or to any third party as part of running the software.

**Data usage:** Both halves of the Bridge (the FH plugin and the MCP server) talk to each
other only over `127.0.0.1` (localhost) — nothing leaves your machine over that channel.
When you ask Claude a question during a Bridge Session, the `run_lua` and
`describe_project` tools return records from your open FH project (names, dates, places,
relationships, etc.) to Claude Desktop so it can answer you. That exchange is then subject
to Anthropic's own [Privacy Policy](https://www.anthropic.com/legal/privacy) and
[Consumer Terms](https://www.anthropic.com/legal/consumer-terms) for whatever Claude
surface you're using it with, the same as any other prompt or tool result in your
conversation — the Bridge itself has no visibility into how Claude Desktop or Anthropic
subsequently handle that content.

This software makes two other network calls, both to family-historian.co.uk and neither
carrying genealogy data or other personal information:

- `check_fh_help_updates`: an explicit, user-triggered fetch of FH8's own bundled help
  content.
- The update check: at most once a day, when Claude calls `describe_project`, the MCP
  server asks family-historian.co.uk which AI Connector version is current, so Claude can
  tell you when a newer one is available. The request sends only the server's version
  number; like any web request, the site sees your IP address. Turn it off with the
  **Check for updates** setting on the extension in Claude Desktop (Settings → Desktop app → Extensions).

**Data storage:** No genealogy data is written to disk by this software beyond FH's own
project file, which you already control. `check_fh_help_updates` caches the downloaded
help/reference corpus locally so it doesn't have to re-fetch it every time; that cache
holds FH's public documentation, not your data. The update check stores the time of the
last check and the latest version number beside the server. `install_fh_plugin` writes a plugin file
only when you explicitly ask Claude to install one, and only into FH's own Plugins folder.

**Third-party sharing:** None, beyond the Claude Desktop / Anthropic exchange described
above (inherent to using an MCP tool with Claude at all), the explicit, user-triggered
help-content fetch, and the daily update check, both to family-historian.co.uk.

**Retention:** Nothing is retained by us, because nothing is collected by us. Locally
cached help content and any plugin files you asked Claude to write stay on your machine
under your control until you delete them yourself.

**Contact:** [fhmcp@family-historian.co.uk](mailto:fhmcp@family-historian.co.uk)
