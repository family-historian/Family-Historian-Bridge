import { describe, expect, it } from "vitest";
import { BridgeConnectionRefusedError } from "./bridgeClient.js";
import { buildQueryFile } from "./fhQueryFile.js";
import type { CreateFhQueryDeps } from "./createFhQueryTool.js";
import { CREATE_FH_QUERY_DESCRIPTION, handleCreateFhQuery } from "./createFhQueryTool.js";
import { SERVER_VERSION } from "./serverVersion.js";

const APP_DATA = "C:\\ProgramData\\Calico Pie\\Family Historian 8";
const CUSTOM = `${APP_DATA}\\Queries\\Custom`;

const QUERY = {
  name: "Men Born 1900",
  queryType: "INDI" as const,
  description: "Males born in 1900",
  columns: [{ heading: "Individual", expression: "INDI" }],
};

function makeDeps(overrides: Partial<CreateFhQueryDeps> = {}): CreateFhQueryDeps {
  return {
    runLuaOnBridge: async () => JSON.stringify(APP_DATA),
    queryBridgeVersion: async () => JSON.stringify({ version: SERVER_VERSION }),
    readdir: async () => [],
    writeFile: async () => {},
    ...overrides,
  };
}

function textOf(result: { content: unknown[] }): string {
  return (result.content[0] as { text: string }).text;
}

describe("handleCreateFhQuery: where the file goes", () => {
  it("looks up FH's app data folder read-only and writes into Queries\\Custom", async () => {
    let forcedReadOnly: boolean | undefined;
    let writtenPath: string | undefined;
    let writtenContent: string | undefined;
    const result = await handleCreateFhQuery(
      QUERY,
      makeDeps({
        runLuaOnBridge: async (_script, options) => {
          forcedReadOnly = options?.forceReadOnly;
          return JSON.stringify(`${APP_DATA}\\`);
        },
        writeFile: async (filePath, content) => {
          writtenPath = filePath;
          writtenContent = content;
        },
      }),
    );

    expect(result.isError).toBeFalsy();
    expect(forcedReadOnly).toBe(true);
    expect(writtenPath).toBe(`${CUSTOM}\\Men Born 1900.fhqx`);
    const expected = buildQueryFile(QUERY);
    expect(expected.ok && writtenContent).toBe(expected.ok && expected.content);
    expect(textOf(result)).toContain("Men Born 1900.fhqx");
  });

  it("uses the explicit path as-is when no Bridge Session is running", async () => {
    let writtenPath: string | undefined;
    const result = await handleCreateFhQuery(
      { ...QUERY, path: "D:\\FH\\Queries\\Custom" },
      makeDeps({
        runLuaOnBridge: async () => {
          throw new BridgeConnectionRefusedError();
        },
        writeFile: async (filePath) => {
          writtenPath = filePath;
        },
      }),
    );

    expect(result.isError).toBeFalsy();
    expect(writtenPath).toBe("D:\\FH\\Queries\\Custom\\Men Born 1900.fhqx");
  });

  it("tells the user to click Start or supply a path when no Session is running and none is given", async () => {
    const result = await handleCreateFhQuery(
      QUERY,
      makeDeps({
        runLuaOnBridge: async () => {
          throw new BridgeConnectionRefusedError();
        },
      }),
    );

    expect(result.isError).toBe(true);
    expect(textOf(result)).toMatch(/click start/i);
    expect(textOf(result)).toMatch(/path/i);
  });

  it("errors without writing when the bridge returns no app data folder", async () => {
    let writeCalled = false;
    const result = await handleCreateFhQuery(
      QUERY,
      makeDeps({
        runLuaOnBridge: async () => JSON.stringify(""),
        writeFile: async () => {
          writeCalled = true;
        },
      }),
    );

    expect(result.isError).toBe(true);
    expect(writeCalled).toBe(false);
  });
});

describe("handleCreateFhQuery: never overwrites", () => {
  async function writtenName(existing: string[], input = QUERY): Promise<{ path: string; content: string }> {
    let path = "";
    let content = "";
    await handleCreateFhQuery(
      input,
      makeDeps({
        readdir: async () => existing,
        writeFile: async (filePath, fileContent) => {
          path = filePath;
          content = fileContent;
        },
      }),
    );
    return { path, content };
  }

  it("versions the name as V2 when a query of that name already exists", async () => {
    const { path } = await writtenName(["Men Born 1900.fhqx", "Other.fhqx"]);
    expect(path).toBe(`${CUSTOM}\\Men Born 1900 V2.fhqx`);
  });

  it("goes past the highest existing version, matching names case-insensitively", async () => {
    const { path } = await writtenName(["men born 1900.FHQX", "Men Born 1900 V2.fhqx", "Men Born 1900 V4.fhqx"]);
    expect(path).toBe(`${CUSTOM}\\Men Born 1900 V5.fhqx`);
  });

  it("writes the final versioned name into the file but keeps the requested title", async () => {
    const { content } = await writtenName(["Men Born 1900.fhqx"]);
    expect(content).toContain('"name":"Men Born 1900 V2"');
    expect(content).toContain('"title":"Men Born 1900"');
  });

  it("reports the final name so the caller can tell the user", async () => {
    const result = await handleCreateFhQuery(QUERY, makeDeps({ readdir: async () => ["Men Born 1900.fhqx"] }));
    expect(textOf(result)).toContain("Men Born 1900 V2");
  });

  it("replaces characters Windows forbids in file names", async () => {
    const { path } = await writtenName([], { ...QUERY, name: 'Born: 1900/1910 "men"' });
    expect(path).toBe(`${CUSTOM}\\Born_ 1900_1910 _men_.fhqx`);
  });
});

describe("handleCreateFhQuery: failures", () => {
  it("returns the validation message and writes nothing for an invalid query", async () => {
    let writeCalled = false;
    const result = await handleCreateFhQuery(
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

  it("reports an unreadable Queries\\Custom folder with its path", async () => {
    const result = await handleCreateFhQuery(
      QUERY,
      makeDeps({
        readdir: async () => {
          throw new Error("ENOENT");
        },
      }),
    );

    expect(result.isError).toBe(true);
    expect(textOf(result)).toContain(CUSTOM);
    expect(textOf(result)).toContain("ENOENT");
  });

  it("reports a failed write with the full path", async () => {
    const result = await handleCreateFhQuery(
      QUERY,
      makeDeps({
        writeFile: async () => {
          throw new Error("EACCES");
        },
      }),
    );

    expect(result.isError).toBe(true);
    expect(textOf(result)).toContain(`${CUSTOM}\\Men Born 1900.fhqx`);
    expect(textOf(result)).toContain("EACCES");
  });

  it("surfaces an unexpected bridge error from the folder lookup", async () => {
    const result = await handleCreateFhQuery(
      QUERY,
      makeDeps({
        runLuaOnBridge: async () => {
          throw new Error("ECONNRESET");
        },
      }),
    );

    expect(result.isError).toBe(true);
    expect(textOf(result)).toContain("ECONNRESET");
  });
});

describe("CREATE_FH_QUERY_DESCRIPTION", () => {
  it("steers Claude on the points that cause bad files", () => {
    expect(CREATE_FH_QUERY_DESCRIPTION).toMatch(/never overwrites/i);
    expect(CREATE_FH_QUERY_DESCRIPTION).toMatch(/upper-?case/i);
    expect(CREATE_FH_QUERY_DESCRIPTION).toMatch(/EstimatedBirthDate/);
    expect(CREATE_FH_QUERY_DESCRIPTION).toMatch(/search_fh_help/);
  });
});
