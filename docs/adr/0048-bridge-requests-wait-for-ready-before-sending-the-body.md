# Bridge requests wait for READY before sending the body

Issue #194. The Bridge serves one connection at a time on FH's thread, so connections that
arrive while a script is running wait in the operating system's accept queue. A server that
sends its whole request as soon as it connects leaves a complete script in that queue. If the
client times out, the Bridge still accepts the connection later and runs the script, so a
write that was reported as timed out can be applied silently.

Decisions:

1. **The body travels only after the Bridge says READY.** Under the handshake the server
   sends the header line alone. Once the Bridge has accepted the connection it replies
   `READY\n`, and only then does the server send the body. A request that stays queued past
   the client's timeout therefore holds only its header. When the Bridge reaches it, sending
   READY or reading the body fails or finds the socket closed, so nothing runs.
2. **Covers every request that runs anything: `LUA`, `LUA_RO` and `UNDO`.** `UNDO` has no
   body, so under the handshake the server sends a one-line go-ahead after READY. `VERSION`
   and `STOP` are unchanged.
3. **Opt-in per request, via a header token.** A handshake request marks its header with a
   token (exact spelling decided during implementation; `requestFraming.parse` must accept
   it together with the existing `assistant=` suffix). A header without the token gets the
   current behaviour, so an older server talking to a newer Bridge still works. The token
   matters because a READY reply sent to an older server would end up at the front of the
   response it parses.
4. **The server uses the handshake only when the Bridge supports it,** which it judges from
   the version returned by the `VERSION` query it already sends before every request
   (ADR 0013). An older Bridge would reject the unknown token.
5. **A stale request is logged, not silently dropped.** When a handshake request's body
   never arrives, the Bridge adds an entry to the session log, so the user can see the
   request was skipped.
6. **The client timeout still covers the whole request, handshake included.** A script that
   starts but runs past the client timeout is a separate problem. The watchdog time limit
   under the client timeout (#193) handles it.

Rejected: a send time in the header with a maximum age (the clocks differ when FH runs in a
VM through an ssh tunnel); checking that the client socket is still open before running
(unclear how reliable that is on Windows/LuaSocket for a connection that sat in the queue,
and it leaves a gap between the check and the run); clearing the queue on Stop alone (the
user would have to notice).
