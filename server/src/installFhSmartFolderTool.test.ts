import { describe, expect, it } from "vitest";
import { BridgeConnectionRefusedError } from "./bridgeClient.js";
import { buildFolderSetFile, type FolderSetInput } from "./fhFolderSetFile.js";
import type { InstallFhSmartFolderDeps } from "./installFhSmartFolderTool.js";
import { handleInstallFhSmartFolder, INSTALL_FH_SMART_FOLDER_DESCRIPTION } from "./installFhSmartFolderTool.js";
import { SERVER_VERSION } from "./serverVersion.js";

const APP_DATA = "C:\\ProgramData\\Calico Pie\\Family Historian 8";
const CUSTOM = `${APP_DATA}\\Smart Folders\\Custom`;
const DOWNLOADED = "C:\\Users\\jane\\Downloads\\By Birthplace.fhsf";

function authored(overrides: Partial<FolderSetInput> = {}): string {
  const result = buildFolderSetFile({
    name: "By Birthplace",
    tagType: "INDI",
    description: "Grouped",
    folders: [{ name: "Born in", groupBy: [{ heading: "Country", expression: "INDI.BIRT.PLAC" }] }],
    ...overrides,
  });
  if (!result.ok) {
    throw new Error(result.error);
  }
  return result.content;
}

function makeDeps(overrides: Partial<InstallFhSmartFolderDeps> = {}): InstallFhSmartFolderDeps {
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

describe("handleInstallFhSmartFolder", () => {
  it("writes the file to Smart Folders\\Custom under the name it was saved with, byte for byte", async () => {
    let forcedReadOnly: boolean | undefined;
    let writtenPath: string | undefined;
    let writtenContent: string | undefined;
    const result = await handleInstallFhSmartFolder(
      { filePath: DOWNLOADED },
      makeDeps({
        runLuaOnBridge: async (_script, options) => {
          forcedReadOnly = options?.forceReadOnly;
          return JSON.stringify(APP_DATA);
        },
        writeFile: async (path, content) => {
          writtenPath = path;
          writtenContent = content;
        },
      }),
    );

    expect(result.isError).toBeFalsy();
    expect(forcedReadOnly).toBe(true);
    expect(writtenPath).toBe(`${CUSTOM}\\By Birthplace.fhsf`);
    expect(writtenContent).toBe(authored());
    expect(textOf(result)).toContain("By Birthplace.fhsf");
  });

  it("takes the set's name from a POSIX-style path too", async () => {
    let writtenPath: string | undefined;
    await handleInstallFhSmartFolder(
      { filePath: "/Users/jane/Downloads/By Birthplace V2.fhsf" },
      makeDeps({ writeFile: async (path) => void (writtenPath = path) }),
    );
    expect(writtenPath).toBe(`${CUSTOM}\\By Birthplace V2.fhsf`);
  });

  it("restores the BOM and CRLF if the file was copied around and lost them", async () => {
    let writtenContent: string | undefined;
    await handleInstallFhSmartFolder(
      { filePath: DOWNLOADED },
      makeDeps({
        readFile: async () => authored().replace(/^\uFEFF/, "").replace(/\r\n/g, "\n"),
        writeFile: async (_path, content) => void (writtenContent = content),
      }),
    );
    expect(writtenContent).toBe(authored());
  });

  it("only accepts a .fhsf file", async () => {
    let readCalled = false;
    const result = await handleInstallFhSmartFolder(
      { filePath: "C:\\x\\set.fhqx" },
      makeDeps({ readFile: async () => void (readCalled = true) as never }),
    );
    expect(result.isError).toBe(true);
    expect(textOf(result)).toMatch(/\.fhsf/);
    expect(readCalled).toBe(false);
  });

  it("refuses a file that is not a folder set, writing nothing", async () => {
    let wrote = false;
    const result = await handleInstallFhSmartFolder(
      { filePath: DOWNLOADED },
      makeDeps({ readFile: async () => "{}", writeFile: async () => void (wrote = true) }),
    );
    expect(result.isError).toBe(true);
    expect(textOf(result)).toMatch(/folder set/i);
    expect(wrote).toBe(false);
  });

  it("never overwrites an installed set: it versions the name", async () => {
    let writtenPath: string | undefined;
    const result = await handleInstallFhSmartFolder(
      { filePath: DOWNLOADED },
      makeDeps({
        readdir: async () => ["By Birthplace.fhsf"],
        writeFile: async (path) => void (writtenPath = path),
      }),
    );
    expect(writtenPath).toBe(`${CUSTOM}\\By Birthplace V2.fhsf`);
    expect(textOf(result)).toContain("By Birthplace V2");
  });

  it("explains that no Session is running when the Bridge is unreachable", async () => {
    const result = await handleInstallFhSmartFolder(
      { filePath: DOWNLOADED },
      makeDeps({
        runLuaOnBridge: async () => {
          throw new BridgeConnectionRefusedError("refused");
        },
      }),
    );
    expect(result.isError).toBe(true);
    expect(textOf(result)).toMatch(/Session|Bridge/);
  });

  it("uses an explicit path when given, without the Bridge", async () => {
    let writtenPath: string | undefined;
    await handleInstallFhSmartFolder(
      { filePath: DOWNLOADED, path: "D:\\FH\\Smart Folders\\Custom" },
      makeDeps({
        runLuaOnBridge: async () => {
          throw new BridgeConnectionRefusedError("refused");
        },
        writeFile: async (path) => void (writtenPath = path),
      }),
    );
    expect(writtenPath).toBe("D:\\FH\\Smart Folders\\Custom\\By Birthplace.fhsf");
  });

  it("tells the user a set with Lua folders runs scripts when its folders open", async () => {
    const result = await handleInstallFhSmartFolder(
      { filePath: DOWNLOADED },
      makeDeps({
        readFile: async () => authored({ folders: [{ name: "Jobs", plugin: { groupByPath: "~.OCCU" } }] }),
      }),
    );
    expect(textOf(result)).toMatch(/Lua/);
  });

  it("reports a failed write with the full path", async () => {
    const result = await handleInstallFhSmartFolder(
      { filePath: DOWNLOADED },
      makeDeps({ writeFile: async () => Promise.reject(new Error("EACCES")) }),
    );
    expect(result.isError).toBe(true);
    expect(textOf(result)).toContain(`${CUSTOM}\\By Birthplace.fhsf`);
  });

  it("reports a non-Error write failure by its string form", async () => {
    const result = await handleInstallFhSmartFolder(
      { filePath: DOWNLOADED },
      makeDeps({ writeFile: async () => Promise.reject("disk full") }),
    );
    expect(result.isError).toBe(true);
    expect(textOf(result)).toBe(`Could not write the folder set to ${CUSTOM}\\By Birthplace.fhsf: disk full`);
  });

  it("reports an unreadable folder-set file, asking the Bridge nothing", async () => {
    let bridgeAsked = false;
    const deps = makeDeps({
      readFile: async () => Promise.reject(new Error("ENOENT")),
      runLuaOnBridge: async () => {
        bridgeAsked = true;
        return JSON.stringify(APP_DATA);
      },
    });
    const result = await handleInstallFhSmartFolder({ filePath: DOWNLOADED }, deps);
    expect(result.isError).toBe(true);
    expect(textOf(result)).toBe(`Could not read the folder set at ${DOWNLOADED}: ENOENT`);
    expect(bridgeAsked).toBe(false);

    const nonError = await handleInstallFhSmartFolder(
      { filePath: DOWNLOADED },
      makeDeps({ readFile: async () => Promise.reject("locked") }),
    );
    expect(textOf(nonError)).toBe(`Could not read the folder set at ${DOWNLOADED}: locked`);
  });

  it("reports an unreadable Smart Folders\\Custom folder, writing nothing", async () => {
    let wrote = false;
    const result = await handleInstallFhSmartFolder(
      { filePath: DOWNLOADED },
      makeDeps({
        readdir: async () => Promise.reject(new Error("EPERM")),
        writeFile: async () => void (wrote = true),
      }),
    );
    expect(result.isError).toBe(true);
    expect(textOf(result)).toBe(`Could not read the Smart Folders\\Custom folder at ${CUSTOM}: EPERM`);
    expect(wrote).toBe(false);

    const nonError = await handleInstallFhSmartFolder(
      { filePath: DOWNLOADED },
      makeDeps({ readdir: async () => Promise.reject("busy") }),
    );
    expect(textOf(nonError)).toBe(`Could not read the Smart Folders\\Custom folder at ${CUSTOM}: busy`);
  });
});

describe("INSTALL_FH_SMART_FOLDER_DESCRIPTION", () => {
  it("only on explicit request, with the saved path, and the no-Bridge fallback", () => {
    expect(INSTALL_FH_SMART_FOLDER_DESCRIPTION).toMatch(/explicitly asks/i);
    expect(INSTALL_FH_SMART_FOLDER_DESCRIPTION).toMatch(/author_fh_smart_folder/);
    expect(INSTALL_FH_SMART_FOLDER_DESCRIPTION).toMatch(/Never overwrites/i);
    expect(INSTALL_FH_SMART_FOLDER_DESCRIPTION).toMatch(/Bridge Session/);
  });
});
