import { describe, expect, it } from "vitest";
import { BridgeConnectionRefusedError } from "./bridgeClient.js";
import { CLIENT_ID } from "./clientIdentity.js";
import {
  appendVersionNote,
  bridgeSupportsHandshake,
  checkBridgeVersion,
  compareVersions,
  interpretVersionResponse,
  runVersionCheckedScript,
} from "./versionCheck.js";

describe("compareVersions", () => {
  it("matches identical versions", () => {
    expect(compareVersions("0.4.0", "0.4.0")).toBe("match");
  });

  it("ignores a patch-only difference, in either direction (issue #201)", () => {
    expect(compareVersions("0.4.0", "0.4.1")).toBe("match");
    expect(compareVersions("0.4.3", "0.4.1")).toBe("match");
  });

  it("blocks a plugin older than the Family Historian Bridge at minor", () => {
    expect(compareVersions("0.3.0", "0.4.0")).toBe("block");
  });

  it("only warns on a plugin newer than the Family Historian Bridge at minor", () => {
    expect(compareVersions("0.5.0", "0.4.0")).toBe("warn");
  });

  it("blocks a plugin older than the Family Historian Bridge at major", () => {
    expect(compareVersions("1.4.0", "2.0.0")).toBe("block");
  });

  it("only warns on a plugin newer than the Family Historian Bridge at major", () => {
    expect(compareVersions("2.0.0", "1.9.9")).toBe("warn");
  });

  it("warns when the bridge version is unparseable, rather than guessing severity", () => {
    expect(compareVersions("garbage", "0.4.0")).toBe("warn");
  });

  it("warns when the server version is unparseable, rather than guessing severity", () => {
    expect(compareVersions("0.4.0", "garbage")).toBe("warn");
  });
});

describe("interpretVersionResponse", () => {
  it("reports match with the bridge's version retained and accessMode null when the reply omits it", () => {
    expect(interpretVersionResponse('{"version":"0.4.0"}', "0.4.0")).toEqual({
      status: "match",
      bridgeVersion: "0.4.0",
      accessMode: null,
      privacySettings: null,
    });
  });

  it("reports warn with both versions and accessMode null attached when the plugin is newer", () => {
    expect(interpretVersionResponse('{"version":"0.5.0"}', "0.4.0")).toEqual({
      status: "warn",
      bridgeVersion: "0.5.0",
      serverVersion: "0.4.0",
      accessMode: null,
      privacySettings: null,
    });
  });

  it("reports block with both versions and accessMode null attached when the plugin is older", () => {
    expect(interpretVersionResponse('{"version":"1.0.0"}', "2.0.0")).toEqual({
      status: "block",
      bridgeVersion: "1.0.0",
      serverVersion: "2.0.0",
      accessMode: null,
      privacySettings: null,
    });
  });

  it("reports unsupported when an old Bridge rejects the VERSION request with its usual malformed-framing error", () => {
    expect(
      interpretVersionResponse('{"error": "expected STOP or LUA <n>"}', "0.4.0"),
    ).toEqual({ status: "unsupported" });
  });

  it("reports unparseable on non-JSON", () => {
    expect(interpretVersionResponse("not json", "0.4.0")).toEqual({ status: "unparseable" });
  });

  it("reports unparseable on JSON that is not an object", () => {
    expect(interpretVersionResponse("[1,2]", "0.4.0")).toEqual({ status: "unparseable" });
    expect(interpretVersionResponse("null", "0.4.0")).toEqual({ status: "unparseable" });
    expect(interpretVersionResponse('"0.4.0"', "0.4.0")).toEqual({ status: "unparseable" });
  });

  it("reports unparseable when the response has neither a version nor the old-bridge error shape", () => {
    expect(interpretVersionResponse('{"unexpected":true}', "0.4.0")).toEqual({
      status: "unparseable",
    });
  });

  it("reports the accessMode a Bridge reply includes, on both match and warn (issue #109)", () => {
    expect(
      interpretVersionResponse('{"version":"0.4.0","accessMode":"read-write"}', "0.4.0"),
    ).toEqual({
      status: "match",
      bridgeVersion: "0.4.0",
      accessMode: "read-write",
      privacySettings: null,
    });

    expect(
      interpretVersionResponse('{"version":"0.5.0","accessMode":"read-only"}', "0.4.0"),
    ).toEqual({
      status: "warn",
      bridgeVersion: "0.5.0",
      serverVersion: "0.4.0",
      accessMode: "read-only",
      privacySettings: null,
    });
  });

  it("treats an unrecognized accessMode value as null rather than passing it through", () => {
    expect(
      interpretVersionResponse('{"version":"0.4.0","accessMode":"sudo"}', "0.4.0"),
    ).toEqual({
      status: "match",
      bridgeVersion: "0.4.0",
      accessMode: null,
      privacySettings: null,
    });
  });

  it("reports the privacySettings a Bridge reply includes, only when both levels are recognized (issue #141)", () => {
    expect(
      interpretVersionResponse(
        '{"version":"0.4.0","privacySettings":{"privateVisibility":"exclude","livingVisibility":"nameOnly"}}',
        "0.4.0",
      ),
    ).toEqual({
      status: "match",
      bridgeVersion: "0.4.0",
      accessMode: null,
      privacySettings: { private: "exclude", living: "nameOnly" },
    });

    expect(
      interpretVersionResponse(
        '{"version":"0.4.0","privacySettings":{"privateVisibility":"exclude","livingVisibility":"bogus"}}',
        "0.4.0",
      ),
    ).toEqual({
      status: "match",
      bridgeVersion: "0.4.0",
      accessMode: null,
      privacySettings: null,
    });
  });
});

describe("checkBridgeVersion", () => {
  it("blocks nothing, returns no note, and reports bridgeState on a match", async () => {
    const result = await checkBridgeVersion(
      async () => '{"version":"0.4.0"}',
      "0.4.0",
    );

    expect(result).toMatchObject({
      block: null,
      note: null,
      bridgeState: {
        bridgeVersion: "0.4.0",
        serverVersion: "0.4.0",
        versionStatus: "match",
        accessMode: null,
        privacySettings: null,
      },
    });
  });

  it("refuses a plugin newer than the Family Historian Bridge at major.minor, since the plugin refuses a mismatched server", async () => {
    const result = await checkBridgeVersion(async () => '{"version":"0.5.0"}', "0.4.0");

    expect(result.block).not.toBeNull();
    if (result.block === null) throw new Error("unreachable");
    expect(result.reason).toBe("version-mismatch");
    const text = (result.block.content[0] as { text: string }).text;
    expect(text).toContain("newer than the Family Historian Bridge");
    expect(text).toContain("0.5.0");
    expect(text).toContain("0.4.0");
  });

  it("with runDespiteOutdated, runs against a newer plugin and warns, reporting bridgeState", async () => {
    const result = await checkBridgeVersion(
      async () => '{"version":"0.5.0"}',
      "0.4.0",
      undefined,
      undefined,
      { runDespiteOutdated: true },
    );

    expect(result.block).toBeNull();
    if (result.block !== null) throw new Error("unreachable");
    expect(result.note).toContain("0.5.0");
    expect(result.note).toContain("0.4.0");
    expect(result.bridgeState).toMatchObject({
      bridgeVersion: "0.5.0",
      serverVersion: "0.4.0",
      versionStatus: "warn",
      accessMode: null,
      privacySettings: null,
    });
  });

  it("does not call an unparseable plugin version newer, though it still only warns", async () => {
    const result = await checkBridgeVersion(async () => '{"version":"dev"}', "0.12.0");

    expect(result.block).toBeNull();
    if (result.block !== null) throw new Error("unreachable");
    expect(result.note).toContain("could not compare");
    expect(result.note).not.toContain("newer than the Family Historian Bridge");
    expect(result.bridgeState.versionStatus).toBe("warn");
  });

  it.each([
    { reply: '{"version":"0.4.0"}', serverVersion: "0.4.0" },
    { reply: '{"version":"dev"}', serverVersion: "0.4.0" },
    { reply: "garbage", serverVersion: "0.4.0" },
  ])("reports the server's install path in bridgeState ($reply vs $serverVersion)", async ({ reply, serverVersion }) => {
    const result = await checkBridgeVersion(async () => reply, serverVersion, "/opt/fh/server");
    if (result.block !== null) throw new Error("unreachable");
    expect(result.bridgeState.serverPath).toBe("/opt/fh/server");
  });

  it("names the server's install path in the newer-plugin note", async () => {
    const result = await checkBridgeVersion(async () => '{"version":"0.5.0"}', "0.4.0", "/opt/fh/server");
    if (result.block === null) throw new Error("unreachable");
    expect((result.block.content[0] as { text: string }).text).toContain("/opt/fh/server");
  });

  it("names the server's install path in the outdated-plugin block, since no bridgeState is returned then", async () => {
    const result = await checkBridgeVersion(async () => '{"version":"1.0.0"}', "2.0.0", "/opt/fh/server");
    if (result.block === null) throw new Error("unreachable");
    expect((result.block.content[0] as { text: string }).text).toContain("/opt/fh/server");
  });

  it("blocks with an actionable error when the plugin is older, naming both versions, tagged as a version-mismatch reason", async () => {
    const result = await checkBridgeVersion(
      async () => '{"version":"1.0.0"}',
      "2.0.0",
    );

    expect(result.block).not.toBeNull();
    if (result.block === null) throw new Error("unreachable");
    expect(result.reason).toBe("version-mismatch");
    expect(result.block.isError).toBe(true);
    const text = (result.block.content[0] as { text: string }).text;
    expect(text).toContain("1.0.0");
    expect(text).toContain("2.0.0");
    expect(text).toContain("older than the Family Historian Bridge");
    expect(text).toContain("https://www.family-historian.co.uk/ai-connector");
    expect(text).toContain("AI Connector*.fh_lua");
    expect(text).toContain("Check for updates");
  });

  it("blocks a plugin too old to report its version", async () => {
    const result = await checkBridgeVersion(async () => '{"error": "expected STOP or LUA <n>"}', "0.4.0");

    expect(result.block).not.toBeNull();
    if (result.block === null) throw new Error("unreachable");
    expect(result.reason).toBe("version-mismatch");
    expect((result.block.content[0] as { text: string }).text).toContain("too old to report its version");
  });

  it("ignores a patch-only difference: no block, no note", async () => {
    const result = await checkBridgeVersion(async () => '{"version":"0.4.0"}', "0.4.1");
    expect(result).toMatchObject({ block: null, note: null });
  });

  it("runDespiteOutdated lets an older plugin through with a WARNING note and versionStatus block", async () => {
    const result = await checkBridgeVersion(async () => '{"version":"0.3.0"}', "0.4.0", undefined, undefined, {
      runDespiteOutdated: true,
    });

    expect(result.block).toBeNull();
    if (result.block !== null) throw new Error("unreachable");
    expect(result.note).toContain("WARNING");
    expect(result.bridgeState).toMatchObject({ bridgeVersion: "0.3.0", versionStatus: "block" });
  });

  it("runDespiteOutdated reports an unsupported plugin with a null bridgeVersion", async () => {
    const result = await checkBridgeVersion(
      async () => '{"error": "expected STOP or LUA <n>"}',
      "0.4.0",
      undefined,
      undefined,
      { runDespiteOutdated: true },
    );

    expect(result.block).toBeNull();
    if (result.block !== null) throw new Error("unreachable");
    expect(result.note).toContain("too old to report its version");
    expect(result.bridgeState).toMatchObject({
      bridgeVersion: null,
      serverVersion: "0.4.0",
      versionStatus: "unsupported",
      accessMode: null,
      privacySettings: null,
    });
  });

  it("returns a generic note (but does not block) and reports bridgeState with a null bridgeVersion/accessMode on an unparseable response", async () => {
    const result = await checkBridgeVersion(async () => "garbage", "0.4.0");

    expect(result.block).toBeNull();
    if (result.block !== null) throw new Error("unreachable");
    expect(result.note).toMatch(/could not determine/i);
    expect(result.bridgeState).toMatchObject({
      bridgeVersion: null,
      serverVersion: "0.4.0",
      versionStatus: "unparseable",
      accessMode: null,
      privacySettings: null,
    });
  });

  it("blocks with the no-Session message when the version query itself can't connect, tagged as a connection-error reason", async () => {
    const result = await checkBridgeVersion(async () => {
      throw new BridgeConnectionRefusedError();
    }, "0.4.0");

    expect(result.block).not.toBeNull();
    if (result.block === null) throw new Error("unreachable");
    expect(result.reason).toBe("connection-error");
    expect(result.block.isError).toBe(true);
    const text = (result.block.content[0] as { text: string }).text;
    expect(text).toMatch(/no .*session/i);
    expect(text).toMatch(/click start/i);
  });

  it("reports the accessMode a Bridge reply includes in bridgeState (issue #109)", async () => {
    const result = await checkBridgeVersion(
      async () => '{"version":"0.4.0","accessMode":"read-write"}',
      "0.4.0",
    );

    expect(result.block).toBeNull();
    if (result.block !== null) throw new Error("unreachable");
    expect(result.bridgeState.accessMode).toBe("read-write");
  });

  it("reports the privacySettings a Bridge reply includes in bridgeState (issue #141)", async () => {
    const result = await checkBridgeVersion(
      async () =>
        '{"version":"0.4.0","privacySettings":{"privateVisibility":"nameOnly","livingVisibility":"all"}}',
      "0.4.0",
    );

    expect(result.block).toBeNull();
    if (result.block !== null) throw new Error("unreachable");
    expect(result.bridgeState.privacySettings).toEqual({ private: "nameOnly", living: "all" });
  });
});

describe("runVersionCheckedScript", () => {
  it("runs the script and returns its result unmodified when versions match", async () => {
    const result = await runVersionCheckedScript(
      {
        runLuaOnBridge: async () => '{"ok":true}',
        queryBridgeVersion: async () => '{"version":"0.4.0"}',
      },
      "0.4.0",
      "return {ok=true}",
    );

    expect(result.isError).toBeFalsy();
    expect(result.content).toEqual([{ type: "text", text: '{"ok":true}' }]);
  });

  it("does not run the script when the plugin is newer than the Family Historian Bridge", async () => {
    let ran = false;
    const result = await runVersionCheckedScript(
      {
        runLuaOnBridge: async () => {
          ran = true;
          return '{"ok":true}';
        },
        queryBridgeVersion: async () => '{"version":"0.5.0"}',
      },
      "0.4.0",
      "return {ok=true}",
    );

    expect(result.isError).toBe(true);
    expect(ran).toBe(false);
    expect((result.content[0] as { text: string }).text).toContain("newer than the Family Historian Bridge");
  });

  it("never runs the script when the plugin is older than the Family Historian Bridge, returning the block result instead", async () => {
    let scriptRan = false;
    const result = await runVersionCheckedScript(
      {
        runLuaOnBridge: async () => {
          scriptRan = true;
          return '{"ok":true}';
        },
        queryBridgeVersion: async () => '{"version":"0.3.0"}',
      },
      "0.4.0",
      "return {ok=true}",
    );

    expect(scriptRan).toBe(false);
    expect(result.isError).toBe(true);
    expect((result.content[0] as { text: string }).text).toContain("0.3.0");
  });

  it("surfaces the script's own connection error unchanged when the version check itself succeeded", async () => {
    const result = await runVersionCheckedScript(
      {
        runLuaOnBridge: async () => {
          throw new BridgeConnectionRefusedError();
        },
        queryBridgeVersion: async () => '{"version":"0.4.0"}',
      },
      "0.4.0",
      "return {ok=true}",
    );

    expect(result.isError).toBe(true);
    const text = (result.content[0] as { text: string }).text;
    expect(text).toMatch(/no .*session/i);
    expect(text).toMatch(/click start/i);
  });
});

describe("appendVersionNote", () => {
  it("returns the result unchanged when there is no note", () => {
    const result = { content: [{ type: "text" as const, text: "hello" }] };
    expect(appendVersionNote(result, null)).toBe(result);
  });

  it("appends the note to the first text block, leaving the original text intact", () => {
    const result = { content: [{ type: "text" as const, text: "hello" }] };
    const withNote = appendVersionNote(result, "a note");

    expect(withNote.content).toEqual([{ type: "text", text: "hello\n\na note" }]);
  });

  it("returns the result unchanged when it has no leading text block to append to", () => {
    const empty = { content: [] };
    expect(appendVersionNote(empty, "a note")).toBe(empty);
    const image = { content: [{ type: "image" as const, data: "AAAA", mimeType: "image/png" }] };
    expect(appendVersionNote(image, "a note")).toBe(image);
  });

  it("preserves isError and any additional content blocks", () => {
    const result = {
      isError: true,
      content: [
        { type: "text" as const, text: "boom" },
        { type: "text" as const, text: "second block" },
      ],
    };
    const withNote = appendVersionNote(result, "a note");

    expect(withNote.isError).toBe(true);
    expect(withNote.content).toEqual([
      { type: "text", text: "boom\n\na note" },
      { type: "text", text: "second block" },
    ]);
  });
});

describe("READY handshake support (docs/adr/0048)", () => {
  it("reads handshake: true from the VERSION reply, and nothing else counts", () => {
    expect(bridgeSupportsHandshake('{"version":"0.4.0","handshake":true}')).toBe(true);
    expect(bridgeSupportsHandshake('{"version":"0.4.0"}')).toBe(false);
    expect(bridgeSupportsHandshake('{"version":"0.4.0","handshake":"yes"}')).toBe(false);
    expect(bridgeSupportsHandshake('{"error": "expected STOP or LUA <n>"}')).toBe(false);
    expect(bridgeSupportsHandshake("garbage")).toBe(false);
  });

  it("checkBridgeVersion reports handshake support from the reply", async () => {
    const supported = await checkBridgeVersion(async () => '{"version":"0.4.0","handshake":true}', "0.4.0");
    const older = await checkBridgeVersion(async () => '{"version":"0.4.0"}', "0.4.0");
    expect(supported).toMatchObject({ block: null, handshake: true });
    expect(older).toMatchObject({ block: null, handshake: false });
  });

  it("runVersionCheckedScript asks for the handshake only when the Bridge supports it", async () => {
    const calls: unknown[] = [];
    const run = (reply: string, assistant?: string) =>
      runVersionCheckedScript(
        {
          runLuaOnBridge: async (_script, options) => {
            calls.push(options);
            return '{"ok":true}';
          },
          queryBridgeVersion: async () => reply,
        },
        "0.4.0",
        "return 1",
        assistant,
      );

    await run('{"version":"0.4.0","handshake":true}');
    await run('{"version":"0.4.0","handshake":true}', "Codex");
    await run('{"version":"0.4.0"}', "Codex");
    await run('{"version":"0.4.0"}');

    expect(calls).toEqual([{ handshake: true }, { assistant: "Codex", handshake: true }, { assistant: "Codex" }, undefined]);
  });
});

describe("other assistants and write reservations (#217)", () => {
  const presenceReply = JSON.stringify({
    version: "0.4.0",
    accessMode: "read-write",
    handshake: true,
    clients: true,
    assistants: [
      { id: CLIENT_ID, name: "Claude", lastSeenSeconds: 0, holdsReservation: false },
      { id: "other", name: "Codex", lastSeenSeconds: 5, holdsReservation: false },
    ],
  });

  it("sends this process's client id and name when the Bridge tracks clients", async () => {
    const calls: unknown[] = [];
    await runVersionCheckedScript(
      {
        runLuaOnBridge: async (_script, options) => {
          calls.push(options);
          return "1";
        },
        queryBridgeVersion: async () => presenceReply,
      },
      "0.4.0",
      "return 1",
      "Claude",
    );
    expect(calls).toEqual([{ assistant: "Claude", handshake: true, client: { id: CLIENT_ID, name: "Claude" } }]);
  });

  it("adds the other-assistants notice to the result and reports them in bridgeState", async () => {
    const result = await runVersionCheckedScript(
      { runLuaOnBridge: async () => "1", queryBridgeVersion: async () => presenceReply },
      "0.4.0",
      "return 1",
    );
    expect((result.content[0] as { text: string }).text).toContain("Codex is also connected to this project");

    const check = await checkBridgeVersion(async () => presenceReply, "0.4.0");
    expect(check).toMatchObject({
      block: null,
      clients: true,
      bridgeState: {
        otherAssistants: [{ name: "Codex", lastSeenSeconds: 5, holdsReservation: false, job: null }],
        writeReservation: null,
      },
    });
  });

  it("sends the reservation token only to a Bridge that takes them", async () => {
    const calls: unknown[] = [];
    const run = (reply: string) =>
      runVersionCheckedScript(
        {
          runLuaOnBridge: async (_script, options) => {
            calls.push(options);
            return "1";
          },
          queryBridgeVersion: async () => reply,
          reservation: "tok",
        },
        "0.4.0",
        "return 1",
        "Claude",
      );
    await run(JSON.stringify({ ...JSON.parse(presenceReply), reservationTokens: true }));
    await run(presenceReply);
    expect(calls).toEqual([
      { assistant: "Claude", handshake: true, client: { id: CLIENT_ID, name: "Claude" }, reservation: "tok" },
      { assistant: "Claude", handshake: true, client: { id: CLIENT_ID, name: "Claude" } },
    ]);
  });

  it("reports no other assistants and sends no client for a Bridge that does not track them", async () => {
    const check = await checkBridgeVersion(async () => '{"version":"0.4.0"}', "0.4.0");
    expect(check).toMatchObject({ block: null, clients: false, note: null, bridgeState: { otherAssistants: null } });
  });
});
