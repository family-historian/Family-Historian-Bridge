# To-Do: Windows test of the query tools (#170)

`author_fh_query` and `install_fh_query` were tested on macOS with FH running in a CrossOver bottle, so the Windows-only parts are untested: the real install path and double-click install.

**Needs:** FH 8 with the AI Connector loaded and a Bridge Session started; the MCP server (2.0.0) registered in Claude.

| # | Do this | It passes if |
|---|---|---|
| W1 | Double-click a `.fhqx` file (any saved by `author_fh_query`) | FH imports it, or offers to, and it appears in the Queries list. Note what actually happens. If nothing does, try Manage Queries -> Import with the same file. |
| W2 | Ask Claude for a simple query | The file appears in your real Downloads folder with the right name. If Downloads is redirected (e.g. OneDrive), note the path it reports. |
| W3 | Ask Claude to install it, with the Session started | The file lands in `C:\ProgramData\Calico Pie\Family Historian 8\Queries\Custom` and shows in the Queries list with no restart or reopen. |
| W4 | Author and install the same name again | Both the Downloads file and the installed one are `Name V2`, listed separately, and the V2 file's name and title say V2. |
| W5 | Stop the Session and ask Claude to install a query | Nothing is written, and Claude tells you to click Start (or to give the folder path). |
| W6 | Open the installed query in the editor and save it | No layout changes. (Already passed on macOS; this is a re-check.) |

W1 and W3 matter most: they decide the instructions the tool gives users.

Record pass/fail per row as a comment on #170.
