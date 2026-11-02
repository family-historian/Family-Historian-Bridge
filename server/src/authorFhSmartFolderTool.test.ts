import { join } from "node:path";
import { describe, expect, it } from "vitest";
import type { AuthorFhSmartFolderDeps } from "./authorFhSmartFolderTool.js";
import { AUTHOR_FH_SMART_FOLDER_DESCRIPTION, handleAuthorFhSmartFolder } from "./authorFhSmartFolderTool.js";
import { buildFolderSetFile } from "./fhFolderSetFile.js";

const DOWNLOADS = "C:\\Users\\jane\\Downloads";

const SET = {
  name: "By Birthplace",
  tagType: "INDI" as const,
  description: "People grouped by where they were born",
  folders: [
    {
      name: "Born in",
      groupBy: [{ heading: "Country", expression: '=TextIfAny(TextPart(%INDI.BIRT[preferred].PLAC%,-1,1,STD),"-")' }],
    },
  ],
};

function makeDeps(overrides: Partial<AuthorFhSmartFolderDeps> = {}): AuthorFhSmartFolderDeps {
  return { downloadsFolder: DOWNLOADS, readdir: async () => [], writeFile: async () => {}, ...overrides };
}

function textOf(result: { content: unknown[] }): string {
  return (result.content[0] as { text: string }).text;
}

describe("handleAuthorFhSmartFolder", () => {
  it("saves the validated folder set into Downloads as a real .fhsf file", async () => {
    let writtenPath: string | undefined;
    let writtenContent: string | undefined;
    const result = await handleAuthorFhSmartFolder(
      SET,
      makeDeps({
        writeFile: async (path, content) => {
          writtenPath = path;
          writtenContent = content;
        },
      }),
    );

    expect(result.isError).toBeFalsy();
    expect(writtenPath).toBe(join(DOWNLOADS, "By Birthplace.fhsf"));
    const expected = buildFolderSetFile(SET);
    expect(writtenContent).toBe(expected.ok ? expected.content : undefined);
  });

  it("says where the file is, that it is not installed, and how the user can install it", async () => {
    const text = textOf(await handleAuthorFhSmartFolder(SET, makeDeps()));

    expect(text).toContain(join(DOWNLOADS, "By Birthplace.fhsf"));
    expect(text).toMatch(/not (yet )?installed/i);
    expect(text).toMatch(/Import/);
    expect(text).toMatch(/install_fh_smart_folder/);
  });

  it("never overwrites: the set is saved as the next free version", async () => {
    let writtenPath: string | undefined;
    await handleAuthorFhSmartFolder(
      SET,
      makeDeps({
        readdir: async () => ["By Birthplace.fhsf", "by birthplace V2.FHSF"],
        writeFile: async (path) => {
          writtenPath = path;
        },
      }),
    );

    expect(writtenPath).toBe(join(DOWNLOADS, "By Birthplace V3.fhsf"));
  });

  it("returns the validation message and writes nothing for an invalid set", async () => {
    let writeCalled = false;
    const result = await handleAuthorFhSmartFolder(
      { ...SET, folders: [{ name: "" }] },
      makeDeps({
        writeFile: async () => {
          writeCalled = true;
        },
      }),
    );

    expect(result.isError).toBe(true);
    expect(textOf(result)).toMatch(/folders\[0\]\.name/);
    expect(writeCalled).toBe(false);
  });

  it("reports an unreadable Downloads folder and a failed write with their paths", async () => {
    const unreadable = await handleAuthorFhSmartFolder(
      SET,
      makeDeps({
        readdir: async () => {
          throw new Error("ENOENT");
        },
      }),
    );
    const unwritable = await handleAuthorFhSmartFolder(
      SET,
      makeDeps({
        writeFile: async () => {
          throw new Error("EACCES");
        },
      }),
    );

    expect(unreadable.isError).toBe(true);
    expect(textOf(unreadable)).toContain(DOWNLOADS);
    expect(unwritable.isError).toBe(true);
    expect(textOf(unwritable)).toContain("EACCES");
  });

  it("warns that a plugin script runs inside FH when the folder opens", async () => {
    const text = textOf(
      await handleAuthorFhSmartFolder(
        { ...SET, folders: [{ name: "Jobs", plugin: { groupByPath: "~.OCCU" } }] },
        makeDeps(),
      ),
    );
    expect(text).toMatch(/Lua/);
    expect(text).toMatch(/runs? (inside FH )?when the folder (is )?opens?/i);
  });
});

describe("AUTHOR_FH_SMART_FOLDER_DESCRIPTION", () => {
  it("steers on when to use it, the install flow and expression lookup", () => {
    expect(AUTHOR_FH_SMART_FOLDER_DESCRIPTION).toMatch(/never installs/i);
    expect(AUTHOR_FH_SMART_FOLDER_DESCRIPTION).toMatch(/install_fh_smart_folder/);
    expect(AUTHOR_FH_SMART_FOLDER_DESCRIPTION).toMatch(/search_gedcom_knowledge/);
    expect(AUTHOR_FH_SMART_FOLDER_DESCRIPTION).toMatch(/grep_fh_help/);
    expect(AUTHOR_FH_SMART_FOLDER_DESCRIPTION).toMatch(/author_fh_query/);
  });

  it("explains group-by levels, the All folder and the display-columns rule", () => {
    expect(AUTHOR_FH_SMART_FOLDER_DESCRIPTION).toMatch(/groupBy/);
    expect(AUTHOR_FH_SMART_FOLDER_DESCRIPTION).toMatch(/"All /);
    expect(AUTHOR_FH_SMART_FOLDER_DESCRIPTION).toMatch(/bare record tag/i);
  });
});

describe("author_fh_smart_folder for non-record types", () => {
  it("refuses a FACT set and writes nothing", async () => {
    let wrote = false;
    const result = await handleAuthorFhSmartFolder(
      { name: "Facts", tagType: "FACT", description: "", folders: [] },
      makeDeps({ writeFile: async () => void (wrote = true) }),
    );

    expect(result.isError).toBe(true);
    expect(textOf(result)).toMatch(/not supported/);
    expect(wrote).toBe(false);
  });

  it("tells agents the types are not supported and to offer a query instead", () => {
    expect(AUTHOR_FH_SMART_FOLDER_DESCRIPTION).toMatch(/FACT, ~SOUR, ~_SHAR/);
    expect(AUTHOR_FH_SMART_FOLDER_DESCRIPTION).toMatch(/not supported/);
    expect(AUTHOR_FH_SMART_FOLDER_DESCRIPTION).toMatch(/author_fh_query/);
  });
});
