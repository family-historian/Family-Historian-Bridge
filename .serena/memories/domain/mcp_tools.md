# Domain — MCP tool behaviors

(File/module layout: `mem:server`. This covers domain semantics only.)

- **run_lua**: the only query/write entry point — a freshly-authored script per call, no
  fixed command set. Avoid "Query tool"/"command".
- **describe_project**: fixed built-in script (not Claude-authored), always runs Read-only
  regardless of Session's Access mode, recomputed every call (no cache, ADR 0002). Returns
  record/tag census, `sourceTemplateFieldDefinitions` (structural only — occurrence counts
  live in `getTemplateFieldCensus` instead), `flagCensus` (Individual record flags only,
  not Fact Flags), `dataQuality.livingStatusAmbiguousCount`, `contextInfo` (9 string/bool
  `CI_*` keys — excludes HWND light-userdata keys and report-only book-context keys),
  `fhAppVersion`, `userModules` (the user project modules installed in the project and user
  folders, each loaded read-only to report loaded/exports/doc; `fhBridge.listModules`, ADR
  0039), `bridgeState` (bridgeVersion/serverVersion/versionStatus/accessMode, merged from the
  same VERSION exchange, no second connection). Unknown fields are `null`, never omitted
  (the server fills in the nulls and empty arrays the Lua side can't send).
  **Update check** (ADR 0046): at most daily, the server fetches the latest AI Connector
  version from family-historian.co.uk and appends an "Update available" text note after
  the JSON (also on no-Session/blocked results). Opt-out `.mcpb` setting
  `check_for_updates` → `FH_AI_CONNECTOR_UPDATE_CHECK`.
- **author_fh_plugin**: scaffolds a standalone Report/Query `.fh_lua` plugin, returned as
  text for the user to save. Report gets `@Type: report` + `FH_GetRecordSectionContent`
  wrapper; Query gets neither (no required header/entry-point in FH's own architecture).
  Distinct trust model from run_lua: never executed by the Bridge, runs under FH's own
  trust once installed — functions run_lua's sandbox excludes (fhShellExecute, filesystem,
  fhMessageBox, fhPromptUserFor*, fhOutputResultSet*) are fair game here, but flagged
  inline in the output.
- **install_fh_plugin**: writes an author_fh_plugin output into FH's Plugins folder. Never
  auto-chained after author_fh_plugin — only on explicit user request (ADR 0008). Resolves
  the folder via a live Session's `CI_APP_DATA_FOLDER` (falls back to confirmed `path`).
  Never overwrites — next unused `V<N>` suffix on filename and `@Title`. Writes via the MCP
  server's own filesystem access (not through the Bridge/sandbox), UTF-8 with leading BOM.
- **write_reservation** (#217): `action` reserve (needs `job`) / release / status. status reads
  the VERSION reply only (no request). Only matters when describe_project's
  `bridgeState.otherAssistants` or a tool note names another assistant; refused when the AI
  Connector's VERSION reply lacks `clients: true`. Reserve returns a `reservation` token
  (#222): with `reservationTokens: true` in VERSION, the holder must pass it on run_lua /
  undo_commits / write_reservation; only the token (never a same name) hands a reservation over.
