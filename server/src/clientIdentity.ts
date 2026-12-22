import { randomUUID } from "node:crypto";
import { resolveAssistantName, sanitiseAssistantName } from "./assistantName.js";

// Which Family Historian Bridge a request comes from, for the AI Connector's write
// reservations: a random id per server process (two Claude Desktop windows both report
// "Claude"), plus the name to show for it.

export interface ClientIdentity {
  id: string;
  name: string | null;
}

/**
 * configuredName: FH_ASSISTANT_NAME, set per server in a subagent's inline MCP config so
 * parallel subagents aren't all "claude-code" or all "Claude" (same-name clients count as one
 * restarting assistant, see bridge/writeReservation.lua). When set it wins over every other name.
 */
export function createClientIdentity(id: string, configuredName: string | null | undefined = null) {
  let remembered: string | null = null;
  const configured = sanitiseAssistantName(configuredName);
  return {
    id,
    /** run_lua: the configured name, else its own assistant argument, else the MCP client name. Remembers the argument. */
    forRunLua(supplied: string | null | undefined, clientName: string | null | undefined): ClientIdentity {
      const own = sanitiseAssistantName(supplied);
      if (own) remembered = own;
      return { id, name: configured ?? resolveAssistantName(supplied, clientName) };
    },
    /** Other tools: the configured name, else the name run_lua was last given, else the MCP client name. */
    forTool(clientName: string | null | undefined): ClientIdentity {
      return { id, name: configured ?? remembered ?? resolveAssistantName(null, clientName) };
    },
  };
}

export const CLIENT_ID = randomUUID();
export const clientIdentity = createClientIdentity(CLIENT_ID, process.env.FH_ASSISTANT_NAME);
