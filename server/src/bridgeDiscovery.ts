import {
  BridgeConnectionRefusedError,
  BridgeTimeoutError,
  DEFAULT_BRIDGE_PORT,
  queryBridgeVersion,
  type RunLuaOnBridgeOptions,
} from "./bridgeClient.js";

// Each AI Connector binds the first free port in this range (bridge/portRange.lua), so
// several Family Historian instances can each run one. Keep the two in step.
export const BRIDGE_PORT_COUNT = 10;
export const BRIDGE_PORTS: readonly number[] = Array.from(
  { length: BRIDGE_PORT_COUNT },
  (_, i) => DEFAULT_BRIDGE_PORT + i,
);

/** The project parameter every tool that talks to the AI Connector takes. */
export const PROJECT_PARAM_DESCRIPTION =
  'Which open Family Historian project to use, by the name describe_project reports (or "name@port" when two instances have the same project open). Leave it out when only one AI Connector is running.';

/** The sentence each such tool's description carries about it. */
export const PROJECT_PARAM_SENTENCE =
  "If more than one Family Historian project has an AI Connector running, pass project to choose one.";

/** One running AI Connector, as its VERSION reply describes it. */
export interface FoundBridge {
  port: number;
  /** Open project's name; null from an AI Connector too old to report it. */
  project: string | null;
  accessMode: string | null;
  /** The VERSION reply, with `port` set to the port it answered on. */
  raw: string;
}

/** Thrown when the running AI Connectors can't be narrowed to exactly one. */
export class BridgeSelectionError extends Error {
  constructor(
    message: string,
    readonly instances: FoundBridge[],
  ) {
    super(message);
    this.name = "BridgeSelectionError";
  }
}

const OLD_BRIDGE_REJECTION_MESSAGE = "expected STOP or LUA <n>";

// A reply counts as an AI Connector only if it is a JSON object with a string `version`, or
// the rejection an AI Connector too old to know VERSION sends. Anything else on a port in
// the range is some other program, and is skipped.
function asFoundBridge(port: number, raw: string): FoundBridge | null {
  let parsed: unknown;
  try {
    parsed = JSON.parse(raw);
  } catch {
    return null;
  }
  if (typeof parsed !== "object" || parsed === null || Array.isArray(parsed)) return null;
  const obj = parsed as Record<string, unknown>;
  if (typeof obj.version !== "string" && obj.error !== OLD_BRIDGE_REJECTION_MESSAGE) return null;
  return {
    port,
    project: typeof obj.project === "string" ? obj.project : null,
    accessMode: typeof obj.accessMode === "string" ? obj.accessMode : null,
    raw: JSON.stringify({ ...obj, port }),
  };
}

// A first pass waits this long per port, so one AI Connector busy running a script doesn't
// hold up a call meant for another. An idle AI Connector answers within one poll tick.
const PROBE_TIMEOUT_MS = 3_000;
// A port not connected after this has nothing listening (see bridgeClient's connectTimeoutMs).
const CONNECT_TIMEOUT_MS = 250;

export interface DiscoveryOptions {
  ports?: readonly number[];
  host?: string;
  /** Full wait for a port that didn't answer the first pass; the client's default if unset. */
  timeoutMs?: number;
  probeTimeoutMs?: number;
}

/**
 * Sends VERSION to each port at once. Returns the AI Connectors that answered, in port order.
 * A refused port has nothing on it. With `collectBusy` (the first pass), a port that accepted
 * but timed out is listed in `busy` and any other failure is skipped; without it (waiting on
 * busy ports), any failure but a refusal is rethrown.
 */
async function probePorts(
  serverVersion: string,
  ports: readonly number[],
  host: string | undefined,
  timeoutMs: number | undefined,
  collectBusy: boolean,
): Promise<{ found: FoundBridge[]; busy: number[] }> {
  const busy: number[] = [];
  const results = await Promise.all(
    ports.map((port) => {
      const clientOptions: RunLuaOnBridgeOptions = { port, connectTimeoutMs: CONNECT_TIMEOUT_MS };
      if (host) clientOptions.host = host;
      if (timeoutMs) clientOptions.timeoutMs = timeoutMs;
      return queryBridgeVersion(serverVersion, clientOptions).then(
        (raw) => asFoundBridge(port, raw),
        (err: unknown) => {
          if (err instanceof BridgeConnectionRefusedError) return null;
          if (!collectBusy) throw err;
          if (err instanceof BridgeTimeoutError) busy.push(port);
          // Any other failure on the first pass (a reset, say) is a program that isn't an
          // AI Connector: skipped, so it can't stop the scan finding the real ones.
          return null;
        },
      );
    }),
  );
  return { found: results.filter((f): f is FoundBridge => f !== null), busy: busy.sort((x, y) => x - y) };
}

function projectLabel(found: FoundBridge): string {
  return found.project === null || found.project === "" ? "(no project name)" : `"${found.project}"`;
}

/**
 * One entry per instance: `"Smith Family" (port 8734, read-only)`. A project open in more
 * than one is shown as `"Smith Family@8734"`, the form the project parameter needs for it.
 */
export function listBridges(found: FoundBridge[]): string {
  return found
    .map((f) => {
      const shared = f.project !== null && found.some((o) => o !== f && o.project === f.project);
      const name = shared ? `"${f.project}@${f.port}"` : projectLabel(f);
      return `${name} (port ${f.port}, ${f.accessMode ?? "unknown Access mode"})`;
    })
    .join("; ");
}

/** The instances `project` (a name, or `name@port`) names. */
function matchProject(found: FoundBridge[], project: string): FoundBridge[] {
  const withPort = project.match(/^(.*)@(\d+)$/);
  return withPort
    ? found.filter((f) => f.project === withPort[1] && f.port === Number(withPort[2]))
    : found.filter((f) => f.project === project);
}

/**
 * Narrows the running AI Connectors to the one `project` names, or the only one when
 * `project` is omitted. `project` is the name describe_project reports, or `name@port`
 * to tell apart two instances with the same project open.
 */
export function selectBridge(found: FoundBridge[], project?: string): FoundBridge {
  if (found.length === 0) throw new BridgeConnectionRefusedError();

  if (project === undefined || project === "") {
    if (found.length === 1) return found[0]!;
    throw new BridgeSelectionError(
      `Several Family Historian projects have an AI Connector running: ${listBridges(found)}. ` +
        `Pass the project parameter to choose one, using the name shown. Ask the user which project they mean if it isn't clear.`,
      found,
    );
  }

  const matches = matchProject(found, project);
  if (matches.length === 1) return matches[0]!;
  if (matches.length === 0) {
    throw new BridgeSelectionError(
      `No running AI Connector has the project "${project}" open. Running: ${listBridges(found)}.`,
      found,
    );
  }
  throw new BridgeSelectionError(
    `More than one AI Connector has the project "${project}" open: ${matches
      .map((f) => `"${f.project}@${f.port}"`)
      .join(", ")}. Pass one of those as the project parameter, or ask the user to close the extra copy.`,
    found,
  );
}

/**
 * Finds the AI Connector for `project` and returns its VERSION reply, with `port` set.
 * Rejects with BridgeConnectionRefusedError when none is running, BridgeSelectionError when
 * the choice is ambiguous or `project` matches none. Scans every call: an instance can close
 * and another start between calls, so a remembered port may now be a different project.
 */
export async function queryChosenBridgeVersion(
  serverVersion: string,
  project?: string,
  options: DiscoveryOptions = {},
): Promise<string> {
  const ports = options.ports ?? BRIDGE_PORTS;
  const probeTimeoutMs = options.probeTimeoutMs ?? PROBE_TIMEOUT_MS;
  const first = await probePorts(serverVersion, ports, options.host, probeTimeoutMs, true);
  if (first.busy.length === 0) return selectBridge(first.found, project).raw;

  if (project !== undefined && project !== "") {
    // A busy port could hold a second copy of the same project; only name@port rules that
    // out. A match among those that answered is used rather than wait on the busy one.
    const match = matchProject(first.found, project);
    if (match.length === 1) return match[0]!.raw;
    if (match.length > 1) return selectBridge(first.found, project).raw; // throws: ambiguous already
  } else if (first.found.length > 0) {
    throw new BridgeSelectionError(
      `Several Family Historian projects have an AI Connector running: ${listBridges(first.found)}; ` +
        `and on port ${first.busy.join(", ")}, one that isn't answering (it may be running a script). ` +
        `Pass the project parameter to choose one. Ask the user which project they mean if it isn't clear.`,
      first.found,
    );
  }

  // Nothing that answered will do: wait the full timeout for the busy ones.
  const second = await probePorts(serverVersion, first.busy, options.host, options.timeoutMs, false);
  const all = [...first.found, ...second.found].sort((x, y) => x.port - y.port);
  return selectBridge(all, project).raw;
}
