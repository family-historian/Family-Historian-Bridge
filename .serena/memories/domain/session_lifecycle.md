# Domain — Session lifecycle terms

- **Session**: period between Start and Stop (or idle timeout / socket STOP / dialog
  close) on the Bridge plugin dialog. Access mode is fixed at Start for the whole Session.
  Avoid "Connection" — one Session spans many short-lived socket connections (one per
  run_lua call).
- **Exit** vs **Stop**: Exit closes the whole Bridge plugin (releases FH's main-window
  lock); Stop only ends the Session, plugin stays loaded, lock stays held. FH's main
  window is locked from plugin-load through Exit, not just Start-to-Stop — deliberate.
  Never use "Stop" when Exit is meant.
- **Access mode**: read-only/read-write toggle set once at Start. Read-write adds the full
  write API (`fhSetLabelledText`, `fhSetValueAs*`, `fhCreateItem`, `fhDeleteItem`,
  `fhMoveItemAfter/Before`, `fhSrcEnableAutoTitle`, unguarded `fhGetFactTag/fhGetFlagTag`).
  Avoid "Permission level" / bare "mode".
- **Visibility settings** (issue #141): two independent levels, one for the Private Record
  Flag and one for the Living Record Flag, each `"exclude"`/`"nameOnly"`/`"all"`, set once
  at Start in the same Settings popup as Debug logging (`bridgeSession.lua`'s
  `currentPrivacySettings()`, persisted via `sessionSettings.lua`). Filters every
  `fhBridge.*` helper (most-restrictive flag wins per record) — does **not** filter raw
  `fh*`/`fhu` calls inside a `run_lua` script, by design, see ADR 0038. A restricted level
  auto-forces Debug logging on for that Session. `runScript.lua`'s `bulkEnumerationViolation`
  pre-scan rejects a script outright (before it runs) if it mentions the raw record-
  enumeration idiom (`MoveToFirstRecord`, `fhu.records`/`allItems`/`indiList`) while either
  level is restricted — narrows, doesn't close, the raw-access gap ADR 0038 documents.
  `describe_project`/`install_fh_plugin`'s fixed internal scripts are exempt from all of
  this (`request.forceReadOnly`) — reviewed source, not user-supplied `run_lua` text.
- **Sandbox**: `bridge/sandbox.lua`'s allowlisted `_ENV` — see `mem:conventions` for the
  allowlist-not-denylist rule. `fhu` is a proxied `fhUtils`, not the raw module (the
  sandbox's `require` loads user project modules only, so `require("fhUtils")` errors). 8
  `fhu` methods are always blocked regardless of Access mode (pop real modal dialogs, or
  touch disk directly): getParam, createUpdateFact, pickIndividualPrompt, yes, stripCommas
  (UI-arg form), saveOptions, loadOptions, resetOptions.
- **User project module**: a `<name>.lua` the user installs by hand, loaded by run_lua's
  `require(name)` and compiled against the calling script's own sandbox env (ADR 0039).
  Two folders, searched in order: the **project folder**
  (`<CI_PROJECT_DATA_FOLDER>\Plugin Data\AI Connector\modules`) and the **user folder**
  (`AI Connector\modules` in FH's per-user Plugin Data folder, the `CURRENT_USER` scope). A
  **user-folder module** that a same-named project module overrides is **shadowed** (names
  compared ignoring case, as Windows does). Avoid "plugin" or "library" for these: a module
  is neither installed through FH nor shipped with the Bridge.
- **FH auto-undo**: FH's own native undo (Ctrl-Z, or automatic on an uncaught Lua error).
  This project implements no undo logic of its own — `run_lua` deliberately re-throws a
  write script's runtime error rather than swallowing it, so this safety net fires (ADR
  0005). Avoid "Rollback" for this mechanism.
- **Version check**: a `VERSION` request sent ahead of every Bridge-talking call, comparing
  server/Bridge versions (ADR 0013). Major mismatch blocks the call; minor/patch mismatch
  only surfaces as a warning (`bridgeState.versionStatus` in describe_project, or result
  text elsewhere). Not a persistent handshake — every check is its own bodyless connection.
- **Commit**: one per successful read-write `run_lua` call (not per write inside it); the
  atomic unit of change and of undo. A failed call is rolled back on its own and never
  counts. Avoid "transaction" or "batch" — there is no open batch spanning calls.
- **Commit count**: how many live Commits this Session holds; resets at Start. Owned by the
  bridge, not the agent. Cross-checked against FH's own remaining-commit count.
- **Undo** (issue #164): step back the Session's last N Commits, N defaults to 1, capped at
  the Commit count so it never reaches changes from before the Session. Distinct from **FH
  auto-undo** above. Edits made in FH's own UI can't interleave: the Bridge holds FH's main
  window locked for the whole plugin load.
