# Undo is a dedicated Bridge request over a commit stack

Issue #164. Each read-write `run_lua` call stays its own commit. Reviewable batches are
handled by agent guidance plus a bounded undo, not an open batch or a dry run.

Decisions:

1. **Undo is its own request (`UNDO <n>`, MCP tool `undo_commits`), not reachable from
   `run_lua`.** A script that could roll back its own history would defeat the
   describe-then-confirm contract.
2. **The Bridge keeps a stack of its commits** (`commitStack.lua`), one entry per FH
   commit, and refuses `n` above the user-visible count. FH itself does not stop an
   over-rollback.
3. **Serials are monotonic, the live count drops.** The log note's "(commit N)" never
   reuses an undone number.
4. **The "undone commit N" note entry is its own commit** (kind `undoNote`, generalised to `connectorNote` by ADR 0055). It sits in
   FH's stack, so it is popped by a later undo but never counted or numbered.
5. **FH's remaining-commit return is checked after every rollback step.** A rollback
   cannot be taken back, so a mismatch halts and reports the partial result
   (`incomplete: true`), and no note entry is added on top of uncertain state.
6. **Preview is the agent's description plus user confirmation**, stated in the
   `run_lua` and `undo_commits` descriptions. More than one commit needs a further confirm.

Rejected: an open batch across calls (locks FH state across a conversation); a bridge dry
run (FH has no transactional preview); undoing from inside `run_lua`.
