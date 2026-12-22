import fs from "node:fs/promises";
import type { McpServer } from "@modelcontextprotocol/sdk/server/mcp.js";
import type { CallToolResult } from "@modelcontextprotocol/sdk/types.js";
import { z } from "zod";
import { runLuaOnBridge as defaultRunLuaOnBridge } from "./bridgeClient.js";
import { PROJECT_PARAM_DESCRIPTION, PROJECT_PARAM_SENTENCE, queryChosenBridgeVersion } from "./bridgeDiscovery.js";
import { textResult } from "./bridgeResponse.js";
import { resolveFhDataFolder, type FhDataFolderDeps } from "./fhDataFolder.js";
import { pickVersionedName, sanitizeFilenameBase } from "./fhFileNaming.js";
import { readFolderSetFile } from "./fhFolderSetFile.js";
import { SERVER_VERSION } from "./serverVersion.js";
import { appendVersionNote } from "./versionCheck.js";

export interface InstallFhSmartFolderDeps extends FhDataFolderDeps {
  readFile: (filePath: string) => Promise<string>;
  readdir: (dirPath: string) => Promise<string[]>;
  writeFile: (filePath: string, content: string) => Promise<void>;
}

const EXTENSION = ".fhsf";
const CUSTOM_SUBFOLDER = "Smart Folders\\Custom";

// FH writes these two and expects them back: a file that was copied or downloaded through
// something text-based may have lost either.
function withFhEncoding(content: string): string {
  return `\uFEFF${content.replace(/^\uFEFF/, "").replace(/\r?\n/g, "\r\n")}`;
}

// A set's name is its file name: the file holds no name of its own.
function setNameFromPath(filePath: string): string {
  const base = filePath.split(/[\\/]/).pop() ?? filePath;
  return base.slice(0, base.length - EXTENSION.length);
}

export async function handleInstallFhSmartFolder(
  input: { filePath: string; path?: string; project?: string },
  deps: InstallFhSmartFolderDeps,
): Promise<CallToolResult> {
  if (!input.filePath.toLowerCase().endsWith(EXTENSION)) {
    return textResult(`filePath must be a ${EXTENSION} file, as saved by author_fh_smart_folder.`, true);
  }

  let fileContent: string;
  try {
    fileContent = await deps.readFile(input.filePath);
  } catch (err) {
    const message = err instanceof Error ? err.message : String(err);
    return textResult(`Could not read the folder set at ${input.filePath}: ${message}`, true);
  }

  const folderSet = readFolderSetFile(fileContent);
  if (!folderSet.ok) {
    return textResult(folderSet.error, true);
  }

  const resolved = await resolveFhDataFolder(
    input.project !== undefined ? { ...deps, project: input.project } : deps,
    input.path,
    CUSTOM_SUBFOLDER,
    "install_fh_smart_folder",
    CUSTOM_SUBFOLDER,
  );
  if ("errorResult" in resolved) {
    return resolved.errorResult;
  }

  let existingNames: string[];
  try {
    existingNames = await deps.readdir(resolved.path);
  } catch (err) {
    const message = err instanceof Error ? err.message : String(err);
    return textResult(`Could not read the ${CUSTOM_SUBFOLDER} folder at ${resolved.path}: ${message}`, true);
  }

  const finalName = pickVersionedName(existingNames, sanitizeFilenameBase(setNameFromPath(input.filePath)), EXTENSION);
  const filename = `${finalName}${EXTENSION}`;
  const fullPath = `${resolved.path}\\${filename}`;
  try {
    await deps.writeFile(fullPath, withFhEncoding(fileContent));
  } catch (err) {
    const message = err instanceof Error ? err.message : String(err);
    return textResult(`Could not write the folder set to ${fullPath}: ${message}`, true);
  }

  const pluginNote = folderSet.hasPlugin
    ? "\n\nThis set has Lua plugin folders; their scripts run inside FH whenever those folders open."
    : "";
  return appendVersionNote(
    textResult(
      `Installed the folder set as "${finalName}" (${filename}) in FH's ${CUSTOM_SUBFOLDER} folder (${resolved.path}).\n\nFH picks up new files there without a restart: it should appear under Manage Folder Sets in the Records Window.${pluginNote}`,
    ),
    resolved.versionNote,
  );
}

export const INSTALL_FH_SMART_FOLDER_DESCRIPTION = `Install a folder set that author_fh_smart_folder saved into FH's own Smart Folders\\Custom folder, so it is available in the Records Window straight away (no restart), instead of the user double-clicking the file or using Manage Folder Sets -> Import.

Only call this when the user explicitly asks you to install the folder set you just authored, never automatically as a follow-up to author_fh_smart_folder. author_fh_smart_folder leaves the file in Downloads so they can look at it first, and a set may contain Lua folders that run inside FH.

Pass filePath exactly as author_fh_smart_folder reported it. The file is checked (it must be a folder set with a valid record type and folders) and never overwrites: if a set of that name is already installed this one is added as "<Name> V2", then "V3", and the result reports the final name, so tell the user it.

Requires an active Bridge Session (same as run_lua) to look up FH's Smart Folders\\Custom folder live. If no Session is running, tell the user to click Start in the AI Connector in Family Historian and retry, or ask them to confirm their Smart Folders\\Custom folder path themselves and pass it as path. Without the Bridge, you cannot install; the user can still double-click the file in Downloads. ${PROJECT_PARAM_SENTENCE}`;

function makeDefaultInstallFhSmartFolderDeps(): InstallFhSmartFolderDeps {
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

const defaultDeps: InstallFhSmartFolderDeps = makeDefaultInstallFhSmartFolderDeps();

export function registerInstallFhSmartFolderTool(
  server: McpServer,
  deps: InstallFhSmartFolderDeps = defaultDeps,
): void {
  server.registerTool(
    "install_fh_smart_folder",
    {
      description: INSTALL_FH_SMART_FOLDER_DESCRIPTION,
      inputSchema: {
        filePath: z.string().describe("Path of the .fhsf file author_fh_smart_folder saved, exactly as it reported it."),
        path: z
          .string()
          .optional()
          .describe("Explicit path to FH's Smart Folders\\Custom folder, used only when no Bridge Session is running to look it up. Ask the user to confirm it rather than guessing."),
        project: z.string().optional().describe(PROJECT_PARAM_DESCRIPTION),
      },
    },
    (input) => handleInstallFhSmartFolder(input, deps),
  );
}
