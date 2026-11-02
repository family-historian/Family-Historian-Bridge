import { z } from "zod";
import { FILTER_OPERATORS, QUERY_TYPES, type QueryFilter } from "./fhQueryFile.js";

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

export const filterSchema: z.ZodType<QueryFilter> = z.lazy(() =>
  z.union([generalFilterSchema, relationshipFilterSchema, namedListFilterSchema, groupFilterSchema]),
);

const groupFilterSchema: z.ZodType<GroupFilterShape> = z.object({
  type: z.literal("GRP"),
  groupType: z.enum(["and", "or"]),
  filters: z.array(filterSchema),
});

export const columnSchema = z.object({
  heading: z.string(),
  expression: z.string().describe("Tag path (INDI.BIRT.DATE:COMPACT) or =Function(...)."),
  width: z.number().int().positive().optional().describe("In quarter-characters; default 80."),
  sort: z.enum(["asc", "desc"]).optional(),
  align: z.enum(["left", "centre", "right"]).optional(),
  columnType: z.enum(["normal", "hidden", "buddy"]).optional(),
});

/** The MCP input shape for describing a query (shared by author_fh_query's schema). */
export const queryInputShape = {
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
};
