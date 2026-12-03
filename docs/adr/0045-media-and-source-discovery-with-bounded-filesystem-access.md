# Media and source discovery helpers; bounded read-only filesystem access

Issue #162. No helper could answer "does this source or media file already exist, and where
is it used?", so duplicates accumulated. The same issue pulled in disk diagnostics
(osTicket 338930) that #28 had deferred.

Decisions:

1. **`run_lua` helpers only, no new MCP tool:** `fhBridge.findExistingSources`,
   `findMedia`, `linkMedia`, `auditMedia`, `hashMediaFiles`, `findMediaByContent`. All but
   `linkMedia` are read-only and wired into both access modes.
2. **Source search** is one literal phrase, case-insensitive, over title, every populated
   Text/URL template field on the source and its citations (not tied to a template), and
   repository name. Identifiers (archive references, URLs) are normalised before matching;
   no fuzzy title matching. `options.citedBy` restricts to sources cited by a person, fact
   or family and works without a query. Results carry each source's citations with owner,
   page/detail and media.
3. **Media search** matches filename, path and title, same paging as `findText`; no query
   lists every media record. Results give files and everything the record is linked to.
   `checkFiles = true` adds a `fileStatus`.
4. **`linkMedia(ptrTarget, mediaId)`** links an existing media record to a person, fact,
   citation or source; already linked is a reported no-op. It never creates records or
   touches files.
5. **Bounded filesystem access, helper-side only.** Raw scripts stay barred from the
   filesystem (sandbox exclusion list unchanged). Helpers call `fhFileUtils.fileExists` and
   `getFolderContents` host-side. Callers pass no paths: only paths stored on media records,
   and the project's media folder, are touched. This narrows ADR 0010's "never reads or
   writes media bytes" and the #28 exclusion policy; neither is removed.
6. **`auditMedia(options)`** returns `{summary, missing, unreferenced}`, each paged. Missing
   = no file of the record exists (absolute, or relative to the media folder). Unreferenced =
   file under the media folder no record points at. Paths compare normalised (case-insensitive
   on Windows, slash style ignored); `Thumbs.db`, `desktop.ini`, dot-files ignored. URL or
   other non-local media is reported by `kind`, not counted missing. Scan capped at 20,000
   files with `truncated`. `sizes = true` adds sizes. Missing entries name the record and its
   links; unreferenced entries give folder, name, size, modified and a `looksLikeRecord`
   hint for a likely renamed or moved file.
7. **Hashing.** `hashMediaFiles(refs, options)` returns `{path, size, md5}` for a media
   record id or an unreferenced file as `auditMedia` returned it; never a free-form path.
   25 MB and 20 files per call, over-limit reported `skipped`. `findMediaByContent(ref)`
   pre-filters by size then hashes only same-size candidates. `auditMedia` never hashes.
   Pure-Lua MD5 speed and `io.open` availability are verified live before implementation;
   the cap follows the `run_lua` timeout.
8. **Visibility.** Media linked only to Excluded or hidden people is omitted from results,
   with the omitted count in the summary. Unreferenced files are always listed. `linkMedia`
   refuses an Excluded owner.

Rejected: a new MCP tool; caller-supplied paths; fuzzy title matching; hashing during every
audit; widening the raw-script filesystem exclusions.
