# Domain — Session lifecycle terms

- **Session**: period between Start and Stop (or idle timeout / socket STOP / dialog
  close) on the Bridge plugin dialog. Access mode is fixed at Start for the whole Session.
  Avoid "Connection" — one Session spans many short-lived socket connections (one per
  run_lua call).
- **Instance** (#218, ADR 0054): one running Family Historian window with its own AI
  Connector; each has its own Session, Access mode, Privacy settings, commits and Session
  log — nothing shared. Listens on the first free port of 8734–8743. Tools pick one by the
  optional **`project` parameter** (the `CI_PROJECT_NAME` describe_project reports, or
  `name@port`); with several running and no `project`, tools refuse and describe_project
  returns `openProjects`. Avoid "connector instance"/"server instance".
- **Exit** vs **Stop**: Exit closes the whole Bridge plugin (releases FH's main-window
  lock); Stop only ends the Session, plugin stays loaded, lock stays held. FH's main
  window is locked from plugin-load through Exit, not just Start-to-Stop — deliberate.
  Never use "Stop" when Exit is meant.
- **Access mode**: read-only/read-write toggle set once at Start. Read-write adds the full
  write API (`fhSetLabelledText`, `fhSetValueAs*`, `fhCreateItem`, `fhDeleteItem`,
  `fhMoveItemAfter/Before`, `fhSrcEnableAutoTitle`, unguarded `fhGetFactTag/fhGetFlagTag`).
  Avoid "Permission level" / bare "mode".
- **Privacy settings** (issue #141; renamed from "Visibility settings" in #206 — ADRs and
  stored keys `privateVisibility`/`livingVisibility` keep the old name): two independent
  **Privacy levels**, the **Private level** and the **Living level**, one per Record Flag,
  each Full access (`"all"`) / Name and sex only (`"nameOnly"`) / Hidden completely
  (`"exclude"`). "Restricted" = either level below Full access. Remembered **per project**
  (#223), along with Access mode and Debug logging; idle timeout and AI client are remembered
  per machine. Unreadable remembered levels count as Hidden completely, never Full access. Avoid "Visibility" in new
  UI/docs. Was: two independent levels, one for the Private Record
  Flag and one for the Living Record Flag, each `"exclude"`/`"nameOnly"`/`"all"`, set once
  at Start in the same Settings popup as Debug logging (`bridgeSession.lua`'s
  `currentPrivacySettings()`, persisted via `sessionSettings.lua`). Filters every
  `fhBridge.*` helper (most-restrictive flag wins per record). While either level is
  restricted, `sandbox.build` blocks every raw `fh*` read/write and all of `fhu` (raise a
  Privacy settings error), keeping only pointer construction and FH-definition lookups
  (`RESTRICTED_FH_GLOBAL_NAMES`) — ADR 0047, superseding ADR 0038 and its
  `bulkEnumerationViolation` pre-scan. Debug logging stays the user's own choice while
  restricted (the auto-force from #141 was dropped in #206: ADR 0047 enforces the restriction).
  `describe_project`/`install_fh_plugin`'s fixed internal scripts are exempt from all of
  this (`request.forceReadOnly`) — reviewed source, not user-supplied `run_lua` text.
- **Private section** (#207): text in a rich-text field enclosed in `[[ ]]` (FH's own help says
  "private text"). While the Private level is restricted, reads return the field with every
  Private section removed (brackets included; an unclosed `[[` removes to the end) and flag
  `privateTextRemoved`; writes to a field holding one are refused. Under Full access, nothing
  changes. Avoid "private span" / "private note" in new text.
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
- **Client** (#217, ADR 0055): one Family Historian Bridge process, identified by the random
  id it sends as `client=<id>` (plus `assistant=<name>`) on every AI request. Active until
  silent 10 minutes. Avoid "connection"/"session" for it: one Session has many clients.
- **Predecessor / Successor** (ADR 0055, #224): a client with the same name as a newer one
  that has made no request since the newer one first appeared is the newer one's
  predecessor (a restarted assistant, a resumed subagent, or a same-name second
  conversation: indistinguishable). A predecessor isn't active unless it holds the
  reservation. Succession decides who counts as active and display names, never who owns a
  Commit. Avoid "old/new client".
- **Commit owner** (#224): the reservation token a Commit was made under, or its client id
  when made without one. While another client is active, only a request with that token
  (or, token-less, that client id) may undo it.
- **Write reservation** (#217, ADR 0055): with two or more clients active in a Read-write
  Session, writing (read-write run_lua, undo_commits) needs it; one holder at a time
  (`write_reservation` tool → `RESERVE`/`RELEASE`; policy in `bridge/writeReservation.lua`).
  Non-holder runs Read-only, writes refused before running. **Automatic hold**: a newcomer
  joining while another client committed within 2 minutes gives that one the reservation
  ("work in progress", 2-minute silence lease; explicit reserve: 5 minutes). Undo steps back
  only the asker's own Commits while another client is active. Reservation events are
  `connectorNote` commits (ADR 0043's `undoNote`, generalised). Avoid "lock" (FH's main-window
  lock is a different thing).
