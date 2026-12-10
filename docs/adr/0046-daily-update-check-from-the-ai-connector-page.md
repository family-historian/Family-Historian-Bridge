# Daily update check against the AI Connector page

Issue #177. ADR 0013 only compares Bridge with server, so two equally old halves look fine
and users never learn a newer release exists without visiting the AI Connector page.

Decisions:

1. **Automatic, in `describe_project`, at most once a day.** Not a manual tool: users
   wouldn't think to ask. The fetch starts before the Bridge call so it overlaps it; 3 s
   timeout; any failure is silent and also waits a day, so an offline machine doesn't pay
   the timeout on every call. The note is appended to the result, including when no Session
   is running or the versions block (an old Bridge is when the note matters most).
   ADR 0002 is unaffected: only the release lookup is cached, never the project census.
2. **Source is family-historian.co.uk, not GitHub.** A site plugin
   (`fh-ai-connector-latest`, family-historian-8-wordpress repo) serves
   `/wp-json/fh-ai-connector/v1/latest` from Download Monitor's own data, so it can't drift
   from the downloads page and checking doesn't count as a download. GitHub releases come
   out before the page, for early testers; announcing them would send most users to a page
   that doesn't have the release yet. The site reports `version: null` while the two
   downloads disagree (mid-upload), and the server treats that as "no update".
3. **Notify if either half is behind.** One version number covers both halves, so the note
   always says to install both the `.fh_lua` and the `.mcpb`.
4. **On by default, with an opt-out.** `.mcpb` `user_config.check_for_updates` →
   `FH_AI_CONNECTOR_UPDATE_CHECK`; only an explicit false/0/no/off disables it. No
   genealogy data is sent; the site sees the IP address and a `fh-mcp-bridge/<version>`
   User-Agent. `privacy.md` and the user guide say so.
5. **State** (`checkedAt`, `latestVersion`) lives in `server/data/update-check.json`, beside
   `fh-help-corpus.meta.json`; gitignored and excluded from the `.mcpb`.

Not yet: downloading and installing the update (#177 phase 2), which needs per-file
`sha256` (already served by the site plugin) and explicit user consent.
