import fs from "node:fs/promises";
import type { McpServer } from "@modelcontextprotocol/sdk/server/mcp.js";
import type { CallToolResult } from "@modelcontextprotocol/sdk/types.js";
import { z } from "zod";
import {
  queryBridgeVersion as defaultQueryBridgeVersion,
  runLuaOnBridge as defaultRunLuaOnBridge,
} from "./bridgeClient.js";
import { textResult } from "./bridgeResponse.js";
import { resolveFhDataFolder, type FhDataFolderDeps } from "./fhDataFolder.js";
import {
  buildQueryFile,
  FILTER_OPERATORS,
  QUERY_TYPES,
  type QueryFilter,
  type QueryInput,
} from "./fhQueryFile.js";
import { SERVER_VERSION } from "./serverVersion.js";
import { appendVersionNote } from "./versionCheck.js";

export interface CreateFhQueryDeps extends FhDataFolderDeps {
  readdir: (dirPath: string) => Promise<string[]>;
  writeFile: (filePath: string, content: string) => Promise<void>;
}

export type CreateFhQueryInput = QueryInput & { path?: string };

const EXTENSION = ".fhqx";

function sanitizeFilenameBase(name: string): string {
  // oxlint-disable-next-line no-control-regex -- intentional: stripping control chars is the point.
  return name.trim().replace(/[<>:"/\\|?*\x00-\x1F]/g, "_");
}

// The plain name is used while it is free; after that V2, V3, ... Names compare
// case-insensitively because Windows file names do.
function pickFinalName(existingNames: string[], base: string): string {
  const lowered = existingNames.map((name) => name.toLowerCase());
  if (!lowered.includes(`${base}${EXTENSION}`.toLowerCase())) {
    return base;
  }
  const escapedBase = base.replace(/[.*+?^${}()|[\]\\]/g, "\\$&");
  const pattern = new RegExp(`^${escapedBase} V(\\d+)\\${EXTENSION}$`, "i");
  let highest = 1;
  for (const name of existingNames) {
    const match = name.match(pattern);
    if (match) {
      highest = Math.max(highest, Number(match[1]));
    }
  }
  return `${base} V${highest + 1}`;
}

export async function handleCreateFhQuery(
  input: CreateFhQueryInput,
  deps: CreateFhQueryDeps,
): Promise<CallToolResult> {
  const { path: explicitPath, ...query } = input;

  const validation = buildQueryFile(query);
  if (!validation.ok) {
    return textResult(validation.error, true);
  }

  const resolved = await resolveFhDataFolder(deps, explicitPath, "Queries\\Custom", "create_fh_query", "Queries\\Custom");
  if ("errorResult" in resolved) {
    return resolved.errorResult;
  }

  let existingNames: string[];
  try {
    existingNames = await deps.readdir(resolved.path);
  } catch (err) {
    const message = err instanceof Error ? err.message : String(err);
    return textResult(`Could not read the Queries\\Custom folder at ${resolved.path}: ${message}`, true);
  }

  const finalName = pickFinalName(existingNames, sanitizeFilenameBase(query.name));
  const built = buildQueryFile({ ...query, name: finalName, title: query.title ?? query.name });
  if (!built.ok) {
    return textResult(built.error, true);
  }

  const filename = `${finalName}${EXTENSION}`;
  const fullPath = `${resolved.path}\\${filename}`;
  try {
    await deps.writeFile(fullPath, built.content);
  } catch (err) {
    const message = err instanceof Error ? err.message : String(err);
    return textResult(`Could not write the query file to ${fullPath}: ${message}`, true);
  }

  return appendVersionNote(
    textResult(
      `Created query "${finalName}" as ${filename} in FH's Queries\\Custom folder (${resolved.path}).\n\nFH picks up new files there without a restart or reopening the Queries window: it should appear in the Queries list${
        query.menuGroups?.some((group) => group !== "") ? ` under "${query.menuGroups.find((group) => group !== "")}"` : ""
      }.`,
    ),
    resolved.versionNote,
  );
}

function makeDefaultCreateFhQueryDeps(): CreateFhQueryDeps {
  return {
    runLuaOnBridge: defaultRunLuaOnBridge,
    queryBridgeVersion: () => defaultQueryBridgeVersion(SERVER_VERSION),
    readdir: (dirPath) => fs.readdir(dirPath),
    // "wx" refuses to overwrite an existing file: a last-line-of-defence race guard on top
    // of the version-name scan above, not a substitute for it.
    writeFile: (filePath, content) => fs.writeFile(filePath, content, { flag: "wx" }),
  };
}

const defaultDeps: CreateFhQueryDeps = makeDefaultCreateFhQueryDeps();

export const CREATE_FH_QUERY_DESCRIPTION = `Create a Family Historian Query (a saved, re-runnable table over one record type) and write it into FH's Queries\\Custom folder, where it appears in the Queries window straight away: no restart, no reopening.

Use it when the user wants a reusable list or report they will run again (e.g. "men born 1874-1900", "people with no birth place"). For a one-off answer use run_lua instead; for a standalone plugin use author_fh_plugin.

Never overwrites. If a query of that name already exists the new one is saved as "<Name> V2", then "V3", and so on; the result reports the final name, so tell the user it.

Columns: one entry per column, with heading and expression. An expression is either a tag path (INDI, INDI.BIRT.DATE:COMPACT, INDI.BIRT[preferred].PLAC, INDI.NAME[2]) or starts with "=" for a function (=RecordId(), =LifeDates(,STD), =HasFlag(,"Living")). Make the first column the bare record tag (INDI for individuals). sort: "asc"/"desc" on the column(s) to order by. columnType "hidden" for sort-only keys.

Filters (all must match, or any if ungroupedFilters is "or"):
- GEN: expression + operator (= > >= < <= begins ends contains null null/empty exists true is) + value. Negate with inverse: true, never with a made-up operator. value is TYPE,payload: TEXT,"x"  NUMBER,0  ENUM,"M"  BOOL,True  DATE,"1874". description is optional; one is generated if you omit it.
- REL: relType ANC, DESC or SPOUSE with maxGens (0 = unlimited), incOriginal, incSpouses. Individuals queries only.
- LST: membership of a Named List, by list name.
- GRP: groupType "and"/"or" around a nested filters list.
- Any GEN or REL filter can prompt: set prompt to a label and FH asks the user for the value each time the query runs; refer to it in expressions as ["Label"]. listValues offers a pick-list.

DATE values must be a bare year (DATE,"1874") or upper-case GEDCOM style (DATE,"1 JAN 1874"). Mixed case such as "1 Jan 1874" silently returns no rows, so this tool upper-cases the value for you. For "born between X and Y" use =EstimatedBirthDate(,LATEST,2) and =EstimatedBirthDate(,EARLIEST,2) rather than INDI.BIRT.DATE: they include people with no recorded birth whose date can be inferred from relatives.

The expression text is NOT checked here, only the structure. Before using a function you are unsure of, look up its exact signature with search_fh_help or grep_fh_help (never probe it live with run_lua), since a wrong expression produces a query that loads but shows blanks or nothing.

Requires an active Bridge Session (same as run_lua) to look up FH's folder location live. If none is running, tell the user to click Start and retry, or ask them to confirm their Queries\\Custom path and pass it as path.`;

const listValueSchema = z.object({
  match: z.enum(["text", "all", "none"]).optional().describe("text (default) is a value to pick; all matches every row; none matches no row."),
  text: z.string(),
});

const promptSchema = z
  .string()
  .optional()
  .describe("Makes this a parameter: FH asks for the value when the query runs, under this label.");

const generalFilterSchema = z.object({
  type: z.literal("GEN"),
  description: z.string().optional().describe("Plain-words summary shown to the user. Generated if omitted."),
  expression: z.string(),
  operator: z.enum(FILTER_OPERATORS),
  inverse: z.boolean().optional(),
  matchCase: z.boolean().optional(),
  value: z.string().optional().describe('TYPE,payload, e.g. TEXT,"x", NUMBER,0, ENUM,"M", DATE,"1874". Omit for null, null/empty, exists, true.'),
  prompt: promptSchema,
  listValues: z.array(listValueSchema).optional(),
});

const relationshipFilterSchema = z.object({
  type: z.literal("REL"),
  relType: z.enum(["ANC", "DESC", "SPOUSE"]),
  inverse: z.boolean().optional(),
  maxGens: z.number().int().min(0).optional(),
  incOriginal: z.boolean().optional(),
  incSpouses: z.boolean().optional(),
  prompt: promptSchema,
});

const namedListFilterSchema = z.object({
  type: z.literal("LST"),
  list: z.string(),
  inverse: z.boolean().optional(),
});

type GroupFilterShape = { type: "GRP"; groupType: "and" | "or"; filters: QueryFilter[] };

const filterSchema: z.ZodType<QueryFilter> = z.lazy(() =>
  z.union([generalFilterSchema, relationshipFilterSchema, namedListFilterSchema, groupFilterSchema]),
);

const groupFilterSchema: z.ZodType<GroupFilterShape> = z.object({
  type: z.literal("GRP"),
  groupType: z.enum(["and", "or"]),
  filters: z.array(filterSchema),
});

const columnSchema = z.object({
  heading: z.string(),
  expression: z.string().describe("Tag path (INDI.BIRT.DATE:COMPACT) or =Function(...)."),
  width: z.number().int().positive().optional().describe("In quarter-characters; default 80."),
  sort: z.enum(["asc", "desc"]).optional(),
  align: z.enum(["left", "centre", "right"]).optional(),
  columnType: z.enum(["normal", "hidden", "buddy"]).optional(),
});

export function registerCreateFhQueryTool(server: McpServer, deps: CreateFhQueryDeps = defaultDeps): void {
  server.registerTool(
    "create_fh_query",
    {
      description: CREATE_FH_QUERY_DESCRIPTION,
      inputSchema: {
        name: z.string().describe("The query's name; also its file name."),
        queryType: z.enum(QUERY_TYPES).describe("What each result row is: INDI individuals, FAM families, FACT facts, ..."),
        description: z.string().describe("What the query finds, in a sentence."),
        title: z.string().optional().describe("Report title when printed. Defaults to the name."),
        printOrientation: z.enum(["landscape", "portrait"]).optional(),
        menuGroups: z
          .array(z.string())
          .max(3)
          .optional()
          .describe('Where it appears in FH\'s query menu, e.g. ["Dates, Timelines and Living"] or "Facts and Events | Deaths" for a submenu.'),
        columns: z.array(columnSchema).min(1),
        filters: z.array(filterSchema).optional(),
        ungroupedFilters: z.literal("or").optional().describe('"or" matches rows passing ANY top-level filter instead of ALL.'),
        path: z
          .string()
          .optional()
          .describe("Explicit path to FH's Queries\\Custom folder, used only when no Bridge Session is running to look it up. Ask the user to confirm it rather than guessing."),
      },
    },
    (input) => handleCreateFhQuery(input as CreateFhQueryInput, deps),
  );
}
