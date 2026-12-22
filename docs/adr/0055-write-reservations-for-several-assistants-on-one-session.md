---
status: accepted
---

# Write reservations for several assistants on one Session

Several AI assistants (for example Claude and Codex) can use one AI Connector at once. A
job often spans several `run_lua` calls. Without coordination, one assistant's writes can
land between another's calls. Issue #217.

Rule: with one assistant active, nothing is reserved, nothing is blocked, and every tool
behaves as before. With two or more active, writing (a read-write `run_lua`, `undo_commits`)
needs the write reservation.

Decided:

- **Client identity.** Each Family Historian Bridge process makes a random id at start-up
  (`server/src/clientIdentity.ts`). It sends the id as `client=<id>`, with its name as
  `assistant=<name>`, on every `LUA`, `LUA_RO`, `UNDO`, `RESERVE` and `RELEASE` request. It
  sends them only when the `VERSION` reply says `clients: true`, because an older AI
  Connector rejects unknown header tokens. The name alone isn't enough: two Claude Desktop
  windows both report "Claude". `VERSION` itself carries no id. The server sends it to every
  port when it scans (ADR 0054), so a client is registered only by a request it actually
  makes.
- **Clients table** (`bridge/writeReservation.lua`, pure). A client counts as active until it
  has been silent for 10 minutes. Two clients with the same name are numbered, as in
  "Claude (2)". The `VERSION` reply carries `assistants` and `reservation`, so each Bridge
  tells its assistant about the others on its next call: in the tool result's note, and in
  `describe_project`'s `bridgeState.otherAssistants` / `writeReservation`.
- **Successor rule.** A restarted assistant comes back with a new id under the same name,
  and its old id would otherwise count as a second assistant for 10 minutes. A resumed
  subagent does the same, because its inline MCP server starts again. So a client that has
  made no request since a newer client of the same name first appeared is a predecessor.
  It is not active for anyone, its commits block no undo, and its reservation passes to the
  newcomer, which logs the handover. The `VERSION` reply leaves predecessors out and sends
  each client's `baseName`. On a client's first call, which comes before the AI Connector has
  seen it, the Bridge leaves out clients with its own name. Accepted cost: two same-name
  clients running side by side aren't protected from each other until the older one makes
  its next request.
  - Subagents share their parent's MCP connection, so they are one client. A custom subagent
    definition can start its own server inline (`mcpServers` frontmatter); setting
    `FH_ASSISTANT_NAME` in that server's env gives it a distinct name, which wins over
    `run_lua`'s `assistant` argument. Without it, two such servers both report "claude-code"
    (or the same `assistant` name) and the successor rule merges them.
  - Rejected: a persisted id with a takeover (two Claude Code sessions from one install
    would retire each other), and only shortening the windows (the restart problem would
    still last minutes).
- **Reservation.** `write_reservation { action: reserve | release | status, job }` maps to
  the new bodyless `RESERVE` / `RELEASE` requests, framed like `UNDO` (with the same READY
  handshake). `status` needs no request of its own: it reads the `VERSION` reply. There is
  one holder at a time. A second `reserve` fails, naming the holder, its job and its start
  time. `reserve` is refused in a read-only Session.
- **Enforcement before running.** A non-holder's `run_lua` runs under the Read-only sandbox,
  and a write name in its text is refused by the pre-scan, with the reservation's reason. So
  nothing is ever written and nothing needs rolling back. A runtime error in such a script
  (for example from an fhBridge write helper, which the pre-scan doesn't name) carries the
  reason too. `undo_commits` from a non-holder is refused before any rollback.
- **Automatic hold.** When a new client first appears, nobody holds the reservation, and
  another active client has made a Commit within the last 2 minutes, that client is treated
  as mid-job and given an automatic hold (job "work in progress"). The newcomer can read; its
  writes wait. An automatic hold ends after 2 minutes without a request from its holder. An
  explicit reservation ends after 5 minutes. Both also end on release, Stop, idle timeout or
  Exit. When a lease runs out, the end is logged as interrupted. The exception is an
  automatic hold whose holder wrote nothing during it, which is logged as ended.
  - Rejected: warning only (leaves the gap open), and making the newcomer reserve first (its
    reservation would then refuse the first assistant's next write mid-job).
- **Undo steps back only your own Commits.** Each `run` entry on the commit stack is tagged
  with its client id. `undo_commits N` is refused, before any rollback, if any of the newest
  N Commits belongs to another *active* client. The refusal names that client and says how
  many of the newest Commits are the asker's. A Commit from a client that is no longer active
  (for example a restarted Claude Desktop, which gets a new id) doesn't block. So with one
  assistant, undo behaves as before.
- **Logging.** Reservation, release, automatic hold, interruption and end entries go in the
  Session's Research Note, not a separate file. The AI Connector writes them itself, like the
  undo note entry. ADR 0043's `undoNote` commit kind is generalised to `connectorNote`, which
  covers both. Each entry is its own commit, never counted or numbered as an undoable Commit.
  It is popped along with the Commits beneath it and written again afterwards, which keeps the
  commit-count cross-check in step. A failed write goes through `discardPending` (ADR 0053).
  If it can't be discarded safely, the plugin ends. A reservation entry starts the note if
  the Session has none yet.
- **Per instance.** Reservations belong to one AI Connector instance (ADR 0054). With
  several instances, each has its own.

Consequences: a reservation does not make a job atomic: each `run_lua` call is still its own
Commit. The newcomer waits at most 2 minutes after the first assistant's last request, and
its refusal says how long. The holder can hand over sooner with one `release`.
