import net from "node:net";
import { afterEach, describe, expect, it } from "vitest";
import { BridgeConnectionRefusedError, BridgeTimeoutError } from "./bridgeClient.js";
import { BridgeSelectionError, queryChosenBridgeVersion } from "./bridgeDiscovery.js";

// Fake AI Connectors: each answers VERSION with a fixed reply, on its own port.
const open: net.Server[] = [];
const held: net.Socket[] = [];

function listen(reply: string): Promise<number> {
  return new Promise((resolve) => {
    const server = net.createServer((socket) => {
      socket.once("data", () => socket.end(reply + "\n"));
    });
    open.push(server);
    server.listen(0, "127.0.0.1", () => resolve((server.address() as net.AddressInfo).port));
  });
}

// Accepts and reads VERSION but answers only after `delayMs`, like an AI Connector busy
// running a script; never answers when delayMs is null.
function busy(project: string, delayMs: number | null): Promise<number> {
  return new Promise((resolve) => {
    // allowHalfOpen: the client half-closes after VERSION; the real AI Connector keeps its side open.
    const server = net.createServer({ allowHalfOpen: true }, (socket) => {
      held.push(socket);
      socket.once("data", () => {
        if (delayMs !== null) {
          setTimeout(() => socket.end(JSON.stringify({ version: "2.8.0", accessMode: "read-only", project }) + "\n"), delayMs);
        }
      });
      socket.on("error", () => {});
    });
    open.push(server);
    server.listen(0, "127.0.0.1", () => resolve((server.address() as net.AddressInfo).port));
  });
}

function connector(project: string, accessMode = "read-only"): Promise<number> {
  return listen(JSON.stringify({ version: "2.8.0", accessMode, project }));
}

// A port nothing listens on: bind one, note it, release it.
async function closedPort(): Promise<number> {
  const server = net.createServer();
  await new Promise<void>((r) => server.listen(0, "127.0.0.1", () => r()));
  const port = (server.address() as net.AddressInfo).port;
  await new Promise<void>((r) => server.close(() => r()));
  return port;
}

afterEach(async () => {
  await Promise.all(
    open.splice(0).map((s) => {
      held.splice(0).forEach((sock) => sock.destroy());
      return new Promise<void>((r) => s.close(() => r()));
    }),
  );
});

describe("queryChosenBridgeVersion", () => {
  it("uses the only running AI Connector and reports the port it answered on", async () => {
    const port = await connector("Smith Family");
    const ports = [await closedPort(), port, await closedPort()];

    const raw = await queryChosenBridgeVersion("2.8.0", undefined, { ports });

    expect(JSON.parse(raw)).toMatchObject({ version: "2.8.0", project: "Smith Family", port });
  });

  it("throws BridgeConnectionRefusedError when no AI Connector is running", async () => {
    const ports = [await closedPort(), await closedPort()];

    await expect(queryChosenBridgeVersion("2.8.0", undefined, { ports })).rejects.toBeInstanceOf(
      BridgeConnectionRefusedError,
    );
  });

  it("refuses to pick one when several are running and no project is named, listing each", async () => {
    const a = await connector("Smith Family");
    const b = await connector("Jones Family", "read-write");

    const err = await queryChosenBridgeVersion("2.8.0", undefined, { ports: [a, b] }).catch((e) => e);

    expect(err).toBeInstanceOf(BridgeSelectionError);
    expect(err.message).toContain(`"Smith Family" (port ${a}, read-only)`);
    expect(err.message).toContain(`"Jones Family" (port ${b}, read-write)`);
    expect(err.instances.map((i: { port: number }) => i.port)).toEqual([a, b]);
  });

  it("picks the instance whose project matches the name given", async () => {
    const a = await connector("Smith Family");
    const b = await connector("Jones Family");

    const raw = await queryChosenBridgeVersion("2.8.0", "Jones Family", { ports: [a, b] });

    expect(JSON.parse(raw)).toMatchObject({ project: "Jones Family", port: b });
  });

  it("refuses a project name that matches no running instance, even when only one is running", async () => {
    const a = await connector("Smith Family");

    const err = await queryChosenBridgeVersion("2.8.0", "Jones Family", { ports: [a] }).catch((e) => e);

    expect(err).toBeInstanceOf(BridgeSelectionError);
    expect(err.message).toContain(`No running AI Connector has the project "Jones Family" open`);
    expect(err.message).toContain(`"Smith Family" (port ${a}, read-only)`);
  });

  it("tells two instances of the same project apart by name@port", async () => {
    const a = await connector("Smith Family");
    const b = await connector("Smith Family");

    const ambiguous = await queryChosenBridgeVersion("2.8.0", "Smith Family", { ports: [a, b] }).catch((e) => e);
    expect(ambiguous).toBeInstanceOf(BridgeSelectionError);
    expect(ambiguous.message).toContain(`"Smith Family@${b}"`);

    const raw = await queryChosenBridgeVersion("2.8.0", `Smith Family@${b}`, { ports: [a, b] });
    expect(JSON.parse(raw)).toMatchObject({ port: b });
  });

  it("ignores a port held by something that is not an AI Connector", async () => {
    const squatter = await listen("HTTP/1.1 400 Bad Request");
    const a = await connector("Smith Family");

    const raw = await queryChosenBridgeVersion("2.8.0", undefined, { ports: [squatter, a] });

    expect(JSON.parse(raw)).toMatchObject({ port: a });
  });

  it("still finds an AI Connector too old to know VERSION, so the version check can refuse it", async () => {
    const old = await listen(JSON.stringify({ error: "expected STOP or LUA <n>" }));

    const raw = await queryChosenBridgeVersion("2.8.0", undefined, { ports: [old] });

    expect(JSON.parse(raw)).toMatchObject({ error: "expected STOP or LUA <n>", port: old });
  });
});

describe("queryChosenBridgeVersion with an AI Connector busy running a script", () => {
  const probeTimeoutMs = 100;

  it("uses the named project without waiting for a busy instance", async () => {
    const stuck = await busy("Smith Family", null);
    const b = await connector("Jones Family");

    const started = Date.now();
    const raw = await queryChosenBridgeVersion("2.8.0", "Jones Family", { ports: [stuck, b], probeTimeoutMs, timeoutMs: 5_000 });

    expect(JSON.parse(raw)).toMatchObject({ port: b });
    expect(Date.now() - started).toBeLessThan(1_000);
  });

  it("waits the full timeout for the only instance when it is slow to answer", async () => {
    const slow = await busy("Smith Family", 300);

    const raw = await queryChosenBridgeVersion("2.8.0", undefined, { ports: [slow], probeTimeoutMs, timeoutMs: 5_000 });

    expect(JSON.parse(raw)).toMatchObject({ project: "Smith Family", port: slow });
  });

  it("refuses at once with no project named when one answers and another is busy, naming the busy port", async () => {
    const a = await connector("Smith Family");
    const stuck = await busy("Jones Family", null);

    const err = await queryChosenBridgeVersion("2.8.0", undefined, { ports: [a, stuck], probeTimeoutMs, timeoutMs: 5_000 }).catch((e) => e);

    expect(err).toBeInstanceOf(BridgeSelectionError);
    expect(err.message).toContain(`port ${stuck}`);
    expect(err.message).toContain(`"Smith Family" (port ${a}, read-only)`);
  });

  it("fails with the timeout when a named project matches nothing that answered and the busy one never does", async () => {
    const a = await connector("Smith Family");
    const stuck = await busy("Jones Family", null);

    await expect(
      queryChosenBridgeVersion("2.8.0", "Jones Family", { ports: [a, stuck], probeTimeoutMs, timeoutMs: 300 }),
    ).rejects.toBeInstanceOf(BridgeTimeoutError);
  });
});

describe("listing two instances with the same project open", () => {
  it("names each as name@port, the form that selects it", async () => {
    const a = await connector("Smith Family", "read-write");
    const b = await connector("Smith Family");

    const err = await queryChosenBridgeVersion("2.8.0", undefined, { ports: [a, b] }).catch((e) => e);

    expect(err.message).toContain(`"Smith Family@${a}" (port ${a}, read-write)`);
    expect(err.message).toContain(`"Smith Family@${b}" (port ${b}, read-only)`);
  });
});

describe("review fixes", () => {
  it("skips a port that resets the connection instead of failing the scan", async () => {
    const resetter = await new Promise<number>((resolve) => {
      const server = net.createServer((socket) => socket.resetAndDestroy());
      open.push(server);
      server.listen(0, "127.0.0.1", () => resolve((server.address() as net.AddressInfo).port));
    });
    const a = await connector("Smith Family");

    const raw = await queryChosenBridgeVersion("2.8.0", undefined, { ports: [resetter, a] });

    expect(JSON.parse(raw)).toMatchObject({ port: a });
  });

  it("refuses at once when a named project matches two that answered, without waiting on a busy port", async () => {
    const a = await connector("Smith Family");
    const b = await connector("Smith Family");
    const stuck = await busy("Jones Family", null);

    const started = Date.now();
    const err = await queryChosenBridgeVersion("2.8.0", "Smith Family", { ports: [a, b, stuck], probeTimeoutMs: 100, timeoutMs: 5_000 }).catch((e) => e);

    expect(err).toBeInstanceOf(BridgeSelectionError);
    expect(err.message).toContain("More than one AI Connector");
    expect(Date.now() - started).toBeLessThan(1_000);
  });
});
