import { findDisallowedLuaNames } from "./fhFolderScriptCheck.js";
import {
  QUERY_TYPES,
  encode,
  encodeColumn,
  encodeFilter,
  validateFilters,
  type QueryColumn,
  type QueryFilter,
  type QueryType,
} from "./fhQueryFile.js";

const UTF8_BOM = "﻿";
const CRLF = "\r\n";

// The name of the always-present first folder, as in FH's own 13 standard sets.
const ALL_FOLDER_NAMES: Record<QueryType, string> = {
  INDI: "All Individuals",
  FAM: "All Families",
  FACT: "All Facts (events and attributes)",
  OBJE: "All Media",
  NOTE: "All Note Records",
  SOUR: "All Sources",
  REPO: "All Repositories",
  SUBM: "All Submitters",
  SUBN: "All Submissions",
  _PLAC: "All Places",
  _ADDR: "All Addresses",
  _RNOT: "All Research Notes",
  _SRCT: "All Source Templates",
  "~SOUR": "All Source Citations",
  "~_SHAR": "All Witnesses",
};

export type GroupByColumn = Omit<QueryColumn, "columnType">;

export interface ColumnSetInput {
  groupValues: string[];
  columns: QueryColumn[];
}

export interface FolderInput {
  name: string;
  /** One expression per sub-folder level, outermost first. */
  groupBy?: GroupByColumn[];
  /** Display columns; given, the folder is `query`, otherwise `query-ex-cols`. */
  columns?: QueryColumn[];
  filters?: QueryFilter[];
  /** Per-group column overrides; each lists the group values (outermost level first) it applies to. */
  columnSets?: ColumnSetInput[];
  /** A Lua-driven folder: either a generated grouping by a tag path, or the caller's own script. */
  plugin?: { groupByPath: string } | { script: string };
  children?: FolderInput[];
}

export interface FolderSetInput {
  name: string;
  tagType: QueryType;
  description: string;
  folders: FolderInput[];
}

export type BuildFolderSetFileResult = { ok: true; content: string } | { ok: false; error: string };

// FH inserts the bare record column itself when a query lacks one; writing it keeps the file
// what FH would save.
const DEFAULT_RECORD_COLUMN: QueryColumn = { heading: "Record", expression: "", width: 120, sort: "asc" };

function queryColumns(folder: FolderInput, tagType: QueryType): QueryColumn[] {
  const groups = (folder.groupBy ?? []).map((group): QueryColumn => ({ ...group, columnType: "group-by" }));
  return [...groups, ...(folder.columns ?? [{ ...DEFAULT_RECORD_COLUMN, expression: tagType }])];
}

function encodeQuery(columns: QueryColumn[], filters: string[], tagType: QueryType): string[] {
  const lines = [
    `,"query":{"type":"query"`,
    `,"version":6`,
    `,"name":""`,
    `,"query-type":${encode(tagType)}`,
    `,"description":""`,
    `,"columns":[${columns.map(encodeColumn).join(",")}]`,
  ];
  if (filters.length) {
    lines.push(`,"filters":[${filters.join(",")}]`);
  }
  lines[lines.length - 1] += "}";
  return lines;
}

// FH starts the first child on a new line and separates the rest with a line break too.
function encodeFolderNode(
  name: string,
  subtype: string,
  queryLines: string[],
  children: string[],
  pluginScript?: string,
): string {
  const lines = [`{"type":"folder"`, `,"name":${encode(name)}`, `,"subtype":${encode(subtype)}`, `,"auto-template":false`, ...queryLines];
  if (pluginScript !== undefined) {
    lines.push(`,"plugin-script":${encode(pluginScript)}`);
  }
  if (children.length) {
    lines.push(`,"children":[`, `${children.join(`${CRLF},`)}]`);
  }
  lines[lines.length - 1] += "}";
  return lines.join(CRLF);
}

function groupingScript(title: string, path: string): string {
  return [
    "--[[",
    `@Title: ${title.replace(/[\r\n]+/g, " ")}`,
    "@Type: Smart Folder",
    "@Author: AI Connector",
    "@Version: 1.0",
    "@Description: Groups records by the values at one tag path.",
    "]]",
    "",
    "fhInitialise(8);",
    "",
    "local g_pi = fhNewItemPtr();",
    "",
    "function FH_GetSmartFolderData(tblInds)",
    "\tlocal tblResult = {};",
    "\tlocal tblWork = {};",
    "\tfor iIndex = 1, #tblInds do",
    "\t\tlocal pi = tblInds[iIndex];",
    `\t\tg_pi:MoveTo(pi, ${encode(path)});`,
    "\t\twhile g_pi:IsNotNull() do",
    "\t\t\tlocal sValue = fhGetValueAsText(g_pi);",
    '\t\t\tif sValue ~= "" then',
    "\t\t\t\tlocal tblValue = tblWork[sValue];",
    "\t\t\t\tif tblValue == nil then",
    "\t\t\t\t\ttblValue = {};",
    '\t\t\t\t\ttblValue["name"] = sValue;',
    "\t\t\t\t\ttblWork[sValue] = tblValue;",
    "\t\t\t\t\ttable.insert(tblResult, tblValue);",
    "\t\t\t\tend",
    "\t\t\t\ttable.insert(tblValue, pi:Clone());",
    "\t\t\tend",
    '\t\t\tg_pi:MoveNext("SAME_TAG");',
    "\t\tend",
    "\tend",
    "\ttable.sort(tblResult, function(a,b) return (string.lower(a.name) < string.lower(b.name)) end);",
    "\treturn tblResult;",
    "end",
    "",
  ].join(CRLF);
}

function pluginScript(folder: FolderInput): string | undefined {
  if (!folder.plugin) {
    return undefined;
  }
  return "script" in folder.plugin
    ? folder.plugin.script
    : groupingScript(folder.name, folder.plugin.groupByPath);
}

function hasQuery(folder: FolderInput): boolean {
  return Boolean(folder.groupBy?.length || folder.columns || folder.filters?.length || folder.columnSets?.length);
}

function encodeColumnSet(folder: FolderInput, set: ColumnSetInput, tagType: QueryType): string {
  const gby = set.groupValues.map((value) => `{"filter-type":"GBY","value":${encode(value)}}`);
  const columns = queryColumns({ groupBy: folder.groupBy, columns: set.columns, name: "" }, tagType);
  return encodeFolderNode("", "column-set", encodeQuery(columns, gby, tagType), []);
}

function encodeFolder(folder: FolderInput, tagType: QueryType): string {
  const columnSets = (folder.columnSets ?? []).map((set) => encodeColumnSet(folder, set, tagType));
  const nested = [...columnSets, ...(folder.children ?? []).map((child) => encodeFolder(child, tagType))];
  const script = pluginScript(folder);
  if (script !== undefined) {
    const query = folder.columns ? encodeQuery(folder.columns, [], tagType) : [];
    return encodeFolderNode(folder.name, folder.columns ? "plugin-query" : "plugin", query, nested, script);
  }
  if (!hasQuery(folder)) {
    return encodeFolderNode(folder.name, "std", [], nested);
  }
  const columns = queryColumns(folder, tagType);
  const filters = (folder.filters ?? []).map(encodeFilter);
  return encodeFolderNode(folder.name, folder.columns ? "query" : "query-ex-cols", encodeQuery(columns, filters, tagType), nested);
}

// Rows that are not records, so their first column is not the record itself.
const UNSUPPORTED_TAG_TYPES: readonly QueryType[] = ["FACT", "~SOUR", "~_SHAR"];

/** Folder set types the tool writes: the record types. */
export const SUPPORTED_TAG_TYPES: readonly QueryType[] = QUERY_TYPES.filter((type) => !UNSUPPORTED_TAG_TYPES.includes(type));

function unsupportedTagType(tagType: string): string | null {
  return UNSUPPORTED_TAG_TYPES.includes(tagType as QueryType)
    ? `${tagType} folder sets are not supported: FH shows them only in the Query Window, never the Records Window, which would confuse users. Use one of: ${SUPPORTED_TAG_TYPES.join(", ")}.`
    : null;
}

function findPrompt(filters: QueryFilter[], path: string): string | null {
  for (const [index, filter] of filters.entries()) {
    const here = `${path}[${index}]`;
    if (filter.type === "GRP") {
      const nested = findPrompt(filter.filters, `${here}.filters`);
      if (nested) {
        return nested;
      }
    } else if ("prompt" in filter && filter.prompt !== undefined) {
      return `${here}.prompt: parameter prompts are not supported in smart folders. Use a fixed value.`;
    }
  }
  return null;
}

function validateDisplayColumns(columns: QueryColumn[], path: string, tagType: QueryType): string | null {
  for (const [index, column] of columns.entries()) {
    if (column.heading.trim() === "" || column.expression.trim() === "") {
      return `${path}[${index}] needs a heading and an expression.`;
    }
  }
  if (columns.length > 0 && columns[0].expression !== tagType) {
    return `${path}[0].expression must be "${tagType}", the bare record column: FH requires it first among a ${tagType} folder's display columns.`;
  }
  return null;
}

function validatePlugin(folder: FolderInput, path: string): string | null {
  const plugin = folder.plugin!;
  if (folder.groupBy?.length || folder.filters?.length) {
    return `${path}: a plugin folder is grouped by its script, so groupBy and filters do not apply.`;
  }
  if ("script" in plugin) {
    if (!plugin.script.includes("FH_GetSmartFolderData")) {
      return `${path}.plugin.script must define FH_GetSmartFolderData(tblRecs).`;
    }
    const banned = findDisallowedLuaNames(plugin.script);
    return banned.length
      ? `${path}.plugin.script uses ${banned.join(", ")}, which run_lua's read-only sandbox does not offer. Folder scripts run whenever the folder opens, so they may only read records with the sandbox's read-only functions (declare variables with local).`
      : null;
  }
  return plugin.groupByPath.trim() === "" || /["\\\r\n]/.test(plugin.groupByPath)
    ? `${path}.plugin.groupByPath must be a tag path such as ~.OCCU, without quotes or backslashes.`
    : null;
}

function validateFolder(folder: FolderInput, path: string, tagType: QueryType): string | null {
  if (folder.name.trim() === "") {
    return `${path}.name must not be empty.`;
  }
  const groupLevels = folder.groupBy?.length ?? 0;
  if (folder.plugin) {
    const pluginProblem = validatePlugin(folder, path);
    if (pluginProblem) {
      return pluginProblem;
    }
  }
  const problems = [
    folder.columns ? validateDisplayColumns(folder.columns, `${path}.columns`, tagType) : null,
    validateFilters(folder.filters ?? [], `${path}.filters`, tagType),
    findPrompt(folder.filters ?? [], `${path}.filters`),
  ];
  for (const [index, set] of (folder.columnSets ?? []).entries()) {
    const setPath = `${path}.columnSets[${index}]`;
    // A plugin names its own folder levels, so only a query folder can be checked against groupBy.
    const maxValues = folder.plugin ? Infinity : groupLevels;
    if (set.groupValues.length === 0 || set.groupValues.length > maxValues) {
      problems.push(
        groupLevels === 0 && !folder.plugin
          ? `${setPath}: a column set applies to a group, so the folder needs groupBy.`
          : `${setPath}.groupValues must name between 1 and ${folder.plugin ? "as many" : groupLevels} group values (outermost level first).`,
      );
    }
    problems.push(validateDisplayColumns(set.columns, `${setPath}.columns`, tagType));
  }
  for (const [index, child] of (folder.children ?? []).entries()) {
    problems.push(validateFolder(child, `${path}.children[${index}]`, tagType));
  }
  return problems.find((problem) => problem !== null) ?? null;
}

export function buildFolderSetFile(input: FolderSetInput): BuildFolderSetFileResult {
  if (!(QUERY_TYPES as readonly string[]).includes(input.tagType)) {
    return { ok: false, error: `tagType "${input.tagType}" is not valid. Use one of: ${SUPPORTED_TAG_TYPES.join(", ")}.` };
  }
  const unsupported = unsupportedTagType(input.tagType);
  if (unsupported) {
    return { ok: false, error: unsupported };
  }
  if (input.name.trim() === "") {
    return { ok: false, error: "name must not be empty." };
  }
  for (const [index, folder] of input.folders.entries()) {
    const problem = validateFolder(folder, `folders[${index}]`, input.tagType);
    if (problem) {
      return { ok: false, error: problem };
    }
  }
  const headLines = [
    `{"type":"folder-set"`,
    `,"tag-type":${encode(input.tagType)}`,
    `,"desc":${encode(input.description.replace(/\r?\n/g, "\r\n"))}`,
    `,"folders":[{"type":"folder"`,
    `,"name":${encode(ALL_FOLDER_NAMES[input.tagType])}`,
    `,"subtype":"std"`,
    `,"auto-template":false}`,
  ];
  // FH joins sibling folders on the same line as the previous one's closing brace.
  const folders = input.folders.map((folder) => `,${encodeFolder(folder, input.tagType)}`).join("");
  const content = `${headLines.join(CRLF)}${folders}]}`;
  return { ok: true, content: UTF8_BOM + content };
}

function pluginScripts(folders: unknown[]): string[] {
  return folders.flatMap((folder) => {
    const node = folder as Record<string, unknown>;
    const own = typeof node["plugin-script"] === "string" ? [node["plugin-script"]] : [];
    return [...own, ...(Array.isArray(node["children"]) ? pluginScripts(node["children"]) : [])];
  });
}

/** Checks a `.fhsf` text is a folder set FH can load; `hasPlugin` marks embedded Lua. */
export function readFolderSetFile(
  content: string,
): { ok: true; tagType: QueryType; hasPlugin: boolean } | { ok: false; error: string } {
  let parsed: unknown;
  try {
    parsed = JSON.parse(content.replace(/^﻿/, ""));
  } catch {
    return { ok: false, error: "The file is not valid JSON, so it is not a Family Historian folder set." };
  }
  const set = parsed as Record<string, unknown> | null;
  if (typeof set !== "object" || set === null || set["type"] !== "folder-set") {
    return { ok: false, error: 'The file is not a folder set: its "type" is not "folder-set".' };
  }
  const tagType = String(set["tag-type"]);
  if (!(QUERY_TYPES as readonly string[]).includes(tagType)) {
    return { ok: false, error: `The file's "tag-type" is not one of: ${SUPPORTED_TAG_TYPES.join(", ")}.` };
  }
  const unsupported = unsupportedTagType(tagType);
  if (unsupported) {
    return { ok: false, error: unsupported };
  }
  if (!Array.isArray(set["folders"]) || set["folders"].length === 0) {
    return { ok: false, error: "The folder set has no folders." };
  }
  const scripts = pluginScripts(set["folders"]);
  for (const script of scripts) {
    const banned = findDisallowedLuaNames(script);
    if (banned.length) {
      return {
        ok: false,
        error: `A plugin script in the folder set uses ${banned.join(", ")}, which run_lua's read-only sandbox does not offer, so it was not accepted.`,
      };
    }
  }
  return { ok: true, tagType: tagType as QueryType, hasPlugin: scripts.length > 0 };
}
