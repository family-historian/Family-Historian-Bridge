import fs from "node:fs/promises";
import type { McpServer } from "@modelcontextprotocol/sdk/server/mcp.js";
import type { CallToolResult } from "@modelcontextprotocol/sdk/types.js";
import { z } from "zod";
import { runLuaOnBridge as defaultRunLuaOnBridge } from "./bridgeClient.js";
import { PROJECT_PARAM_DESCRIPTION, PROJECT_PARAM_SENTENCE, queryChosenBridgeVersion } from "./bridgeDiscovery.js";
import { textResult } from "./bridgeResponse.js";
import { resolveFhDataFolder, type FhDataFolderDeps } from "./fhDataFolder.js";
import { pickVersionedName, sanitizeFilenameBase } from "./fhFileNaming.js";
import { readQueryFile, renameQueryFile } from "./fhQueryFile.js";
import { SERVER_VERSION } from "./serverVersion.js";
import { appendVersionNote } from "./versionCheck.js";

export interface InstallFhQueryDeps extends FhDataFolderDeps {
  readFile: (filePath: string) => Promise<string>;
  readdir: (dirPath: string) => Promise<string[]>;
  writeFile: (filePath: string, content: string) => Promise<void>;
}

const EXTENSION = ".fhqx";
const CUSTOM_QUERIES_SUBFOLDER = "Queries\\Custom";

// FH writes these two and expects them back: a file that was copied or downloaded through
// something text-based may have lost either.
function withFhEncoding(content: string): string {
  return `﻿${content.replace(/^﻿/, "").replace(/\r?\n/g, "\r\n")}`;
}

export async function handleInstallFhQuery(
  input: { filePath: string; path?: string; project?: string },
  deps: InstallFhQueryDeps,
): Promise<CallToolResult> {
  if (!input.filePath.toLowerCase().endsWith(EXTENSION)) {
    return textResult(`filePath must be a ${EXTENSION} file, as saved by author_fh_query.`, true);
  }

  let fileContent: string;
  try {
    fileContent = await deps.readFile(input.filePath);
  } catch (err) {
    const message = err instanceof Error ? err.message : String(err);
    return textResult(`Could not read the query file at ${input.filePath}: ${message}`, true);
  }

  const query = readQueryFile(fileContent);
  if (!query.ok) {
    return textResult(query.error, true);
  }

  const resolved = await resolveFhDataFolder(
    input.project !== undefined ? { ...deps, project: input.project } : deps,
    input.path,
    CUSTOM_QUERIES_SUBFOLDER,
    "install_fh_query",
    CUSTOM_QUERIES_SUBFOLDER,
  );
  if ("errorResult" in resolved) {
    return resolved.errorResult;
  }

  let existingNames: string[];
  try {
    existingNames = await deps.readdir(resolved.path);
  } catch (err) {
    const message = err instanceof Error ? err.message : String(err);
    return textResult(`Could not read the ${CUSTOM_QUERIES_SUBFOLDER} folder at ${resolved.path}: ${message}`, true);
  }

  const finalName = pickVersionedName(existingNames, sanitizeFilenameBase(query.name), EXTENSION);
  const filename = `${finalName}${EXTENSION}`;
  const fullPath = `${resolved.path}\\${filename}`;
  try {
    await deps.writeFile(fullPath, withFhEncoding(renameQueryFile(fileContent, finalName)));
  } catch (err) {
    const message = err instanceof Error ? err.message : String(err);
    return textResult(`Could not write the query file to ${fullPath}: ${message}`, true);
  }

  return appendVersionNote(
    textResult(
      `Installed the query as "${finalName}" (${filename}) in FH's ${CUSTOM_QUERIES_SUBFOLDER} folder (${resolved.path}).\n\nFH picks up new files there without a restart or reopening the Queries window: it should appear in the Queries list.`,
    ),
    resolved.versionNote,
  );
}

export const INSTALL_FH_QUERY_DESCRIPTION = `Install a query that author_fh_query saved into FH's own Queries\\Custom folder, so it is in the user's Queries list straight away (no restart, no reopening the Queries window), instead of them double-clicking the file or using Manage Queries -> Import.

Only call this when the user explicitly asks you to install the query you just authored, never automatically as a follow-up to author_fh_query. Installing is still the user choosing to add it to their FH; author_fh_query leaves the file in Downloads so they can look at it first.

Pass filePath exactly as author_fh_query reported it. The file is checked (it must be a version 6 query with columns) and never overwrites: if a query of that name is already installed this one is added as "<Name> V2", then "V3", and the result reports the final name, so tell the user it.

Requires an active Bridge Session (same as run_lua) to look up FH's Queries\\Custom folder live. If no Session is running, tell the user to click Start in the AI Connector in Family Historian and retry, or ask them to confirm their Queries\\Custom folder path themselves and pass it as path. Without the Bridge, you cannot install; the user can still double-click the file in Downloads. ${PROJECT_PARAM_SENTENCE}`;

function makeDefaultInstallFhQueryDeps(): InstallFhQueryDeps {
  return {
    runLuaOnBridge: defaultRunLuaOnBridge,
    queryBridgeVersion: (project) => queryChosenBridgeVersion(SERVER_VERSION, project),
    readFile: (filePath) => fs.readFile(filePath, "utf8"),
    readdir: (dirPath) => fs.readdir(dirPath),
    // "wx" refuses to overwrite an existing file: a last-line-of-defence race guard on top
    // of the version-name scan, not a substitute for it.
    writeFile: (filePath, content) => fs.writeFile(filePath, content, { flag: "wx" }),
  };
}

const defaultDeps: InstallFhQueryDeps = makeDefaultInstallFhQueryDeps();

export function registerInstallFhQueryTool(server: McpServer, deps: InstallFhQueryDeps = defaultDeps): void {
  server.registerTool(
    "install_fh_query",
    {
      description: INSTALL_FH_QUERY_DESCRIPTION,
      inputSchema: {
        filePath: z.string().describe("Path of the .fhqx file author_fh_query saved, exactly as it reported it."),
        path: z
          .string()
          .optional()
          .describe("Explicit path to FH's Queries\\Custom folder, used only when no Bridge Session is running to look it up. Ask the user to confirm it rather than guessing."),
        project: z.string().optional().describe(PROJECT_PARAM_DESCRIPTION),
      },
    },
    (input) => handleInstallFhQuery(input, deps),
  );
}
