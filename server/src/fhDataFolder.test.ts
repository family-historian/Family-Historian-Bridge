import { describe, expect, it } from "vitest";
import { BridgeConnectionRefusedError, type RunLuaOnBridgeOptions } from "./bridgeClient.js";
import { type FhDataFolderDeps, resolveFhDataFolder } from "./fhDataFolder.js";
import { SERVER_VERSION } from "./serverVersion.js";
import { BridgeSelectionError } from "./bridgeDiscovery.js";

const APP_DATA = "C:\\ProgramData\\Calico Pie\\Family Historian 8";

function makeDeps(overrides: Partial<FhDataFolderDeps> = {}): FhDataFolderDeps {
  return {
    runLuaOnBridge: async () => JSON.stringify(APP_DATA),
    queryBridgeVersion: async () => JSON.stringify({ version: SERVER_VERSION }),
    ...overrides,
  };
}

function resolve(deps: FhDataFolderDeps, explicitPath?: string) {
  return resolveFhDataFolder(deps, explicitPath, "Queries\\Custom", "install_fh_query", "Queries");
}

function errorText(resolved: Awaited<ReturnType<typeof resolve>>): string {
  if (!("errorResult" in resolved)) throw new Error(`expected an error, got ${resolved.path}`);
  expect(resolved.errorResult.isError).toBe(true);
  return (resolved.errorResult.content[0] as { text: string }).text;
}

describe("resolveFhDataFolder", () => {
  it("joins FH's app-data folder and the subfolder, trimming a trailing separator", async () => {
    const resolved = await resolve(makeDeps({ runLuaOnBridge: async () => JSON.stringify(`${APP_DATA}\\`) }));
    expect(resolved).toEqual({ path: `${APP_DATA}\\Queries\\Custom`, versionNote: null });
  });

  it("asks for the READY handshake only when the Bridge's VERSION reply supports it", async () => {
    const seen: (RunLuaOnBridgeOptions | undefined)[] = [];
    const runLuaOnBridge = async (_script: string, options?: RunLuaOnBridgeOptions) => {
      seen.push(options);
      return JSON.stringify(APP_DATA);
    };
    await resolve(makeDeps({ runLuaOnBridge, queryBridgeVersion: async () => JSON.stringify({ version: SERVER_VERSION, handshake: true }) }));
    await resolve(makeDeps({ runLuaOnBridge }));
    expect(seen).toEqual([{ forceReadOnly: true, handshake: true }, { forceReadOnly: true }]);
  });

  it("stops on a Bridge version mismatch without looking the folder up", async () => {
    let looked = false;
    const resolved = await resolve(
      makeDeps({
        queryBridgeVersion: async () => JSON.stringify({ version: "0.0.1" }),
        runLuaOnBridge: async () => {
          looked = true;
          return JSON.stringify(APP_DATA);
        },
      }),
      "D:\\explicit",
    );
    expect(errorText(resolved)).toMatch(/AI Connector/);
    expect(looked).toBe(false);
  });

  it("falls back to the explicit path, with no version note, when no Session is running", async () => {
    const refused = async () => {
      throw new BridgeConnectionRefusedError();
    };
    const resolved = await resolve(makeDeps({ queryBridgeVersion: refused, runLuaOnBridge: refused }), "D:\\FH\\Queries\\Custom");
    expect(resolved).toEqual({ path: "D:\\FH\\Queries\\Custom", versionNote: null });
  });

  it("explains how to proceed when no Session is running and no path was given", async () => {
    const refused = async () => {
      throw new BridgeConnectionRefusedError();
    };
    const text = errorText(await resolve(makeDeps({ queryBridgeVersion: refused, runLuaOnBridge: refused })));
    expect(text).toContain("click Start");
    expect(text).toContain("Queries folder path");
  });

  it("reports any other connection failure as a Bridge connection error", async () => {
    const text = errorText(
      await resolve(
        makeDeps({
          runLuaOnBridge: async () => {
            throw new Error("socket hang up");
          },
        }),
        "D:\\explicit",
      ),
    );
    expect(text).toContain("socket hang up");
  });

  it("passes a Bridge script error straight through", async () => {
    const text = errorText(await resolve(makeDeps({ runLuaOnBridge: async () => JSON.stringify({ error: "boom" }) })));
    expect(text).toBe("Script error: boom");
  });

  it("asks for the path when FH reports no app-data folder", async () => {
    const text = errorText(await resolve(makeDeps({ runLuaOnBridge: async () => JSON.stringify("  ") })));
    expect(text).toContain("FH returned no app-data folder path");
  });
});

describe("resolveFhDataFolder with more than one AI Connector", () => {
  it("looks the folder up on the named project's port", async () => {
    let asked: string | undefined;
    let options: RunLuaOnBridgeOptions | undefined;
    const resolved = await resolve(
      makeDeps({
        project: "Jones Family",
        queryBridgeVersion: async (project) => {
          asked = project;
          return JSON.stringify({ version: SERVER_VERSION, port: 8735 });
        },
        runLuaOnBridge: async (_script, opts) => {
          options = opts;
          return JSON.stringify(APP_DATA);
        },
      }),
    );

    expect(asked).toBe("Jones Family");
    expect(options).toEqual({ forceReadOnly: true, port: 8735 });
    expect(resolved).toEqual({ path: `${APP_DATA}\\Queries\\Custom`, versionNote: null });
  });

  it("stops on an ambiguous choice rather than falling back to the default port or the explicit path", async () => {
    let ran = false;
    const resolved = await resolve(
      makeDeps({
        queryBridgeVersion: async () => {
          throw new BridgeSelectionError("Several Family Historian projects have an AI Connector running", []);
        },
        runLuaOnBridge: async () => {
          ran = true;
          return JSON.stringify(APP_DATA);
        },
      }),
      "C:\\explicit",
    );

    expect(errorText(resolved)).toContain("Several Family Historian projects");
    expect(ran).toBe(false);
  });
});

describe("resolveFhDataFolder when the version check times out", () => {
  it("stops rather than looking the folder up on the default port", async () => {
    const { BridgeTimeoutError } = await import("./bridgeClient.js");
    let ran = false;
    const resolved = await resolve(
      makeDeps({
        queryBridgeVersion: async () => {
          throw new BridgeTimeoutError(30_000);
        },
        runLuaOnBridge: async () => {
          ran = true;
          return JSON.stringify(APP_DATA);
        },
      }),
      "C:\\explicit",
    );

    expect(errorText(resolved)).toContain("Timed out");
    expect(ran).toBe(false);
  });
});
