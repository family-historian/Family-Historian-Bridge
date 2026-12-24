# Bridge plugin

The FH-side half of the MCP bridge. See the repo root `CONTEXT.md` and
`docs/adr/0001-arbitrary-sandboxed-lua-execution.md` for the concepts and decisions this
implements.

- `AI Connector.fh_lua`: the entry file, now just a stub (issue #75, docs/adr/0018).
  It holds the `@Title`/`@Type`/... header FH's plugin loader reads, then
  `fhInitialise(8, 0, 0, "save_required")` as its very first statement, before any
  `require()`, so FH prompts to save unsaved changes the moment the plugin loads rather than
  partway through (issue #33). Cancel there ends the plugin before the dialog is ever built.
  Then `fhSetStringEncoding("UTF-8")` (also mandatorily direct here, never inside a required
  module, see `bridgeSession.lua` below), then one `require("bridgeSession")`. Nothing else
  lives here any more.
- `bridgeSession.lua`: the dialog UI (Access-mode selector, idle-timeout countdown,
  Start/Stop/Settings, idle auto-Stop timer; the idle-timeout spin-box is in the Settings popup), TCP listener, and request framing, moved out
  of the entry file itself (issue #75, docs/adr/0018) so Serena's symbol tools can cover it.
  `.fh_lua` files can't be recognized by Serena's Lua language server; `.lua` files can. Also
  calls `fhUpdateDisplay()` after every accepted request, so any change a write script made
  is reflected on FH's own screen right away (issue #33). Like the entry file before it, this
  has no automatable seam (it needs `iup`/`luasocket`/FH's own globals regardless of which
  file it lives in), so there's no `bridgeSession.test.lua`. It's tested manually inside FH
  instead (see "Manual test" below). Issue #88 proposes a second split, on ADR 0018's
  reasoning, to get the policy logic (access mode, idle timeout, ADR 0020's freshness-confirm
  rule) under test.
- `commitStack.lua`: the Session's stack of FH commits and the bounded newest-first undo over
  it (rollback injected, so testable standalone; ADR 0043).
- `requestFraming.lua` (also the `ready=1` READY-handshake token, docs/adr/0048): parses a request's first line (`STOP` / `LUA <n>` / `LUA_RO <n>` /
  `UNDO <n>` / `VERSION <server-version>`) into a structured form. `LUA_RO` forces the Read-only sandbox
  regardless of the Session's own Access mode (issue #16, used exclusively by
  `describe_project`). `VERSION <server-version>` (issue #45) carries no body: the server's
  version travels in the header line itself, ahead of every actual `LUA`/`LUA_RO` connection.
  See `versionCompare.lua` below and the entry file's own handling of `request.kind ==
  "version"`.
- `runScript.lua`: compiles and runs a submitted script inside the sandbox (guarded by the
  watchdog), returns a JSON-encoded result or error.
- `sandbox.lua`: builds the allowlist `_ENV` a script executes inside.
- `jsonEncode.lua`: hand-rolled JSON encoder (FH's Lua ships none).
- `watchdog.lua`: aborts a script that exceeds an instruction budget, so an accidental
  infinite loop can't hang FH with no recovery path.
- `timeoutDisplay.lua`: pure formatting/conversion/clamping helpers for the Session
  idle-timeout spin-box and its live countdown label (issue #34): minutes-to-seconds
  conversion, `M:SS` formatting, and clamping a spin-box reading to the ticket's stated
  5–120 minute range.
- `versionCompare.lua`: compares this Bridge's version against the server's (issue #45),
  returning `"match"` / `"warn"` / `"block"` (strict major-version-only; inert while this
  project is pre-1.0, since major is `0` on both sides today, see the module's own comment).
  The Bridge's own version isn't hand-duplicated anywhere: `BRIDGE_VERSION` is injected as a
  runtime constant by `scripts/build.lua`/`scripts/bundler.lua`, parsed straight from this
  file's own `@Version` header at build time.
- `sourceHelper.lua`: `fhBridge.createSourceFromTemplate(...)` (issue #18), a read-write-
  only helper that creates a fully populated templated Source record in one call instead of
  hand-assembling the `_SRCT`-link + metafield-shortcut dance every time. Wired into the
  sandbox by `sandbox.lua` alongside the rest of the write API, see
  `docs/superpowers/specs/2026-07-30-createSourceFromTemplate-design.md`. Also exposes
  `fhBridge.citeSource(ptrTarget, sourceIdOrTitle)`, attaching a `SOUR` citation to any target
  item (an INDI/FAM record for a Whole-record citation, or a Fact item) instead of
  hand-assembling `fhCreateItem("SOUR", ...)` + `fhSetValueAsLink`, see
  `docs/adr/0006-cite-every-fact-a-source-supports.md`. Unlike those two,
  `fhBridge.findSources(templateNameOrId, fieldFilters)` (issue #65) is read-only and wired
  into the sandbox for both access modes, alongside `familyHelper.lua`'s members (see that
  entry below). It calls no write primitive, only `familyHelper.getAllDetails` to build each
  result and to scan for citations. It finds every `SOUR` record linked to the given template
  whose populated fields match every `fieldFilters` entry (`{[fieldCode] = matchValue}`):
  case-insensitive substring for Text/Name/Place/Address/URL fields, exact match (against the
  same rendered display text `getAllDetails` already shows) for Enum/Date/Repository fields.
  Which of `fieldFilters` is checked against the source record's own fields vs. its
  citations' fields is decided per field by the template's own `CITN` flag (`FDEF`'s
  "Citation-specific" child, see `gedcom-knowledge-corpus`'s `source-template-fields` entry),
  not something the caller chooses, since a citation-level field is only ever populated
  per-citation, not once for the source as a whole. A citation-level filter matches a
  candidate if *any* of its citations has a matching value. Returns an array of `{source =
  <getAllDetails-shape tree for the SOUR record>, citedBy = array of {tag, qualifiedId} for
  every fact/record across every INDI/FAM in the project that cites it}`. `citedBy` is
  unconditional (present with or without `fieldFilters`), so a caller can see how a template
  is actually used (e.g. "usually cited on `BIRT` plus a dated `OCCU`") without a second
  helper call. It errors on a field code the template doesn't define at all, same validation
  as `createSourceFromTemplate`; a field that's merely unpopulated on a given candidate
  source just fails to match, not an error.
- `factHelper.lua`: `fhBridge.createFact(ptrRecord, sTag, sPlace, dtDate, sAddress, sValue,
  sAge)` (issue #113), a read-write-only helper that creates a Fact on an `INDI`/`FAM` record
  via `fhu.createFact` in one call instead of hand-assembling `fhCreateItem` +
  `fhSetValueAsText`/`Date`/etc. per field. `ptrRecord` accepts a live Item Pointer or a
  qualified id string (e.g. `"I219"`, `"F3"`), same as `familyHelper.lua`'s query helpers,
  but never a bare number, since `createFact` spans both `INDI` and `FAM` and a number alone
  can't disambiguate (same reasoning as `getAllDetails`/`getFactsByTag`, issue #65). Returns
  the new Fact's own live item Pointer, not a `qualifiedId`, so a script can chain straight
  into `fhBridge.citeSource(thatPointer, sourceNameOrId, fields)` to cite it within the same
  `run_lua` call, see `docs/adr/0006-cite-every-fact-a-source-supports.md`. Citing is a
  deliberate separate step; `createFact` itself never touches a Source or citation.
- `sessionLogHelper.lua`: `fhBridge.logActivity(ptrRecord, action, media)` (issue #36; the
  optional `media` param from issue #39), a read-write-only helper that logs a Session's
  record-creating activity into one Research Note (`_RNOT`) per Session. The first call in a
  Session creates a new note titled with a creation timestamp and writes the first log entry
  into it; every subsequent call in the same Session appends a further entry to that same
  note. Each entry's record reference is a live FTF record link (`RichText:AddRecordLink`),
  not plain text. This exploits the Bridge plugin being one continuously-running Lua process
  for a Session's lifetime: a module-level Research Note pointer and RichText buffer persist
  across every `run_lua` call via `require()`'s module caching, and reset on the next Session
  (fresh plugin load). `media` is an optional `{name, location}` table for media the user
  still needs to add by hand once the Session ends. When given, it appends an indented `[ ]
  #ToDo Media to be added <name>` sub-line (plain FTF text, not an interactive checkbox)
  under that entry, with the location in parentheses when one was mentioned. This never
  touches the media file's bytes or the filesystem; the user drags the file into FH
  themselves after the Session ends.
- `sourceDiscoveryHelper.lua`/`mediaHelper.lua`/`mediaFileSystem.lua`/`discoveryUtil.lua`: `fhBridge.findExistingSources`, `findMedia`, `linkMedia`, `auditMedia`, `hashMediaFiles`, `findMediaByContent`. Find existing sources and media (including missing files, unused files in the Media folder and identical-content duplicates) so they are reused, not duplicated. `findExistingSources` searches in time-bounded batches with a resumable cursor, like `findText`. `mediaFileSystem.lua` is the only code that touches the disk, read-only, at paths from media records or the project's Media folder; scripts have no filesystem access. The 20,000-file scan cap limits what is returned, not the work: FH lists the whole Media folder first.
- `noteEditHelper.lua`: `fhBridge.getNote(ptr)`/`fhBridge.editNote(ptr, edits, opts)` edit part of a
  rich-text field (including ones with embedded citations) without losing links, citations,
  tables or Private sections (`[[ ]]`); loss is refused unless named in `opts.allowLoss`.
- `privateSection.lua`: pure `strip(text)`/`contains(text)` for Private sections (`[[ ]]`). While
  the Private level is restricted, the rich-text readers strip them (flagging
  `privateTextRemoved`) and the writers refuse a field holding one.
- `richTextHelper.lua`: `fhBridge.getTftfText(ptr)`/`fhBridge.setTftfText(ptr, text)`
  (issue #107, docs/adr/0025-tftf-full-rewrite-for-mid-document-richtext-edit.md), a safe way
  to edit in the middle of an existing large RichText field (Notes, Source `TEXT`, citation
  `DATA/TEXT`), not just append to the end of it the way `logActivity` above already does
  well. `GetText()`'s own eFTF text uses index-based `<rec=N,...>` tags paired with a
  `tblRecLinks` table; any hand-extension of that table for `SetText`'s eFTF path returns
  `false` silently (issue #106), and `AddText`/`AddRecordLink` on a live object only appends
  to the end. `getTftfText` sidesteps both by resolving every `<rec=N,...>` to a
  self-contained `<rec=QualifiedId,...>` one (tFTF, via `fhGetQualifiedRecordId`), a plain
  string a caller can splice/reorder anywhere with ordinary Lua string operations
  (`string.find(text, anchor, 1, true)` for a literal, non-pattern anchor), and
  `setTftfText` commits the whole thing back in one `SetText(text, true, true)` rewrite,
  which needs no side table at all and so cannot hit the #106 bug. `getTftfText` is a pure
  read (present under both access modes, like `findSources`); `setTftfText` is
  read-write-only. Neither function will touch a field that already has embedded source
  citations: tFTF cannot represent them, and `SetText(..., true, true)` does not error on
  one, it silently discards it (confirmed live). `getTftfText` reports `editable = false`
  with a `reason`, and `setTftfText` re-checks and errors outright rather than risk that
  loss. Editing a citation-bearing field's interior remains an open problem, deliberately out
  of scope here; see docs/adr/0025.
- `candidateHelper.lua`: `fhBridge.findCandidates(criteria, options)`, read-only and wired into both
  access modes. Finds Individuals by combined `name`, `dates` (whole years), `place`, `spouse`,
  `father` and `mother` criteria; each is `match`, `unknown` (no data) or `conflict`, and only a
  conflict eliminates. Place and dates scan every fact on the person and on Families they are a
  spouse in; matches return `matchedFacts`. Name matching is shared with `findByNames`
  (`nameMatch.lua`). People below `all` (Full access) are skipped when any non-name criterion is
  given; `options.requireMatch` drops people whose every criterion is `unknown`. Contract: the module header and the corpus entry.
- `textSearchHelper.lua`: `fhBridge.findText(query, options)`, read-only and wired into both access
  modes. Free-text search of note text (inline and shared Note records), Research Notes, citation
  transcriptions and source titles; one literal case-insensitive phrase per query, a list of queries
  answered in one walk, paged like `findByNames`. Hits on records hidden by the Privacy settings are skipped and
  not counted. Contract: the module header and the corpus entry.
- `personEventsHelper.lua`: `fhBridge.getPersonEvents(ptrIndividual, opts)`, read-only and wired
  into both access modes. Wraps `fhIndGetFactList` and returns one chronological list of the
  person's own, family, witnessed (and, with `opts.timeline`, close relatives') facts, each as
  a plain descriptor with its owner, a `locator` (resolved by `fhBridge.getFactByLocator`),
  principals, notes, citations (with citation-specific template fields) and media, returned as
  `{ entries, scope }` where `scope` echoes the options and counts of hidden entries. Privacy settings
  are applied per entry; the full contract is in the module header and the corpus entry
  `fhbridge-getpersonevents`.
- `witnessRoleHelper.lua`: `fhBridge.getDefinedRoles`/`getUsedRoles` (read-only, both access modes) and
  `fhBridge.addWitnessChecked` (read-write only), wrapping `fhGetFactTypeInfo` and `fhu.addWitness`.
  Contract: the module headers and the `fhbridge-*roles`/`fhbridge-addwitnesschecked` corpus entries.
- `familyHelper.lua`: six read-only query helpers, unlike the three above (each of
  `sourceHelper.lua`/`sessionLogHelper.lua`/`richTextHelper.lua` has at least one
  read-write-only member). Every fh* function this module calls is a read primitive already
  granted in the Read-only half of the sandbox, so `sandbox.lua` wires `env.fhBridge` up with
  these for both access modes, and only *adds* the read-write-only members above on top of
  that same table. `fhBridge.getFamilyGroup(indiPtr, type)` (`type`:
  `"all"`/`"parents"`/`"siblings"`/`"spouses"`/`"children"`, default `"all"`, which includes children) walks every FAMC/FAMS record
  the Individual belongs to and returns an array of `{ relationship, individual, family }`.
  `relationship` is `"father"`/`"mother"`/`"sibling"`/`"spouse"`/`"child"`, and `family` identifies
  which FAMC/FAMS record the relationship came through (so a caller can tell full siblings
  from half-siblings, or one marriage from another, by comparing `.family.id`).
  `fhBridge.getAncestors(indiPtr, maxGenerations, dnaLine)` walks the same FAMC chain
  breadth-first, as far up as `maxGenerations` allows (omit/nil for unlimited), returning an
  array of `{ generation, line, individual, family }`. `line` is an array of
  `"father"`/`"mother"` steps from `indiPtr` down to that ancestor (e.g. `{"mother",
  "father"}` is the maternal grandfather), left unresolved to an English title like
  "grandfather" since that's a presentation choice, not this helper's job. Both dedupe by
  record id (pedigree collapse) and never hand back a raw Item Pointer:
  `individual`/`family` are plain descriptor tables (`id`, `qualifiedId`, plus `name`/`sex`
  for an individual), since jsonEncode.lua cannot encode a pointer at all.
  `fhBridge.getDescendants(indiPtr, maxGenerations, dnaLine)` (issue #64) is the mirror image
  of `getAncestors`: breadth-first walk down every FAMS/CHIL record instead of up
  FAMC/HUSB/WIFE, same optional generation cap and pedigree-collapse dedupe. `line` entries
  are `"son"`/`"daughter"` (read off each step's own SEX, `"child"` if unrecorded) rather
  than `getAncestors`' `"father"`/`"mother"` role labels, since a CHIL item carries no
  equivalent role of its own. Both functions share an optional third argument `dnaLine`
  (`"y-chrom"`/`"mtdna"`/`"blood"`) that filters the result to ancestors/descendants sharing
  that DNA line, or for `"blood"` (issue #78) any blood relation at all, with `indiPtr`, via
  FH's own built-in `DnaShareYChrom`/`DnaShareMtDna`/`DnaBloodRelation` functions
  (`fhCallBuiltInFunction`) rather than this module reimplementing DNA inheritance/relatedness
  rules itself. See `docs/adr/0016-getdescendants-defers-dna-line-logic-to-fh-builtin.md` and
  `docs/adr/0021-blood-relation-filter-shared-by-ancestors-and-descendants.md`.
  `fhBridge.getAllDetails(ptr)` works on any item pointer (a whole record or a single
  field/Fact) and recursively describes it and every child item beneath it as one plain tree
  (`tag`, `id`/`qualifiedId` for record items, `value` for items that store one, `link` for
  link-classed items, a descriptor of the linked record, not the record's own fields, to
  avoid walking back out of the record passed in, and `children`). Richtext fields go through
  `GetPlainText()` rather than raw FTF markup, same reasoning as
  `run-lua-get-plain-text-from-richtext` in the gedcom-knowledge-corpus. Every one of the
  four also accepts a qualified id string (e.g. `"I219"`, exactly the form each
  `.qualifiedId` field above already uses) anywhere it takes a pointer, resolved via
  `MoveToRecordById`, so a script can call e.g.
  `fhBridge.getAllDetails(entry.individual.qualifiedId)` directly on a
  `getFamilyGroup`/`getAncestors`/`getDescendants` result entry, without first re-resolving
  it to a live pointer by hand. `getFamilyGroup`/`getAncestors`/`getDescendants`
  (Individual-only) raise a clear error if the qualified id resolves to a non-`INDI` record
  (e.g. passing a family's `"F13"` by mistake); `getAllDetails` accepts any record type's
  qualified id, matching its own "any record pointer" contract. `fhBridge.findByNames(query,
  exactMatch)` resolves one or a batch of plain-text names in a single call: `query` is a
  name string, or an array of them; `exactMatch` (default `false`, scoped to the whole call)
  switches from substring to exact-whole-word matching. Matching is word-set containment --
  `query` splits on whitespace and every word must independently match, case-insensitive,
  against the `FULL` Data Reference qualifier of any NAME on the record, primary or
  alternative (the resolved complete name, not the raw stored NAME text), so word order never matters: `findByNames("Crabb Issac")` and
  `findByNames("Issac Crabb")` match the same people, and both also match "Robert Henry
  TAUBMAN" for the query "Robert Taubman". Each search's result is `{matches, totalMatches}`
  -- `matches` holds one page (default the top 30) of the ranked entries; the optional third argument `options` (`{limit, offset, approximate}`, `limit` 1-100, default 30; whole-call scope) pages through the rest, and the result also carries `offset` and `hasMore`. `approximate = true` also matches a word with no literal hit by bounded edit distance (1 edit up to 5 letters, 2 above) or Soundex; each match then carries `matchKind` (`literal`, `edit` or `soundex`) and ranks below literal hits. Search spelling variants as extra batch entries (exact-word matches outrank
  substring-only, ties broken by closer overall name length to the query), `totalMatches`
  the true pre-cap count, never a silent slice. Each visible match carries `matchedName` (`{text, alternative}`), the NAME that matched, and a person matching via several NAMEs appears once. Output shape mirrors input shape: a single
  `query` string returns one such object; a list returns an array of them, one per entry,
  position-preserving -- a no-match entry stays in place (empty `matches`, `totalMatches:
  0`) rather than being dropped; note `jsonEncode.lua` sends an empty `matches` over the
  wire as `{}`, not `[]`, since an empty Lua table can't self-report as an array. Any
  blank/whitespace-only query entry errors the whole
  call. Unlike the other five, it doesn't take a pointer/qualified-id argument: it scans
  every Individual record in the project itself (`MoveToFirstRecord("INDI")` +
  `MoveNext()`), once regardless of how many queries are batched in. `fhBridge.getFactsByTag(ptr,
  tags)` filters `ptr`'s own direct children (a record's "1st level", the level a Fact tag
  actually lives at) to just the ones matching `tags`, an exact/case-sensitive FH tag string
  (e.g. `"CENS"`) or an array of them (e.g. `{"BIRT", "DEAT"}`), and returns an array with
  one full `getAllDetails`-shape tree per match, in record order, not deduped, so a repeated
  tag (multiple `CENS` entries across census years, a Rejected + Preferred `BIRT`) is fully
  surfaced rather than collapsed. Works on any record type (`MARR`/`DIV` live on `FAM`
  records), accepts a qualified id string the same as `getAllDetails`, and returns an empty
  array, not an error, when nothing matches; it errors only on a null pointer or a
  missing/malformed `tags` argument (nil, `""`, an empty array, or a non-string entry in the
  array).
- `userModules.lua`: user project modules. Gives every run_lua script a
  `require(name)` that loads `<name>.lua` from `<CI_PROJECT_DATA_FOLDER>\Plugin Data\AI
  Connector\modules\`, then from the user's own `AI Connector\modules\` in FH's per-user
  Plugin Data folder, compiled against the calling script's own sandbox env, plus
  `fhBridge.listModules()`. `require` is attached by `runScript.lua`, which owns the pre-scans;
  `listModules` sits in `sandbox.lua`'s read-only `fhBridge` table with the other members; in
  a Read-only Session it loads each module through the script's `require`, on
  `watchdog.pcallWithBudget` budgets (a tenth of the instruction limit per module, a fifth
  per call), to report what it exports. `bridgeSession.lua` asks
  `userModules.foldersFromFH()` for both folders on each call, and adds the Session's real
  Privacy settings: modules compile against the script's env, so a restricted Session's
  env restriction (ADR 0047) covers them, and describe_project's unfiltered listing then
  lists them by name only. Module text gets runScript's unrecognized-`fh*` and leading-dot
  pre-scans, not the write-name one. See
  `docs/adr/0039-user-project-modules-compile-against-the-calling-sandbox.md`.

`requestFraming.lua`, `runScript.lua`, `sandbox.lua`, `jsonEncode.lua`, `watchdog.lua`,
`timeoutDisplay.lua`, `sourceHelper.lua`, `sessionLogHelper.lua`, `sessionSettings.lua`,
`familyHelper.lua`, `richTextHelper.lua`, `userModules.lua`, and `versionCompare.lua` have
standalone unit tests, in `tests/`
(`*.test.lua`, run with a plain `lua` interpreter, no FH dependency). Keeping tests out
of this folder means every file directly in `bridge/`
is exactly what `scripts/build.lua` bundles into the single installable file (see
`docs/adr/0009-bundle-bridge-plugin-for-install.md`), nothing to filter by name.

Run all of them at once from the repo root:

```bash
npm run test:bridge
```

That is `scripts/run-bridge-tests.mjs`. It discovers `bridge/tests/*.test.lua`, runs each
through a Lua interpreter, and stops at the first failure. It finds the interpreter via
`LUA_BIN`, then `lua` on `PATH`, then `C:\Utils\lua\lua.exe` (where `installer/stage.ps1`
expects it on Windows). To run just one file while working on it:

```bash
lua bridge/tests/sandbox.test.lua
```

`scripts/build.lua` (and its `scripts/bundler.lua` logic) bundle those sibling modules into
`dist/AI Connector.fh_lua`, the single file that actually gets installed (step 1
below), and also parse this file's own `@Version` header to inject a runtime
`BRIDGE_VERSION` constant (issue #45), since the header itself isn't readable by the
plugin's own running code otherwise. Both are build tooling, not part of the plugin itself,
same reason `tests/` is kept out of the top level: `dist/` is generated and gitignored,
rebuilt with `lua bridge/scripts/build.lua`.

`bridgeSession.lua` (the socket/IUP dialog plumbing, moved out of the entry file by issue
#75/docs/adr/0018) has no automatable seam. FH is proprietary and Windows/CrossOver-only.
It's tested manually, inside FH:

## Manual test

1. Build the single-file plugin (`lua bridge/scripts/build.lua` from the repo root, see
   docs/adr/0009-bundle-bridge-plugin-for-install.md) and copy the resulting
   `bridge/dist/AI Connector.fh_lua` into FH's Plugins folder,
   `C:\ProgramData\Calico Pie\Family Historian\Plugins\` on native Windows, or the
   equivalent path under CrossOver's virtual C: drive on Mac.
2. In FH: Tools -> Plugins -> New, open `AI Connector.fh_lua` from that folder, click Run.
   Confirm `fhInitialise`'s save-required prompt (issue #33) fires here, before the Bridge's
   own dialog appears: with unsaved changes in the open project, FH shows its own dialog
   saying saving is required, with OK/Cancel. Click OK and confirm the project is saved
   (check FH's own title bar/modified indicator) and the Bridge dialog then appears as
   normal. Reload the plugin, make another unsaved change, run it again, and this time
   click Cancel, confirming the plugin ends immediately with no Bridge dialog shown at all.
   With no unsaved changes, confirm this prompt is skipped entirely and the Bridge dialog
   appears directly (fhInitialise's documented behavior when there's nothing to save).
3. A small "AI Connector" dialog appears on a light grey background (issue #142) with a
   full-width "Mode" frame holding the Read-only/Read-write selector (Read-only selected by
   default on a machine with no prior settings file, issue #80, see step 3a below for the
   persisted case), and a Start/Stop/Settings.../Exit button row pinned to the bottom edge.
   Click Settings... and confirm the popup opens with an "Idle timeout" frame first ("Stop the session
   after [N] minutes of inactivity", spinnable between 5 and 120, issue #34) above the "Privacy: what the AI assistant can see" frame.
   In that frame, confirm each dropdown lists Full access / Name and sex only / Hidden
   completely, and the Experimental line
   starts with a warning sign (not garbled characters: UTF8MODE is on), with dialogs in FH's
   Property Box font. Confirm "More about
   privacy settings" and the Help button both open the AI Connector Settings help page in
   the browser. Set a level below Full access with Logging unticked, Start, and confirm no
   session log is written and Logging is still unticked after Stop (issue #206).
   Confirm the selector and the spin-box are both clickable/editable, close the popup (OK),
   then click Start. Confirm the selector and Settings... button both grey out (inactive)
   once the Session is running, the status label shows the chosen mode, e.g. "Listening on
   127.0.0.1:8734 (read-only)", and a "Time left: M:SS" label appears beside the buttons and
   counts down once per second. Confirm the full text is visible,
   not clipped to a couple of characters (the label is created with an empty title, so it
   needs an explicit `expand="HORIZONTAL"`, same fix as `lblStatus`, or it maps too narrow
   for the text set into it later). Click Stop and confirm the selector
   and Settings... button both become active again, and the "Time left" label clears. Select
   Read-write, click Start again, and confirm the status label now shows "(read-write)".
   Sandbox behavior is unchanged either way this stage, so only the label/lock differs.
   Click Stop.
3a. Settings persistence (issue #80): with the dialog still open from step 3 (Read-write/
   a non-default idle-timeout minutes last used), close the plugin (window X, no Session
   running so no confirm prompt) and reload it (Tools -> Plugins -> Run again). Confirm the
   Access-mode selector and (via Settings...) the idle-timeout spin-box both reopen with the
   same values you left them on, not reset to Read-only/15. Change the idle-timeout to a
   different in-range value in the Settings popup without clicking Start, then reload again. Confirm that unsaved change was *not*
   persisted (settings are only saved on a successful Start, per issue #80's ticket), i.e.
   the dialog still shows the value from the last successful Start. Then click Start with
   the new value, Stop, reload, confirming it now sticks.
   Click Stop.
4. Resize: drag the dialog wider and taller. Confirm the status label's text isn't
   truncated at the new width, and that the Start/Stop buttons stay pinned to the bottom
   of the dialog rather than floating in the middle. Try shrinking it back down and
   confirm it stops shrinking while the buttons are still fully visible (the MINSIZE
   floor) instead of letting them go off-screen (issue #12).
4a. Several instances (issue #218): open a second Family Historian window with a different
   project, load the AI Connector there too, and Start both. Confirm the first says
   "Listening on 127.0.0.1:8734" and the second "127.0.0.1:8735". Ask Claude to call
   `describe_project` with no `project`: it should return `openProjects` listing both, with
   their ports and Access modes. Call `run_lua` with `project` set to each name in turn and
   confirm each answers from its own project; without `project` it refuses and lists both.
   Stop the first: `run_lua` with no `project` now goes to the second. Stop both.
   Same file: open the first window's project in a third window too and load the AI Connector
   there. With the first Started in Read-write, select Read-write in the third and Start it.
   Its dialog must show read-only, with "Read-only: the AI Connector on port 8734 is editing
   this file too." on a line of its own, unclipped, and a `run_lua` write to it (project
   `"<name>@<port>"`) must fail with that reason in the result. Stop all.
   The terminal checks below assume a single instance on 8734.
4b. Write reservations (issue #217, ADR 0055): Start one AI Connector in Read-write and
   connect two assistants to it (for example Claude Desktop and Claude Code, or two Claude
   Desktop windows). With only the first connected, confirm a write works as before and the
   dialog shows no "Assistants:" line. Have the first make a write; within 2 minutes have the
   second call `describe_project`. Confirm the dialog shows "Assistants: ... <first> holds
   writing: work in progress", the Session note gains a "writing held for <first> ..." entry,
   and a write from the second is refused, naming the first. Confirm the first's next result
   says the other joined and to release. Have the first call `write_reservation` with action
   "release": the note gains "<first> released writing ...", and a write from the second is
   now refused with "writing needs the reservation". Have the second reserve with a job, write,
   then try `undo_commits` from the first: refused, as the newest commit is the second's.
   Leave the second silent for 5 minutes: the note gains "... write reservation was
   interrupted ...: no request from ... for 5 minutes". Reserve again, click Stop, and confirm
   an interrupted entry with "the Session stopped". Then `undo_commits` over the Commits on
   both sides of those entries and confirm the note's reservation lines come back after the
   undo.
4c. Reservation tokens (issue #222): with two assistants connected, have the first reserve and
   note the `reservation` token in its result. A first-assistant write without the token is
   refused and told to pass it; with it, it works. Start a second conversation under the same
   assistant name (for example a second Codex session with the same `FH_ASSISTANT_NAME`): its
   write is refused, and the first's reservation stays with the first. Restart the first's
   server (quit and reopen its app), then write passing the same token: the note gains
   "<first> restarted and kept writing", and the write goes through.
5. From a terminal, send a trivial script and confirm the JSON comes back correctly:
   ```bash
   python3 -c "
   import socket
   script = b'return {ok=true, echoed=42}'
   s = socket.create_connection(('127.0.0.1', 8734), timeout=5)
   s.sendall(('LUA %d\n' % len(script)).encode() + script)
   s.shutdown(socket.SHUT_WR)
   print(s.recv(4096).decode())
   s.close()
   "
   ```
   Expected output: `{"ok":true,"echoed":42}`
6. Try a script that errors, and confirm it comes back as a JSON error instead of
   crashing the Session (the dialog should still show "Listening..." afterward):
   ```bash
   python3 -c "
   import socket
   script = b\"error('deliberate test failure')\"
   s = socket.create_connection(('127.0.0.1', 8734), timeout=5)
   s.sendall(('LUA %d\n' % len(script)).encode() + script)
   s.shutdown(socket.SHUT_WR)
   print(s.recv(4096).decode())
   s.close()
   "
   ```
   Expected output: a JSON object containing `"error"` and `"deliberate test failure"`.
7. Try a deliberately runaway script and confirm the watchdog aborts it, the dialog
   should stay responsive, and this should return within a few seconds rather than
   hanging FH:
   ```bash
   python3 -c "
   import socket
   script = b'while true do end'
   s = socket.create_connection(('127.0.0.1', 8734), timeout=15)
   s.sendall(('LUA %d\n' % len(script)).encode() + script)
   s.shutdown(socket.SHUT_WR)
   print(s.recv(4096).decode())
   s.close()
   "
   ```
   Expected output: a JSON object containing `"error"` and `"instruction limit"`.
8. Click Stop (or send `STOP\n` the same way as the prototype's original test). FH
   should become interactive again immediately.
9. Idle-timeout auto-Stop and countdown (issue #34): the spin-box enforces a 5–120 minute
   range with no override in the UI, so for a fast test, temporarily lower
   `timeoutDisplay.MIN_MINUTES` (e.g. to `1`), copy the modified `timeoutDisplay.lua`
   alongside the rest of `bridge/`'s files, reload the plugin, set the spin-box (Settings...
   popup) to its new minimum, click Start, then leave the Session idle (no request sent). Confirm the
   "Time left" label counts down to "0:00" and the dialog then auto-returns to "Not
   listening." with the selector and Settings... button both clickable again, with no request sent
   and without clicking Stop. Restore `timeoutDisplay.MIN_MINUTES` to `5` afterward (and
   re-run `lua bridge/tests/timeoutDisplay.test.lua` to confirm the restored value still
   passes its assertions).
10. FH read allowlist: with a real FH project open and a Session started (read-only),
   confirm `fhu.records("INDI")` and the raw primitives are actually wired up against
   real data. Count every `INDI` record and cross-check against FH's own count (e.g.
   Tools -> Reports, or the project's Individual count shown elsewhere in FH's UI). The
   script below assumes `fhu.records(tag)` is a for-in iterator, per fhUtils' own docs
   (this repo doesn't bundle fhUtils, it ships with every FH install, see issue #1's
   "fhUtils dependency" note); adjust the loop shape if that's wrong:
   ```bash
   python3 -c "
   import socket
   script = b'local n = 0; for indi in fhu.records(\"INDI\") do n = n + 1 end; return n'
   s = socket.create_connection(('127.0.0.1', 8734), timeout=15)
   s.sendall(('LUA %d\n' % len(script)).encode() + script)
   s.shutdown(socket.SHUT_WR)
   print(s.recv(4096).decode())
   s.close()
   "
   ```
   Expected output: a bare number matching FH's own count of Individuals in the open
   project.
11. FH write allowlist (issue #14): with a real FH project open, select Read-write, click
   Start, then create an Individual and set a field on it, confirming the change lands in
   the open project (check FH's own tree/Individual list after the script runs):
   ```bash
   python3 -c "
   import socket
   script = b'''
   local ptr = fhCreateItem(nil, \"INDI\")
   fhSetValueAsText(ptr, \"NAME\", \"Test /Person/\")
   return fhGetItemText(ptr, \"~\")
   '''
   s = socket.create_connection(('127.0.0.1', 8734), timeout=15)
   s.sendall(('LUA %d\n' % len(script)).encode() + script)
   s.shutdown(socket.SHUT_WR)
   print(s.recv(4096).decode())
   s.close()
   "
   ```
   Expected output: a JSON string, and a new Individual named "Test /Person/" visible in
   FH once you look at the project (undo with Ctrl-Z to clean up, see CONTEXT.md "FH
   auto-undo"). If the Records Window or a diagram showing this record is visible
   on-screen at the time, confirm it reflects the new record without you having to click
   or switch windows yourself, that's `fhUpdateDisplay()` (issue #33) firing right after
   the response is sent. Then repeat with Read-only selected instead and confirm the same
   script now fails with a JSON error calling a nil value (`fhCreateItem` absent).
12. `describe_project` forced Read-only (issue #16): with a Read-write Session started,
   send a `LUA_RO` request directly (this is what `describeProjectTool.ts` sends) and
   confirm it still cannot reach a write function, even though the Session itself is
   Read-write:
   ```bash
   python3 -c "
   import socket
   script = b'return fhCreateItem'
   s = socket.create_connection(('127.0.0.1', 8734), timeout=5)
   s.sendall(('LUA_RO %d\n' % len(script)).encode() + script)
   s.shutdown(socket.SHUT_WR)
   print(s.recv(4096).decode())
   s.close()
   "
   ```
   Expected output: `null` (`fhCreateItem` is `nil` in the forced Read-only sandbox).
   Confirm a plain `LUA` request in the same Read-write Session returns something other
   than `null` for the same script, proving the two forms genuinely differ.
13. `fhBridge.createSourceFromTemplate` (issue #18): with a real FH project open that has a
   Source Template you can use (the example below uses "Civil Registration Certificate"
   with a "Type" field, per the "Civil Registration Certificate" template used for source
   #41 in this project, substitute a template name and field code/value that actually
   exist in your own project's Source Templates otherwise), select Read-write, click Start:
   ```bash
   python3 -c "
   import socket
   script = b'''
   local result = fhBridge.createSourceFromTemplate(\"Civil Registration Certificate\", { Type = \"Birth\" }, \"Test transcription\")
   return result
   '''
   s = socket.create_connection(('127.0.0.1', 8734), timeout=15)
   s.sendall(('LUA %d\n' % len(script)).encode() + script)
   s.shutdown(socket.SHUT_WR)
   print(s.recv(4096).decode())
   s.close()
   "
   ```
   Expected output: a JSON object with `id` and `title`. Confirm in FH's own UI that a new
   Source record now exists, linked to the chosen template, with its `Type` field set to
   "Birth", a "Text from Source" of "Test transcription", and an auto-generated title
   (undo with Ctrl-Z to clean up, see CONTEXT.md "FH auto-undo"). Then repeat with
   Read-only selected instead and confirm the same script now fails calling `fhBridge` as
   nil, the same way any other write attempt does (step 11's negative case).
14. `fhBridge.citeSource` (issue #18 follow-up, ADR 0006): with a real FH project open that
   has at least one Source record (the example below cites Source #41 in this project's own
   tree, substitute a Source record id/title that actually exists in yours), select
   Read-write, click Start:
   ```bash
   python3 -c "
   import socket
   script = b'''
   local p = fhNewItemPtr()
   p:MoveToFirstRecord(\"INDI\")
   while p:IsNotNull() and fhGetRecordId(p) ~= 124 do p:MoveNext() end
   fhBridge.citeSource(p, 41)
   return \"ok\"
   '''
   s = socket.create_connection(('127.0.0.1', 8734), timeout=15)
   s.sendall(('LUA %d\n' % len(script)).encode() + script)
   s.shutdown(socket.SHUT_WR)
   print(s.recv(4096).decode())
   s.close()
   "
   ```
   Expected output: `"ok"`. Confirm in FH's own UI that the Individual now has a new
   Whole-record source citation to the chosen Source (undo with Ctrl-Z to clean up). Then
   repeat with Read-only selected instead and confirm the same script now fails calling
   `fhBridge` as nil (step 11's negative case).
15. Write-mode error handling / FH auto-undo (issues #15, #19, ADR 0005): with a real FH
   project open, select Read-write, click Start:
   ```bash
   python3 -c "
   import socket
   script = b'''
   fhu.createIndi(\"ZZ_MANUAL_TEST_ROLLBACK\", \"Male\")
   error(\"deliberate error after write, manual test\")
   '''
   s = socket.create_connection(('127.0.0.1', 8734), timeout=15)
   s.sendall(('LUA %d\n' % len(script)).encode() + script)
   s.shutdown(socket.SHUT_WR)
   print(s.recv(4096).decode())
   s.close()
   "
   ```
   Expected output: a JSON error object containing `"writeSessionRolledBack":true`. FH
   should then pop its own "Plugin Error" dialog naming the same error, asking "Do you
   wish to rollback (i.e. undo) all changes to data records made by this plugin?", click
   Yes and confirm the new Individual is gone. The Bridge Session ends as part of this (the
   dialog closes, the socket stops listening), reopen the plugin via Tools -> Plugins and
   click Start again before the next step.

   Negative case (nothing written before the error): same setup, but a script that never
   calls a write function first,
   ```bash
   python3 -c "
   import socket
   script = b'error(\"boom, nothing written first\")'
   s = socket.create_connection(('127.0.0.1', 8734), timeout=15)
   s.sendall(('LUA %d\n' % len(script)).encode() + script)
   s.shutdown(socket.SHUT_WR)
   print(s.recv(4096).decode())
   s.close()
   "
   ```
   Expected output: a plain JSON error object with no `writeSessionRolledBack` field, no
   FH dialog, and the Session still listening afterward. Send a trivial script (step 5)
   again on the same Session to confirm it's still up.

   Read-only case: repeat the first script (the one that calls `fhu.createIndi`) with
   Read-only selected instead of Read-write. Expected output: a JSON error calling
   `fhu.createIndi` as nil (step 11's negative case). `fhu`'s write methods are gated the
   same way the raw write primitives are, so nothing is ever written and there's nothing
   for FH to roll back.
16. `fhBridge.logActivity` (issue #36): with a real FH project open, select Read-write,
   click Start:
   ```bash
   python3 -c "
   import socket
   script = b'''
   local p = fhNewItemPtr()
   p:MoveToFirstRecord(\"INDI\")
   fhBridge.logActivity(p, \"created\")
   fhBridge.logActivity(p, \"fact added Birth\")
   return \"ok\"
   '''
   s = socket.create_connection(('127.0.0.1', 8734), timeout=15)
   s.sendall(('LUA %d\n' % len(script)).encode() + script)
   s.shutdown(socket.SHUT_WR)
   print(s.recv(4096).decode())
   s.close()
   "
   ```
   Expected output: `"ok"`. Confirm in FH's own UI that exactly one new Research Note
   record now exists (View -> Research Notes), titled with a creation timestamp, containing
   two log entries, each with a working, clickable link to the Individual record (undo with
   Ctrl-Z to clean up). Send a third `fhBridge.logActivity` call on the same Session and
   confirm it appends a third entry to the SAME note rather than creating another one. Stop
   the Session, click Start again (a new Session), and send one more `fhBridge.logActivity`
   call: confirm this creates a second, separate Research Note rather than appending to the
   first Session's note. Then repeat with Read-only selected instead and confirm the same
   script now fails calling `fhBridge` as nil (step 11's negative case).
17. `fhBridge.logActivity`'s optional `media` param (issue #39): on a Read-write Session,
   send `fhBridge.logActivity(p, "fact added Birth", {name = "bc-nellie.jpg"})`. Confirm the
   note gets a new entry with an indented `[ ] #ToDo Media to be added bc-nellie.jpg`
   sub-line directly under it. Send another call with
   `{name = "cert.jpg", location = "family archive box"}` and confirm that sub-line reads
   `[ ] #ToDo Media to be added cert.jpg (family archive box)`. Send a plain two-argument
   call again and confirm it appends an entry with no sub-line at all.
18. Version mismatch reporting (issue #45): click Start, then send a `VERSION` request
   claiming a different server version than the Bridge's own, and confirm the reply and the
   dialog both reflect it:
   ```bash
   python3 -c "
   import socket
   s = socket.create_connection(('127.0.0.1', 8734), timeout=5)
   s.sendall(b'VERSION 0.0.1\n')
   s.shutdown(socket.SHUT_WR)
   print(s.recv(4096).decode())
   s.close()
   "
   ```
   Expected output: a JSON object `{"version": "<the Bridge's actual version>"}`. Confirm
   the dialog's status label now also shows a "Version mismatch" line. Then send a trivial
   script (step 5) on the same Session and confirm the mismatch line is *still* shown
   alongside the normal "Last request handled at ..." line, it must not vanish the moment
   the next ordinary request is handled. Finally, send another `VERSION` request that
   matches the Bridge's own version (check the dialog title bar/`@Version` header for the
   exact string, or just send the same one back) and confirm the mismatch line disappears
   from the next status update.
19. `fhBridge.getFamilyGroup`/`getAllDetails`/`getAncestors`/`findByNames`/`getFactsByTag`
   (familyHelper.lua): with a real FH project open, select **Read-only** (not Read-write,
   the point of this step is that these five work without the write gate), click Start:
   ```bash
   python3 -c "
   import socket
   script = b'''
   local p = fhNewItemPtr()
   p:MoveToFirstRecord(\"INDI\")
   return {
     group = fhBridge.getFamilyGroup(p, \"all\"),
     details = fhBridge.getAllDetails(p),
     ancestors = fhBridge.getAncestors(p, 3),
     byName = fhBridge.findByNames(fhGetItemText(p, \"~.NAME:FULL\")),
     byTag = fhBridge.getFactsByTag(p, {\"BIRT\", \"CENS\"}),
   }
   '''
   s = socket.create_connection(('127.0.0.1', 8734), timeout=15)
   s.sendall(('LUA %d\n' % len(script)).encode() + script)
   s.shutdown(socket.SHUT_WR)
   print(s.recv(65536).decode())
   s.close()
   "
   ```
   Expected output: a JSON object with `group` (an array of `{relationship, individual,
   family}` entries for the first Individual's parents/siblings/spouses/children, cross-check
   names/relationships against FH's own Family view for that person), `details` (a nested
   tree with the record's own `tag`/`id`/`qualifiedId` and a `children` array covering
   every field FH's own Property Box shows for that person), `ancestors` (an array of
   `{generation, line, individual, family}` entries no deeper than generation 3), `byName`
   (an array of `{id, qualifiedId, name, sex}` entries, every Individual whose given
   name(s) contain the first Individual's own given name(s); confirm the first Individual
   itself is in the list, and cross-check the count against FH's own Find dialog searching
   that same forename), and `byTag` (an array of full detail trees, one per `BIRT`/`CENS`
   fact recorded directly on that first Individual, cross-check the count and each entry's
   `DATE`/`PLAC` children against FH's own Facts tab for that person; an Individual with no
   census facts recorded should still get a valid, non-error result covering just their
   `BIRT`, or `[]` if they have neither). Confirm nothing in the project changed (these are
   read-only). Then repeat with Read-write selected instead and confirm the same script
   still succeeds with the same shape of result, unlike
   `fhBridge.createSourceFromTemplate`/`citeSource`/`logActivity`, these five are not
   gated to Read-write.
20. `fhBridge.createFact` (issue #113, docs/adr/0030): with a real FH project open, select
   Read-write, click Start:
   ```bash
   python3 -c "
   import socket
   script = b'''
   local p = fhNewItemPtr()
   p:MoveToFirstRecord(\"INDI\")
   local fact = fhBridge.createFact(p, \"CENS\", \"Someplace\", \"1901\")
   return fhGetTag(fact)
   '''
   s = socket.create_connection(('127.0.0.1', 8734), timeout=15)
   s.sendall(('LUA %d\n' % len(script)).encode() + script)
   s.shutdown(socket.SHUT_WR)
   print(s.recv(4096).decode())
   s.close()
   "
   ```
   `dtDate` accepts a plain string (`"1901"`), a pre-built `fhNewDate(...)` object, or the
   `{year=, month=, day=[, subtype=]}` table shorthand, all three resolved via
   `familyHelper.resolveDate` (docs/adr/0030) before `fhu.createFact` ever runs, so an
   unrecognized string (e.g. `"not a date"`) rejects cleanly up front rather than creating the
   Fact item first and only failing on the `DATE` subfield write.
   Expected output: `"CENS"`. Confirm in FH's own UI that the first Individual now has a new
   Census fact with Place "Someplace" and Date "1901" (undo with Ctrl-Z to clean up). Then
   repeat with a qualified id string in place of the live pointer (e.g.
   `fhBridge.createFact("I1", "CENS", "Someplace", "1901")`, substituting a real qualified id
   from your project) and confirm it creates the fact the same way. Then repeat with
   Read-only selected instead and confirm the same script now fails calling `fhBridge` as nil
   (step 11's negative case).
