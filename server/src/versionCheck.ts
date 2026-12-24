import type { CallToolResult } from "@modelcontextprotocol/sdk/types.js";
import {
  describeBridgeConnectionError,
  interpretBridgeResponse,
  textResult,
} from "./bridgeResponse.js";
import { logBridgeFailure } from "./bridgeLog.js";
import { BridgeSelectionError } from "./bridgeDiscovery.js";
import { BridgeConnectionRefusedError } from "./bridgeClient.js";
import { UPDATE_BUTTON_STEPS } from "./updateCheck.js";
import { SERVER_ROOT } from "./serverVersion.js";
import { otherAssistants, parsePresence, presenceFor, presenceNote, type OtherAssistant } from "./assistantPresence.js";
import { clientIdentity, type ClientIdentity } from "./clientIdentity.js";

// Bridge/server version-mismatch detection: resolved design at
// https://forgejo-direct.taubman.uk/jane/fh-mcp-bridge/issues/45#issuecomment-354.
//
// A dedicated VERSION request/response is sent as its own connection ahead of every
// LUA/LUA_RO request (see bridgeClient.ts's queryBridgeVersion and
// bridge/requestFraming.lua) — this module is the server-side half: comparing the two
// version strings, interpreting the Bridge's raw reply (including an older Bridge that
// doesn't know the VERSION verb at all), and deciding what a caller (run_lua /
// describe_project) should do about it.

export type VersionMismatchSeverity = "match" | "warn" | "block";

// Same rule as bridge/versionCompare.lua's compare(): identical strings match; otherwise
// major.minor decides, directionally. A Bridge plugin older than the server at major.minor
// blocks (the plugin is the enforcement point, so an old one can't be trusted to filter);
// a newer one is "warn", which checkBridgeVersion still refuses because the plugin refuses a
// mismatched server itself; a patch-only difference is ignored (reported as a match); an
// unparseable version on either side only warns.
function majorMinorOf(version: string): [number, number] | null {
  const match = version.match(/^(\d+)\.(\d+)\./);
  return match ? [Number(match[1]), Number(match[2])] : null;
}

export function compareVersions(bridgeVersion: string, serverVersion: string): VersionMismatchSeverity {
  if (bridgeVersion === serverVersion) return "match";

  const bridge = majorMinorOf(bridgeVersion);
  const server = majorMinorOf(serverVersion);
  if (bridge === null || server === null) return "warn";

  if (bridge[0] !== server[0]) return bridge[0] < server[0] ? "block" : "warn";
  if (bridge[1] !== server[1]) return bridge[1] < server[1] ? "block" : "warn";
  return "match";
}

export type AccessMode = "read-only" | "read-write";

// Visibility levels for the Private/Living Record Flags -- same three-value
// shape on both sides of the wire as bridge/sessionSettings.lua's own privateVisibility/
// livingVisibility fields.
export type VisibilityLevel = "exclude" | "nameOnly" | "all";
export interface PrivacySettings {
  private: VisibilityLevel;
  living: VisibilityLevel;
}

/**
 * True when the Bridge's VERSION reply advertises the READY handshake, so the
 * server may send the `ready=1` header token. Any reply that isn't JSON with `handshake: true`
 * (an older Bridge, an error reply) means no.
 */
export function bridgeSupportsHandshake(raw: string): boolean {
  try {
    const parsed: unknown = JSON.parse(raw);
    return (
      typeof parsed === "object" && parsed !== null && (parsed as Record<string, unknown>).handshake === true
    );
  } catch {
    return false;
  }
}

/** A top-level field of the VERSION reply, or null when absent or not of the expected type. */
function replyField<T>(raw: string, key: string, is: (value: unknown) => value is T): T | null {
  try {
    const parsed: unknown = JSON.parse(raw);
    const value = typeof parsed === "object" && parsed !== null ? (parsed as Record<string, unknown>)[key] : undefined;
    return is(value) ? value : null;
  } catch {
    return null;
  }
}

export type VersionCheckOutcome =
  | { status: "match"; bridgeVersion: string; accessMode: AccessMode | null; privacySettings: PrivacySettings | null }
  | { status: "warn"; bridgeVersion: string; serverVersion: string; accessMode: AccessMode | null; privacySettings: PrivacySettings | null }
  | { status: "block"; bridgeVersion: string; serverVersion: string; accessMode: AccessMode | null; privacySettings: PrivacySettings | null }
  // An older Bridge that predates this feature doesn't recognize the VERSION verb and
  // rejects it with the same malformed-framing error every unrecognized header gets
  // (bridge/requestFraming.lua) — this is itself the "stale Bridge" signal the version check exists
  // to catch, so it's treated as a distinct, expected case rather than a parse failure.
  | { status: "unsupported" }
  | { status: "unparseable" };

const OLD_BRIDGE_REJECTION_MESSAGE = "expected STOP or LUA <n>";

export function interpretVersionResponse(raw: string, serverVersion: string): VersionCheckOutcome {
  let parsed: unknown;
  try {
    parsed = JSON.parse(raw);
  } catch {
    return { status: "unparseable" };
  }

  if (typeof parsed !== "object" || parsed === null || Array.isArray(parsed)) {
    return { status: "unparseable" };
  }
  const obj = parsed as Record<string, unknown>;

  if (obj.error === OLD_BRIDGE_REJECTION_MESSAGE) {
    return { status: "unsupported" };
  }

  if (typeof obj.version === "string") {
    // The Bridge's VERSION reply grows from {version} to {version, accessMode}
    // so describe_project's bridgeState can report the Session's real Access mode. An
    // older Bridge that predates this field (but already supports VERSION itself) simply
    // omits accessMode -- reads as null here, same as any other unrecognized value,
    // distinct from the "unsupported" case above (which never gets this far at all).
    const accessMode: AccessMode | null =
      obj.accessMode === "read-only" || obj.accessMode === "read-write" ? obj.accessMode : null;
    // Same reasoning as accessMode above: an older Bridge that predates the Visibility settings omits
    // privacySettings entirely (or a field within it), which reads as null here rather than
    // erroring -- describe_project's bridgeState shape stays fixed regardless.
    const rawPrivacy =
      typeof obj.privacySettings === "object" && obj.privacySettings !== null
        ? (obj.privacySettings as Record<string, unknown>)
        : null;
    const isVisibilityLevel = (v: unknown): v is VisibilityLevel =>
      v === "exclude" || v === "nameOnly" || v === "all";
    const privacySettings: PrivacySettings | null =
      rawPrivacy && isVisibilityLevel(rawPrivacy.privateVisibility) && isVisibilityLevel(rawPrivacy.livingVisibility)
        ? { private: rawPrivacy.privateVisibility, living: rawPrivacy.livingVisibility }
        : null;
    const severity = compareVersions(obj.version, serverVersion);
    if (severity === "match") return { status: "match", bridgeVersion: obj.version, accessMode, privacySettings };
    return { status: severity, bridgeVersion: obj.version, serverVersion, accessMode, privacySettings };
  }

  return { status: "unparseable" };
}

export interface BridgeState {
  bridgeVersion: string | null;
  serverVersion: string;
  serverPath: string;
  // "block" (plugin older than the server at major.minor) only reaches a BridgeState for
  // describe_project, the one caller that still runs against an outdated plugin; every other
  // caller is refused before a BridgeState is built.
  versionStatus: VersionMismatchSeverity | "unsupported" | "unparseable";
  accessMode: AccessMode | null;
  privacySettings: PrivacySettings | null;
  // Why the Session is read-only whatever its toggle says (another AI Connector has the
  // same file open), or null.
  readOnlyReason: string | null;
  // The other assistants active on this Session, or null when the Bridge doesn't track them.
  otherAssistants: OtherAssistant[] | null;
  // Who holds writing, or null when nobody does (or the Bridge doesn't track it).
  writeReservation: WriteReservationState | null;
}

export interface WriteReservationState {
  holder: string;
  youHold: boolean;
  job: string;
  startedAt: string;
  automatic: boolean;
  secondsLeft: number;
}

// Builds describe_project's bridgeState section from the same VersionCheckOutcome every
// caller of checkBridgeVersion already computes (docs/adr/0026) -- four call
// sites below (one per outcome that doesn't already block the call outright) need this
// exact shape in lockstep, so a shared builder beats four hand-written literals drifting
// apart. "unsupported"/"unparseable" have no bridgeVersion/accessMode to report at all --
// null, not an omitted key, so describe_project's response shape stays fixed regardless.
function bridgeStateFor(
  outcome: VersionCheckOutcome,
  serverVersion: string,
  serverPath: string,
): BridgeState {
  switch (outcome.status) {
    case "match":
    case "warn":
    case "block":
      return {
        bridgeVersion: outcome.bridgeVersion,
        serverVersion,
        serverPath,
        versionStatus: outcome.status,
        accessMode: outcome.accessMode,
        privacySettings: outcome.privacySettings,
        readOnlyReason: null,
        otherAssistants: null,
        writeReservation: null,
      };
    case "unsupported":
    case "unparseable":
      return {
        bridgeVersion: null,
        serverVersion,
        serverPath,
        versionStatus: outcome.status,
        accessMode: null,
        privacySettings: null,
        readOnlyReason: null,
        otherAssistants: null,
        writeReservation: null,
      };
  }
}

export type CheckBridgeVersionResult =
  // reason distinguishes why block is set: "connection-error" means the VERSION exchange
  // itself couldn't reach the Bridge (install_fh_plugin's resolvePluginsFolder treats this
  // one differently — its own subsequent Bridge call has a tailored no-Session message and
  // an explicit-path fallback, so it defers to that rather than surfacing this generic one
  // twice); "version-mismatch" is a genuine incompatibility every caller should stop for;
  // "selection" (the project parameter didn't narrow the running AI Connectors to one) and
  // "communication-error" (a port accepted but failed, e.g. timed out) are blocks no caller
  // may fall back to the default port from.
  | { block: CallToolResult; reason: "connection-error" | "communication-error" | "version-mismatch" | "selection" }
  // bridgeState is describe_project's own structured home for the same verdict `note`
  // carries as free text (docs/adr/0026) -- run_lua/install_fh_plugin ignore
  // it and use `note` unchanged, so it's populated unconditionally here rather than behind
  // a caller-supplied flag.
  // handshake: the Bridge supports the READY handshake, so the caller passes it on to the
  // request it sends next (bridgeClient.ts).
  // port: the port the chosen AI Connector answered on (bridgeDiscovery.ts), for the request
  // that follows; null when the reply doesn't say, and the client's default port is used.
  // clients: the Bridge tracks clients, so requests carry client=/assistant= (bridgeClient.ts).
  // reservationTokens: requests may also carry reservation=.
  // presenceNote: the other-assistants notice alone (also in note), for describe_project.
  | {
      block: null;
      note: string | null;
      bridgeState: BridgeState;
      handshake: boolean;
      port: number | null;
      clients: boolean;
      reservationTokens: boolean;
      presenceNote: string | null;
    };

/**
 * Runs the VERSION exchange and decides what a tool handler should do: `block` is set to a
 * ready-to-return CallToolResult when the script must not run at all (a genuine major-
 * version mismatch, or the version check's own connection failing the same way the real
 * request would); otherwise `block` is null and `note` is either null (versions match) or a
 * short message to surface alongside the real request's own result. `bridgeState` reports
 * the same verdict structurally regardless of `note`.
 */
export async function checkBridgeVersion(
  queryBridgeVersion: () => Promise<string>,
  serverVersion: string,
  serverPath: string = SERVER_ROOT,
  tool?: string,
  options: { runDespiteOutdated?: boolean } = {},
): Promise<CheckBridgeVersionResult> {
  let raw: string;
  try {
    raw = await queryBridgeVersion();
  } catch (err) {
    if (err instanceof BridgeSelectionError) {
      return { block: textResult(err.message, true), reason: "selection" };
    }
    return {
      block: describeBridgeConnectionError(err, tool),
      reason: err instanceof BridgeConnectionRefusedError ? "connection-error" : "communication-error",
    };
  }

  const outcome = interpretVersionResponse(raw, serverVersion);
  const outdated =
    outcome.status === "block" ||
    outcome.status === "unsupported";
  // compareVersions also warns when a version can't be parsed; only a parsed one is "newer".
  const newerPlugin =
    outcome.status === "warn" && majorMinorOf(outcome.bridgeVersion) !== null && majorMinorOf(serverVersion) !== null;
  if (newerPlugin && !options.runDespiteOutdated) {
    logBridgeFailure("version-block", undefined, tool, `Bridge v${outcome.bridgeVersion} newer than server v${serverVersion}`);
    return {
      block: textResult(newerPluginMessage(outcome.bridgeVersion, serverVersion, serverPath), true),
      reason: "version-mismatch",
    };
  }
  if (outdated && !options.runDespiteOutdated) {
    const bridgeVersion = outcome.status === "block" ? outcome.bridgeVersion : null;
    logBridgeFailure(
      "version-block",
      undefined,
      tool,
      `Bridge ${bridgeVersion ? "v" + bridgeVersion : "(no version reporting)"} older than server v${serverVersion}`,
    );
    return {
      block: textResult(outdatedPluginMessage(bridgeVersion, serverVersion, serverPath), true),
      reason: "version-mismatch",
    };
  }

  const handshake = bridgeSupportsHandshake(raw);
  const port = replyField(raw, "port", (v): v is number => typeof v === "number" && Number.isInteger(v));
  const readOnlyReason = replyField(raw, "readOnlyReason", (v): v is string => typeof v === "string" && v !== "");
  const reservationTokens = replyField(raw, "reservationTokens", (v): v is true => v === true) === true;
  const reported = parsePresence(raw);
  // This process's own name, for its first call (before the AI Connector has registered it).
  const own = clientIdentity.forTool(null);
  const presence = reported ? presenceFor(reported, own.id, own.name) : null;
  const held = presence?.reservation ?? null;
  const bridgeState = {
    ...bridgeStateFor(outcome, serverVersion, serverPath),
    readOnlyReason,
    otherAssistants: presence ? otherAssistants(presence, own.id) : null,
    writeReservation: held
      ? {
          holder: held.name,
          youHold: held.id === own.id,
          job: held.job,
          startedAt: held.startedAt,
          automatic: held.automatic,
          secondsLeft: held.secondsLeft,
        }
      : null,
  };
  const accessMode = outcome.status === "match" || outcome.status === "warn" || outcome.status === "block"
    ? outcome.accessMode
    : null;
  const presenceLine = presence ? presenceNote(presence, own.id, accessMode, own.name) : null;

  let note: string | null;
  switch (outcome.status) {
    case "match":
      note = null;
      break;
    case "warn":
      note = newerPlugin
        ? `WARNING: ${newerPluginMessage(outcome.bridgeVersion, serverVersion, serverPath)}`
        : `Note: could not compare the AI Connector's version (${outcome.bridgeVersion}) with the Family Historian Bridge's (${serverVersion}, running from ${serverPath}) — continuing anyway. If the AI Connector is older than the Family Historian Bridge it may not enforce Privacy settings; install the AI Connector that matches the Family Historian Bridge.`;
      break;
    case "block":
    case "unsupported":
      note = `WARNING: ${outdatedPluginMessage(outcome.status === "block" ? outcome.bridgeVersion : null, serverVersion, serverPath)}`;
      break;
    case "unparseable":
      note = "Note: could not determine the AI Connector's version (unexpected response to the version check) — continuing anyway.";
      break;
  }
  // Set when another AI Connector may have the same file open: the Session is read-only,
  // and the toggle can't change that, so the agent must not ask the user to switch it.
  if (readOnlyReason !== null) {
    const forced = `${readOnlyReason.replace(/\s*\n\s*/g, " ")} Editing two copies of one file would lose changes, so don't ask the user to switch this Session to Read-write.`;
    note = note === null ? forced : `${note}\n\n${forced}`;
  }
  if (presenceLine !== null) note = note === null ? presenceLine : `${note}\n\n${presenceLine}`;
  const clients = presence !== null;
  return {
    block: null, note, bridgeState, handshake, port, clients,
    reservationTokens: clients && reservationTokens, presenceNote: presenceLine,
  };
}

/** The refusal/warning text for a Bridge plugin older than the server at major.minor. */
export function outdatedPluginMessage(
  bridgeVersion: string | null,
  serverVersion: string,
  serverPath: string,
): string {
  const which = bridgeVersion
    ? `The AI Connector (v${bridgeVersion}) is older than the Family Historian Bridge (v${serverVersion}, running from ${serverPath})`
    : `The AI Connector is too old to report its version, so it is older than the Family Historian Bridge (v${serverVersion}, running from ${serverPath})`;
  return `${which}. An old AI Connector may not enforce Privacy settings or other protections, so requests are refused. Tell the user: ${UPDATE_BUTTON_STEPS}. If that button isn't there, download the new AI Connector.fh_lua from https://www.family-historian.co.uk/ai-connector, install it, and delete any older "AI Connector*.fh_lua" still in the Family Historian Plugins folder (an old and a new copy side by side both load).`;
}

/** The refusal/warning text for a Bridge plugin newer than the server at major.minor. */
export function newerPluginMessage(bridgeVersion: string, serverVersion: string, serverPath: string): string {
  return `The AI Connector (v${bridgeVersion}) is newer than the Family Historian Bridge (v${serverVersion}, running from ${serverPath}). The AI Connector refuses requests from a Family Historian Bridge that does not match it, so requests are refused. Tell the user: ${UPDATE_BUTTON_STEPS}, which installs the matching Family Historian Bridge. Otherwise update the Family Historian Bridge to v${bridgeVersion.replace(/\.\d+$/, ".x")} or later, then restart Claude.`;
}

/** Appends a version-check note (if any) to a tool result's first text block. */
export function appendVersionNote(result: CallToolResult, note: string | null): CallToolResult {
  if (!note) return result;
  const first = result.content[0];
  if (!first || first.type !== "text") return result;

  return {
    ...result,
    content: [{ type: "text", text: `${first.text}\n\n${note}` }, ...result.content.slice(1)],
  };
}

export interface BridgeScriptDeps {
  runLuaOnBridge: (
    script: string,
    options?: {
      assistant?: string | null;
      handshake?: boolean;
      port?: number;
      client?: ClientIdentity;
      reservation?: string;
    },
  ) => Promise<string>;
  /** VERSION reply of the AI Connector for `project` (bridgeDiscovery.ts's queryChosenBridgeVersion). */
  queryBridgeVersion: (project?: string) => Promise<string>;
  // Names the calling tool in the stderr failure log; each tool's handler sets it.
  tool?: string;
  // The tool's project parameter, when given; each tool's handler sets it.
  project?: string;
  // run_lua's reservation argument, sent only to a Bridge that takes tokens.
  reservation?: string;
}

/** Binds `project` into a queryBridgeVersion call, leaving the call bare when it's absent. */
export function queryForProject(
  queryBridgeVersion: (project?: string) => Promise<string>,
  project: string | undefined,
): () => Promise<string> {
  return project === undefined ? () => queryBridgeVersion() : () => queryBridgeVersion(project);
}

export type VersionCheckedScriptRun =
  | { block: CallToolResult }
  // versionCheck here is always the non-blocking CheckBridgeVersionResult variant --
  // narrowed by construction below, never re-checked by callers.
  | {
      block: null;
      versionCheck: { note: string | null; bridgeState: BridgeState; presenceNote: string | null };
      raw: string;
    };

/**
 * Shared "check the Bridge's version, then run the script" steps — used by both run_lua
 * (runVersionCheckedScript below) and describe_project (describeProjectTool.ts), which
 * differ only in their final response-shaping step: run_lua appends `note` as free text,
 * describe_project merges `bridgeState` into its script's own JSON result instead (docs/adr/0026). install_fh_plugin's Bridge call has a different shape entirely (it
 * parses the response as a plain JSON value itself, plus a no-Session/explicit-path
 * fallback the other two don't have) and calls checkBridgeVersion directly instead of
 * going through this.
 */
export async function checkVersionThenRunScript(
  deps: BridgeScriptDeps,
  serverVersion: string,
  script: string,
  assistant?: string | null,
  options: { runDespiteOutdated?: boolean } = {},
): Promise<VersionCheckedScriptRun> {
  const { tool } = deps;
  const versionCheck = await checkBridgeVersion(
    queryForProject(deps.queryBridgeVersion, deps.project),
    serverVersion,
    undefined,
    tool,
    options,
  );
  if (versionCheck.block) return { block: versionCheck.block };

  let raw: string;
  try {
    const options: {
      assistant?: string | null;
      handshake?: boolean;
      port?: number;
      client?: ClientIdentity;
      reservation?: string;
    } = {};
    if (assistant) options.assistant = assistant;
    if (versionCheck.handshake) options.handshake = true;
    if (versionCheck.port !== null) options.port = versionCheck.port;
    if (versionCheck.clients) options.client = { id: clientIdentity.id, name: assistant ?? null };
    if (versionCheck.reservationTokens && deps.reservation) options.reservation = deps.reservation;
    raw = await (Object.keys(options).length > 0
      ? deps.runLuaOnBridge(script, options)
      : deps.runLuaOnBridge(script));
  } catch (err) {
    return { block: describeBridgeConnectionError(err, tool) };
  }

  return { block: null, versionCheck, raw };
}

export async function runVersionCheckedScript(
  deps: BridgeScriptDeps,
  serverVersion: string,
  script: string,
  assistant?: string | null,
): Promise<CallToolResult> {
  const run = await checkVersionThenRunScript(deps, serverVersion, script, assistant);
  if (run.block) return run.block;

  return appendVersionNote(interpretBridgeResponse(run.raw), run.versionCheck.note);
}
