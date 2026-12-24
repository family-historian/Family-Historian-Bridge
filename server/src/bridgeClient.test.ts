import net from "node:net";
import { afterEach, describe, expect, it } from "vitest";
import {
  BridgeConnectionRefusedError,
  queryBridgeVersion,
  releaseOnBridge,
  reserveOnBridge,
  runLuaOnBridge,
  undoOnBridge,
} from "./bridgeClient.js";

// A fake Bridge: speaks the same STOP/LUA<n>/LUA_RO<n> request framing and
// send-then-close response shape as the real bridge.fh_lua, without needing FH itself.
// This is the spec's one automatable seam for the MCP-server side of the protocol.
// handleScript's second argument is the raw header line, for tests that care which
// framing verb was actually sent (e.g. LUA vs LUA_RO — see issue #16).
function startFakeBridge(
  handleScript: (script: string, header: string) => string,
): Promise<{ port: number; close: () => Promise<void> }> {
  return new Promise((resolve) => {
    const server = net.createServer((socket) => {
      let buffered = Buffer.alloc(0);
      let expectedBytes: number | null = null;
      let receivedHeader = "";

      socket.on("data", (chunk) => {
        const chunkBuf = Buffer.isBuffer(chunk) ? chunk : Buffer.from(chunk, "utf8");
        buffered = Buffer.concat([buffered, chunkBuf]);

        if (expectedBytes === null) {
          const newlineIndex = buffered.indexOf("\n");
          if (newlineIndex === -1) return;

          const header = buffered.subarray(0, newlineIndex).toString("utf8");
          buffered = buffered.subarray(newlineIndex + 1);

          const match = header.match(/^LUA(_RO)? (\d+)( assistant=\S*)?$/);
          if (!match) {
            socket.end(JSON.stringify({ error: "expected STOP or LUA <n>" }));
            return;
          }
          receivedHeader = header;
          expectedBytes = Number(match[2]);
        }

        if (expectedBytes !== null && buffered.byteLength >= expectedBytes) {
          const script = buffered.subarray(0, expectedBytes).toString("utf8");
          socket.end(handleScript(script, receivedHeader));
        }
      });
    });

    server.listen(0, "127.0.0.1", () => {
      const address = server.address();
      if (address === null || typeof address === "string") {
        throw new Error("expected an AddressInfo from a TCP server");
      }
      resolve({
        port: address.port,
        close: () => new Promise((res) => server.close(() => res())),
      });
    });
  });
}

// A fake Bridge that only understands the bodyless VERSION <server-version> framing
// — mirrors startFakeBridge's shape but for a single-line request/response
// with no following byte-counted body.
function startFakeVersionBridge(
  handleVersion: (serverVersion: string) => string,
): Promise<{ port: number; close: () => Promise<void> }> {
  return new Promise((resolve) => {
    const server = net.createServer((socket) => {
      let buffered = Buffer.alloc(0);

      socket.on("data", (chunk) => {
        const chunkBuf = Buffer.isBuffer(chunk) ? chunk : Buffer.from(chunk, "utf8");
        buffered = Buffer.concat([buffered, chunkBuf]);

        const newlineIndex = buffered.indexOf("\n");
        if (newlineIndex === -1) return;

        const header = buffered.subarray(0, newlineIndex).toString("utf8");
        const match = header.match(/^VERSION (.+)$/);
        if (!match) {
          socket.end(JSON.stringify({ error: "expected STOP or LUA <n>" }));
          return;
        }
        socket.end(handleVersion(match[1] as string));
      });
    });

    server.listen(0, "127.0.0.1", () => {
      const address = server.address();
      if (address === null || typeof address === "string") {
        throw new Error("expected an AddressInfo from a TCP server");
      }
      resolve({
        port: address.port,
        close: () => new Promise((res) => server.close(() => res())),
      });
    });
  });
}

describe("queryBridgeVersion", () => {
  let cleanup: (() => Promise<void>) | undefined;

  afterEach(async () => {
    await cleanup?.();
    cleanup = undefined;
  });

  it("sends VERSION <server-version> and returns the Bridge's raw response", async () => {
    let receivedVersion: string | undefined;
    const { port, close } = await startFakeVersionBridge((serverVersion) => {
      receivedVersion = serverVersion;
      return '{"version":"0.4.0"}';
    });
    cleanup = close;

    const result = await queryBridgeVersion("0.5.0", { port });

    expect(receivedVersion).toBe("0.5.0");
    expect(result).toBe('{"version":"0.4.0"}');
  });

  it("throws BridgeConnectionRefusedError when nothing is listening (no Session running)", async () => {
    const { port, close } = await startFakeVersionBridge(() => "unused");
    await close();

    await expect(queryBridgeVersion("0.5.0", { port })).rejects.toBeInstanceOf(
      BridgeConnectionRefusedError,
    );
  });
});

describe("undoOnBridge", () => {
  it("sends the bodyless UNDO <n> header and returns the raw response", async () => {
    let header: string | undefined;
    const server = net.createServer((socket) => {
      socket.on("data", (chunk) => {
        header = chunk.toString("utf8");
        socket.end('{"remainingCount":0}');
      });
    });
    await new Promise<void>((res) => server.listen(0, "127.0.0.1", () => res()));
    const address = server.address();
    if (address === null || typeof address === "string") throw new Error("no address");

    const result = await undoOnBridge(2, { port: address.port });
    await new Promise((res) => server.close(() => res(undefined)));

    expect(header).toBe("UNDO 2\n");
    expect(result).toBe('{"remainingCount":0}');
  });
});

describe("runLuaOnBridge", () => {
  let cleanup: (() => Promise<void>) | undefined;

  afterEach(async () => {
    await cleanup?.();
    cleanup = undefined;
  });

  it("sends a correctly-framed request and returns the response body", async () => {
    const { port, close } = await startFakeBridge(
      () => '{"ok":true,"echoed":42}',
    );
    cleanup = close;

    const result = await runLuaOnBridge("return {ok=true, echoed=42}", {
      port,
    });

    expect(result).toBe('{"ok":true,"echoed":42}');
  });

  it("frames the request using the byte length, not the character length, of the script", async () => {
    // "É" is 1 character but 2 UTF-8 bytes — a byte-length bug would truncate this.
    const script = 'return "É café"';
    let receivedScript: string | undefined;
    const { port, close } = await startFakeBridge((s) => {
      receivedScript = s;
      return '"ok"';
    });
    cleanup = close;

    await runLuaOnBridge(script, { port });

    expect(receivedScript).toBe(script);
  });

  it("adds a percent-encoded assistant= suffix to the LUA header when an assistant is given", async () => {
    let header = "";
    const { port, close } = await startFakeBridge((_s, h) => {
      header = h;
      return '"ok"';
    });
    cleanup = close;

    await runLuaOnBridge("return 1", { port, assistant: "Claude Code" });

    expect(header).toBe("LUA 8 assistant=Claude%20Code");
  });

  it("omits the assistant suffix when none is given, and on LUA_RO", async () => {
    const headers: string[] = [];
    const { port, close } = await startFakeBridge((_s, h) => {
      headers.push(h);
      return '"ok"';
    });
    cleanup = close;

    await runLuaOnBridge("return 1", { port });
    await runLuaOnBridge("return 1", { port, forceReadOnly: true, assistant: "Codex" });

    expect(headers).toEqual(["LUA 8", "LUA_RO 8"]);
  });

  it("surfaces a Lua-side error response body unchanged (the tool layer interprets it)", async () => {
    const { port, close } = await startFakeBridge(
      () => '{"error":"deliberate test failure"}',
    );
    cleanup = close;

    const result = await runLuaOnBridge("error('deliberate test failure')", {
      port,
    });

    expect(result).toBe('{"error":"deliberate test failure"}');
  });

  it("throws BridgeConnectionRefusedError when nothing is listening (no Session running)", async () => {
    // Bind to get a genuinely free port, then close it immediately — connecting to it
    // afterward reliably yields ECONNREFUSED on loopback, simulating "no Session".
    const { port, close } = await startFakeBridge(() => "unused");
    await close();

    await expect(runLuaOnBridge("return 1", { port })).rejects.toBeInstanceOf(
      BridgeConnectionRefusedError,
    );
  });

  it("frames the request as LUA_RO <n> when forceReadOnly is set (issue #16)", async () => {
    let receivedHeader: string | undefined;
    const { port, close } = await startFakeBridge((_script, header) => {
      receivedHeader = header;
      return '"ok"';
    });
    cleanup = close;

    await runLuaOnBridge("return 1", { port, forceReadOnly: true });

    expect(receivedHeader).toBe("LUA_RO 8");
  });

  it("still frames the request as plain LUA <n> when forceReadOnly is left unset", async () => {
    let receivedHeader: string | undefined;
    const { port, close } = await startFakeBridge((_script, header) => {
      receivedHeader = header;
      return '"ok"';
    });
    cleanup = close;

    await runLuaOnBridge("return 1", { port });

    expect(receivedHeader).toBe("LUA 8");
  });

  it("rejects with a timeout error if the Bridge never responds", async () => {
    const openSockets: net.Socket[] = [];
    const server = net.createServer((socket) => {
      // Accept the connection but never write anything back. Still needs an error
      // listener — the client's timeout-triggered destroy() resets this socket, and an
      // unhandled 'error' on a server-side socket would otherwise crash the process.
      socket.on("error", () => {});
      openSockets.push(socket);
    });
    await new Promise<void>((res) => server.listen(0, "127.0.0.1", res));
    const address = server.address();
    if (address === null || typeof address === "string") {
      throw new Error("expected an AddressInfo from a TCP server");
    }
    cleanup = () =>
      new Promise((res) => {
        for (const socket of openSockets) socket.destroy();
        server.close(() => res());
      });

    await expect(
      runLuaOnBridge("return 1", { port: address.port, timeoutMs: 50 }),
    ).rejects.toThrow(/timed out/i);
  });
});

// READY handshake: the client sends the header alone and the body only after
// the Bridge's READY line, so a queued connection never holds a script.
describe("READY handshake", () => {
  interface Seen {
    firstBytes: string;
    afterReady: string;
  }

  // A fake Bridge that records what arrived before it said READY (after waiting for the
  // client to pause) and what arrived after.
  function startHandshakeBridge(reply: (seen: Seen) => string, readyLine = "READY\n") {
    const seen: Seen = { firstBytes: "", afterReady: "" };
    return new Promise<{ port: number; seen: Seen; close: () => Promise<void> }>((resolve) => {
      const server = net.createServer((socket) => {
        let phase: "header" | "body" = "header";
        socket.on("data", (chunk) => {
          if (phase === "header") {
            seen.firstBytes += chunk.toString("utf8");
            phase = "body";
            setTimeout(() => (readyLine === "READY\n" ? socket.write(readyLine) : socket.end(readyLine)), 30);
          } else {
            seen.afterReady += chunk.toString("utf8");
          }
        });
        // A non-READY first line already ended the socket; replying again would throw.
        socket.on("end", () => {
          if (!socket.writableEnded) socket.end(reply(seen));
        });
      });
      server.listen(0, "127.0.0.1", () => {
        const address = server.address();
        if (address === null || typeof address === "string") throw new Error("no address");
        resolve({
          port: address.port,
          seen,
          close: () => new Promise((res) => server.close(() => res(undefined))),
        });
      });
    });
  }

  it("sends only the header (with ready=1 before assistant=) until READY, then the body", async () => {
    const bridge = await startHandshakeBridge(() => '{"ok":true}');
    const result = await runLuaOnBridge("return 1", { port: bridge.port, handshake: true, assistant: "Codex" });
    await bridge.close();

    expect(bridge.seen.firstBytes).toBe("LUA 8 ready=1 assistant=Codex\n");
    expect(bridge.seen.afterReady).toBe("return 1");
    expect(result).toBe('{"ok":true}');
  });

  it("sends LUA_RO with the ready token too", async () => {
    const bridge = await startHandshakeBridge(() => "{}");
    await runLuaOnBridge("return 1", { port: bridge.port, handshake: true, forceReadOnly: true });
    await bridge.close();

    expect(bridge.seen.firstBytes).toBe("LUA_RO 8 ready=1\n");
    expect(bridge.seen.afterReady).toBe("return 1");
  });

  it("sends UNDO's go-ahead line only after READY", async () => {
    const bridge = await startHandshakeBridge(() => '{"remainingCount":0}');
    const result = await undoOnBridge(2, { port: bridge.port, handshake: true });
    await bridge.close();

    expect(bridge.seen.firstBytes).toBe("UNDO 2 ready=1\n");
    expect(bridge.seen.afterReady).toBe("GO\n");
    expect(result).toBe('{"remainingCount":0}');
  });

  // Write reservations: each request says which Family Historian Bridge (client) sent it.
  const client = { id: "c0ffee-1", name: "Claude Code" };

  it("adds client= and assistant= to LUA, LUA_RO and UNDO when a client is given", async () => {
    const lua = await startHandshakeBridge(() => "{}");
    await runLuaOnBridge("return 1", { port: lua.port, handshake: true, client });
    await lua.close();
    expect(lua.seen.firstBytes).toBe("LUA 8 ready=1 client=c0ffee-1 assistant=Claude%20Code\n");

    const ro = await startHandshakeBridge(() => "{}");
    await runLuaOnBridge("return 1", { port: ro.port, handshake: true, forceReadOnly: true, client });
    await ro.close();
    expect(ro.seen.firstBytes).toBe("LUA_RO 8 ready=1 client=c0ffee-1 assistant=Claude%20Code\n");

    const undo = await startHandshakeBridge(() => "{}");
    await undoOnBridge(1, { port: undo.port, handshake: true, client: { id: "c0ffee-1", name: null } });
    await undo.close();
    expect(undo.seen.firstBytes).toBe("UNDO 1 ready=1 client=c0ffee-1\n");
  });

  it("sends RESERVE with the job, and RELEASE, each going ahead after READY", async () => {
    const reserve = await startHandshakeBridge(() => '{"reserved":true}');
    const result = await reserveOnBridge("merge the Smiths", { port: reserve.port, handshake: true, client });
    await reserve.close();
    expect(reserve.seen.firstBytes).toBe(
      "RESERVE ready=1 client=c0ffee-1 assistant=Claude%20Code job=merge%20the%20Smiths\n",
    );
    expect(reserve.seen.afterReady).toBe("GO\n");
    expect(result).toBe('{"reserved":true}');

    const release = await startHandshakeBridge(() => '{"released":true}');
    await releaseOnBridge({ port: release.port, handshake: true, client });
    await release.close();
    expect(release.seen.firstBytes).toBe("RELEASE ready=1 client=c0ffee-1 assistant=Claude%20Code\n");
  });

  it("adds reservation= after the client tokens on LUA, UNDO, RESERVE and RELEASE when a token is given", async () => {
    const reservation = "3f2a9c1e-0b7d-4e5f-9a8b-1c2d3e4f5a6b";
    const lua = await startHandshakeBridge(() => "{}");
    await runLuaOnBridge("return 1", { port: lua.port, handshake: true, client, reservation });
    await lua.close();
    expect(lua.seen.firstBytes).toBe(`LUA 8 ready=1 client=c0ffee-1 assistant=Claude%20Code reservation=${reservation}\n`);

    const undo = await startHandshakeBridge(() => "{}");
    await undoOnBridge(1, { port: undo.port, handshake: true, client, reservation });
    await undo.close();
    expect(undo.seen.firstBytes).toBe(`UNDO 1 ready=1 client=c0ffee-1 assistant=Claude%20Code reservation=${reservation}\n`);

    const reserve = await startHandshakeBridge(() => '{"reserved":true}');
    await reserveOnBridge("x", { port: reserve.port, handshake: true, client, reservation });
    await reserve.close();
    expect(reserve.seen.firstBytes).toBe(
      `RESERVE ready=1 client=c0ffee-1 assistant=Claude%20Code reservation=${reservation} job=x\n`,
    );

    const release = await startHandshakeBridge(() => '{"released":true}');
    await releaseOnBridge({ port: release.port, handshake: true, client, reservation });
    await release.close();
    expect(release.seen.firstBytes).toBe(`RELEASE ready=1 client=c0ffee-1 assistant=Claude%20Code reservation=${reservation}\n`);
  });

  it("sends no reservation= without a client, since an AI Connector that predates clients rejects it", async () => {
    const lua = await startHandshakeBridge(() => "{}");
    await runLuaOnBridge("return 1", { port: lua.port, handshake: true, reservation: "tok" });
    await lua.close();
    expect(lua.seen.firstBytes).toBe("LUA 8 ready=1\n");
  });

  it("does not send the body when the Bridge answers with something other than READY", async () => {
    const bridge = await startHandshakeBridge(() => "", '{"error":"expected STOP or LUA <n>"}\n');
    const result = await runLuaOnBridge("return 1", { port: bridge.port, handshake: true });
    await bridge.close();

    expect(bridge.seen.afterReady).toBe("");
    expect(result).toContain("expected STOP or LUA <n>");
  });

  it("never sends the body when the Bridge never says READY (request stuck in the queue)", async () => {
    let received = "";
    const server = net.createServer((socket) => {
      socket.on("data", (chunk) => {
        received += chunk.toString("utf8");
      });
    });
    await new Promise<void>((res) => server.listen(0, "127.0.0.1", () => res()));
    const address = server.address();
    if (address === null || typeof address === "string") throw new Error("no address");

    await expect(
      runLuaOnBridge("write something", { port: address.port, handshake: true, timeoutMs: 100 }),
    ).rejects.toThrow(/timed out/i);
    await new Promise((res) => server.close(() => res(undefined)));

    expect(received).toBe("LUA 15 ready=1\n");
    expect(received).not.toContain("write something");
  });

  it("without the handshake option sends header and body together, as before", async () => {
    const bridge = await startHandshakeBridge(() => "{}");
    // Without handshake the fake Bridge still sees header+body in one write.
    await runLuaOnBridge("return 1", { port: bridge.port });
    await bridge.close();

    expect(bridge.seen.firstBytes).toBe("LUA 8\nreturn 1");
  });
});
