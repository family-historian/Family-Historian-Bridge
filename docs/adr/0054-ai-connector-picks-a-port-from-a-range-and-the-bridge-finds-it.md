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
  compares each reply's `CI_GEDCOM_FILE` with its own (case and slashes ignored). The Session
  is read-only whatever the toggle says when another copy has the file open in Read-write.
  It is also read-only when an AI Connector accepts but doesn't answer within 3 seconds. The
  dialog shows why. The `VERSION` reply carries the reason as `readOnlyReason`. The Bridge
  adds it to every tool result and to `describe_project`'s `bridgeState`. A copy that is
  itself read-only doesn't block, since it can't edit.
- `VERSION` doesn't count as activity for the idle timeout. Every call sends it to every AI
  Connector, so counting it would keep each idle Session alive while another is in use.
- Scans don't wait for a refusal. On Windows a closed localhost port takes about 2 seconds to
  refuse, but a listener accepts in milliseconds even when busy. The Bridge treats a port
  not connected within 250 ms as empty, and the AI Connector does the same after 150 ms.
- Copying between projects is a read from one in a `run_lua` call and a write to the other in
  another. Each call obeys its own instance's Access mode and Privacy settings.

This extends ADR 0013 (the `VERSION` exchange now also locates the instance) and ADR 0048
(the request that follows goes to the port the exchange found).

## Consequences

- A port that accepts but never answers can't be told apart from an AI Connector busy
  running a script. Both are treated as possibly busy. With no `project` named, a call is then
  refused rather than risk the wrong project. Naming the project gets past it. At Start
  the Session goes read-only, and Stop and Start retries. Some other program that holds a
  port in the range and never answers would therefore need `project` on every call, and would
  keep Sessions read-only.
- Two copies of the same file Started within about 3 seconds of each other can't answer each
  other's `PEER` and both go read-only. Stop one and Start it again.
- One AI Connector with one assistant behaves exactly as before: port 8734, no `project`.
- After Stop and Start, an instance may come back on a different port, since the old one can
  still be held briefly without `reuseaddr`. The scan finds it wherever it is.
- An AI Connector older than this still binds 8734 with `reuseaddr`, and its `VERSION` reply
  has no `project`. The version check refuses it anyway.
