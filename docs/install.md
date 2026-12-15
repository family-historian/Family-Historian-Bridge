# FH MCP Bridge — Install Guide

This is the install path for **end users**: two small downloads, no building from source, no
command line, no hand-editing Claude Desktop's config file. If you're setting this project up
to develop or contribute to it instead, see [docs/build.md](build.md).

## What this is

FH MCP Bridge lets you ask Claude natural-language questions about your own Family Historian
(FH) tree — "who died between 1914 and 1918 in France or Belgium", "how many Munros are in
the tree", "who are so-and-so's grandparents" — and get answers grounded in your actual,
currently open FH data. No exporting a GEDCOM file, no separate app to learn.

It's two small pieces that talk to each other only on your own PC: a plugin that runs inside
FH, and a small background program ("server") that Claude Desktop talks to. The two steps
below install each half.

## Before you start

You need, already installed and working:

1. **Family Historian** itself (Windows natively, or via CrossOver on a Mac).
2. **[Claude Desktop](https://claude.ai/download)**.

That's everything.

## Step 1 — Install the MCP server into Claude Desktop

1. Download the `fh-mcp-bridge-X.Y.Z.mcpb` file from the
   [latest release](https://github.com/family-historian/Family-Historian-Bridge/releases) (the
   `X.Y.Z` is a version number).
2. In Claude Desktop, open **Settings → Desktop app → Extensions → Advanced Settings → Install Extension**,
   and select the downloaded `.mcpb` file. Double-clicking the `.mcpb` doesn't work on
   Windows: Claude Desktop doesn't register the file type, so Windows doesn't know what to
   open it with.
3. If Claude Desktop was already open, restart it so it picks up the new extension. If you're
   opening it for the first time, nothing extra to do.

That's the whole server-side install — no `claude_desktop_config.json` to find or edit by
hand.

## Step 2 — Load the Bridge plugin into Family Historian

1. Download the `AI_Connector.fh_lua` file from the same release. If you already have an
   older `AI Connector.fh_lua` (note the space) in FH's Plugins folder, delete it first: the
   download has a different filename, so it installs beside the old one, and both load.
2. Load it into FH, either way:
   - **Double-click it.** FH itself will offer to install it (a prompt from FH, not from this
     project) — follow that prompt through. It may also warn the plugin comes from an
     unidentified publisher; that's expected for any third-party FH plugin, click through it.
   - **Or, in FH:** go to **Tools → Plugins → New** (or **Import**), browse to wherever you
     downloaded `AI_Connector.fh_lua`, open it, then click **Run**.

Either way, once it's loaded and running you'll see a small **"AI Connector"** dialog
appear inside FH, with **Start**/**Stop** buttons and a **Read-only**/**Read-write** choice.
Leave that dialog where it is — you'll use it every time you want to ask Claude about this
project.

## Updating

On Windows, the AI Connector updates both parts itself. In its dialog, click **Stop** if a
session is running, then **Check for updates...** under **Updates**. It downloads the
published AI Connector and Claude Desktop connection from family-historian.co.uk, checks
them, replaces the plugin and opens the connection in Claude Desktop: click **Install** or
**Update** there, then reopen the AI Connector. If Claude Desktop isn't installed, the
**Updates** section says so and links to its download.

If you use the MCP server with an AI client other than Claude Desktop, set **Settings → AI
client** to **Other**. **Check for updates...** then still updates the AI Connector, but
saves the MCP server package (`.mcpb`) to your Downloads folder for you to install in your
client, and skips the Claude Desktop checks.

On a Mac (Family Historian under CrossOver) the button opens the AI Connector page
instead: download both files and repeat Steps 1 and 2.

## Step 3 — Use it

1. Open your project in Family Historian.
2. In the **"AI Connector"** dialog, choose **Read-only** (Claude can look things up
   only) or **Read-write** (Claude can also create, edit, and delete records), then click
   **Start**. FH's main window will lock while a session is running — that's expected, not a
   fault.
3. Switch to Claude Desktop and ask your question in plain English — no fixed list of
   commands to learn.
4. Click **Stop** in the dialog when you're done, to get FH back.

For what Claude can and can't do in each mode, how to get it to write you a standalone plugin
instead, and day-to-day troubleshooting, see **[docs/user-guide.md](user-guide.md)** —
everything from its "Using it" section onward applies here too.

## Using it from both Claude Desktop and Claude Code

Claude Desktop and Claude Code don't share an install. Installing the extension in Claude
Desktop does not update a server you registered earlier with Claude Code (for example in
`~/.claude.json`), so the two can run different versions side by side.

- **Which one answered?** `describe_project` reports `bridgeState.serverVersion` and
  `bridgeState.serverPath`, the folder the running server was loaded from. A version-mismatch
  note or refusal names the same path. A plugin and server that differ at major.minor refuse to
  work together (patch differences are ignored). Compare it with where you installed the extension to see which
  install you're talking to.
- **Update both.** After installing a new version in Claude Desktop, update or re-register the
  Claude Code copy too.
- **Tool names can differ.** The same server may appear under different tool-name prefixes in
  different clients (for example `mcp__fh-mcp-bridge__*` in one and
  `mcp__Family_Historian_Bridge__*` in another). Don't hard-code the prefix in notes or skills;
  refer to the tools by their short names (`run_lua`, `describe_project`).

## Privacy and security notes

Everything stays on your own PC (`127.0.0.1` only), with one deliberate exception (an
explicit, user-triggered check for updated FH help content), and scripts run in a restricted
sandbox that can only read FH data, never your filesystem or network. Full details:
[docs/user-guide.md, "Privacy and security notes"](user-guide.md#privacy-and-security-notes).
