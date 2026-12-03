# Edit notes by eFTF passthrough, with explicit loss

Issue #163. `getTftfText`/`setTftfText` (ADR 0025) refuse any rich-text field with an
embedded citation, so a note with a citation could not be edited at all.

Finding (sample project, FH 8.0.6, separate `run_lua` calls): an eFTF round-trip --
`GetText()` then `SetText(text, bRich, false, tblRecLinks, tblCitations)` -- preserved person
links, embedded and non-embedded citations, duplicate citations to one source, web links,
tables, bullets and `[[private]]` spans. Extending `tblRecLinks` with a new person, and
`tblCitations` with a new citation item, both persisted when the added entry resolved. This
contradicts ADR 0025's "hand-extension returns false silently"; re-test on other FH versions.

Decisions:

1. **`fhBridge.getNote` / `fhBridge.editNote` are `run_lua` helpers only.** No new MCP tool;
   the caller logs. `getTftfText`, `setTftfText` and `setNote` stay, and their citation
   refusals point at the new helpers.
2. **Edit text uses stable markers, not table indices.** People: `<rec=I1,"Name",auto>`
   (one form, new or existing). Citations: `<existingCit=S2>` on read, repeats numbered
   `S2#2`, `S2#3`; `<addCit=S7>` or `<addCit=S7,"p. 12">` to insert. Only a page /
   where-within-source detail is supported; richer detail uses `citeSource`.
3. **Operations** are `replace`, `insertBefore`, `insertAfter`, `append`, `remove`, with
   literal anchors that must match exactly once. All-or-nothing.
4. **Loss is refused and named.** An edit that would drop a person link or embedded citation
   changes nothing and names each item. `allowLoss = {"cit:S2#2", ...}` overrides one item
   at a time; there is no blanket override.
5. **An allowed citation removal deletes it.** Dropping a citation from the table makes FH
   delete its `SOUR` child too (live-verified; the earlier "ghost child" finding applied only
   to removing marker text while keeping the table entry). The helper rebuilds the table
   without it and renumbers markers; reported as `citations.removed`. Non-embedded
   citations are unaffected.
6. **Non-embedded citations are never touched** and are reported separately.
7. **A new citation to a source that does not resolve is refused.** FH accepts the bad link
   silently and leaves a dead marker plus an orphan `SOUR` child.
8. **Write is verified.** The field is re-read and its link and citation lists compared with
   the expected result; a mismatch errors and rolls the call back.
9. **Visibility.** Refuse notes owned by an Excluded person, links to anyone below `all`,
   and any edit to a note containing `[[private]]` text while Private visibility is
   restricted (a restricted read hides those spans, so writing back would delete them).

Rejected: widening `setTftfText` (tFTF cannot represent citations); a blanket `allowLoss`;
keeping a dropped citation as a non-embedded one (FH deletes the child; recreating it would lose its detail); a new MCP tool.
