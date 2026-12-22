---
status: accepted
---

# A rollback first creates a sentinel record, so it can never undo an earlier commit

FH 8's rollback function discards uncommitted changes when there are any. When there are none, it
steps back the newest commit instead. This was confirmed live on FH 8.0.6 (#219). The
sandbox's write tracker arms when a write is *attempted*. So a failed read-write script whose
write never changed the tree has nothing pending, which happens when FH declines the write or
a `pcall` swallows the failure. A bare rollback would then silently undo the previous good
script and the Session log note it created. `logActivity` would fail for the rest of the
Session.

Decided: every Bridge commit and rollback goes through `bridge/fhTransaction.lua`. To discard
a failed script's changes, `discardPending` first creates a scratch NOTE record, so something
is always pending, and then rolls back. The rollback removes the scratch record along with
the script's own changes. A rolled-back record leaves no gap in record ids.
`fhTransaction` also keeps FH's commit count for the plugin load. That count is what both
primitives return, and Stop/Start doesn't reset it. A rollback that still drops the count is
reported as a failure.

If the sentinel can't be created, or the rollback throws or still steps back a commit, the
Bridge falls back to ending the plugin as in ADR 0005, rather than carry on with an
untrustworthy tree.

`undo_commits` steps back commits on purpose and uses `fhTransaction.stepBack`. That reports
the commits left in the current Session, not in the plugin load, so its check against the
Session's own commit list still holds after a Stop/Start.

## Consequences

- After any rollback, `sessionLogHelper` looks the Session's note up again by record id
  instead of trusting its "committed" flag, and starts a new note if the record is gone.
- Each rollback creates and removes one NOTE record. Nothing of it survives in the project.
