import { describe, expect, it } from "vitest";
import { BridgeConnectionRefusedError } from "./bridgeClient.js";
import { buildQueryFile } from "./fhQueryFile.js";
import type { InstallFhQueryDeps } from "./installFhQueryTool.js";
import { handleInstallFhQuery, INSTALL_FH_QUERY_DESCRIPTION } from "./installFhQueryTool.js";
import { SERVER_VERSION } from "./serverVersion.js";

const APP_DATA = "C:\\ProgramData\\Calico Pie\\Family Historian 8";
const CUSTOM = `${APP_DATA}\\Queries\\Custom`;
const DOWNLOADED = "C:\\Users\\jane\\Downloads\\Men Born 1900.fhqx";

function authored(overrides: Record<string, unknown> = {}): string {
  const result = buildQueryFile({
    name: "Men Born 1900",
    queryType: "INDI",
    description: "Males born in 1900",
    columns: [{ heading: "Individual", expression: "INDI" }],
    ...overrides,
  } as Parameters<typeof buildQueryFile>[0]);
  if (!result.ok) {
    throw new Error(result.error);
  }
  return result.content;
}

function makeDeps(overrides: Partial<InstallFhQueryDeps> = {}): InstallFhQueryDeps {
  return {
    runLuaOnBridge: async () => JSON.stringify(APP_DATA),
    queryBridgeVersion: async () => JSON.stringify({ version: SERVER_VERSION }),
    readFile: async () => authored(),
    readdir: async () => [],
    writeFile: async () => {},
    ...overrides,
  };
}

function textOf(result: { content: unknown[] }): string {
  return (result.content[0] as { text: string }).text;
}

describe("handleInstallFhQuery: reading the authored file", () => {
  it("reads the file at filePath and writes it to Queries\\Custom byte for byte", async () => {
    let readPath: string | undefined;
    let forcedReadOnly: boolean | undefined;
    let writtenPath: string | undefined;
    let writtenContent: string | undefined;
    const result = await handleInstallFhQuery(
      { filePath: DOWNLOADED },
      makeDeps({
        readFile: async (path) => {
          readPath = path;
          return authored();
        },
        runLuaOnBridge: async (_script, options) => {
          forcedReadOnly = options?.forceReadOnly;
          return JSON.stringify(`${APP_DATA}\\`);
        },
        writeFile: async (path, content) => {
          writtenPath = path;
          writtenContent = content;
        },
      }),
    );

    expect(result.isError).toBeFalsy();
    expect(readPath).toBe(DOWNLOADED);
    expect(forcedReadOnly).toBe(true);
    expect(writtenPath).toBe(`${CUSTOM}\\Men Born 1900.fhqx`);
    expect(writtenContent).toBe(authored());
    expect(textOf(result)).toContain("Men Born 1900.fhqx");
  });

  it("restores the BOM and CRLF if the file was copied around and lost them", async () => {
    let writtenContent: string | undefined;
    await handleInstallFhQuery(
      { filePath: DOWNLOADED },
      makeDeps({
        readFile: async () => authored().replace(/^\uFEFF/, "").replace(/\r\n/g, "\n"),
        writeFile: async (_path, content) => {
          writtenContent = content;
        },
      }),
    );

    expect(writtenContent).toBe(authored());
  });

  it("only accepts a .fhqx file", async () => {
    let readCalled = false;
    const result = await handleInstallFhQuery(
      { filePath: "C:\\Users\\jane\\Downloads\\notes.txt" },
      makeDeps({
        readFile: async () => {
          readCalled = true;
          return authored();
        },
      }),
    );

    expect(result.isError).toBe(true);
    expect(textOf(result)).toMatch(/\.fhqx/);
    expect(readCalled).toBe(false);
  });

  it("reports an unreadable file with its path", async () => {
    const result = await handleInstallFhQuery(
      { filePath: DOWNLOADED },
      makeDeps({
        readFile: async () => {
          throw new Error("ENOENT");
        },
      }),
    );

    expect(result.isError).toBe(true);
    expect(textOf(result)).toContain(DOWNLOADED);
    expect(textOf(result)).toContain("ENOENT");
  });

  it.each([
    ["is not JSON", "not a query"],
    ["is not a query object", JSON.stringify({ type: "folder-set" })],
    ["is not version 6", authored().replace('"version":6', '"version":5')],
    ["has an unknown query type", authored().replace('"query-type":"INDI"', '"query-type":"BOGUS"')],
    ["has no columns", authored().replace(/,"columns":\[.*\]\}$/, ',"columns":[]}')],
  ])("rejects a file that %s, without writing", async (_label, content) => {
    let writeCalled = false;
    const result = await handleInstallFhQuery(
      { filePath: DOWNLOADED },
      makeDeps({
        readFile: async () => content,
        writeFile: async () => {
          writeCalled = true;
        },
      }),
    );

    expect(result.isError).toBe(true);
    expect(writeCalled).toBe(false);
  });
});

describe("handleInstallFhQuery: where the file goes", () => {
  it("uses the explicit path as-is when no Bridge Session is running", async () => {
    let writtenPath: string | undefined;
    const result = await handleInstallFhQuery(
      { filePath: DOWNLOADED, path: "D:\\FH\\Queries\\Custom" },
      makeDeps({
        runLuaOnBridge: async () => {
          throw new BridgeConnectionRefusedError();
        },
        writeFile: async (path) => {
          writtenPath = path;
        },
      }),
    );

    expect(result.isError).toBeFalsy();
    expect(writtenPath).toBe("D:\\FH\\Queries\\Custom\\Men Born 1900.fhqx");
  });

  it("tells the user to click Start or supply a path when no Session is running and none is given", async () => {
    const result = await handleInstallFhQuery(
      { filePath: DOWNLOADED },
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
    const result = await handleInstallFhQuery(
      { filePath: DOWNLOADED },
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

  it("surfaces an unexpected bridge error from the folder lookup", async () => {
    const result = await handleInstallFhQuery(
      { filePath: DOWNLOADED },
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

describe("handleInstallFhQuery: never overwrites", () => {
  async function written(existing: string[], content = authored()): Promise<{ path: string; content: string }> {
    let path = "";
    let written = "";
    await handleInstallFhQuery(
      { filePath: DOWNLOADED },
      makeDeps({
        readFile: async () => content,
        readdir: async () => existing,
        writeFile: async (filePath, fileContent) => {
          path = filePath;
          written = fileContent;
        },
      }),
    );
    return { path, content: written };
  }

  it("versions the name as V2 when a query of that name already exists", async () => {
    expect((await written(["Men Born 1900.fhqx", "Other.fhqx"])).path).toBe(`${CUSTOM}\\Men Born 1900 V2.fhqx`);
  });

  it("goes past the highest existing version, matching names case-insensitively", async () => {
    const { path } = await written(["men born 1900.FHQX", "Men Born 1900 V2.fhqx", "Men Born 1900 V4.fhqx"]);
    expect(path).toBe(`${CUSTOM}\\Men Born 1900 V5.fhqx`);
  });

  it("writes the versioned name into the file, and into the title when the title was just the name", async () => {
    const { content } = await written(["Men Born 1900.fhqx"]);
    expect(content).toContain('"name":"Men Born 1900 V2"');
    expect(content).toContain('"title":"Men Born 1900 V2"');
  });

  it("leaves a title that was chosen separately from the name alone", async () => {
    const { content } = await written(["Men Born 1900.fhqx"], authored({ title: "Men born in 1900" }));
    expect(content).toContain('"name":"Men Born 1900 V2"');
    expect(content).toContain('"title":"Men born in 1900"');
  });

  it("reports the final name so the caller can tell the user", async () => {
    const result = await handleInstallFhQuery(
      { filePath: DOWNLOADED },
      makeDeps({ readdir: async () => ["Men Born 1900.fhqx"] }),
    );
    expect(textOf(result)).toContain("Men Born 1900 V2");
  });

  it("replaces characters Windows forbids in file names", async () => {
    const { path } = await written([], authored({ name: 'Born: 1900/1910 "men"' }));
    expect(path).toBe(`${CUSTOM}\\Born_ 1900_1910 _men_.fhqx`);
  });

  it("reports an unreadable Queries\\Custom folder with its path", async () => {
    const result = await handleInstallFhQuery(
      { filePath: DOWNLOADED },
      makeDeps({
        readdir: async () => {
          throw new Error("ENOENT");
        },
      }),
    );

    expect(result.isError).toBe(true);
    expect(textOf(result)).toContain(CUSTOM);
  });

  it("reports a failed write with the full path", async () => {
    const result = await handleInstallFhQuery(
      { filePath: DOWNLOADED },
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
});

describe("INSTALL_FH_QUERY_DESCRIPTION", () => {
  it("tells Claude to install only on request, and why the Bridge must be running", () => {
    expect(INSTALL_FH_QUERY_DESCRIPTION).toMatch(/explicitly asks/i);
    expect(INSTALL_FH_QUERY_DESCRIPTION).toMatch(/never overwrites/i);
    expect(INSTALL_FH_QUERY_DESCRIPTION).toMatch(/Bridge Session/);
    expect(INSTALL_FH_QUERY_DESCRIPTION).toMatch(/author_fh_query/);
  });
});
