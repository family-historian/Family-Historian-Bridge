import { join } from "node:path";
import { describe, expect, it } from "vitest";
import type { AuthorFhQueryDeps } from "./authorFhQueryTool.js";
import { AUTHOR_FH_QUERY_DESCRIPTION, handleAuthorFhQuery } from "./authorFhQueryTool.js";
import { buildQueryFile } from "./fhQueryFile.js";

const DOWNLOADS = "C:\\Users\\jane\\Downloads";

const QUERY = {
  name: "Men Born 1900",
  queryType: "INDI" as const,
  description: "Males born in 1900",
  columns: [{ heading: "Individual", expression: "INDI" }],
};

function makeDeps(overrides: Partial<AuthorFhQueryDeps> = {}): AuthorFhQueryDeps {
  return {
    downloadsFolder: DOWNLOADS,
    readdir: async () => [],
    writeFile: async () => {},
    ...overrides,
  };
}

function textOf(result: { content: unknown[] }): string {
  return (result.content[0] as { text: string }).text;
}

describe("handleAuthorFhQuery", () => {
  it("saves the validated query into the Downloads folder as a real .fhqx file", async () => {
    let writtenPath: string | undefined;
    let writtenContent: string | undefined;
    const result = await handleAuthorFhQuery(
      QUERY,
      makeDeps({
        writeFile: async (path, content) => {
          writtenPath = path;
          writtenContent = content;
        },
      }),
    );

    expect(result.isError).toBeFalsy();
    expect(writtenPath).toBe(join(DOWNLOADS, `Men Born 1900.fhqx`));
    const expected = buildQueryFile(QUERY);
    expect(expected.ok && writtenContent).toBe(expected.ok && expected.content);
  });

  it("says where the file is and that nothing has been installed into FH", async () => {
    const result = await handleAuthorFhQuery(QUERY, makeDeps());
    const text = textOf(result);

    expect(text).toContain(join(DOWNLOADS, `Men Born 1900.fhqx`));
    expect(text).toMatch(/not (yet )?installed/i);
    expect(text).toMatch(/double-click/i);
    expect(text).toMatch(/Import/);
    expect(text).toMatch(/install_fh_query/);
  });

  it("never overwrites a file already in Downloads", async () => {
    let writtenPath: string | undefined;
    await handleAuthorFhQuery(
      QUERY,
      makeDeps({
        readdir: async () => ["Men Born 1900.fhqx", "men born 1900 V2.FHQX"],
        writeFile: async (path) => {
          writtenPath = path;
        },
      }),
    );

    expect(writtenPath).toBe(join(DOWNLOADS, `Men Born 1900 V3.fhqx`));
  });

  it("puts the versioned name into the file's name and default title, so copies are told apart", async () => {
    let writtenContent = "";
    await handleAuthorFhQuery(
      QUERY,
      makeDeps({
        readdir: async () => ["Men Born 1900.fhqx"],
        writeFile: async (_path, content) => {
          writtenContent = content;
        },
      }),
    );

    expect(writtenContent).toContain('"name":"Men Born 1900 V2"');
    expect(writtenContent).toContain('"title":"Men Born 1900 V2"');
  });

  it("leaves a title the caller chose alone when the name is versioned", async () => {
    let writtenContent = "";
    await handleAuthorFhQuery(
      { ...QUERY, title: "Men born in 1900" },
      makeDeps({
        readdir: async () => ["Men Born 1900.fhqx"],
        writeFile: async (_path, content) => {
          writtenContent = content;
        },
      }),
    );

    expect(writtenContent).toContain('"name":"Men Born 1900 V2"');
    expect(writtenContent).toContain('"title":"Men born in 1900"');
  });

  it("returns the validation message and writes nothing for an invalid query", async () => {
    let writeCalled = false;
    const result = await handleAuthorFhQuery(
      { ...QUERY, columns: [] },
      makeDeps({
        writeFile: async () => {
          writeCalled = true;
        },
      }),
    );

    expect(result.isError).toBe(true);
    expect(textOf(result)).toMatch(/column/i);
    expect(writeCalled).toBe(false);
  });

  it("reports an unreadable Downloads folder with its path", async () => {
    const result = await handleAuthorFhQuery(
      QUERY,
      makeDeps({
        readdir: async () => {
          throw new Error("ENOENT");
        },
      }),
    );

    expect(result.isError).toBe(true);
    expect(textOf(result)).toContain(DOWNLOADS);
  });

  it("reports a failed write with the full path", async () => {
    const result = await handleAuthorFhQuery(
      QUERY,
      makeDeps({
        writeFile: async () => {
          throw new Error("EACCES");
        },
      }),
    );

    expect(result.isError).toBe(true);
    expect(textOf(result)).toContain(join(DOWNLOADS, `Men Born 1900.fhqx`));
    expect(textOf(result)).toContain("EACCES");
  });
});

describe("AUTHOR_FH_QUERY_DESCRIPTION", () => {
  // Found by giving a fresh agent only this description and the corpora: it guessed
  // =AgeAt(,INDI.DEAT.DATE) because nothing pointed it at date qualifiers.
  it("points at the corpora for tags, qualifiers and function signatures", () => {
    expect(AUTHOR_FH_QUERY_DESCRIPTION).toMatch(/search_gedcom_knowledge/);
    expect(AUTHOR_FH_QUERY_DESCRIPTION).toMatch(/date qualifiers/i);
    expect(AUTHOR_FH_QUERY_DESCRIPTION).toMatch(/grep_fh_help/);
  });

  it("prefers a qualifier over a function, using age at death as the example", () => {
    expect(AUTHOR_FH_QUERY_DESCRIPTION).toContain("INDI.DEAT.DATE:AGE_AT");
  });

  it("explains how tag addresses and empty arguments work inside a function", () => {
    expect(AUTHOR_FH_QUERY_DESCRIPTION).toContain("%FACT%");
    expect(AUTHOR_FH_QUERY_DESCRIPTION).toMatch(/empty argument/i);
  });

  it("says when to use a FACT query rather than an individuals one", () => {
    expect(AUTHOR_FH_QUERY_DESCRIPTION).toMatch(/one row per (individual|person)/i);
    expect(AUTHOR_FH_QUERY_DESCRIPTION).toMatch(/one row per fact/i);
  });

  it("shows how to pick one occurrence of a repeated tag, with the year form", () => {
    expect(AUTHOR_FH_QUERY_DESCRIPTION).toContain("INDI.CENS[year=1911].PLAC");
  });

  it("says a missing value sorts first and that sort keys apply in column order", () => {
    expect(AUTHOR_FH_QUERY_DESCRIPTION).toMatch(/column order/i);
    expect(AUTHOR_FH_QUERY_DESCRIPTION).toMatch(/empty value sorts first/i);
  });

  it("says the bare record column already shows the name", () => {
    expect(AUTHOR_FH_QUERY_DESCRIPTION).toMatch(/already shows the (person's )?name/i);
  });

  it("steers Claude on the points that cause bad files", () => {
    expect(AUTHOR_FH_QUERY_DESCRIPTION).toMatch(/upper-?case/i);
    expect(AUTHOR_FH_QUERY_DESCRIPTION).toMatch(/EstimatedBirthDate/);
    expect(AUTHOR_FH_QUERY_DESCRIPTION).toMatch(/search_fh_help/);
    expect(AUTHOR_FH_QUERY_DESCRIPTION).toMatch(/install_fh_query/);
    expect(AUTHOR_FH_QUERY_DESCRIPTION).toMatch(/never installs/i);
  });
});
