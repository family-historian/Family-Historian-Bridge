import { randomUUID } from "node:crypto";
import { resolveAssistantName, sanitiseAssistantName } from "./assistantName.js";

// Which Family Historian Bridge a request comes from, for the AI Connector's write
// reservations: a random id per server process (two Claude Desktop windows both report
// "Claude"), plus the name to show for it.

export interface ClientIdentity {
  id: string;
  name: string | null;
}

export function createClientIdentity(id: string) {
  let remembered: string | null = null;
  return {
    id,
    /** run_lua: its own assistant argument, else the MCP client name. Remembers the argument. */
    forRunLua(supplied: string | null | undefined, clientName: string | null | undefined): ClientIdentity {
      const own = sanitiseAssistantName(supplied);
      if (own) remembered = own;
      return { id, name: resolveAssistantName(supplied, clientName) };
    },
    /** Other tools: the name run_lua was last given, else the MCP client name. */
    forTool(clientName: string | null | undefined): ClientIdentity {
      return { id, name: remembered ?? resolveAssistantName(null, clientName) };
    },
  };
}

export const CLIENT_ID = randomUUID();
export const clientIdentity = createClientIdentity(CLIENT_ID);
