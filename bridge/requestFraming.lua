-- Parses a Bridge request's first line into a structured form the caller can act on.
-- Pure string parsing, no socket/FH dependency, so (unlike bridge.fh_lua's socket/IUP
-- plumbing) this is testable standalone.
--
-- Two LUA forms exist:
--   LUA <n>     -- run under the Session's own current Access mode (run_lua's own requests)
--   LUA_RO <n>  -- force the Read-only sandbox regardless of the Session's Access mode
--                  (describe_project's fixed script always uses this)
-- Both are followed by exactly n bytes: the script body, read separately by the caller.
-- STOP takes no byte-count and carries no script body.
-- UNDO <n>  -- no body. Rolls back the Session's newest n committed read-write calls
--              (undo_commits' own request; never reachable from a run_lua script).
-- RESERVE client=<id> job=<text> / RELEASE client=<id> -- no body. Take or give up the
--              Session's write reservation (write_reservation's requests; writeReservation.lua).
-- Every AI request (LUA, LUA_RO, UNDO, RESERVE, RELEASE) may carry `client=<id>` (the
-- Family Historian Bridge's random per-process id), `assistant=<name>` and
-- `reservation=<token>` (the write reservation's token).
-- VERSION <server-version> -- sent as its own connection ahead of every
--                             LUA/LUA_RO request, carrying the server's version so each
--                             side can compare it against its own (see versionCompare.lua
--                             and AI Connector.fh_lua's VERSION handling). Carries no
--                             separate body — the version travels in the header line.

local M = {}

-- Returns a table describing the parsed request, or nil if the header is malformed:
--   { kind = "stop" }
--   { kind = "lua", byteCount = <n>, forceReadOnly = <bool>, assistant = <string|nil>, handshake = <bool> }
--   { kind = "undo", count = <n>, handshake = <bool> }   -- n >= 1
--   { kind = "reserve", job = <string>, handshake = <bool> } / { kind = "release", handshake = <bool> }
-- lua/undo/reserve/release also carry client, assistant and reservation (each <string|nil>);
-- reserve and release require a client.
-- handshake is true when the header carries `ready=1`: the Bridge then replies READY before the
-- body (LUA/LUA_RO) or go-ahead line (UNDO) is read, so a request whose client gave up while it
-- sat in the accept queue never runs.
function M.parse(header)
  if header:upper() == "STOP" then
    return { kind = "stop" }
  end
  -- Another AI Connector asking which file this one has open (peerCheck.lua).
  if header == "PEER" then
    return { kind = "peer" }
  end

  local reservationVerb, reservationRest = header:match("^(%u+)(.*)$")
  if reservationVerb == "RESERVE" or reservationVerb == "RELEASE" then
    local isReserve = reservationVerb == "RESERVE"
    local options = M.parseOptions(reservationRest, isReserve)
    if not options or not options.client then return nil end
    local job = isReserve and M.decodeText(options.job, 100) or nil
    if isReserve and not job then return nil end
    return { kind = isReserve and "reserve" or "release", job = job, client = options.client,
      assistant = M.decodeAssistant(options.assistant), handshake = options.handshake,
      reservation = options.reservation }
  end

  local verb, count, rest = header:match("^(%u[%u_]*) (%d+)(.*)$")
  if verb == "UNDO" or verb == "LUA_RO" or verb == "LUA" then
    local options = M.parseOptions(rest, false)
    if not options then return nil end
    count = tonumber(count)
    if verb == "UNDO" then
      if count < 1 then return nil end
      return { kind = "undo", count = count, handshake = options.handshake, client = options.client,
        assistant = M.decodeAssistant(options.assistant), reservation = options.reservation }
    end
    return {
      kind = "lua",
      byteCount = count,
      forceReadOnly = verb == "LUA_RO",
      assistant = M.decodeAssistant(options.assistant),
      client = options.client,
      reservation = options.reservation,
      handshake = options.handshake,
    }
  end

  local serverVersion = header:match("^VERSION (%S+)$")
  if serverVersion then
    return { kind = "version", serverVersion = serverVersion }
  end

  return nil
end

-- Parses the optional space-separated tokens after a header's verb and count: `ready=1` (the
-- request uses the READY handshake), `client=<id>` and `reservation=<token>` (each letters,
-- digits, hyphens; at most 40), `assistant=<percent-encoded name>` and, when allowJob,
-- `job=<percent-encoded text>`. Returns { handshake = bool, client, reservation, assistant, job }, or nil when any other token appears (or one
-- appears twice), so an unknown token is still malformed framing.
function M.parseOptions(rest, allowJob)
  local options = { handshake = false }
  for token in rest:gmatch("%S+") do
    local key, value = token:match("^(%l+)=(%S*)$")
    if token == "ready=1" and not options.handshake then
      options.handshake = true
    elseif (key == "client" or key == "reservation") and not options[key]
      and value:match("^[%w%-]+$") and #value <= 40 then
      options[key] = value
    elseif key == "assistant" and not options.assistant then
      options.assistant = value
    elseif key == "job" and allowJob and not options.job then
      options.job = value
    else
      return nil
    end
  end
  if rest ~= "" and not rest:match("^ %S") then return nil end
  if options.reservation and not options.client then return nil end
  return options
end

-- Resolves the access mode a parsed "lua" request should actually run under: a forced
-- Read-only request always wins over the Session's own current Access mode -- this is the
-- one line that decides whether describe_project's forcing form actually forces anything.
function M.resolveAccessMode(request, currentAccessMode)
  if request.forceReadOnly then
    return "read-only"
  end
  return currentAccessMode
end

-- requestFraming.decodeAssistant(encoded)
-- Percent-decodes the header's assistant name, then re-sanitises it (control characters to
-- spaces, whitespace collapsed, trimmed, capped at 40 chars) so a non-conforming server
-- can't inject anything into the note. Returns nil for nil/empty input.
function M.decodeAssistant(encoded)
  return M.decodeText(encoded, 40)
end

-- requestFraming.decodeText(encoded, maxLength)
-- decodeAssistant's percent-decoding and sanitising, capped at maxLength characters.
function M.decodeText(encoded, maxLength)
  if not encoded or encoded == "" then
    return nil
  end
  local decoded = encoded:gsub("%%(%x%x)", function(hex)
    return string.char(tonumber(hex, 16))
  end)
  decoded = decoded:gsub("[\0-\31\127]", " "):gsub("[ \t\r\n\f\v]+", " "):gsub("^ ", ""):gsub(" $", "")
  if #decoded > maxLength then
    decoded = decoded:sub(1, maxLength):gsub(" $", "")
  end
  if decoded == "" then
    return nil
  end
  return decoded
end

return M
