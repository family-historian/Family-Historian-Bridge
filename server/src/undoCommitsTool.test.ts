import { describe, expect, it, vi } from "vitest";
import { Client } from "@modelcontextprotocol/sdk/client/index.js";
import { InMemoryTransport } from "@modelcontextprotocol/sdk/inMemory.js";
import { McpServer } from "@modelcontextprotocol/sdk/server/mcp.js";
import { BridgeConnectionRefusedError } from "./bridgeClient.js";
import { SERVER_VERSION } from "./serverVersion.js";
import {
  handleUndoCommits,
  registerUndoCommitsTool,
  UNDO_COMMITS_DESCRIPTION,
  type UndoCommitsDeps,
} from "./undoCommitsTool.js";

const matchingVersion = async () => JSON.stringify({ version: SERVER_VERSION });

function deps(raw: string, undo = vi.fn(async (_count: number) => raw)): UndoCommitsDeps {
  return { undoOnBridge: undo, queryBridgeVersion: matchingVersion };
}

function textOf(result: Awaited<ReturnType<typeof handleUndoCommits>>): string {
  const first = result.content[0];
  return first && first.type === "text" ? first.text : "";
}

describe("handleUndoCommits handshake", () => {
  const reply = '{"undone":{},"remaining":{},"remainingCount":0,"noteEntry":false}';

  it("asks for the READY handshake only when the Bridge's VERSION reply supports it", async () => {
    const undo = vi.fn(async (_count: number, _options?: { handshake?: boolean }) => reply);
    await handleUndoCommits(
      { count: 2 },
      {
        undoOnBridge: undo,
        queryBridgeVersion: async () => JSON.stringify({ version: SERVER_VERSION, handshake: true }),
      },
    );
    await handleUndoCommits({ count: 2 }, { undoOnBridge: undo, queryBridgeVersion: matchingVersion });

    expect(undo.mock.calls).toEqual([[2, { handshake: true }], [2]]);
  });

  it("sends the reservation token only to an AI Connector that takes them", async () => {
    const undo = vi.fn(async (_count: number, _options?: { reservation?: string }) => reply);
    const version = (fields: Record<string, unknown>) => async () =>
      JSON.stringify({ version: SERVER_VERSION, clients: true, assistants: [], ...fields });
    await handleUndoCommits({ reservation: "tok" }, { undoOnBridge: undo, queryBridgeVersion: version({ reservationTokens: true }) });
    await handleUndoCommits({ reservation: "tok" }, { undoOnBridge: undo, queryBridgeVersion: version({}) });
    expect(undo.mock.calls.map(([, options]) => options?.reservation)).toEqual(["tok", undefined]);
  });
});

describe("handleUndoCommits", () => {
  it("sends the count (default 1) to the Bridge", async () => {
    const undo = vi.fn(async (_count: number) => '{"undone":{},"remaining":{},"remainingCount":0,"noteEntry":false}');
    await handleUndoCommits({}, deps("", undo));
    await handleUndoCommits({ count: 3 }, deps("", undo));
    expect(undo.mock.calls.map((c) => c[0])).toEqual([1, 3]);
  });

  it("reports undone commits and what remains", async () => {
    const raw = JSON.stringify({
      undone: [{ commit: 3, actions: ["created"] }],
      remaining: [1, 2],
      remainingCount: 2,
      noteEntry: true,
    });
    const result = await handleUndoCommits({}, deps(raw));
    expect(result.isError).toBeFalsy();
    expect(JSON.parse(textOf(result))).toEqual({
      undone: [{ commit: 3, actions: ["created"] }],
      remaining: [1, 2],
      remainingCount: 2,
      noteEntry: true,
    });
  });

  it("restores the empty arrays Lua encodes as {}", async () => {
    const raw = '{"undone":[{"commit":1,"actions":{}}],"remaining":{},"remainingCount":0,"noteEntry":false}';
    const body = JSON.parse(textOf(await handleUndoCommits({}, deps(raw))));
    expect(body.remaining).toEqual([]);
    expect(body.undone[0].actions).toEqual([]);
  });

  it("returns a refusal as a tool error carrying the Bridge's message and commit count", async () => {
    const raw = JSON.stringify({ error: "cannot undo 5 commit(s): this Session has only 2", undone: {}, remaining: [1, 2], remainingCount: 2, noteEntry: false });
    const result = await handleUndoCommits({ count: 5 }, deps(raw));
    expect(result.isError).toBe(true);
    expect(textOf(result)).toContain("only 2");
    expect(JSON.parse(textOf(result)).remainingCount).toBe(2);
  });

  it("reports a partial undo as an error that still lists what was undone", async () => {
    const raw = JSON.stringify({
      error: "FH's remaining commit count disagree",
      incomplete: true,
      undone: [{ commit: 3, actions: {} }],
      remaining: [1, 2],
      remainingCount: 2,
      noteEntry: false,
    });
    const result = await handleUndoCommits({ count: 2 }, deps(raw));
    const body = JSON.parse(textOf(result));
    expect(result.isError).toBe(true);
    expect(body.incomplete).toBe(true);
    expect(body.undone).toHaveLength(1);
  });

  it("tells the user to update an older Bridge that does not know UNDO", async () => {
    const result = await handleUndoCommits({}, deps('{"error":"expected STOP or LUA <n>"}'));
    expect(result.isError).toBe(true);
    expect(textOf(result)).toMatch(/Check for updates/);
  });

  it("explains a missing Session", async () => {
    const result = await handleUndoCommits({}, {
      undoOnBridge: async () => {
        throw new BridgeConnectionRefusedError();
      },
      queryBridgeVersion: matchingVersion,
    });
    expect(result.isError).toBe(true);
    expect(textOf(result)).toContain("click Start");
  });

  it("does not undo anything when the Bridge's major version differs", async () => {
    const undo = vi.fn(async (_count: number) => "{}");
    const result = await handleUndoCommits({}, {
      undoOnBridge: undo,
      queryBridgeVersion: async () => JSON.stringify({ version: "0.0.0" }),
    });
    expect(result.isError).toBe(true);
    expect(undo).not.toHaveBeenCalled();
  });

  it("reports a reply that is not JSON as a tool error quoting it", async () => {
    const result = await handleUndoCommits({}, deps("not json"));
    expect(result.isError).toBe(true);
    expect(textOf(result)).toContain("could not be parsed as JSON: not json");
  });

  it("reports a JSON reply that is not an object as unexpected", async () => {
    const result = await handleUndoCommits({}, deps("[1,2]"));
    expect(result.isError).toBe(true);
    expect(textOf(result)).toBe("Unexpected response from the Bridge: [1,2]");
  });

  it("reports a bare Bridge error with no undo result as an undo failure", async () => {
    const result = await handleUndoCommits({}, deps('{"error":"Session is read-only"}'));
    expect(result.isError).toBe(true);
    expect(textOf(result)).toBe("Undo failed: Session is read-only");
  });
});

describe("undo_commits registration", () => {
  it("is described as confirm-before-more-than-one and rejects bad counts", async () => {
    expect(UNDO_COMMITS_DESCRIPTION).toMatch(/confirm/i);
    const server = new McpServer({ name: "t", version: "0" });
    registerUndoCommitsTool(server, deps('{"undone":{},"remaining":{},"remainingCount":0,"noteEntry":false}'));
    const [a, b] = InMemoryTransport.createLinkedPair();
    const client = new Client({ name: "c", version: "0" });
    await Promise.all([server.connect(a), client.connect(b)]);
    const tools = await client.listTools();
    expect(tools.tools.map((t) => t.name)).toContain("undo_commits");
    const bad = await client.callTool({ name: "undo_commits", arguments: { count: 0 } });
    expect(bad.isError).toBe(true);
  });
});

describe("handleUndoCommits with more than one AI Connector", () => {
  it("asks for the named project and undoes on the port its VERSION reply names", async () => {
    const reply = '{"undone":{},"remaining":{},"remainingCount":0,"noteEntry":false}';
    const query = vi.fn(async (_project?: string) => JSON.stringify({ version: SERVER_VERSION, port: 8736 }));
    const undo = vi.fn(async (_count: number, _options?: { port?: number }) => reply);

    const result = await handleUndoCommits({ count: 1, project: "Jones Family" }, { undoOnBridge: undo, queryBridgeVersion: query });

    expect(result.isError).toBeFalsy();
    expect(query).toHaveBeenCalledWith("Jones Family");
    expect(undo).toHaveBeenCalledWith(1, { port: 8736 });
  });
});
