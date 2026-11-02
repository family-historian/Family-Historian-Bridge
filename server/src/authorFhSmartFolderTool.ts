import fs from "node:fs/promises";
import os from "node:os";
import { join } from "node:path";
import type { McpServer } from "@modelcontextprotocol/sdk/server/mcp.js";
import type { CallToolResult } from "@modelcontextprotocol/sdk/types.js";
import { textResult } from "./bridgeResponse.js";
import { pickVersionedName, sanitizeFilenameBase } from "./fhFileNaming.js";
import { buildFolderSetFile, readFolderSetFile, type FolderSetInput } from "./fhFolderSetFile.js";
import { folderSetInputShape } from "./fhFolderSetSchema.js";

export interface AuthorFhSmartFolderDeps {
  downloadsFolder: string;
  readdir: (dirPath: string) => Promise<string[]>;
  writeFile: (filePath: string, content: string) => Promise<void>;
}

const EXTENSION = ".fhsf";

export async function handleAuthorFhSmartFolder(
  input: FolderSetInput,
  deps: AuthorFhSmartFolderDeps,
): Promise<CallToolResult> {
  const built = buildFolderSetFile(input);
  if (!built.ok) {
    return textResult(built.error, true);
  }

  let existingNames: string[];
  try {
    existingNames = await deps.readdir(deps.downloadsFolder);
  } catch (err) {
    const message = err instanceof Error ? err.message : String(err);
    return textResult(`Could not read the Downloads folder at ${deps.downloadsFolder}: ${message}`, true);
  }

  // FH names a set from its file name, so the version lives only in the file name.
  const finalName = pickVersionedName(existingNames, sanitizeFilenameBase(input.name), EXTENSION);
  const fullPath = join(deps.downloadsFolder, `${finalName}${EXTENSION}`);
  try {
    await deps.writeFile(fullPath, built.content);
  } catch (err) {
    const message = err instanceof Error ? err.message : String(err);
    return textResult(`Could not write the folder set to ${fullPath}: ${message}`, true);
  }

  const plugin = readFolderSetFile(built.content);
  const pluginNote =
    plugin.ok && plugin.hasPlugin
      ? "\n\nThis set contains Lua plugin folders: the script runs inside FH when the folder opens. Tell the user so they can review it first."
      : "";
  return textResult(
    `Saved the folder set "${finalName}" as ${fullPath}. It is not installed in Family Historian yet.\n\nTo install it, the user can double-click the file, or in FH open Manage Folder Sets in the Records Window and click Import and choose it. Or, if they ask you to, call install_fh_smart_folder with filePath set to the path above to put it straight into FH's Smart Folders\\Custom folder (this needs the FH Bridge running).${pluginNote}`,
  );
}

export const AUTHOR_FH_SMART_FOLDER_DESCRIPTION = `Create a Family Historian Smart Folder set (a tree of folders in the Records Window that groups and filters one record type) as a real .fhsf file in the user's Downloads folder, ready for them to install. It never installs anything into FH itself.

Use it when the user wants a browsable, grouped view of their records (e.g. "people grouped by birth country, then county", "sources by repository"). For one flat re-runnable table use author_fh_query; for a one-off answer use run_lua.

After it saves, tell the user the file's path and that it is not installed yet. They can double-click it, or use Manage Folder Sets -> Import in FH's Records Window. Only if they explicitly ask you to install it for them, call install_fh_smart_folder with the path this tool returned. Do not call install_fh_smart_folder on your own.

Shape: tagType picks the record type; every set automatically starts with an "All ..." folder, so list only your own folders. A folder with just name and children is a plain container. A folder with groupBy, filters or columns is a query folder:
- groupBy: one entry per sub-folder level, outermost first (country, then county). Each becomes a level of nested folders.
- filters: which records the folder shows. Same shapes as author_fh_query (GEN, REL, LST, GRP) but no prompting filters.
- columns: give them only when the folder should show specific display columns; omit to inherit FH's default columns, which is usually right. When given, the first column must be the bare record tag (INDI for individuals; not for FACT, ~SOUR, ~_SHAR sets).
- columnSets: other display columns for particular group values; groupValues lists the values outermost level first. Needs groupBy or a plugin (then the values are the folder names the script returns).
- plugin: for grouping a query cannot do (multi-valued tags such as occupations). plugin.groupByPath (e.g. "~.OCCU") generates the Lua for you; plugin.script is for your own: it must define FH_GetSmartFolderData(tblRecs) and may use only what run_lua's read-only sandbox offers (basic Lua, os.date, the read-side fh* functions, and fhu via require("fhUtils") except its write and dialog methods; declare variables local). Anything else is rejected. The script runs inside FH when the folder opens, so prefer groupByPath.
- children: sub-folders that start from the same records.

FACT, ~SOUR and ~_SHAR sets (facts, source citations, witnesses): query folders do not work for these types in Family Historian, so groupBy, filters, columns and columnSets are rejected there. Group them with plugin folders instead: a folder with plugin.groupByPath or plugin.script (optionally with columns), alone or inside a plain container folder. These sets also appear only in FH's Query Window, never the Records Window.

Expressions: look things up BEFORE writing them, never guess and never probe with run_lua. Tag paths and :QUALIFIERs: search_gedcom_knowledge. Functions: search_fh_help or grep_fh_help (pattern "Function Name:\\s*FactName"). The expression text is NOT checked here, only the structure.

Never overwrites: if a file of that name is already in Downloads the new one is saved as "<Name> V2", then "V3".`;

function makeDefaultAuthorFhSmartFolderDeps(): AuthorFhSmartFolderDeps {
  return {
    downloadsFolder: join(os.homedir(), "Downloads"),
    readdir: (dirPath) => fs.readdir(dirPath),
    // "wx" refuses to overwrite an existing file: a last-line-of-defence race guard on top
    // of the version-name scan, not a substitute for it.
    writeFile: (filePath, content) => fs.writeFile(filePath, content, { flag: "wx" }),
  };
}

const defaultDeps: AuthorFhSmartFolderDeps = makeDefaultAuthorFhSmartFolderDeps();

export function registerAuthorFhSmartFolderTool(
  server: McpServer,
  deps: AuthorFhSmartFolderDeps = defaultDeps,
): void {
  server.registerTool(
    "author_fh_smart_folder",
    { description: AUTHOR_FH_SMART_FOLDER_DESCRIPTION, inputSchema: folderSetInputShape },
    (input) => handleAuthorFhSmartFolder(input as FolderSetInput, deps),
  );
}
