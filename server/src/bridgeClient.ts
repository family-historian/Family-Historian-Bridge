import net from "node:net";
import type { ClientIdentity } from "./clientIdentity.js";

// First port of the range the AI Connector binds from (bridgeDiscovery.ts's BRIDGE_PORTS);
// the port a request goes to when the caller names none.
export const DEFAULT_BRIDGE_HOST = "127.0.0.1";
export const DEFAULT_BRIDGE_PORT = 8734;

/** Thrown when the Bridge isn't listening — i.e. no FH Session is running. */
export class BridgeConnectionRefusedError extends Error {
  constructor() {
    super("Connection refused — no FH Bridge Session is listening");
    this.name = "BridgeConnectionRefusedError";
  }
}

/** Thrown when the Bridge accepted the connection but didn't answer in time. */
export class BridgeTimeoutError extends Error {
  constructor(timeoutMs: number) {
    super(`Timed out waiting for the FH Bridge after ${timeoutMs}ms`);
    this.name = "BridgeTimeoutError";
  }
}

export interface RunLuaOnBridgeOptions {
  host?: string;
  port?: number;
  timeoutMs?: number;
  /**
   * Treat a connection not yet established after this long as refused. For scanning: on
   * Windows a closed localhost port takes about 2 seconds to refuse, while a listener (even
   * a busy one) accepts in milliseconds.
   */
  connectTimeoutMs?: number;
  /**
   * Forces the Bridge to run this script under its Read-only sandbox regardless of the
   * Session's own Access mode, via the LUA_RO request form (see bridge/requestFraming.lua).
   * Used exclusively by describeProjectTool.ts — run_lua's own requests
   * always leave this unset, so they use the Session's actual Access mode.
   */
  forceReadOnly?: boolean;
  /**
   * Name of the AI assistant making this run_lua call (already sanitised, see
   * assistantName.ts). Sent as an `assistant=<percent-encoded>` header suffix on the plain
   * LUA form only; the Bridge uses it for the session log's title.
   */
  assistant?: string | null;
  /**
   * Use the READY handshake: send the header alone, wait for the Bridge's
   * `READY` line, then send the body. A request that sat in the Bridge's accept queue past
   * this client's timeout then never holds a script, so it is never run. Set only when the
   * Bridge's VERSION reply says it supports it; an older Bridge would reject the header token.
   */
  handshake?: boolean;
  /**
   * Which Family Historian Bridge sent this request (clientIdentity.ts), for the AI
   * Connector's write reservations: `client=<id>` and, when known, `assistant=<name>` on every
   * verb. Set only when the Bridge's VERSION reply says `clients: true`; an older Bridge would
   * reject the tokens. Replaces `assistant` when given.
   */
  client?: ClientIdentity;
  /**
   * The write reservation's token, sent as `reservation=<token>` after the client
   * tokens, and only with them. Set only when the VERSION reply says `reservationTokens: true`.
   */
  reservation?: string;
}

/** The ` client=… assistant=… reservation=…` header tokens for options.client, or "". */
function clientTokens(options: RunLuaOnBridgeOptions): string {
  if (!options.client) return "";
  const name = options.client.name ? ` assistant=${encodeURIComponent(options.client.name)}` : "";
  const reservation = options.reservation ? ` reservation=${options.reservation}` : "";
  return ` client=${options.client.id}${name}${reservation}`;
}

/** Sends a bodyless header that, with the handshake, waits for READY and then says GO. */
function sendGoRequest(header: string, options: RunLuaOnBridgeOptions): Promise<string> {
  if (options.handshake) {
    return sendRawToBridge(Buffer.from(header.replace(/^(\S+( \d+)?)/, "$1 ready=1") + "\n", "utf8"), options,
      Buffer.from("GO\n", "utf8"));
  }
  return sendRawToBridge(Buffer.from(`${header}\n`, "utf8"), options);
}

/**
 * Opens a connection to the Bridge, sends `payload` verbatim, and resolves with the raw
 * response body once the Bridge closes the connection. Shared low-level plumbing for both
 * the LUA/LUA_RO framing (runLuaOnBridge) and the bodyless VERSION framing
 * (queryBridgeVersion) — connect/timeout/error handling is identical between them, only
 * the bytes sent differ.
 */
function sendRawToBridge(
  payload: Buffer,
  options: RunLuaOnBridgeOptions = {},
  afterReady: Buffer | null = null,
): Promise<string> {
  const host = options.host ?? DEFAULT_BRIDGE_HOST;
  const port = options.port ?? DEFAULT_BRIDGE_PORT;
  const timeoutMs = options.timeoutMs ?? 30_000;

  return new Promise((resolve, reject) => {
    const socket = net.connect({ host, port });
    const chunks: Buffer[] = [];
    let settled = false;

    const fail = (err: Error) => {
      if (settled) return;
      settled = true;
      socket.destroy();
      reject(err);
    };

    const succeed = (value: string) => {
      if (settled) return;
      settled = true;
      resolve(value);
    };

    if (options.connectTimeoutMs !== undefined) {
      const connectTimer = setTimeout(() => fail(new BridgeConnectionRefusedError()), options.connectTimeoutMs);
      socket.once("connect", () => clearTimeout(connectTimer));
      socket.once("close", () => clearTimeout(connectTimer));
    }

    socket.setTimeout(timeoutMs, () => {
      fail(new BridgeTimeoutError(timeoutMs));
    });

    socket.on("error", (err: NodeJS.ErrnoException) => {
      if (err.code === "ECONNREFUSED") {
        fail(new BridgeConnectionRefusedError());
      } else {
        fail(err);
      }
    });

    // Handshake: only the header goes out on connect; afterReady (the body, or UNDO's "GO\n")
    // goes out once the first line the Bridge sends is READY. Any other first line is the
    // Bridge's own final response (for example a framing error) and is passed through.
    let awaitingReady = afterReady !== null;
    let pending = Buffer.alloc(0);

    socket.on("connect", () => {
      if (afterReady === null) {
        socket.end(payload);
      } else {
        socket.write(payload);
      }
    });

    socket.on("data", (chunk) => {
      const buf = Buffer.isBuffer(chunk) ? chunk : Buffer.from(chunk, "utf8");
      if (!awaitingReady) {
        chunks.push(buf);
        return;
      }
      pending = Buffer.concat([pending, buf]);
      const newline = pending.indexOf(0x0a);
      if (newline === -1) return;
      awaitingReady = false;
      if (pending.subarray(0, newline).toString("utf8") === "READY") {
        if (afterReady !== null) socket.end(afterReady);
        const rest = pending.subarray(newline + 1);
        if (rest.length > 0) chunks.push(rest);
      } else {
        chunks.push(pending);
      }
      pending = Buffer.alloc(0);
    });

    socket.on("close", () => {
      if (pending.length > 0) chunks.push(pending);
      succeed(Buffer.concat(chunks).toString("utf8"));
    });
  });
}

/**
 * Sends a Lua script to the Bridge under the LUA <n> / LUA_RO <n> length-prefixed framing
 * (see bridge/bridge.fh_lua, bridge/requestFraming.lua) and resolves with the raw response
 * body once the Bridge closes the connection. Does not parse the response — the caller
 * (the run_lua / describe_project tool) decides how to interpret it.
 */
export function runLuaOnBridge(
  script: string,
  options: RunLuaOnBridgeOptions = {},
): Promise<string> {
  const scriptBytes = Buffer.from(script, "utf8");
  const verb = options.forceReadOnly ? "LUA_RO" : "LUA";
  const identityTokens = options.client
    ? clientTokens(options)
    : !options.forceReadOnly && options.assistant
      ? ` assistant=${encodeURIComponent(options.assistant)}`
      : "";
  const readyToken = options.handshake ? " ready=1" : "";
  const header = Buffer.from(
    `${verb} ${scriptBytes.byteLength}${readyToken}${identityTokens}\n`,
    "utf8",
  );
  if (options.handshake) return sendRawToBridge(header, options, scriptBytes);
  return sendRawToBridge(Buffer.concat([header, scriptBytes]), options);
}

/**
 * Sends this server's own version to the Bridge under the bodyless VERSION <server-version>
 * framing (see bridge/requestFraming.lua) and resolves with the Bridge's raw
 * response — a `{"version": "..."}` JSON object from a Bridge that supports this, or the
 * older `{"error": "expected STOP or LUA <n>"}` rejection from one that predates it. Sent
 * as its own connection ahead of every LUA/LUA_RO request, not cached — the server has no
 * other way to observe when a Bridge Session actually started or restarted.
 */
export function queryBridgeVersion(
  serverVersion: string,
  options: RunLuaOnBridgeOptions = {},
): Promise<string> {
  const header = Buffer.from(`VERSION ${serverVersion}\n`, "utf8");
  return sendRawToBridge(header, options);
}

/**
 * Asks the Bridge to roll back the Session's newest `count` committed read-write calls,
 * under the bodyless UNDO <n> framing (see bridge/requestFraming.lua). Resolves with the
 * Bridge's raw JSON response.
 */
export function undoOnBridge(count: number, options: RunLuaOnBridgeOptions = {}): Promise<string> {
  return sendGoRequest(`UNDO ${count}${clientTokens(options)}`, options);
}

/**
 * Asks the Bridge to give this client the Session's write reservation for `job`, under the
 * bodyless `RESERVE client=<id> job=<text>` framing. Needs options.client.
 */
export function reserveOnBridge(job: string, options: RunLuaOnBridgeOptions): Promise<string> {
  return sendGoRequest(`RESERVE${clientTokens(options)} job=${encodeURIComponent(job)}`, options);
}

/** Asks the Bridge to end this client's write reservation (`RELEASE client=<id>`). */
export function releaseOnBridge(options: RunLuaOnBridgeOptions): Promise<string> {
  return sendGoRequest(`RELEASE${clientTokens(options)}`, options);
}
