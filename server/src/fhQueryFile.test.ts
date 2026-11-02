import { readFileSync } from "node:fs";
import { describe, expect, it } from "vitest";
import { buildQueryFile } from "./fhQueryFile.js";

// FH-saved files are the independent source of truth for the layout: BOM, CRLF, one
// top-level key per line, columns/filters each on a single line.
function fixture(name: string): string {
  return readFileSync(new URL(`./fixtures/${name}`, import.meta.url), "utf8");
}

describe("buildQueryFile: columns-only query", () => {
  it("reproduces FH's own Testing.fhqx byte for byte", () => {
    const result = buildQueryFile({
      name: "Testing",
      queryType: "INDI",
      description: "This is my test query",
      title: "New Custom Query",
      columns: [
        { heading: "Individual", expression: "INDI", width: 120, sort: "asc" },
        { heading: "Record Id", expression: "=RecordId()", width: 44 },
        { heading: "Dates", expression: "=LifeDates(,STD)", width: 44 },
        { heading: "Birth Place", expression: "INDI.BIRT[preferred].PLAC", width: 52 },
        { heading: "Relationship to Root", expression: "=Relationship(FileRoot(),,TEXT,1)", width: 100 },
        { heading: "Living", expression: '=HasFlag(,"Living")', width: 44 },
        { heading: "Private", expression: '=HasFlag(,"Private")', width: 44 },
        { heading: '"Bookmarks"', expression: '=IsInList(,"Bookmarks")', width: 44 },
        { heading: "Updated", expression: "=LastUpdated()", width: 64 },
      ],
    });

    expect(result).toEqual({ ok: true, content: fixture("Testing.fhqx") });
  });
});

describe("buildQueryFile: filters and menu groups", () => {
  it("reproduces FH's own WW1 Conscription Age Men.fhqx byte for byte", () => {
    const result = buildQueryFile({
      name: "WW1 Conscription Age Men",
      queryType: "INDI",
      description:
        "Males born 1874-1900, i.e. aged 18-41 at some point during the Military Service Acts (1916-1918). Uses estimated birth dates, so people with no recorded birth but e.g. a baptism are included.",
      menuGroups: ["Dates, Timelines and Living"],
      columns: [
        { heading: "Individual", expression: "INDI", width: 160 },
        { heading: "Record Id", expression: "=RecordId()", width: 57 },
        { heading: "Birth Date", expression: "INDI.BIRT.DATE:COMPACT", sort: "asc" },
        { heading: "Birth Place", expression: "INDI.BIRT[preferred].PLAC", width: 120 },
        { heading: "Death Date", expression: "INDI.DEAT.DATE:COMPACT" },
        { heading: "Age at Death", expression: "INDI.DEAT.DATE:AGE_AT", width: 60, align: "centre" },
      ],
      filters: [
        {
          type: "GEN",
          description: "person is male",
          expression: "INDI.SEX",
          operator: "=",
          value: 'ENUM,"M"',
        },
        {
          type: "GEN",
          description: "person's estimated birth date is not earlier than 1874",
          expression: "=EstimatedBirthDate(,LATEST,2)",
          operator: "<",
          inverse: true,
          value: 'DATE,"1 JAN 1874"',
        },
        {
          type: "GEN",
          description: "person's estimated birth date is not later than 1900",
          expression: "=EstimatedBirthDate(,EARLIEST,2)",
          operator: "<=",
          value: 'DATE,"30 DEC 1900"',
        },
      ],
    });

    expect(result).toEqual({ ok: true, content: fixture("WW1 Conscription Age Men.fhqx") });
  });
});

describe("buildQueryFile: generated filter descriptions", () => {
  function descriptionOf(filter: {
    expression: string;
    operator: string;
    inverse?: boolean;
    value?: string;
    prompt?: string;
  }): string {
    const result = buildQueryFile({
      name: "Q",
      queryType: "INDI",
      description: "",
      columns: [{ heading: "Individual", expression: "INDI" }],
      filters: [{ type: "GEN", ...filter }],
    });
    if (!result.ok) {
      throw new Error(result.error);
    }
    const encoded = result.content.match(/"description":("(?:[^"\\]|\\.)*"),"expression"/)?.[1];
    return encoded === undefined ? "" : (JSON.parse(encoded) as string);
  }

  it("summarises expression, operator and value in words when none is given", () => {
    expect(descriptionOf({ expression: "INDI.SEX", operator: "=", value: 'ENUM,"M"' })).toBe("INDI.SEX = M");
  });

  it("wraps an inverted filter in 'not'", () => {
    expect(
      descriptionOf({ expression: "INDI.SEX", operator: "=", inverse: true, value: 'ENUM,"M"' }),
    ).toBe("not (INDI.SEX = M)");
  });

  it("omits the value for operators that take none", () => {
    expect(descriptionOf({ expression: "INDI.BIRT.DATE", operator: "null" })).toBe("INDI.BIRT.DATE null");
  });

  it("shows a prompt as its label in place of the value", () => {
    expect(
      descriptionOf({ expression: "INDI.BIRT.DATE", operator: ">", value: 'DATE,"1874"', prompt: "Year" }),
    ).toBe('INDI.BIRT.DATE > ["Year"]');
  });

  it("keeps a caller-supplied description", () => {
    const result = buildQueryFile({
      name: "Q",
      queryType: "INDI",
      description: "",
      columns: [{ heading: "Individual", expression: "INDI" }],
      filters: [
        { type: "GEN", description: "person is male", expression: "INDI.SEX", operator: "=", value: 'ENUM,"M"' },
      ],
    });
    expect(result.ok && result.content).toContain('"description":"person is male"');
  });
});

describe("buildQueryFile: structural validation", () => {
  const validColumns = [{ heading: "Individual", expression: "INDI" }];

  function errorFor(overrides: Record<string, unknown>): string {
    const result = buildQueryFile({
      name: "Q",
      queryType: "INDI",
      description: "",
      columns: validColumns,
      ...overrides,
    } as Parameters<typeof buildQueryFile>[0]);
    if (result.ok) {
      throw new Error("expected a validation error");
    }
    return result.error;
  }

  const genFilter = (fields: Record<string, unknown>) => ({
    type: "GEN",
    expression: "INDI.SEX",
    operator: "=",
    value: 'ENUM,"M"',
    ...fields,
  });

  it("rejects an empty name", () => {
    expect(errorFor({ name: "  " })).toMatch(/name/i);
  });

  it("rejects a query with no columns", () => {
    expect(errorFor({ columns: [] })).toMatch(/column/i);
  });

  it("rejects an unknown query type", () => {
    expect(errorFor({ queryType: "BOGUS" })).toMatch(/queryType/);
  });

  it("rejects more than three menu groups", () => {
    expect(errorFor({ menuGroups: ["a", "b", "c", "d"] })).toMatch(/menuGroups/);
  });

  it("rejects an operator FH does not store", () => {
    expect(errorFor({ filters: [genFilter({ operator: "equals" })] })).toMatch(/operator/);
  });

  it("rejects an operator that needs a value when none is given", () => {
    expect(errorFor({ filters: [genFilter({ value: undefined })] })).toMatch(/value/);
  });

  it("rejects a value that is not in TYPE,payload form with a known TYPE", () => {
    expect(errorFor({ filters: [genFilter({ value: "M" })] })).toMatch(/value/);
    expect(errorFor({ filters: [genFilter({ value: 'WORD,"M"' })] })).toMatch(/value/);
  });

  it("rejects a column with an empty heading or expression, naming it", () => {
    expect(errorFor({ columns: [{ heading: " ", expression: "INDI" }] })).toMatch(/columns\[0\]\.heading/);
    expect(errorFor({ columns: [validColumns[0], { heading: "X", expression: "" }] })).toMatch(
      /columns\[1\]\.expression/,
    );
  });

  it("rejects a relationship filter on a query that is not about individuals", () => {
    expect(errorFor({ queryType: "FAM", filters: [{ type: "REL", relType: "ANC" }] })).toMatch(/INDI/);
  });

  it("rejects a named-list filter on a non-record query type", () => {
    expect(errorFor({ queryType: "FACT", filters: [{ type: "LST", list: "Key Individuals" }] })).toMatch(
      /record/i,
    );
  });

  it("names the failing filter by position", () => {
    expect(errorFor({ filters: [genFilter({}), genFilter({ operator: "equals" })] })).toMatch(/filters\[1\]/);
  });
});

describe("buildQueryFile: other filter types", () => {
  const columns = [{ heading: "Individual", expression: "INDI" }];
  const build = (extra: Record<string, unknown>) => {
    const result = buildQueryFile({
      name: "Q",
      queryType: "INDI",
      description: "",
      columns,
      ...extra,
    } as Parameters<typeof buildQueryFile>[0]);
    if (!result.ok) {
      throw new Error(result.error);
    }
    return result.content;
  };

  // Expected strings below are copied from FH's own shipped queries (All Relatives,
  // Addresses for Named List Individuals) and the Query File Format research doc.
  it("writes a prompting REL filter as FH does", () => {
    const content = build({
      filters: [{ type: "REL", relType: "ANC", incOriginal: true, prompt: "Starting Person" }],
    });
    expect(content).toContain(
      '{"filter-type":"REL","rel-type":"ANC","inverse":0,"max-gens":0,"inc-original":1,"inc-spouses":0,"prompt":1,"prompt-label":"Starting Person","enabled":1}',
    );
  });

  it("writes a non-prompting REL filter without prompt members", () => {
    const content = build({ filters: [{ type: "REL", relType: "DESC", maxGens: 2, incSpouses: true }] });
    expect(content).toContain(
      '{"filter-type":"REL","rel-type":"DESC","inverse":0,"max-gens":2,"inc-original":0,"inc-spouses":1,"enabled":1}',
    );
  });

  it("writes a named-list filter", () => {
    const content = build({ filters: [{ type: "LST", list: "Key Individuals" }] });
    expect(content).toContain('{"filter-type":"LST","inverse":0,"list":"Key Individuals","enabled":1}');
  });

  it("writes a GRP with a prompting list-valued GEN child", () => {
    const content = build({
      filters: [
        {
          type: "GRP",
          groupType: "or",
          filters: [
            {
              type: "GEN",
              description: '"Media" not selected',
              expression: '=Text("Media")',
              operator: "=",
              inverse: true,
              value: 'TEXT,""',
              prompt: "Media/note required",
              listValues: [{ text: "Media" }, { text: "Note" }],
            },
            { type: "GEN", description: "it has media", expression: "=MediaCount()", operator: ">", value: "NUMBER,0" },
          ],
        },
      ],
    });
    expect(content).toContain(
      '{"filter-type":"GRP","group-type":"or","child-filters":[{"filter-type":"GEN","description":"\\"Media\\" not selected","expression":"=Text(\\"Media\\")","operator":"=","inverse":1,"match-case":0,"value":"TEXT,\\"\\"","prompt":1,"prompt-label":"Media\\/note required","use-list-values":1,"list-values":[{"match":"text","text":"Media"},{"match":"text","text":"Note"}],"enabled":1},{"filter-type":"GEN","description":"it has media","expression":"=MediaCount()","operator":">","inverse":0,"match-case":0,"value":"NUMBER,0","enabled":1}],"enabled":1}',
    );
  });

  it("writes ungrouped-filters straight after query-type when top-level filters are OR-ed", () => {
    const content = build({
      ungroupedFilters: "or",
      filters: [{ type: "LST", list: "A" }, { type: "LST", list: "B" }],
    });
    expect(content).toContain('"query-type":"INDI"\r\n,"ungrouped-filters":"or"\r\n,"description"');
  });

  it("rejects a bad filter nested in a GRP, naming its path", () => {
    const result = buildQueryFile({
      name: "Q",
      queryType: "INDI",
      description: "",
      columns,
      filters: [
        { type: "GRP", groupType: "and", filters: [{ type: "LST", list: "" }] },
      ],
    });
    expect(result).toEqual({ ok: false, error: expect.stringContaining("filters[0].filters[0].list") });
  });

  it("rejects a prompt label that is empty", () => {
    const result = buildQueryFile({
      name: "Q",
      queryType: "INDI",
      description: "",
      columns,
      filters: [{ type: "REL", relType: "ANC", prompt: " " }],
    });
    expect(result).toEqual({ ok: false, error: expect.stringContaining("filters[0].prompt") });
  });
});

describe("buildQueryFile: DATE filter values", () => {
  function dateFilterValue(value: string): string {
    const result = buildQueryFile({
      name: "Dates",
      queryType: "INDI",
      description: "",
      columns: [{ heading: "Individual", expression: "INDI" }],
      filters: [
        {
          type: "GEN",
          description: "birth",
          expression: "INDI.BIRT.DATE",
          operator: ">",
          value,
        },
      ],
    });
    if (!result.ok) {
      throw new Error(result.error);
    }
    const match = result.content.match(/"value":"(DATE,[^}]*?)","enabled"/);
    return match?.[1] ?? "";
  }

  it("upper-cases the month, since FH returns no rows for mixed case", () => {
    expect(dateFilterValue('DATE,"1 Jan 1874"')).toBe('DATE,\\"1 JAN 1874\\"');
  });

  it("leaves a bare year untouched", () => {
    expect(dateFilterValue('DATE,"1874"')).toBe('DATE,\\"1874\\"');
  });
});
