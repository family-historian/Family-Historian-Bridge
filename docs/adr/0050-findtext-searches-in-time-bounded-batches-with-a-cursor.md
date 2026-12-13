# findText searches in time-bounded batches with a cursor

Issue #193. `findText` walked every item of every record and collected every hit before
paging, so on a project with ~170k records one call hit the instruction limit or the 30 s
client timeout, and a timed-out call left FH busy. Stopping once `offset + limit` hits are
found would not help: a phrase with few hits still walks everything.

## Decision

1. **A call searches for a bounded time, then returns a cursor.** `findText` stops before the
   next record once it has searched about 12 s, the script's own time limit is within 5 s, or
   the helper has used 60% of its instruction limit. It always searches at least one record, so
   each call makes progress. It returns `complete = false` and `nextCursor = {tag, id}`, the
   first record not searched; `options.cursor` resumes there. The walk order is fixed (record
   types in a set order, records in id order), so a cursor stays valid between calls. A record
   deleted in between does not break it: the walk continues from the next higher id.
2. **The cursor is the way to page.** A call also stops before the next record once a query
   has `offset + limit` hits, so `nextCursor` always sits just after the last hit returned and
   following it never skips or repeats a hit. A page holds every hit found past `offset`, so it
   can run past `limit` when its last record holds several hits. `offset` with a cursor errors
   (paging one call's hits by offset was not repeatable: where a call stops depends on the
   clock); `offset` without one skips hits from the project start. `totalMatches` counts that
   call's hits and is a lower bound for the project until `complete` is true. Guidance says
   `complete = false` means the rest has not been searched.
3. **A wall-clock limit of 25 s per script** in the watchdog's count hook (under the 30 s
   client timeout), so a runaway script ends, the Bridge frees FH's thread and the error says
   "took too long". The hook runs between FH API calls, so a single call that itself runs
   longer than the limit cannot be interrupted.

Rejected: stopping only at `offset + limit` hits (does not bound a search with few hits); a cursor
that is an offset into the walk (shifts when records are added or deleted).

`findExistingSources` (#203) uses the same contract: the same stop rules (shared in
`discoveryUtil`), `complete`/`nextCursor = {tag = "SOUR", id}`, and `hasMore` true while a cursor
is pending.
