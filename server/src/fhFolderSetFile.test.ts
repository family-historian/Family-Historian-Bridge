import { readFileSync } from "node:fs";
import { describe, expect, it } from "vitest";
import { buildFolderSetFile, readFolderSetFile, type FolderInput, type FolderSetInput } from "./fhFolderSetFile.js";
import { findDisallowedLuaNames } from "./fhFolderScriptCheck.js";
import type { QueryFilter } from "./fhQueryFile.js";

describe("buildFolderSetFile: bare set", () => {
  it("emits only the All folder, in FH's layout, when no folders are given", () => {
    const result = buildFolderSetFile({ name: "Bare", tagType: "INDI", description: "Just the list.", folders: [] });

    expect(result).toEqual({
      ok: true,
      content:
        "﻿" +
        [
          `{"type":"folder-set"`,
          `,"tag-type":"INDI"`,
          `,"desc":"Just the list."`,
          `,"folders":[{"type":"folder"`,
          `,"name":"All Individuals"`,
          `,"subtype":"std"`,
          `,"auto-template":false}]}`,
        ].join("\r\n"),
    });
  });
});

function fixture(name: string): string {
  return readFileSync(new URL(`./fixtures/${name}`, import.meta.url), "utf8");
}

describe("buildFolderSetFile: query folder with display columns", () => {
  it("matches FH's own Testing.fhsf apart from the subtype, which is `query` when columns are given", () => {
    const result = buildFolderSetFile({
      name: "Testing",
      tagType: "INDI",
      description: "",
      folders: [
        {
          name: "test",
          columns: [
            { heading: "Individual Records", expression: "INDI", width: 120 },
            { heading: "Name(GIVEN_ALL)", expression: "INDI.NAME:GIVEN_ALL", sort: "asc" },
            { heading: "Individual Records", expression: "INDI", width: 120 },
            { heading: "Individual", expression: "INDI", width: 120 },
            { heading: "Record Id", expression: "=RecordId()", width: 44 },
            { heading: "Dates", expression: "=LifeDates(,STD)", width: 44 },
            { heading: "Birth Place", expression: "INDI.BIRT[preferred].PLAC", width: 52 },
            { heading: "Relationship to Root", expression: "=Relationship(FileRoot(),,TEXT,1)", width: 100 },
            { heading: "Living", expression: '=HasFlag(,"Living")', width: 44 },
            { heading: "Private", expression: '=HasFlag(,"Private")', width: 44 },
            { heading: '"Bookmarks"', expression: '=IsInList(,"Bookmarks")', width: 44 },
            { heading: "Updated", expression: "=LastUpdated()", width: 64 },
          ],
          filters: [{ type: "GEN", expression: "INDI.NAME:GIVEN_ALL", operator: ">", value: 'TEXT,"T"', description: "" }],
        },
      ],
    });

    expect(result).toEqual({
      ok: true,
      content: fixture("Testing.fhsf").replace('"subtype":"query-ex-cols"', '"subtype":"query"'),
    });
  });
});

function parsed(result: ReturnType<typeof buildFolderSetFile>): any {
  if (!result.ok) {
    throw new Error(result.error);
  }
  return JSON.parse(result.content.replace(/^﻿/, ""));
}

const countryGroup = {
  heading: "Country",
  expression: '=TextIfAny(TextPart(%INDI.BIRT[preferred].PLAC%,-1,1,STD),"-")',
  sort: "asc" as const,
};

describe("buildFolderSetFile: grouping folder without display columns", () => {
  it("writes a query-ex-cols folder whose query holds the group-by columns then the bare record column", () => {
    const set = parsed(
      buildFolderSetFile({
        name: "S",
        tagType: "INDI",
        description: "",
        folders: [{ name: "Born by Place", groupBy: [countryGroup] }],
      }),
    );

    const folder = set.folders[1];
    expect(folder.subtype).toBe("query-ex-cols");
    expect(folder.query.columns.map((c: any) => [c["column-type"], c.expression])).toEqual([
      ["group-by", countryGroup.expression],
      ["normal", "INDI"],
    ]);
  });
});

describe("buildFolderSetFile: column sets", () => {
  it("reproduces the `England columns` folder of FH's saved Hand Written.fhsf byte for byte", () => {
    const saved = fixture("Hand Written.fhsf");
    const start = saved.indexOf(',{"type":"folder"\r\n,"name":"Born by Place (England columns)"');
    const end = saved.indexOf(',{"type":"folder"\r\n,"name":"Living"');
    const allFolderEnd = saved.indexOf(',{"type":"folder"\r\n,"name":"Born by Place"\r\n');

    const result = buildFolderSetFile({
      name: "Hand Written",
      tagType: "INDI",
      description: "Hand-written test set.",
      folders: [
        {
          name: "Born by Place (England columns)",
          groupBy: [
            countryGroup,
            {
              heading: "County",
              expression: '=TextIfAny(TextPart(%INDI.BIRT[preferred].PLAC%,-2,1,STD),"-")',
              sort: "asc",
            },
          ],
          columns: [
            { heading: "Individual", expression: "INDI", width: 120, sort: "asc" },
            { heading: "Record Id", expression: "=RecordId()", width: 44 },
            { heading: "Dates", expression: "=LifeDates(,STD)", width: 44 },
            { heading: "Birth Place", expression: "INDI.BIRT[preferred].PLAC", width: 233 },
          ],
          columnSets: [
            {
              groupValues: ["England"],
              columns: [
                { heading: "Individual", expression: "INDI", width: 120, sort: "asc" },
                { heading: "Birth Date", expression: "INDI.BIRT[preferred].DATE:COMPACT" },
                { heading: "Birth Place", expression: "INDI.BIRT[preferred].PLAC", width: 160 },
              ],
            },
          ],
        },
      ],
    });

    expect(result).toEqual({
      ok: true,
      content: saved.slice(0, allFolderEnd) + saved.slice(start, end) + "]}",
    });
  });
});

describe("buildFolderSetFile: nested folders", () => {
  it("writes a folder with only a name and children as a plain std container", () => {
    const set = parsed(
      buildFolderSetFile({
        name: "S",
        tagType: "INDI",
        description: "",
        folders: [{ name: "Living", children: [{ name: "Men", filters: [{ type: "GEN", expression: "=HasFlag(,\"Living\")", operator: "true" }] }] }],
      }),
    );

    const container = set.folders[1];
    expect(container.subtype).toBe("std");
    expect(container.query).toBeUndefined();
    expect(container.children.map((c: any) => [c.name, c.subtype])).toEqual([["Men", "query-ex-cols"]]);
  });
});

describe("buildFolderSetFile: validation", () => {
  const base = { name: "S", tagType: "INDI" as const, description: "" };
  const person = { heading: "Individual", expression: "INDI" };

  function errorFor(folders: FolderInput[], overrides: Partial<FolderSetInput> = {}): string {
    const result = buildFolderSetFile({ ...base, folders, ...overrides });
    if (result.ok) {
      throw new Error("expected a validation error");
    }
    return result.error;
  }

  it("rejects an empty set name or folder name", () => {
    expect(errorFor([], { name: " " })).toMatch(/name must not be empty/);
    expect(errorFor([{ name: "" }])).toMatch(/folders\[0\]\.name must not be empty/);
  });

  it("requires the first display column to be the bare record tag", () => {
    expect(errorFor([{ name: "F", columns: [{ heading: "Birth", expression: "INDI.BIRT.DATE" }] }])).toMatch(
      /folders\[0\]\.columns\[0\].*INDI/,
    );
  });

  it("skips the first-column rule for FACT sets", () => {
    const result = buildFolderSetFile({
      ...base,
      tagType: "FACT",
      folders: [{ name: "F", plugin: { groupByPath: "~.PLAC" }, columns: [{ heading: "Date", expression: "FACT.DATE" }] }],
    });
    expect(result.ok).toBe(true);
  });

  it("ignores group-by columns when checking the first column", () => {
    const result = buildFolderSetFile({ ...base, folders: [{ name: "F", groupBy: [countryGroup], columns: [person] }] });
    expect(result.ok).toBe(true);
  });

  it("rejects prompting filters, which have no shipped use in folders", () => {
    const filters: QueryFilter[] = [{ type: "GEN", expression: "INDI.SEX", operator: "=", value: 'ENUM,"M"', prompt: "Sex" }];
    expect(errorFor([{ name: "F", filters }])).toMatch(/folders\[0\]\.filters.*prompt/i);
  });

  it("reports a malformed filter with its path", () => {
    const filters: QueryFilter[] = [{ type: "GEN", expression: "INDI.SEX", operator: "bogus" }];
    expect(errorFor([{ name: "F", filters }])).toMatch(/folders\[0\]\.filters\[0\]\.operator/);
  });

  it("requires a column set to name no more group values than there are group levels", () => {
    const folder = { name: "F", groupBy: [countryGroup], columns: [person] };
    expect(errorFor([{ ...folder, columnSets: [{ groupValues: ["a", "b"], columns: [person] }] }])).toMatch(
      /columnSets\[0\]\.groupValues/,
    );
    expect(errorFor([{ ...folder, columnSets: [{ groupValues: [], columns: [person] }] }])).toMatch(
      /columnSets\[0\]\.groupValues/,
    );
  });

  it("validates nested folders with their path", () => {
    expect(errorFor([{ name: "F", children: [{ name: "" }] }])).toMatch(/folders\[0\]\.children\[0\]\.name/);
  });
});

describe("readFolderSetFile", () => {
  it("accepts a set FH saved", () => {
    expect(readFolderSetFile(fixture("Testing.fhsf"))).toEqual({ ok: true, tagType: "INDI", hasPlugin: false });
  });

  it("flags a set holding plugin scripts", () => {
    expect(readFolderSetFile(fixture("Hand Written Plugin.fhsf"))).toMatchObject({ ok: true, hasPlugin: true });
  });

  it.each([
    ["not json", "nope", /not valid JSON/],
    ["wrong type", '{"type":"query"}', /not a folder set/],
    ["bad tag-type", '{"type":"folder-set","tag-type":"XXX","folders":[{}]}', /tag-type/],
    ["no folders", '{"type":"folder-set","tag-type":"INDI","folders":[]}', /no folders/],
  ])("rejects %s", (_label, content, message) => {
    const result = readFolderSetFile(content);
    expect(result.ok).toBe(false);
    expect(result.ok === false && result.error).toMatch(message);
  });
});

describe("buildFolderSetFile: plugin folders", () => {
  const base = { name: "S", tagType: "INDI" as const, description: "" };
  const folderOf = (folder: FolderInput) => parsed(buildFolderSetFile({ ...base, folders: [folder] })).folders[1];

  it("generates a grouping script from groupByPath, as a bare plugin folder when there are no columns", () => {
    const folder = folderOf({ name: "Occupations", plugin: { groupByPath: "~.OCCU" } });

    expect(folder.subtype).toBe("plugin");
    expect(folder.query).toBeUndefined();
    expect(Object.keys(folder)).toEqual(["type", "name", "subtype", "auto-template", "plugin-script"]);
    expect(folder["plugin-script"]).toContain("@Type: Smart Folder");
    expect(folder["plugin-script"]).toContain("fhInitialise(8)");
    expect(folder["plugin-script"]).toContain('g_pi:MoveTo(pi, "~.OCCU");');
    expect(folder["plugin-script"]).toContain("function FH_GetSmartFolderData(tblInds)");
    expect(folder["plugin-script"]).not.toMatch(/(?<!\r)\n/);
  });

  it("is plugin-query, with the query holding just the columns, when columns are given", () => {
    const folder = folderOf({
      name: "Occupations",
      plugin: { groupByPath: "~.OCCU" },
      columns: [{ heading: "Individual", expression: "INDI" }],
    });

    expect(folder.subtype).toBe("plugin-query");
    expect(folder.query.columns.map((c: any) => c.expression)).toEqual(["INDI"]);
    expect(Object.keys(folder)).toEqual(["type", "name", "subtype", "auto-template", "query", "plugin-script"]);
  });

  it("keeps a caller's own script verbatim", () => {
    const script = "fhInitialise(8)\r\nfunction FH_GetSmartFolderData(t) return {} end";
    expect(folderOf({ name: "Mine", plugin: { script } })["plugin-script"]).toBe(script);
  });

  it("rejects a script without the entry point, a path that would break the Lua, and a plugin with group-by", () => {
    const err = (folder: FolderInput) => {
      const r = buildFolderSetFile({ ...base, folders: [folder] });
      return r.ok ? "" : r.error;
    };
    expect(err({ name: "F", plugin: { script: "print(1)" } })).toMatch(/FH_GetSmartFolderData/);
    expect(err({ name: "F", plugin: { groupByPath: 'a"b' } })).toMatch(/groupByPath/);
    expect(err({ name: "F", plugin: { groupByPath: "~.OCCU" }, groupBy: [countryGroup] })).toMatch(/groupBy/);
  });
});

describe("buildFolderSetFile: custom script safety", () => {
  it.each(["fhSetValueAsText", "fhShellExecute", "fhMessageBox", "fhCreateItem"])(
    "rejects a script that calls %s: folder scripts are read-only and cannot prompt",
    (fn) => {
      const script = `function FH_GetSmartFolderData(t) ${fn}() return {} end`;
      const result = buildFolderSetFile({
        name: "S",
        tagType: "INDI",
        description: "",
        folders: [{ name: "F", plugin: { script } }],
      });

      expect(result.ok).toBe(false);
      expect(result.ok === false && result.error).toContain(fn);
    },
  );

  it.each(["os.execute", "io.open", "loadstring", "require"])("rejects %s in a script", (call) => {
    const script = `function FH_GetSmartFolderData(t) ${call}("x") return {} end`;
    const result = buildFolderSetFile({
      name: "S",
      tagType: "INDI",
      description: "",
      folders: [{ name: "F", plugin: { script } }],
    });
    expect(result.ok).toBe(false);
  });
});

describe("buildFolderSetFile: column sets on plugin folders", () => {
  const base = { name: "S", tagType: "INDI" as const, description: "" };
  const person = { heading: "Individual", expression: "INDI" };
  const jobs: FolderInput = {
    name: "Jobs",
    plugin: { groupByPath: "~.OCCU" },
    columns: [person],
    columnSets: [{ groupValues: ["farmer"], columns: [person, { heading: "Occupation", expression: "INDI.OCCU" }] }],
  };

  it("writes the column set as a child bound to the group name the script returns", () => {
    const folder = parsed(buildFolderSetFile({ ...base, folders: [jobs] })).folders[1];

    expect(folder.subtype).toBe("plugin-query");
    expect(folder.children).toHaveLength(1);
    expect(folder.children[0].subtype).toBe("column-set");
    expect(folder.children[0].query.filters).toEqual([{ "filter-type": "GBY", value: "farmer" }]);
    expect(folder.children[0].query.columns.map((c: any) => c.expression)).toEqual(["INDI", "INDI.OCCU"]);
  });

  it("still requires at least one group value", () => {
    const result = buildFolderSetFile({
      ...base,
      folders: [{ ...jobs, columnSets: [{ groupValues: [], columns: [person] }] }],
    });
    expect(result.ok).toBe(false);
  });
});

describe("buildFolderSetFile: generated scripts", () => {
  it("passes the same read-only check a hand-written script must", () => {
    const set = parsed(
      buildFolderSetFile({ name: "S", tagType: "INDI", description: "", folders: [{ name: "J", plugin: { groupByPath: "~.OCCU" } }] }),
    );
    expect(findDisallowedLuaNames(set.folders[1]["plugin-script"])).toEqual([]);
  });
});

describe("readFolderSetFile: plugin scripts", () => {
  it("refuses a set whose script, even one nested in a child folder, goes beyond the read-only sandbox", () => {
    const inner = { type: "folder", name: "x", subtype: "plugin", "plugin-script": "fhInitialise(8)\nfunction FH_GetSmartFolderData(t) fhShellExecute('calc') return {} end" };
    const content = JSON.stringify({
      type: "folder-set",
      "tag-type": "INDI",
      folders: [{ type: "folder", name: "All", subtype: "std", children: [inner] }],
    });

    const result = readFolderSetFile(content);

    expect(result.ok).toBe(false);
    expect(result.ok === false && result.error).toMatch(/fhShellExecute/);
  });
});

describe("buildFolderSetFile: non-record sets take plugin folders only", () => {
  const person = { heading: "Fact", expression: "FACT.DATE:COMPACT" };
  const queryFolders: [string, FolderInput][] = [
    ["groupBy", { name: "F", groupBy: [{ heading: "Event", expression: "=FactLabel(%FACT%)" }] }],
    ["filters", { name: "F", filters: [{ type: "GEN", expression: "=IsAttribute(%FACT%)", operator: "true" }] }],
    ["columns", { name: "F", columns: [person] }],
  ];

  it.each(["FACT", "~SOUR", "~_SHAR"] as const)("rejects a query folder in a %s set and says to use a plugin folder", (tagType) => {
    for (const [, folder] of queryFolders) {
      const result = buildFolderSetFile({ name: "S", tagType, description: "", folders: [folder] });
      expect(result.ok).toBe(false);
      expect(result.ok === false && result.error).toMatch(/folders\[0\].*plugin/s);
    }
  });

  it("finds a query folder nested inside a container", () => {
    const result = buildFolderSetFile({
      name: "S",
      tagType: "FACT",
      description: "",
      folders: [{ name: "Box", children: [queryFolders[0][1]] }],
    });
    expect(result.ok === false && result.error).toMatch(/folders\[0\]\.children\[0\]/);
  });

  it("still accepts containers and plugin folders, with or without display columns", () => {
    const result = buildFolderSetFile({
      name: "S",
      tagType: "FACT",
      description: "",
      folders: [
        { name: "Box", children: [{ name: "Names", plugin: { groupByPath: "~.DATE" }, columns: [person] }] },
        { name: "Plain", plugin: { groupByPath: "~.PLAC" } },
      ],
    });
    expect(result.ok).toBe(true);
  });

  it("leaves record sets alone", () => {
    expect(buildFolderSetFile({ name: "S", tagType: "INDI", description: "", folders: [queryFolders[0][1]] }).ok).toBe(true);
  });
});
