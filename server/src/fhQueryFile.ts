const UTF8_BOM = "\uFEFF";
const CRLF = "\r\n";

// FH compares FACT, ~SOUR and ~_SHAR case-sensitively in folder sets, so the tags are
// always written exactly as listed here.
export const QUERY_TYPES = [
  "INDI",
  "FAM",
  "NOTE",
  "OBJE",
  "REPO",
  "SOUR",
  "SUBM",
  "SUBN",
  "_SRCT",
  "_PLAC",
  "_ADDR",
  "_RNOT",
  "FACT",
  "~SOUR",
  "~_SHAR",
] as const;

export type QueryType = (typeof QUERY_TYPES)[number];

// The strings FH stores for GEN filters; the UI's friendlier wording is never written.
export const FILTER_OPERATORS = [
  "=",
  ">",
  ">=",
  "<",
  "<=",
  "begins",
  "ends",
  "contains",
  "null",
  "null/empty",
  "exists",
  "true",
  "is",
] as const;

const OPERATORS_WITHOUT_VALUE: readonly string[] = ["null", "null/empty", "exists", "true"];
const VALUE_TYPES = ["TEXT", "DATE", "NUMBER", "FLOAT", "ENUM", "BOOL", "MMDD", "SPAN", "TAGADDR", "ALL", "NO-VALUE"];
const REL_TYPES = ["ANC", "DESC", "SPOUSE"] as const;
// Not rows of a record: FH rejects named-list filters on these.
const NON_RECORD_QUERY_TYPES: readonly string[] = ["FACT", "~SOUR", "~_SHAR"];
const MAX_MENU_GROUPS = 3;
const DEFAULT_WIDTH = 80;

export interface QueryColumn {
  heading: string;
  expression: string;
  width?: number;
  sort?: "asc" | "desc";
  align?: "left" | "centre" | "right";
  columnType?: "normal" | "hidden" | "buddy" | "group-by";
}

export interface ListValue {
  /** "text" (default) is a value to pick; "all" matches every row; "none" matches none. */
  match?: "text" | "all" | "none";
  text: string;
}

interface PromptFields {
  /** Makes the filter a parameter: FH asks for the value at run time, under this label. */
  prompt?: string;
}

export interface GeneralFilter extends PromptFields {
  type: "GEN";
  /** Plain-words summary shown to the user; generated from the other fields when omitted. */
  description?: string;
  expression: string;
  operator: string;
  inverse?: boolean;
  matchCase?: boolean;
  /** Typed value string as FH stores it, e.g. `ENUM,"M"` or `DATE,"1 JAN 1874"`. */
  value?: string;
  /** With `prompt`: offer these values to pick from instead of free entry. */
  listValues?: ListValue[];
}

export interface RelationshipFilter extends PromptFields {
  type: "REL";
  relType: (typeof REL_TYPES)[number];
  inverse?: boolean;
  /** 0 (default) is unlimited. */
  maxGens?: number;
  incOriginal?: boolean;
  incSpouses?: boolean;
}

export interface NamedListFilter {
  type: "LST";
  list: string;
  inverse?: boolean;
}

export interface GroupFilter {
  type: "GRP";
  groupType: "and" | "or";
  filters: QueryFilter[];
}

export type QueryFilter = GeneralFilter | RelationshipFilter | NamedListFilter | GroupFilter;

export interface QueryInput {
  name: string;
  queryType: QueryType;
  description: string;
  title?: string;
  printOrientation?: "landscape" | "portrait";
  /** Up to three FH query-menu groups; a "A | B" entry is a submenu path. */
  menuGroups?: string[];
  columns: QueryColumn[];
  filters?: QueryFilter[];
  /** "or" combines the top-level filters with OR instead of the default AND. */
  ungroupedFilters?: "or";
}

export type BuildQueryFileResult = { ok: true; content: string } | { ok: false; error: string };

// FH escapes every forward slash as \/ and writes everything else literally, so
// JSON.stringify alone would produce a file that differs from FH's own on save.
export function encode(value: unknown): string {
  return JSON.stringify(value).replace(/\//g, "\\/");
}

export function encodeObject(members: [string, unknown][]): string {
  return `{${members.map(([key, value]) => `${encode(key)}:${encode(value)}`).join(",")}}`;
}

export function encodeColumn(column: QueryColumn): string {
  const members: [string, unknown][] = [
    ["type", "column"],
    ["width", column.width ?? DEFAULT_WIDTH],
    ["heading", column.heading],
    ["expression", column.expression],
  ];
  if (column.sort) {
    members.push(["sort", column.sort]);
  }
  members.push(
    ["column-type", column.columnType ?? "normal"],
    ["enabled", 1],
    ["align", column.align ?? "left"],
  );
  return encodeObject(members);
}

// FH silently returns no rows for a DATE value with a mixed-case month ("1 Jan 1874"),
// so the GEDCOM-style upper-case form is the only one written.
function normaliseFilterValue(value: string): string {
  const match = value.match(/^(DATE,")(.*)(")$/i);
  return match ? `DATE,"${match[2].toUpperCase()}"` : value;
}

// "TEXT,\"Open\"" -> Open, "NUMBER,0" -> 0; the TYPE prefix and quoting are storage detail.
function displayValue(value: string): string {
  const payload = value.slice(value.indexOf(",") + 1);
  return payload.replace(/^"(.*)"$/, "$1").replace(/""/g, '"');
}

function describeGeneralFilter(filter: GeneralFilter): string {
  const parts = [filter.expression, filter.operator];
  if (filter.prompt !== undefined) {
    parts.push(`["${filter.prompt}"]`);
  } else if (filter.value !== undefined) {
    parts.push(displayValue(filter.value));
  }
  const summary = parts.join(" ");
  return filter.inverse ? `not (${summary})` : summary;
}

function promptMembers(filter: PromptFields): [string, unknown][] {
  return filter.prompt === undefined ? [] : [["prompt", 1], ["prompt-label", filter.prompt]];
}

export function encodeFilter(filter: QueryFilter): string {
  switch (filter.type) {
    case "GEN": {
      const members: [string, unknown][] = [
        ["filter-type", "GEN"],
        ["description", filter.description ?? describeGeneralFilter(filter)],
        ["expression", filter.expression],
        ["operator", filter.operator],
        ["inverse", filter.inverse ? 1 : 0],
        ["match-case", filter.matchCase ? 1 : 0],
      ];
      if (filter.value !== undefined) {
        members.push(["value", normaliseFilterValue(filter.value)]);
      }
      members.push(...promptMembers(filter));
      if (filter.listValues?.length) {
        members.push(
          ["use-list-values", 1],
          ["list-values", filter.listValues.map((item) => ({ match: item.match ?? "text", text: item.text }))],
        );
      }
      members.push(["enabled", 1]);
      return encodeObject(members);
    }
    case "REL":
      return encodeObject([
        ["filter-type", "REL"],
        ["rel-type", filter.relType],
        ["inverse", filter.inverse ? 1 : 0],
        ["max-gens", filter.maxGens ?? 0],
        ["inc-original", filter.incOriginal ? 1 : 0],
        ["inc-spouses", filter.incSpouses ? 1 : 0],
        ...promptMembers(filter),
        ["enabled", 1],
      ]);
    case "LST":
      return encodeObject([
        ["filter-type", "LST"],
        ["inverse", filter.inverse ? 1 : 0],
        ["list", filter.list],
        ["enabled", 1],
      ]);
    case "GRP":
      return `{"filter-type":"GRP","group-type":${encode(filter.groupType)},"child-filters":[${filter.filters
        .map(encodeFilter)
        .join(",")}],"enabled":1}`;
  }
}

function validatePrompt(filter: PromptFields, path: string): string | null {
  return filter.prompt !== undefined && filter.prompt.trim() === ""
    ? `${path}.prompt must not be empty when given: it is the label FH shows.`
    : null;
}

function validateGeneralFilter(filter: GeneralFilter, path: string): string | null {
  if (!(FILTER_OPERATORS as readonly string[]).includes(filter.operator)) {
    return `${path}.operator "${filter.operator}" is not one FH stores. Use one of: ${FILTER_OPERATORS.join(", ")}.`;
  }
  if (filter.value === undefined) {
    if (!OPERATORS_WITHOUT_VALUE.includes(filter.operator)) {
      return `${path}.value is required for operator "${filter.operator}".`;
    }
  } else {
    const type = filter.value.split(",", 1)[0].toUpperCase();
    if (!filter.value.includes(",") || !VALUE_TYPES.includes(type)) {
      return `${path}.value must be TYPE,payload with TYPE one of ${VALUE_TYPES.join(", ")} (e.g. ENUM,"M" or NUMBER,0).`;
    }
  }
  if (filter.listValues?.length && filter.prompt === undefined) {
    return `${path}.listValues only applies to a prompting filter; set ${path}.prompt too.`;
  }
  return validatePrompt(filter, path);
}

function validateFilter(filter: QueryFilter, path: string, queryType: QueryType): string | null {
  switch (filter.type) {
    case "GEN":
      return validateGeneralFilter(filter, path);
    case "REL":
      if (queryType !== "INDI") {
        return `${path}: relationship (REL) filters only work on INDI queries, not ${queryType}.`;
      }
      return (REL_TYPES as readonly string[]).includes(filter.relType)
        ? validatePrompt(filter, path)
        : `${path}.relType "${filter.relType}" is not valid. Use one of: ${REL_TYPES.join(", ")}.`;
    case "LST":
      if (NON_RECORD_QUERY_TYPES.includes(queryType)) {
        return `${path}: named-list (LST) filters only work on record queries, not ${queryType}.`;
      }
      return filter.list.trim() === "" ? `${path}.list must name a Named List.` : null;
    case "GRP":
      return validateFilters(filter.filters, `${path}.filters`, queryType);
    default:
      return `${path}.type is not a known filter type. Use GEN, REL, LST or GRP.`;
  }
}

export function validateFilters(filters: QueryFilter[], path: string, queryType: QueryType): string | null {
  for (const [index, filter] of filters.entries()) {
    const problem = validateFilter(filter, `${path}[${index}]`, queryType);
    if (problem) {
      return problem;
    }
  }
  return null;
}

function validateQuery(input: QueryInput): string | null {
  if (input.name.trim() === "") {
    return "name must not be empty.";
  }
  if (!(QUERY_TYPES as readonly string[]).includes(input.queryType)) {
    return `queryType "${input.queryType}" is not valid. Use one of: ${QUERY_TYPES.join(", ")}.`;
  }
  if (input.columns.length === 0) {
    return "A query needs at least one column.";
  }
  if ((input.menuGroups?.length ?? 0) > MAX_MENU_GROUPS) {
    return `menuGroups may hold at most ${MAX_MENU_GROUPS} entries.`;
  }
  for (const [index, column] of input.columns.entries()) {
    if (column.heading.trim() === "") {
      return `columns[${index}].heading must not be empty.`;
    }
    if (column.expression.trim() === "") {
      return `columns[${index}].expression must not be empty.`;
    }
  }
  return validateFilters(input.filters ?? [], "filters", input.queryType);
}

function encodeMenuGroups(groups: string[]): string {
  return encode([groups[0] ?? "", groups[1] ?? "", groups[2] ?? ""]);
}

export function buildQueryFile(input: QueryInput): BuildQueryFileResult {
  const problem = validateQuery(input);
  if (problem) {
    return { ok: false, error: problem };
  }
  const lines = [
    `{"type":"query"`,
    `,"version":6`,
    `,"name":${encode(input.name)}`,
    `,"query-type":${encode(input.queryType)}`,
  ];
  if (input.ungroupedFilters === "or") {
    lines.push(`,"ungrouped-filters":"or"`);
  }
  lines.push(
    `,"description":${encode(input.description)}`,
    `,"title":${encode(input.title ?? input.name)}`,
    `,"subtitle":"%#x"`,
    `,"print-orientation":${encode(input.printOrientation ?? "landscape")}`,
    `,"multi-page-handling":"down-then-across"`,
  );
  if (input.menuGroups?.some((group) => group !== "")) {
    lines.push(`,"menu-groups":${encodeMenuGroups(input.menuGroups)}`);
  }
  const columnsLine = `,"columns":[${input.columns.map(encodeColumn).join(",")}]`;
  if (input.filters?.length) {
    lines.push(columnsLine, `,"filters":[${input.filters.map(encodeFilter).join(",")}]}`);
  } else {
    lines.push(`${columnsLine}}`);
  }
  return { ok: true, content: UTF8_BOM + lines.join(CRLF) };
}

// FH ignores the `name` line on load (the file name wins), but a versioned copy should still
// say which copy it is, so `name` is rewritten to match the file name. The title is only
// followed when it was just the old name: a title the author chose is theirs to keep.
export function renameQueryFile(content: string, newName: string): string {
  const oldName = /^,"name":(.*)$/m.exec(content)?.[1];
  const oldTitle = /^,"title":(.*)$/m.exec(content)?.[1];
  let renamed = content.replace(/^,"name":.*$/m, () => `,"name":${encode(newName)}`);
  if (oldName !== undefined && oldTitle === oldName) {
    renamed = renamed.replace(/^,"title":.*$/m, () => `,"title":${encode(newName)}`);
  }
  return renamed;
}

/** Checks a `.fhqx` text is a version 6 query FH can load, returning its name or an error. */
export function readQueryFile(content: string): { ok: true; name: string } | { ok: false; error: string } {
  let parsed: unknown;
  try {
    parsed = JSON.parse(content.replace(/^\uFEFF/, ""));
  } catch {
    return { ok: false, error: "The file is not valid JSON, so it is not a Family Historian query." };
  }
  const query = parsed as Record<string, unknown> | null;
  if (typeof query !== "object" || query === null || query["type"] !== "query") {
    return { ok: false, error: 'The file is not a query: its "type" is not "query".' };
  }
  if (query["version"] !== 6) {
    return { ok: false, error: 'Only version 6 queries can be installed ("version":6).' };
  }
  if (!(QUERY_TYPES as readonly string[]).includes(String(query["query-type"]))) {
    return { ok: false, error: `The file's "query-type" is not one of: ${QUERY_TYPES.join(", ")}.` };
  }
  if (!Array.isArray(query["columns"]) || query["columns"].length === 0) {
    return { ok: false, error: "The query has no columns." };
  }
  const name = query["name"];
  if (typeof name !== "string" || name.trim() === "") {
    return { ok: false, error: 'The query has no "name".' };
  }
  return { ok: true, name };
}
