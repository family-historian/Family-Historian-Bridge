---
status: accepted
---

# The AI Connector picks a port from a range, and the Bridge finds it by VERSION

Family Historian can run more than one instance, each with its own project open. Each
instance can run its own AI Connector, with its own Session, Access mode, Privacy settings,
commits and Session log. With one fixed port (8734), only one of them could listen at a time.

Decided:

- At Start, the AI Connector binds the first free port of 8734–8743 (`bridge/portRange.lua`).
  "Failed to bind" appears only when all ten are taken. It binds without `reuseaddr`: with
  it, Windows lets a second socket bind a port another socket already listens on, so the
  second instance would share 8734 instead of moving on.
- The `VERSION` reply also carries `project` (`CI_PROJECT_NAME`) and `port`.
- Before every request, the Family Historian Bridge sends `VERSION` to all ten ports at once
  (`server/src/bridgeDiscovery.ts`). On localhost a closed port refuses at once: a scan of
  ten closed ports measured about 0.25 ms. Nothing is cached: an instance can close and another start between two calls,
  so a remembered port could now belong to another project.
- Every tool that talks to the AI Connector takes an optional `project`: the name
  `describe_project` reports, or `name@port` when two instances have the same project open.
  - One instance running: it is used, as before. A `project` that doesn't match it is an error.
  - Several running and no `project`: an error that lists each one (name, port, Access mode),
    so a write can never land in the wrong project by default. `describe_project` returns
    that list as its result instead of an error.
  - An AI Connector running a script doesn't answer until it finishes. The first pass waits
    2 seconds per port. A port that hasn't answered by then is busy. A named project that
    matches exactly one instance that did answer is used without waiting. With no project
    named, one answering instance plus a busy one is a refusal that names the busy port. Otherwise
    the busy ports get the full timeout, so a single slow instance behaves as before. A
    busy port could hold a second copy of the named project; `name@port` rules that out.
  - Any other failure on a port fails the call. The install tools never fall back to the
    default port after one.
- Two instances with the same file open must never both edit it: each would save over the
  other's changes. At Start, the AI Connector sends `PEER` to the other ports in the range and
  compares each reply's `CI_GEDCOM_FILE` with its own (case and slashes ignored). On a match,
  or when an AI Connector accepts but doesn't answer within 3 seconds, the Session is read-only
  whatever the toggle says. The dialog shows why. The `VERSION` reply carries the reason as
  `readOnlyReason`, which the Bridge adds to every tool result. The one that Started first
  keeps its Access mode.
- Scans don't wait for a refusal. On Windows a closed localhost port takes about 2 seconds to
  refuse, but a listener accepts in milliseconds even when busy. The Bridge treats a port
  not connected within 250 ms as empty, and the AI Connector does the same after 150 ms.
- Copying between projects is a read from one in a `run_lua` call and a write to the other in
  another. Each call obeys its own instance's Access mode and Privacy settings.

This extends ADR 0013 (the `VERSION` exchange now also locates the instance) and ADR 0048
(the request that follows goes to the port the exchange found).

## Consequences

- One AI Connector with one assistant behaves exactly as before: port 8734, no `project`.
- After Stop and Start, an instance may come back on a different port, since the old one can
  still be held briefly without `reuseaddr`. The scan finds it wherever it is.
- An AI Connector older than this still binds 8734 with `reuseaddr`, and its `VERSION` reply
  has no `project`. The version check refuses it anyway.
