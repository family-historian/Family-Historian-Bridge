import { randomUUID } from "node:crypto";
import { z } from "zod";
import type { McpServer } from "@modelcontextprotocol/sdk/server/mcp.js";
import type { CallToolResult } from "@modelcontextprotocol/sdk/types.js";
import {
  releaseOnBridge as defaultReleaseOnBridge,
  reserveOnBridge as defaultReserveOnBridge,
  type RunLuaOnBridgeOptions,
} from "./bridgeClient.js";
import { PROJECT_PARAM_DESCRIPTION, PROJECT_PARAM_SENTENCE, queryChosenBridgeVersion } from "./bridgeDiscovery.js";
import { describeBridgeConnectionError, textResult } from "./bridgeResponse.js";
import { clientIdentity } from "./clientIdentity.js";
import { SERVER_VERSION } from "./serverVersion.js";
import { UPDATE_BUTTON_STEPS } from "./updateCheck.js";
import { appendVersionNote, checkBridgeVersion, queryForProject } from "./versionCheck.js";

export interface WriteReservationDeps {
  reserveOnBridge: (job: string, options: RunLuaOnBridgeOptions) => Promise<string>;
  releaseOnBridge: (options: RunLuaOnBridgeOptions) => Promise<string>;
  queryBridgeVersion: (project?: string) => Promise<string>;
}

const defaultDeps: WriteReservationDeps = {
  reserveOnBridge: defaultReserveOnBridge,
  releaseOnBridge: defaultReleaseOnBridge,
  queryBridgeVersion: (project) => queryChosenBridgeVersion(SERVER_VERSION, project),
};

export const WRITE_RESERVATION_DESCRIPTION = `Reserve writing to the Family Historian project while another AI assistant is connected to the same AI Connector, so a job spanning several run_lua calls isn't interleaved with its writes. Only needed when describe_project or a tool result says another assistant is connected; with one assistant, nothing needs reserving.

action "reserve" (with "job", a short description of the work) takes the reservation; only one assistant holds it at a time. While it's held, the other assistants can still read, but their writes and undo_commits are refused. The result carries a "reservation" token: pass it as "reservation" on every run_lua, undo_commits and write_reservation call until you release, or your own writes are refused too. Keep it after releasing: undo_commits needs it to undo the commits you made under it (pass it to "reserve" too if you must reserve again to undo). action "release" gives it up: release as soon as the job is done. action "status" reports the connected assistants and who holds writing.

A reservation also ends after 5 minutes without a request from its holder, or when the user clicks Stop. Each run_lua call is still its own commit: a reservation doesn't make a job one undoable step. ${PROJECT_PARAM_SENTENCE}`;

/** The reservation argument of run_lua, undo_commits and write_reservation. */
export const RESERVATION_PARAM = z
  .string()
  .regex(/^[A-Za-z0-9-]{1,40}$/)
  .optional()
  .describe(
    'The token write_reservation "reserve" returned. Pass it on every call while you hold the reservation, and to undo_commits afterwards to undo commits made under it; omit it otherwise.',
  );

const OLD_BRIDGE_MESSAGE = `The running AI Connector does not support write reservations. Tell the user: ${UPDATE_BUTTON_STEPS}.`;

/** note without the presence line, which a reserve or release has just made out of date. */
function withoutPresence(note: string | null, presenceNote: string | null): string | null {
  if (note === null || presenceNote === null) return note;
  const rest = note.replace(`\n\n${presenceNote}`, "").replace(presenceNote, "").trim();
  return rest === "" ? null : rest;
}

export async function handleWriteReservation(
  input: { action: "reserve" | "release" | "status"; job?: string; reservation?: string; project?: string },
  deps: WriteReservationDeps = defaultDeps,
  clientName?: string | null,
): Promise<CallToolResult> {
  const job = input.job?.trim() ?? "";
  if (input.action === "reserve" && job === "") {
    return textResult('action "reserve" needs "job": a short description of the work, shown to the other assistants and logged.', true);
  }

  const versionCheck = await checkBridgeVersion(
    queryForProject(deps.queryBridgeVersion, input.project),
    SERVER_VERSION,
    undefined,
    "write_reservation",
  );
  if (versionCheck.block) return versionCheck.block;
  if (!versionCheck.clients) return textResult(OLD_BRIDGE_MESSAGE, true);

  if (input.action === "status") {
    const { accessMode, otherAssistants, writeReservation } = versionCheck.bridgeState;
    return appendVersionNote(
      textResult(JSON.stringify({ accessMode, otherAssistants, writeReservation })),
      versionCheck.note,
    );
  }

  const options: RunLuaOnBridgeOptions = { client: clientIdentity.forTool(clientName) };
  if (versionCheck.handshake) options.handshake = true;
  if (versionCheck.port !== null) options.port = versionCheck.port;
  // A reserve without the holder's token gets a new one, which a held reservation refuses.
  if (versionCheck.reservationTokens) {
    const reservation = input.reservation ?? (input.action === "reserve" ? randomUUID() : undefined);
    if (reservation !== undefined) options.reservation = reservation;
  }

  let raw: string;
  try {
    raw = input.action === "reserve" ? await deps.reserveOnBridge(job, options) : await deps.releaseOnBridge(options);
  } catch (err) {
    return describeBridgeConnectionError(err, "write_reservation");
  }

  let parsed: unknown;
  try {
    parsed = JSON.parse(raw);
  } catch {
    return textResult(`Bridge returned a response that could not be parsed as JSON: ${raw}`, true);
  }
  if (typeof parsed !== "object" || parsed === null || Array.isArray(parsed)) {
    return textResult(`Unexpected response from the Bridge: ${raw}`, true);
  }
  const obj = parsed as Record<string, unknown>;
  const note = withoutPresence(versionCheck.note, versionCheck.presenceNote);
  if (typeof obj.error === "string") {
    return appendVersionNote(textResult(`${input.action === "reserve" ? "Reserve" : "Release"} refused: ${obj.error}`, true), note);
  }
  const token = typeof obj.reservation === "string" ? obj.reservation : null;
  const keep = (t: string) => `Keep "reservation": "${t}" after releasing: undo_commits needs it to undo the commits you made under this reservation.`;
  const tokenNote = token !== null
    ? `Until you release it, pass "reservation": "${token}" on every run_lua, undo_commits and write_reservation call. Without it your writes are refused. ${keep(token)}`
    : input.action === "release" && input.reservation && obj.released === true
      ? keep(input.reservation)
      : null;
  return appendVersionNote(textResult(JSON.stringify(obj)), tokenNote === null ? note : note === null ? tokenNote : `${tokenNote}\n\n${note}`);
}

export function registerWriteReservationTool(server: McpServer, deps: WriteReservationDeps = defaultDeps): void {
  server.registerTool(
    "write_reservation",
    {
      description: WRITE_RESERVATION_DESCRIPTION,
      inputSchema: {
        action: z
          .enum(["reserve", "release", "status"])
          .describe('"reserve" takes writing for a job, "release" gives it up, "status" reports who holds it.'),
        job: z
          .string()
          .max(100)
          .optional()
          .describe('For "reserve": a short description of the work, e.g. "merge duplicate Smith families".'),
        reservation: RESERVATION_PARAM,
        project: z.string().optional().describe(PROJECT_PARAM_DESCRIPTION),
      },
    },
    (input) => handleWriteReservation(input, deps, server.server.getClientVersion()?.name),
  );
}
