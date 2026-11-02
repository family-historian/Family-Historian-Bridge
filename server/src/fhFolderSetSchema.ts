import { z } from "zod";
import { SUPPORTED_TAG_TYPES, type FolderInput } from "./fhFolderSetFile.js";
import { columnSchema, filterSchema } from "./fhQuerySchema.js";

const groupByColumnSchema = z.object({
  heading: z.string(),
  expression: z.string().describe("What to group by, e.g. =TextIfAny(TextPart(%INDI.BIRT[preferred].PLAC%,-1,1,STD),\"-\")."),
  width: z.number().int().positive().optional(),
  sort: z.enum(["asc", "desc"]).optional().describe("Order of the sub-folders."),
});

const columnSetSchema = z.object({
  groupValues: z
    .array(z.string())
    .min(1)
    .describe("The group value(s) this applies to, outermost groupBy level first. Matched case-insensitively."),
  columns: z.array(columnSchema).min(1),
});

const pluginSchema = z
  .union([
    z.object({ groupByPath: z.string().describe("Tag path whose values become sub-folders, e.g. ~.OCCU or ~.SEX.") }),
    z.object({ script: z.string().describe("Own Lua. Must define FH_GetSmartFolderData(tblRecs); only run_lua's read-only sandbox functions are allowed (fhu too, bar its write and dialog methods).") }),
  ])
  .optional();

const folderSchema: z.ZodType<FolderInput> = z.lazy(() =>
  z.object({
    name: z.string(),
    groupBy: z.array(groupByColumnSchema).optional().describe("One entry per sub-folder level, outermost first."),
    columns: z.array(columnSchema).optional().describe("Display columns. Give them and the folder shows exactly these; omit to inherit FH's default columns."),
    filters: z.array(filterSchema).optional().describe("Which records the folder shows. No prompting filters."),
    columnSets: z.array(columnSetSchema).optional().describe("Different columns for particular group values. Needs groupBy, or a plugin (then groupValues are the folder names its script returns)."),
    plugin: pluginSchema.describe("Lua-driven grouping, for what a query cannot group by (multi-valued tags such as OCCU)."),
    children: z.array(folderSchema).optional().describe("Sub-folders; they start from the same records as this folder."),
  }),
);

/** The MCP input shape for describing a folder set (author_fh_smart_folder's schema). */
export const folderSetInputShape = {
  name: z.string().describe("The set's name; also its file name."),
  tagType: z.enum(SUPPORTED_TAG_TYPES as [string, ...string[]]).describe("The record type the set browses: INDI, FAM, SOUR, REPO, ..."),
  description: z.string().describe("What the set is for, shown in FH's folder-set list."),
  folders: z.array(folderSchema).describe('The folders after the automatic first "All ..." folder.'),
};
