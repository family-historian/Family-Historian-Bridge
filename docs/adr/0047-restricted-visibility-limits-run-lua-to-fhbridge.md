# Restricted Visibility limits run_lua to the fhBridge helpers

Issue #147. Supersedes ADR 0038, which left raw `fh*`/`fhu` calls unfiltered and relied on
a pre-scan (`bulkEnumerationViolation`) that only string-matched the enumeration idiom. An
agent got round a redacted Living person that way.

Decisions:

1. **While either Visibility level is below "all", `sandbox.build` replaces every raw `fh*`
   read and write, and all of `fhu`, with a function that raises "... is unavailable while
   this Session's Private/Living Visibility is restricted".** Writes are blocked too: a raw
   write could copy a hidden person's details into a visible record for a helper to read
   back. The fhBridge read and write helpers are the only way to records.
2. **What stays (`RESTRICTED_FH_GLOBAL_NAMES`):** pointer construction (`fhNewItemPtr`,
   current-selection getters), the date/age/rich-text constructors, and lookups of FH's own
   definitions that never take a record pointer (fact types, data lists, named lists,
   record-type tags and counts, text encoding, FTF encoding, read-only `fhGetFlagTag`/
   `fhGetFactTag`). Helpers take pointers, so scripts must still be able to make them.
   Pointer navigation methods can't be removed (they live on the pointer object) and need
   not be: without a read function a pointer reveals nothing. `fhGetTag`/`fhGetRecordId` are
   blocked, since they reveal which facts and records exist.
3. **The bulk-enumeration pre-scan is removed.** Looping over records to pass each to a
   helper is now safe, and the env enforces what the pre-scan only approximated.
4. **The helpers become the barrier, so they were audited.** `getTftfText` had no
   Visibility check; it, `getNote` and `editNote` now refuse an owner below "all" (Name
   Only shows only the name and sex; `editNote`'s find text could probe content). `findSources`
   leaves hidden owners out of `citedBy` and its citation filters.
   `getFamilyGroup`/`getAncestors`/`getDescendants` refuse an Excluded starting person
   (they listed that person's relatives).
5. **User project modules** compile against the calling env (ADR 0039), so they get the
   same restriction. `describe_project` runs unfiltered (its census needs raw reads), so its
   module listing reports names only, without loading, while the Session is restricted;
   the old switch of helper Visibility during the listing is gone.
6. **Fixed internal scripts** (`describe_project`, `install_fh_plugin`) stay exempt, as
   before: reviewed source, not run_lua text. `describe_project`'s counts include hidden
   records.

Cost, accepted: a restricted Session answers only what the helpers cover. The Settings
dialog still labels the levels Experimental.

Amended (issue #206): ADR 0038's auto-forced Debug logging while restricted is dropped. It was
the fallback record for raw reads ADR 0038 left open; decision 1 closes them, so logging is
the user's choice again. The levels are now called Privacy settings in UI and agent text.
