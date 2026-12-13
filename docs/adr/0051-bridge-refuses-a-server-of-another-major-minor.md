# The Bridge refuses a server of another major.minor

Issue #205. Supersedes ADR 0049's "plugin newer than the server: warn only".

A newer plugin with an older server ran with a "safe to carry on" note, but the older
server's tool descriptions and guidance describe an older helper API and wire protocol (an
older server may not use the READY handshake, ADR 0048). The plugin could not tell, so it
served requests it might not handle as the server expected.

## Decision

- **The Bridge refuses `LUA` and `UNDO`** when the last `VERSION` request named a server whose
  major.minor differs from its own, in either direction. The error says which side to update.
  The dialog's status label says the same. A match or a fresh Start clears it.
- **`LUA_RO` still runs**, so `describe_project` can report the mismatch and
  `install_fh_plugin` can resolve the Plugins folder.
- **The server refuses a newer plugin up front** (`checkBridgeVersion`) instead of sending a
  request the Bridge would refuse. With `runDespiteOutdated` (`describe_project`) it runs and
  appends a WARNING. `bridgeState.versionStatus` stays `"warn"` for a newer plugin.
- **Patch differences are ignored**, and an unparseable version still only warns, with a note
  that the versions could not be compared.

The Bridge keys the refusal on the most recent `VERSION` request. The server sends one ahead of
every request, so this is the server that sends the next one.
