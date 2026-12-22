import { describe, expect, it } from "vitest";
import { CLIENT_ID, createClientIdentity } from "./clientIdentity.js";

describe("client identity", () => {
  it("is one id per process, in the Bridge's client= token alphabet", () => {
    expect(CLIENT_ID).toMatch(/^[0-9a-f-]{1,40}$/);
  });

  it("run_lua names the call by its own assistant argument, else the MCP client name, as before", () => {
    const identity = createClientIdentity("abc");
    expect(identity.forRunLua("Claude", "claude-ai")).toEqual({ id: "abc", name: "Claude" });
    expect(identity.forRunLua(undefined, "claude-ai")).toEqual({ id: "abc", name: "claude-ai" });
    expect(identity.forRunLua(undefined, undefined)).toEqual({ id: "abc", name: null });
  });

  it("other tools use the name run_lua was last given, over the MCP client name", () => {
    const identity = createClientIdentity("abc");
    expect(identity.forTool("claude-ai")).toEqual({ id: "abc", name: "claude-ai" });
    identity.forRunLua("Claude", "claude-ai");
    expect(identity.forTool("claude-ai")).toEqual({ id: "abc", name: "Claude" });
    expect(createClientIdentity("abc").forTool(undefined)).toEqual({ id: "abc", name: null });
  });

  it("a configured name (FH_ASSISTANT_NAME, e.g. per subagent) wins over run_lua's argument and the MCP client name", () => {
    const identity = createClientIdentity("abc", "Claude (places)");
    expect(identity.forTool("claude-code")).toEqual({ id: "abc", name: "Claude (places)" });
    expect(identity.forRunLua(undefined, "claude-code")).toEqual({ id: "abc", name: "Claude (places)" });
    expect(identity.forRunLua("Claude", "claude-code").name).toBe("Claude (places)");
    expect(identity.forTool("claude-code").name).toBe("Claude (places)");
  });
});
