-- At Start, asks every other AI Connector in the port range which file it has open. Two
-- Family Historian instances editing the same file would each save over the other's
-- changes, so a Session that finds another on its file runs read-only.

local M = {}

-- Localhost connects to a listener in a few milliseconds; a closed port on Windows takes
-- about 2 seconds to refuse, so a connect still pending after this has nothing listening.
-- Ports are asked one after another, so this bounds how long Start takes.
local CONNECT_TIMEOUT_SECONDS = 0.15
-- An idle AI Connector answers within one poll tick. One busy running a script doesn't.
local REPLY_TIMEOUT_SECONDS = 3

-- Paths compare case-insensitively with either slash, as Windows treats them.
local function normalise(path)
  return (path:lower():gsub("\\", "/"))
end

-- socketLib: LuaSocket (or a fake with its tcp() shape). decode: jsonDecode.decode.
-- ownFile: this instance's GEDCOM file path ("" when unsaved). ports: the others to ask.
-- Returns nil, or { port, reason }: reason "same-file" (open there in Read-write), or
-- "no-answer" when an AI Connector accepted but didn't answer, so its file is unknown.
function M.findClash(socketLib, decode, ownFile, ports)
  if not ownFile or ownFile == "" then return nil end
  local own = normalise(ownFile)
  for _, port in ipairs(ports) do
    local sock = socketLib.tcp()
    if sock then
      sock:settimeout(CONNECT_TIMEOUT_SECONDS)
      if sock:connect("127.0.0.1", port) then
        sock:settimeout(REPLY_TIMEOUT_SECONDS)
        sock:send("PEER\n")
        local line, err = sock:receive("*l")
        sock:close()
        if not line and err == "timeout" then
          return { port = port, reason = "no-answer" }
        end
        local reply = line and decode(line)
        -- A copy that is itself read-only can't edit, so it doesn't block this one.
        if type(reply) == "table" and type(reply.gedcomFile) == "string" and reply.gedcomFile ~= ""
            and normalise(reply.gedcomFile) == own and reply.accessMode ~= "read-only" then
          return { port = port, reason = "same-file" }
        end
      else
        sock:close()
      end
    end
  end
  return nil
end

-- The dialog's error line, and the note the Family Historian Bridge passes on to the agent.
function M.message(clash)
  if clash.reason == "same-file" then
    return "Read-only: the AI Connector on port " .. clash.port .. " is editing this file too.\n" ..
      "Close that copy, or switch it to Read-only, to edit here."
  end
  return "Read-only: the AI Connector on port " .. clash.port .. " didn't answer, so it may have this file open.\n" ..
    "Stop and Start again once it is idle."
end

return M
