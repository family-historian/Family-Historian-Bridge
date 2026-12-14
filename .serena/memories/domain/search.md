# Domain — name search vocabulary

- **findByNames** (`bridge/familyHelper.lua`, replaces `searchByName` — ADR 0037): takes
  `query` (a plain-text name string, or an array of them for a batch call) and an optional
  `exactMatch` boolean (whole-call scope, not per-entry; a non-boolean errors, to catch the
  old two-string `searchByName(forename, surname)` habit). Matches via **word-set
  containment**: `query` split on whitespace, every word independently matched
  case-insensitive against `~.NAME:FULL` (substring by default, exact whole-word under
  `exactMatch`), order never significant. Single haystack (`NAME:FULL`), not the old
  `GIVEN_ALL`+`SURNAME` split.
- **Word-set containment**: the match rule above — *every* query word must be found, so a
  returned result always has 100% of query words matched by definition (this is why a
  "count of matched words" ranking signal was rejected as dead weight — it can never
  differ between two results that are in the result set at all).
- **Result shape**: each search's result is `{matches: [...], totalMatches: N}` — `matches`
  one page of the ranked results (`options.limit` default 30, max 100, and `options.offset`; result also carries `offset` and `hasMore`), `totalMatches` the true pre-cap count (never a silent slice,
  same honesty precedent as issue #135's `search_gedcom_knowledge` fix). Output shape
  mirrors input shape — one object for a single `query` string, an array of that shape (one
  per entry, position-preserving, no-match entries kept with empty `matches` and
  `totalMatches: 0`) for a list. Wire note: `jsonEncode.lua` can't mark an empty Lua table
  as an array, so an empty `matches` crosses as `{}`, not `[]` — deliberate, project-wide,
  not a findByNames-specific gap.
- **lifeDates** (issue #138): each match in `matches` carries a `lifeDates` string field
  (e.g. `"1865-1932"`), computed once per match during the same scan via
  `fhCallBuiltInFunction("LifeDates", ptr, "STD")` — local to `findByNames` only, not
  folded into the shared `indiDescriptor` (`getFamilyGroup`/`getAncestors`/
  `getDescendants` output is untouched). Key is omitted entirely, not `""`, when FH has
  nothing to report.
- **Ranking**: exact-word match outranks substring-only match; ties break by closer overall
  `NAME:FULL` length to the query.

- **Approximate spelling** (issue #180, planned): opt-in `options.approximate` on `findByNames`;
  two methods, bounded Damerau-Levenshtein edit distance (1 edit up to 5 letters, 2 above;
  `matchKind = "edit"`, ranked by distance) and Soundex (`matchKind = "soundex"`, ranked last), both
  below literal hits. Similarity is a
  recall aid, never identity. User-supplied spelling variants are just extra batch entries — no
  dedicated parameter.
- **Candidate search** (issue #180, planned): combined criteria (name plus dates, places, spouse,
  parents) live in a separate function, not `findByNames`, which stays name-only.
- **Criterion status**: per criterion a candidate is `match`, `unknown` (the data is absent) or
  `conflict` (present and disagrees). Only `conflict` eliminates; every result reports each
  criterion's status, so missing data is never mistaken for contradicting data.
- **Triggering facts** (issue #180, planned): candidate search scans every fact on the person (plus
  facts of families where they are a spouse) for place/address text and dates; each match returns
  `matchedFacts` (`{tag, date, text}`) so the agent judges the hit itself. Place and date are
  top-level criteria over any fact, not tied to birth/death.
- **Candidate search rules** (issue #180, planned): `date` match = any dated fact overlaps the range, or the
  birth-to-death span does; no dated facts = `unknown`. Date and place may be satisfied by
  different facts; `matchedFacts` flags a fact that hits both. Ranking: name quality, then count of
  `match` (not `unknown`) criteria, then record order. Spouse = any partner; father/mother = HUSB/WIFE
  of any family as a child. People below `all` visibility are skipped when any non-name criterion is
  given (see #147).

- **findText** (issue #181; `bridge/textSearchHelper.lua`): read-only free-text search for
  "where have I recorded this reference?". `query` is a string or array (output mirrors input), at
  least 3 characters after trim. One literal phrase, case-insensitive (accents significant), matched against
  plain text (FTF markup stripped, links reduced to display text). Searches note text (Note records
  and inline NOTE), Research Note records, citation transcriptions and source titles; `options.fields`
  narrows. Names, places, other facts and template fields are not searched; the corpus entry points to
  `findByNames`, `findCandidates`, `findSources`, `getPersonEvents` for those. Result per query: `{matches,
  totalMatches, offset, hasMore}` plus `scope.fields`, paged by `options.{limit, offset}` like
  `findByNames`, stable record-then-field order. A match carries the owning record, `field`,
  `excerpt` (~80 chars around the first hit) and a fact locator when the text sits on a fact.
- **Hidden hit** (issue #181): a hit whose Individual is below `all` visibility, or whose Family has
  any spouse below `all`. Skipped silently and not counted in `totalMatches`, never an error (ADR 0042).
  Shared Note/Research Note records return one match with `linkedFrom` (visible linked owners only),
  skipped if linked owners exist but none are visible, visible if none are linked. A transcription is
  returned once per citation. A note on a witness link (`_SHAR`) to a hidden person is skipped, like the person's own. Source titles are always visible. Private sections (`[[ ]]`) are excluded
  while Private visibility is restricted.
- **Existing-material discovery** (`bridge/sourceDiscoveryHelper.lua`, `bridge/mediaHelper.lua`, issue #162, ADR 0045): `findExistingSources` (phrase over source
  title, populated Text/URL template fields on source and citations, repository; normalised identifiers; `citedBy`; batched with `options.cursor`/`complete`/`nextCursor` via `discoveryUtil.eachRecord`+`newShouldStop`, ADR 0050, #203),
  `findMedia` (filename/path/title; no query lists all; `checkFiles`), `linkMedia` (link an existing media record;
  already-linked is a no-op), `auditMedia` (no `sizes` option: `findMedia checkFiles` returns file sizes; `missing` = no file of a media record exists; `unreferenced` = file under
  the project media folder no record points at; both paged, scan capped at 20,000 files), `hashMediaFiles` and
  `findMediaByContent` (MD5, size-prefiltered, 25 MB/20 files per call). Filesystem access is helper-side only,
  read-only, no caller-supplied paths; raw scripts stay barred.
