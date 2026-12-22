---
type: document
subtype: flowchart
title: AI Connector program flow
project: FH MCP Bridge
ai_generated: true
created: 2026-12-18
tags:
  - fh-mcp-bridge
  - flowchart
  - mermaid
---

# AI Connector program flow

Flow of the AI Connector (FH MCP Bridge) as of bridge v2.7.0. Derived from `bridgeSession.lua`, `runScript.lua`, `sessionPolicy.lua`, `server/src/index.ts`, `bridgeClient.ts` and `runLuaTool.ts`.

Four views: the big picture, the Session lifecycle, one request through the poll tick, and the script sandbox.

## 1. Big picture

Two halves on the user's machine, joined by a localhost TCP socket (`127.0.0.1`, the first free port of 8734-8743; one per running FH instance).

```mermaid
flowchart LR
    U([User]) -->|asks a question| C[Claude Desktop]
    C <-->|MCP over stdio| S["MCP server<br/>server/src/index.ts"]
    S -->|"LUA n / LUA_RO n / UNDO n<br/>VERSION v / STOP"| B["Bridge plugin<br/>AI Connector.fh_lua<br/>bridgeSession.lua"]
    B -->|JSON response| S
    B <-->|"fh* API<br/>inside sandbox"| FH[("Open FH project")]
    S -.->|reads| K[("Bundled corpora<br/>FH help + GEDCOM")]
    S -.->|"authors files only,<br/>install_* via Bridge"| F["Plugins / Queries /<br/>Smart Folders"]
```

MCP tools registered by `index.ts`: `run_lua`, `undo_commits`, `describe_project`, `author_fh_plugin`, `install_fh_plugin`, `author_fh_query`, `install_fh_query`, `author_fh_smart_folder`, `install_fh_smart_folder`, the FH help tools, `check_fh_help_updates` (the only one that touches the network) and the GEDCOM knowledge tools.

## 2. Session lifecycle (Bridge plugin in FH)

```mermaid
flowchart TD
    A([User loads AI Connector plugin]) --> B["fhInitialise 8.0.0, save_required<br/>FH asks to save unsaved changes"]
    B -->|Cancel| X1([Plugin ends])
    B -->|OK| C["fhSetStringEncoding UTF-8<br/>require bridgeSession"]
    C --> D["Build dialog<br/>Access mode, idle timeout,<br/>Settings, Start / Stop / Exit"]
    D --> E[iup.MainLoop]
    E --> F{User clicks Start}
    F --> G["portRange.bindFirstFree<br/>127.0.0.1:8734-8743"]
    G -->|all taken| H["Red dialog:<br/>Failed to bind any of ports"]
    H --> E
    G -->|ok| I["Save settings<br/>reset commit stack and version flags<br/>start debug log if enabled<br/>lock widgets, start poll timer"]
    I --> J["Session running<br/>grey to green read-only<br/>or amber read-write"]
    J --> K["timPoll tick<br/>see diagram 3"]
    K --> L{"Idle longer than<br/>idle timeout?"}
    L -->|yes| N
    L -->|no| M{"Stop button,<br/>STOP request,<br/>or fatal write error?"}
    M -->|no| K
    M -->|yes| N["Stop session<br/>close server socket, stop timer<br/>unlock FH, reset dialog"]
    N --> E
    E --> O{Exit or window X}
    O --> P{"Session running and last<br/>request under confirm window?"}
    P -->|yes| Q["Confirm dialog"]
    Q -->|cancel| E
    Q -->|ok| R
    P -->|no| R([Close dialog, plugin ends])
    R --> S{"Pending rethrow<br/>from a failed write?"}
    S -->|yes| T["Re-raise error at top level<br/>so FH auto-undo can fire"]
    S -->|no| U([Done])
```

## 3. One request through the poll tick

Every tick of `timPoll:action_cb`, plus the server side that produces the request.

```mermaid
flowchart TD
    subgraph SRV["MCP server side"]
        T1["Claude calls run_lua script"] --> T2["resolveAssistantName"]
        T2 --> T3["runVersionCheckedScript"]
        T3 --> T4["VERSION v on its own connection"]
        T4 --> T5["Send LUA n ready=1 header<br/>wait for READY, then send script body"]
    end

    subgraph BR["Bridge timPoll tick"]
        P0["Idle check, update countdown label"] --> P1{"server:accept<br/>pending client?"}
        P1 -->|no| PEND([Return, wait for next tick])
        P1 -->|yes| P2["settimeout 5s, read header line"]
        P2 --> P3{"requestFraming.parse"}
        P3 -->|malformed| PE1["Reply error:<br/>expected STOP or LUA n<br/>idle timer NOT reset"]
        P3 -->|STOP| PS["Reply STOPPING<br/>run Stop"]
        P3 -->|VERSION| PV["Reply version, access mode,<br/>privacy settings, handshake=true<br/>compare versions"]
        PV --> PV2{"Versions match?"}
        PV2 -->|yes| PV3["Clear mismatch flags"]
        PV2 -->|no| PV4["Set warning and<br/>serverMismatchError"]
        P3 -->|UNDO n| PM1
        P3 -->|"LUA n or LUA_RO n"| PM1{"Mismatch error set and<br/>UNDO or plain LUA?"}
        PM1 -->|yes| PM2["Reply version mismatch error"]
        PM1 -->|no, UNDO| PU1["Handshake READY / GO<br/>commitStack.undo via fhRollback<br/>write note, fhCommit"]
        PM1 -->|no, LUA| PL1{"Handshake?"}
        PL1 -->|yes| PL2["Send READY, read body<br/>stale client gone: skip, note it"]
        PL1 -->|no| PL3["Read n bytes"]
        PL2 --> PL4
        PL3 --> PL4["Reset idle timer<br/>resolve access mode<br/>LUA_RO forces read-only<br/>apply Privacy settings<br/>load user modules"]
        PL4 --> PR["runScript.run<br/>see diagram 4"]
        PR --> PS2["Send JSON response, close socket"]
        PS2 --> PS3{"transactionResult"}
        PS3 -->|committed| PS4["commitStack.push<br/>mark session note committed"]
        PS3 -->|rolledback| PS5["Resync session note state"]
        PS3 -->|none| PS6
        PS4 --> PS6["Debug log run_lua if enabled<br/>fhUpdateDisplay<br/>update status label, change count"]
        PS5 --> PS6
        PS6 --> PS7{"Rethrow error<br/>from failed write?"}
        PS7 -->|yes| PS8["Stop session, return iup.CLOSE"]
        PS7 -->|no| PEND
    end

    T5 --> P1
    PS2 --> T6["Server parses response<br/>bridgeResponse.ts"]
    T6 --> T7["Tool result back to Claude"]
```

## 4. Script execution and sandbox (`runScript.run`)

```mermaid
flowchart TD
    R0["Script text, access mode,<br/>privacy settings, modules"] --> R1{"Pre-scan violation?<br/>writes in read-only,<br/>unknown fh names,<br/>excluded names,<br/>bad Data Reference"}
    R1 -->|yes| E1["Return JSON error"]
    R1 -->|no| R2["sandbox.build<br/>allowlist _ENV<br/>no filesystem, no network"]
    R2 -->|fails| E2["Return failed to build sandbox"]
    R2 -->|ok| R3["Attach user modules<br/>load script as chunk"]
    R3 -->|compile error| E3["Return compile error"]
    R3 -->|ok| R4["watchdog.start<br/>pcall chunk<br/>watchdog.stop"]
    R4 --> R5{"pcall ok?"}
    R5 -->|no, read-write and wrote| RB["fhRollback<br/>error plus writeSessionRolledBack"]
    R5 -->|no, otherwise| E4["Return runtime error"]
    R5 -->|yes| R6{"Read-write and<br/>wrote to tree?"}
    R6 -->|no| R9
    R6 -->|yes| R7{"fhBridge.logActivity<br/>called?"}
    R7 -->|no| RB2["fhRollback<br/>error: wrote without logging"]
    R7 -->|yes| R8["fhCommit"]
    R8 -->|throws| RB3["Rollback response"]
    R8 -->|ok| R9["json.encode result"]
    R9 -->|encode fails| E5["Return encode error<br/>still reports committed"]
    R9 -->|ok| R10["Return JSON result<br/>transactionResult = committed or none"]
```

## Notes

- Ports 8734-8743 are fixed on both sides (`bridge/portRange.lua`, `BRIDGE_PORTS` in `bridgeDiscovery.ts`). The server sends `VERSION` to all ten before every request and uses the instance the tool's `project` parameter names, or the only one running (ADR 0054).
- `LUA_RO` is used only by `describe_project` and `install_fh_plugin`'s fixed internal scripts. It is never logged and ignores the version-mismatch block, so `describe_project` can still report a mismatch.
- Write scripts that touch the tree without calling `fhBridge.logActivity` are rolled back after they finish, so the log is mandatory in read-write mode.
- A write-mode runtime error ends the whole Session so FH's own auto-undo can fire. The user has to restart the plugin.
- Related: [[bridge/README]], [[server/README]], [[docs/user-guide]].
