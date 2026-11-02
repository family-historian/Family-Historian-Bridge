# To-Do: Windows tests of the query (#170) and smart folder (#172) tools

## Query tools (#170)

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

## Smart folder tools (#172)

`author_fh_smart_folder` and `install_fh_smart_folder` were tested on macOS with FH in a CrossOver bottle. Authoring and importing a `.fhsf` worked there for INDI and `_ADDR` sets; the real install path was not run (the Bridge reports Windows paths the Mac server can't write).

**Needs:** same as above. Use record-type sets only: `FACT`, `~SOUR` and `~_SHAR` are refused on purpose.

| # | Do this | It passes if |
|---|---|---|
| S1 | Double-click a `.fhsf` file (any saved by `author_fh_smart_folder`) | FH imports it, or offers to, and the set appears in the Records Window. Note what actually happens. If nothing does, try Manage Folder Sets -> Import with the same file. (Both routes worked on macOS.) |
| S2 | Ask Claude for a smart folder set: two group-by levels, a filter folder, and a plugin folder (e.g. by sex) | The file appears in your real Downloads folder with the right name. If Downloads is redirected (e.g. OneDrive), note the path it reports. |
| S3 | Ask Claude to install it, with the Session started | The file lands in `C:\ProgramData\Calico Pie\Family Historian 8\Smart Folders\Custom` and the set shows in the Records Window with no restart. |
| S4 | Author and install the same name again | Both the Downloads file and the installed one are `Name V2`, listed separately. |
| S5 | Stop the Session and ask Claude to install a set | Nothing is written, and Claude tells you to click Start (or to give the folder path). |
| S6 | Open each folder of the installed set | The group-by levels nest as asked, the filter folder shows its columns, and the plugin folder groups and its column set applies to the named group. |
| S7 | Ask Claude for a fact, source citation or witness set | Claude refuses, saying they are not supported (Query Window only). Nothing is written. |
| S8 | Edit the installed set in Query Window design mode and save | No unexpected layout changes. (Already passed for INDI on macOS; re-check on Windows.) |

S1 and S3 matter most: they decide the instructions the tool gives users.

Record pass/fail per row as a comment on #172.
