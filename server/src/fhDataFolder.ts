import type { CallToolResult } from "@modelcontextprotocol/sdk/types.js";
import {
  BridgeConnectionRefusedError,
  type RunLuaOnBridgeOptions,
} from "./bridgeClient.js";
import {
  describeBridgeConnectionError,
  interpretBridgeResponse,
  textResult,
} from "./bridgeResponse.js";
import { SERVER_VERSION } from "./serverVersion.js";
import { checkBridgeVersion, queryForProject } from "./versionCheck.js";

export interface FhDataFolderDeps {
  runLuaOnBridge: (script: string, options?: RunLuaOnBridgeOptions) => Promise<string>;
  queryBridgeVersion: (project?: string) => Promise<string>;
  // The tool's project parameter, when given.
  project?: string;
}

// Same fixed read-only script install_fh_plugin uses: CI_APP_DATA_FOLDER is unrestricted in
// the run_lua sandbox. FH's Plugins, Queries and Smart Folders folders all sit directly
// under it.
export const GET_APP_DATA_FOLDER_SCRIPT = `return fhGetContextInfo("CI_APP_DATA_FOLDER")`;

export type ResolvedFhFolder =
  | { path: string; versionNote: string | null }
  | { errorResult: CallToolResult };

/**
 * Finds one of FH's per-user data folders (e.g. `Queries\Custom`) by asking the Bridge for
 * FH's app data folder. Falls back to `explicitPath`, used as-is, when no Session is running.
 */
export async function resolveFhDataFolder(
  deps: FhDataFolderDeps,
  explicitPath: string | undefined,
  subfolder: string,
  toolName: string,
  folderLabel: string,
): Promise<ResolvedFhFolder> {
  // A version mismatch, an ambiguous choice of AI Connector or a failed (not refused)
  // connection stops here: the lookup would hit the same Bridge, or the default port. A
  // refused connection is left to the lookup below, which has its own tailored no-Session
  // message and explicit-path fallback.
  const versionCheck = await checkBridgeVersion(
    queryForProject(deps.queryBridgeVersion, deps.project),
    SERVER_VERSION,
    undefined,
    toolName,
  );
  if (versionCheck.block && versionCheck.reason !== "connection-error") {
    return { errorResult: versionCheck.block };
  }
  const versionNote = versionCheck.block ? null : versionCheck.note;

  let raw: string;
  try {
    raw = await deps.runLuaOnBridge(GET_APP_DATA_FOLDER_SCRIPT, {
      forceReadOnly: true,
      ...(!versionCheck.block && versionCheck.handshake ? { handshake: true } : {}),
      ...(!versionCheck.block && versionCheck.port !== null ? { port: versionCheck.port } : {}),
    });
  } catch (err) {
    if (err instanceof BridgeConnectionRefusedError) {
      if (explicitPath) {
        return { path: explicitPath, versionNote };
      }
      return {
        errorResult: textResult(
          `No FH Bridge Session is running, so the ${folderLabel} folder location can't be looked up live. Either ask the user to click Start in the AI Connector in Family Historian and retry, or ask them to confirm their ${folderLabel} folder path themselves and pass it as the path parameter.`,
          true,
        ),
      };
    }
    return { errorResult: describeBridgeConnectionError(err, toolName) };
  }

  const bridgeResult = interpretBridgeResponse(raw);
  if (bridgeResult.isError) {
    return { errorResult: bridgeResult };
  }

  const appDataFolder: unknown = JSON.parse((bridgeResult.content[0] as { text: string }).text);
  if (typeof appDataFolder !== "string" || appDataFolder.trim() === "") {
    return {
      errorResult: textResult(
        `FH returned no app-data folder path, so the ${folderLabel} folder location could not be determined. Ask the user to confirm their ${folderLabel} folder path and pass it as the path parameter.`,
        true,
      ),
    };
  }
  return { path: `${appDataFolder.replace(/[\\/]+$/, "")}\\${subfolder}`, versionNote };
}
