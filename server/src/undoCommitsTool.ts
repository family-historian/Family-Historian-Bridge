import { z } from "zod";
import type { McpServer } from "@modelcontextprotocol/sdk/server/mcp.js";
import type { CallToolResult } from "@modelcontextprotocol/sdk/types.js";
import { undoOnBridge as defaultUndoOnBridge } from "./bridgeClient.js";
import { PROJECT_PARAM_DESCRIPTION, PROJECT_PARAM_SENTENCE, queryChosenBridgeVersion } from "./bridgeDiscovery.js";
import { describeBridgeConnectionError, textResult } from "./bridgeResponse.js";
import { SERVER_VERSION } from "./serverVersion.js";
import { clientIdentity, type ClientIdentity } from "./clientIdentity.js";
import { appendVersionNote, checkBridgeVersion, queryForProject } from "./versionCheck.js";
import { UPDATE_BUTTON_STEPS } from "./updateCheck.js";
import { RESERVATION_PARAM } from "./writeReservationTool.js";

export interface UndoCommitsDeps {
  undoOnBridge: (
    count: number,
    options?: { handshake?: boolean; port?: number; client?: ClientIdentity; reservation?: string },
  ) => Promise<string>;
  queryBridgeVersion: (project?: string) => Promise<string>;
}

const defaultDeps: UndoCommitsDeps = {
  undoOnBridge: (count, options) => defaultUndoOnBridge(count, options),
  queryBridgeVersion: (project) => queryChosenBridgeVersion(SERVER_VERSION, project),
};

export const UNDO_COMMITS_DESCRIPTION = `Undo the most recent committed changes made by run_lua in this Bridge Session, newest first, so one bad call in a long clean-up can be reversed without losing the earlier work. Each read-write run_lua call is one commit; "count" says how many to undo (default 1).

Before ANY write, describe to the user what you intend to change and wait for their confirmation — there is no dry run. Confirm with the user before undoing more than one commit.

Only commits made in this Session can be undone; asking for more than exist is refused and nothing changes. Only your own commits can be undone. A commit made under a write reservation needs that reservation's token, even after you released it: pass it as "reservation". With another AI assistant connected, undoing also needs the write reservation: reserve it again passing that same token. And commits made by an earlier connection of yours (for example before a restart) count as someone else's unless made under your token. The Session's log note gets an "undone commit N" entry; history is not deleted and commit numbers are never reused. The result lists each commit undone (with the actions it logged) and which commits remain. If "incomplete" is true the undo stopped part-way: report exactly what the result says and let the user decide — don't retry.

Requires an active read-write Bridge Session. ${PROJECT_PARAM_SENTENCE}`;

const RESULT_KEYS = ["undone", "remaining"] as const;

// Lua cannot send an empty array: the Bridge's JSON encodes one as {}. Put them back.
function asArray(value: unknown): unknown[] {
  return Array.isArray(value) ? value : [];
}

function reshape(parsed: Record<string, unknown>): Record<string, unknown> {
  const out: Record<string, unknown> = { ...parsed };
  for (const key of RESULT_KEYS) out[key] = asArray(parsed[key]);
  out.undone = (out.undone as Record<string, unknown>[]).map((entry) => ({
    ...entry,
    actions: asArray(entry.actions),
  }));
  return out;
}

const OLD_BRIDGE_REJECTION_MESSAGE = "expected STOP or LUA <n>";

export async function handleUndoCommits(
  input: { count?: number; reservation?: string; project?: string },
  deps: UndoCommitsDeps = defaultDeps,
  clientName?: string | null,
): Promise<CallToolResult> {
  const count = input.count ?? 1;
  const versionCheck = await checkBridgeVersion(
    queryForProject(deps.queryBridgeVersion, input.project),
    SERVER_VERSION,
    undefined,
    "undo_commits",
  );
  if (versionCheck.block) return versionCheck.block;

  let raw: string;
  try {
    const options: { handshake?: boolean; port?: number; client?: ClientIdentity; reservation?: string } = {};
    if (versionCheck.handshake) options.handshake = true;
    if (versionCheck.port !== null) options.port = versionCheck.port;
    if (versionCheck.clients) options.client = clientIdentity.forTool(clientName);
    if (versionCheck.reservationTokens && input.reservation) options.reservation = input.reservation;
    raw = await (Object.keys(options).length > 0 ? deps.undoOnBridge(count, options) : deps.undoOnBridge(count));
  } catch (err) {
    return describeBridgeConnectionError(err, "undo_commits");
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
  if (obj.error === OLD_BRIDGE_REJECTION_MESSAGE) {
    return textResult(
      "The running AI Connector is too old to undo commits. Tell the user: " + UPDATE_BUTTON_STEPS + ".",
      true,
    );
  }
  if (typeof obj.error === "string" && obj.undone === undefined) {
    return textResult(`Undo failed: ${obj.error}`, true);
  }

  const result = reshape(obj);
  return appendVersionNote(textResult(JSON.stringify(result), typeof result.error === "string"), versionCheck.note);
}

export function registerUndoCommitsTool(
  server: McpServer,
  deps: UndoCommitsDeps = defaultDeps,
): void {
  server.registerTool(
    "undo_commits",
    {
      description: UNDO_COMMITS_DESCRIPTION,
      inputSchema: {
        count: z
          .number()
          .int()
          .min(1)
          .optional()
          .describe(
            "How many of the newest commits to undo. Default 1. Confirm with the user before using more than 1.",
          ),
        reservation: RESERVATION_PARAM,
        project: z.string().optional().describe(PROJECT_PARAM_DESCRIPTION),
      },
    },
    (input) => handleUndoCommits(input, deps, server.server.getClientVersion()?.name),
  );
}
