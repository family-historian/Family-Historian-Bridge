import fs from "node:fs/promises";
import os from "node:os";
import { join } from "node:path";
import type { McpServer } from "@modelcontextprotocol/sdk/server/mcp.js";
import type { CallToolResult } from "@modelcontextprotocol/sdk/types.js";
import { textResult } from "./bridgeResponse.js";
import { pickVersionedName, sanitizeFilenameBase } from "./fhFileNaming.js";
import { buildQueryFile, type QueryInput } from "./fhQueryFile.js";
import { queryInputShape } from "./fhQuerySchema.js";

export interface AuthorFhQueryDeps {
  downloadsFolder: string;
  readdir: (dirPath: string) => Promise<string[]>;
  writeFile: (filePath: string, content: string) => Promise<void>;
}

const EXTENSION = ".fhqx";

export async function handleAuthorFhQuery(
  input: QueryInput,
  deps: AuthorFhQueryDeps,
): Promise<CallToolResult> {
  const validation = buildQueryFile(input);
  if (!validation.ok) {
    return textResult(validation.error, true);
  }

  let existingNames: string[];
  try {
    existingNames = await deps.readdir(deps.downloadsFolder);
  } catch (err) {
    const message = err instanceof Error ? err.message : String(err);
    return textResult(`Could not read the Downloads folder at ${deps.downloadsFolder}: ${message}`, true);
  }

  const finalName = pickVersionedName(existingNames, sanitizeFilenameBase(input.name), EXTENSION);
  // The file name, the query name and (unless the caller chose one) the title all carry the
  // version, so two copies are told apart in FH's list and on a printed report.
  const built = buildQueryFile({ ...input, name: finalName, title: input.title ?? finalName });
  if (!built.ok) {
    return textResult(built.error, true);
  }
  const filename = `${finalName}${EXTENSION}`;
  const fullPath = join(deps.downloadsFolder, filename);
  try {
    await deps.writeFile(fullPath, built.content);
  } catch (err) {
    const message = err instanceof Error ? err.message : String(err);
    return textResult(`Could not write the query file to ${fullPath}: ${message}`, true);
  }

  return textResult(
    `Saved the query "${finalName}" as ${fullPath}. It is not installed in Family Historian yet.\n\nTo install it, the user can double-click the file, or in FH open the Query Window's Manage Queries dialog and click Import and choose it. Or, if they ask you to, call install_fh_query with filePath set to the path above to put it straight into FH's Queries\\Custom folder (this needs the FH Bridge running).`,
  );
}

export const AUTHOR_FH_QUERY_DESCRIPTION = `Create a Family Historian Query (a saved, re-runnable table over one record type) as a real .fhqx file in the user's Downloads folder, ready for them to install. It never installs anything into FH itself.

Use it when the user wants a reusable list or report they will run again (e.g. "men born 1874-1900", "people with no birth place"). For a one-off answer use run_lua instead; for a standalone plugin use author_fh_plugin.

After it saves, tell the user the file's path and that it is not installed yet. They can double-click it, or use Manage Queries -> Import in FH's Query Window. Only if they explicitly ask you to install it for them, call install_fh_query with the path this tool returned. Do not call install_fh_query on your own.

Columns: one entry per column, with heading and expression. An expression is either a tag path (INDI, INDI.BIRT.DATE:COMPACT, INDI.BIRT[preferred].PLAC, INDI.NAME[2]) or starts with "=" for a function (=RecordId(), =LifeDates(,STD), =HasFlag(,"Living")). Make the first column the bare record tag (INDI for individuals). sort: "asc"/"desc" on the column(s) to order by. columnType "hidden" for sort-only keys.

Filters (all must match, or any if ungroupedFilters is "or"):
- GEN: expression + operator (= > >= < <= begins ends contains null null/empty exists true is) + value. Negate with inverse: true, never with a made-up operator. value is TYPE,payload: TEXT,"x"  NUMBER,0  ENUM,"M"  BOOL,True  DATE,"1874". description is optional; one is generated if you omit it.
- REL: relType ANC, DESC or SPOUSE with maxGens (0 = unlimited), incOriginal, incSpouses. Individuals queries only.
- LST: membership of a Named List, by list name. Not for FACT, ~SOUR or ~_SHAR queries.
- GRP: groupType "and"/"or" around a nested filters list.
- Any GEN or REL filter can prompt: set prompt to a label and FH asks the user for the value each time the query runs; refer to it in expressions as ["Label"]. listValues offers a pick-list.

DATE values must be a bare year (DATE,"1874") or upper-case GEDCOM style (DATE,"1 JAN 1874"). Mixed case such as "1 Jan 1874" silently returns no rows, so this tool upper-cases the value for you. For "born between X and Y" use =EstimatedBirthDate(,LATEST,2) and =EstimatedBirthDate(,EARLIEST,2) rather than INDI.BIRT.DATE: they include people with no recorded birth whose date can be inferred from relatives.

The expression text is NOT checked here, only the structure. Before using a function you are unsure of, look up its exact signature with search_fh_help or grep_fh_help (never probe it live with run_lua), since a wrong expression produces a query that loads but shows blanks or nothing.

Never overwrites: if a file of that name is already in Downloads the new one is saved as "<Name> V2", then "V3".`;

function makeDefaultAuthorFhQueryDeps(): AuthorFhQueryDeps {
  return {
    downloadsFolder: join(os.homedir(), "Downloads"),
    readdir: (dirPath) => fs.readdir(dirPath),
    // "wx" refuses to overwrite an existing file: a last-line-of-defence race guard on top
    // of the version-name scan, not a substitute for it.
    writeFile: (filePath, content) => fs.writeFile(filePath, content, { flag: "wx" }),
  };
}

const defaultDeps: AuthorFhQueryDeps = makeDefaultAuthorFhQueryDeps();

export function registerAuthorFhQueryTool(server: McpServer, deps: AuthorFhQueryDeps = defaultDeps): void {
  server.registerTool(
    "author_fh_query",
    { description: AUTHOR_FH_QUERY_DESCRIPTION, inputSchema: queryInputShape },
    (input) => handleAuthorFhQuery(input as QueryInput, deps),
  );
}
