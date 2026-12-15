import type { CallToolResult } from "@modelcontextprotocol/sdk/types.js";
import { BridgeConnectionRefusedError } from "./bridgeClient.js";
import { logBridgeFailure } from "./bridgeLog.js";

// Shared response handling for any tool that sends a script to the Bridge over
// runLuaOnBridge and gets back its raw wire response — currently run_lua and
// describe_project. Both go through the same socket/JSON-framing protocol, so a
// connection failure or a malformed response means the same thing regardless of which
// tool triggered it.

export function textResult(text: string, isError = false): CallToolResult {
  return { content: [{ type: "text", text }], isError };
}

// bridge_prototype_v2.fh_lua (an earlier, superseded prototype plugin) answers any
// connection on the same port with a "PROJECT_NAME: ...\n...\nEND" handshake block
// instead of the current Bridge's JSON framing. Left running, it silently steals the
// port from bridge.fh_lua and every call fails with a raw JSON-parse error that doesn't
// name the actual cause — beta feedback, 2026-07-29.
function isStalePrototypeHandshake(raw: string): boolean {
  const trimmed = raw.trim();
  return trimmed.startsWith("PROJECT_NAME:") && trimmed.endsWith("END");
}

// {"error": "<message>"} on any script failure, plus {"writeSessionRolledBack": true} on
// a write-mode runtime error specifically — see bridge/runScript.lua and
// docs/adr/0005-write-mode-errors-rethrown-for-fh-auto-undo.md. A script that legitimately
// returns one of these shapes as its own data is (mis)read the same way; accepted as a
// rare edge case of this wire shape rather than a reason to redesign an already-shipped,
// manually-verified protocol (ticket #2).
function isLuaErrorShape(
  value: unknown,
): value is { error: string; writeSessionRolledBack?: true } {
  if (typeof value !== "object" || value === null || Array.isArray(value)) {
    return false;
  }
  const obj = value as Record<string, unknown>;
  const keys = Object.keys(obj);
  if (typeof obj.error !== "string") {
    return false;
  }
  if (keys.length === 1) {
    return true;
  }
  return keys.length === 2 && obj.writeSessionRolledBack === true;
}

/**
 * Maps a thrown error from runLuaOnBridge to the tool result Claude should see, and logs
 * it to stderr (the only thing Claude Desktop's MCP log captures). `tool` names the
 * calling tool in that log line.
 */
export function describeBridgeConnectionError(err: unknown, tool?: string): CallToolResult {
  if (err instanceof BridgeConnectionRefusedError) {
    logBridgeFailure("connection-failure", err, tool);
    return textResult(
      "No FH Bridge Session is running — ask the user to click Start in the AI Connector in Family Historian before retrying.",
      true,
    );
  }
  const message = err instanceof Error ? err.message : String(err);
  logBridgeFailure("communication-error", err, tool);
  return textResult(
    `Bridge communication error: ${message}\n\nDo not retry this call — report the message above to the user and let them decide.`,
    true,
  );
}

// mergeIntoResult: describe_project's own way to fold bridgeState into its
// fixed script's own JSON object before stringifying, without teaching this shared
// module (used by run_lua too) anything about what bridgeState is. Only reached on the
// success path below -- an error/malformed response returns before mergeIntoResult is
// ever applied, so it never leaks into an error result. run_lua never passes it, so its
// arbitrary script results are unaffected.
// reshape, when given, rewrites a successful object result before the merge: describe_project
// uses it to put back what Lua can't send (null fields, empty arrays).
export function interpretBridgeResponse(
  raw: string,
  mergeIntoResult?: Record<string, unknown>,
  reshape?: (result: Record<string, unknown>) => Record<string, unknown>,
): CallToolResult {
  let parsed: unknown;
  try {
    parsed = JSON.parse(raw);
  } catch {
    if (isStalePrototypeHandshake(raw)) {
      return textResult(
        "This is the old bridge_prototype_v2 plugin answering on port 8734, not the current Bridge. Tell the user to Stop and close its dialog (it's modal, so it blocks Tools -> Plugins until closed), then load and Run bridge.fh_lua instead.",
        true,
      );
    }
    return textResult(
      `Bridge returned a response that could not be parsed as JSON: ${raw}`,
      true,
    );
  }

  if (isLuaErrorShape(parsed)) {
    const undoHint = parsed.writeSessionRolledBack
      ? " This script wrote to the tree before failing, and the Bridge Session has ended as a result. FH should now be showing its own \"Plugin Error\" dialog asking whether to undo the changes this plugin made — tell the user to check for it and click Yes to undo the partial write, then start a new Session in the Bridge dialog to continue."
      : "";
    return textResult(`Script error: ${parsed.error}${undoHint}`, true);
  }

  const isObject = typeof parsed === "object" && parsed !== null && !Array.isArray(parsed);
  const reshaped = reshape && isObject ? reshape(parsed as Record<string, unknown>) : parsed;
  const result = mergeIntoResult
    ? { ...(reshaped as Record<string, unknown>), ...mergeIntoResult }
    : reshaped;
  return textResult(JSON.stringify(result));
}
