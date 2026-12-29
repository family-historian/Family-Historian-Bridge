-- Write reservations for several assistants on one Session: the clients table, the
-- reservation and its lease, and the rule deciding whether a client may write. Pure policy,
-- time passed in, so it is testable outside FH; bridgeSession.lua does the I/O.
--
-- A client is one Family Historian Bridge process, identified by the random id it sends
-- with every request (two Claude Desktop windows both report "Claude").
--
-- Successor rule: a restarted assistant (or a resumed subagent, whose inline MCP server starts
-- again) comes back with a new id under the same name. A client of the same name as a newer
-- one that has made no request since the newer one first appeared is taken to be its
-- predecessor: it is not active for anyone. It keeps any reservation it holds, and its commits
-- stay its own for undo: a same-name newcomer may be a second conversation, not a restart.
--
-- Reservation token: an explicit reserve may carry a token. While the
-- reservation has one, only requests carrying it count as the holder's, whatever their client
-- id, and a request from another client id carrying it takes the reservation over.

local M = {}

-- A client counts as active until silent this long.
M.ACTIVE_SECONDS = 600
-- A reservation ends once its holder has been silent this long: an explicit reserve, and the
-- automatic hold given to an assistant already mid-job when another joins.
M.LEASE_SECONDS = 300
M.AUTO_HOLD_SECONDS = 120

function M.new()
  return { clients = {}, order = {}, requests = 0 }
end

local function clock(time)
  return os.date("%H:%M", time)
end

local function minutes(seconds)
  local n = math.max(1, math.ceil(seconds / 60))
  return n .. (n == 1 and " minute" or " minutes")
end

-- True when a newer client of the same name has appeared since client's last request (see
-- the successor rule above). Compares request numbers, not times: os.time() has whole-second
-- resolution, so a restart in the same second would otherwise tie.
local function superseded(r, client)
  for _, id in ipairs(r.order) do
    local other = r.clients[id]
    if other ~= client and other.baseName == client.baseName and other.firstRequest > client.lastRequest then
      return true
    end
  end
  return false
end

-- The client holding the reservation (nil when nobody does).
local function holderClient(r)
  return r.holder and r.clients[r.holder.id]
end

-- Seconds of silence after which the current reservation ends.
local function leaseOf(holder)
  return holder.automatic and M.AUTO_HOLD_SECONDS or M.LEASE_SECONDS
end

-- Seconds until the reservation ends if its holder stays silent from now. The lease runs from
-- holder.lastSeen, the last request that held it: a token-less request from the holder's client
-- id doesn't renew a token-bound reservation.
function M.secondsLeft(r, now)
  local holder = r.holder
  if not holder then return nil end
  return math.max(0, leaseOf(holder) - (now - holder.lastSeen))
end

-- True when a request from client id carrying token counts as the holder's.
local function holds(r, id, token)
  local holder = r.holder
  if not holder then return false end
  if holder.token then return token == holder.token end
  return holder.id == id
end

local TOKEN_HINT = " If you reserved it, pass the \"reservation\" token write_reservation gave you" ..
  " on every run_lua, undo_commits and write_reservation call."

-- "Writing is reserved by Claude for "job" (since 14:02) ..." for a request that doesn't hold it
-- (from client id). Says to pass the token when the asker could be the holder: the same
-- client id, or the same name.
local function heldMessage(r, now, id)
  local holder = r.holder
  local holding = holderClient(r)
  local name = holding.name
  local text = "Writing is reserved by " .. name .. " for \"" .. holder.job .. "\" (since " ..
    clock(holder.startedAt) .. "). You can still read. The reservation ends when " .. name ..
    " releases it, or after " .. minutes(leaseOf(holder)) .. " without a request from " .. name ..
    " (at most " .. minutes(M.secondsLeft(r, now)) .. " from now)."
  local asker = id and r.clients[id]
  if holder.token and asker and (asker == holding or asker.baseName == holding.baseName) then
    text = text .. TOKEN_HINT
  end
  return text
end

local function event(r, kind, extra)
  local holder = r.holder
  local result = { kind = kind, id = holder.id, name = holderClient(r).name, job = holder.job,
    startedAt = holder.startedAt, automatic = holder.automatic }
  for key, value in pairs(extra or {}) do result[key] = value end
  return result
end

-- writeReservation.touch(r, id, name, now, token)
-- Records a request from client id. A request carrying the reservation's token from another
-- client id takes it over: returns that "handedOver" event. A client seen for the first time while another active
-- client committed within AUTO_HOLD_SECONDS, and nobody holds the reservation, gives the most
-- recent committer an automatic hold so its job isn't interrupted: returns that "reserved"
-- event (joinedName = the newcomer), else nil.
function M.touch(r, id, name, now, token)
  local client = r.clients[id]
  local isNew = client == nil
  if not client then
    client = { id = id }
    r.clients[id] = client
    r.order[#r.order + 1] = id
  end
  r.requests = r.requests + 1
  client.firstRequest = client.firstRequest or r.requests
  client.lastRequest = r.requests
  local renamed = isNew or (name ~= nil and name ~= client.baseName)
  if renamed then client.baseName = name or "An assistant" end
  client.lastSeen = now
  -- Before naming, so a successor taking the reservation over isn't numbered after its predecessor.
  local handedOver = token ~= nil and r.holder ~= nil and r.holder.token == token and r.holder.id ~= id
  if handedOver then r.holder.id = id end
  if holds(r, id, token) then r.holder.lastSeen = now end
  -- Display name: the base name, with " (2)", " (3)"... when another active client already shows
  -- it (predecessors don't count, so a resumed assistant keeps its plain name). Kept until it
  -- clashes, so a name doesn't change mid-job.
  local taken = {}
  for _, other in ipairs(M.active(r, now)) do
    if other ~= client then taken[other.name] = true end
  end
  if renamed or taken[client.name] then
    local n, display = 1, client.baseName
    while taken[display] do
      n = n + 1
      display = client.baseName .. " (" .. n .. ")"
    end
    client.name = display
  end
  if handedOver then return event(r, "handedOver") end
  if not isNew or r.holder then return nil end
  local mid
  for _, other in ipairs(M.others(r, id, now)) do
    if other.lastCommitAt and now - other.lastCommitAt <= M.AUTO_HOLD_SECONDS
      and (not mid or other.lastCommitAt > mid.lastCommitAt) then
      mid = other
    end
  end
  if not mid then return nil end
  r.holder = { id = mid.id, job = "work in progress", startedAt = now, automatic = true, lastSeen = mid.lastSeen }
  return event(r, "reserved", { joinedName = client.name })
end

-- writeReservation.reserve(r, id, job, now, token)
-- Gives client id (already touched) the reservation, bound to token when given (nil: a
-- token-less reservation, held by client id). Returns the "reserved" event, or nil and the
-- refusal when it is held and this request doesn't hold it. The holder reserving again
-- replaces the job, its lease becomes an explicit reserve's, and an existing token is kept.
function M.reserve(r, id, job, now, token)
  if r.holder and not holds(r, id, token) then
    return nil, heldMessage(r, now, id)
  end
  r.clients[id].lastSeen = now
  if r.holder then
    r.holder.id = id
    r.holder.job = job
    r.holder.automatic = false
    r.holder.token = r.holder.token or token
    r.holder.lastSeen = now
  else
    r.holder = { id = id, job = job, startedAt = now, automatic = false, token = token, lastSeen = now }
  end
  return event(r, "reserved")
end

-- writeReservation.release(r, id, now, token)
-- Ends the reservation when this request holds it. Returns the "released" event, or nil and why not.
function M.release(r, id, now, token)
  if not holds(r, id, token) then
    if r.holder and r.holder.token and r.holder.id == id then
      return nil, "the write reservation can only be released with its token." .. TOKEN_HINT
    end
    return nil, "you do not hold the write reservation, so there is nothing to release"
  end
  local released = event(r, "released", { endedAt = now })
  r.holder = nil
  return released
end

-- writeReservation.recordCommit(r, id, now)
-- Records that client id's request just made a Commit.
function M.recordCommit(r, id, now)
  local client = r.clients[id]
  if not client then return end
  client.lastSeen = now
  client.lastCommitAt = now
  if r.holder and r.holder.id == id then
    r.holder.wrote = true
    r.holder.lastSeen = now
  end
end

-- writeReservation.expire(r, now)
-- Ends the reservation once its holder has been silent past its lease. Returns the event to
-- log ("interrupted", or "ended" for an automatic hold with no write during it), or nil.
function M.expire(r, now)
  local holder = r.holder
  if not holder or now - holder.lastSeen <= leaseOf(holder) then
    return nil
  end
  local kind = (holder.automatic and not holder.wrote) and "ended" or "interrupted"
  local expired = event(r, kind, { endedAt = now,
    reason = "no request from " .. holderClient(r).name .. " for " .. minutes(leaseOf(holder)) })
  r.holder = nil
  return expired
end

-- writeReservation.endSession(r, reason)
-- The Session is ending: returns the "interrupted" event for a reservation still held, or nil.
function M.endSession(r, reason)
  if not r.holder then return nil end
  local ended = event(r, "interrupted", { reason = reason })
  r.holder = nil
  return ended
end

-- Active clients (seen within ACTIVE_SECONDS, not a predecessor), in the order they first
-- appeared. A predecessor holding the reservation stays listed, so all can see who holds it.
function M.active(r, now)
  local list = {}
  for _, id in ipairs(r.order) do
    local client = r.clients[id]
    local holding = r.holder ~= nil and r.holder.id == id
    if now - client.lastSeen <= M.ACTIVE_SECONDS and (holding or not superseded(r, client)) then
      list[#list + 1] = client
    end
  end
  return list
end

-- writeReservation.writeRefusal(r, id, now, token)
-- nil when a request from client id carrying token may write now, else the refusal message.
function M.writeRefusal(r, id, now, token)
  if r.holder then
    if holds(r, id, token) then return nil end
    return heldMessage(r, now, id)
  end
  local others = M.others(r, id, now)
  if #others == 0 then return nil end
  return M.joinNames(others) .. (#others == 1 and " is" or " are") .. " also connected to this project, so " ..
    "writing needs the reservation. Call write_reservation with action \"reserve\" " ..
    "and a short description of the job first."
end

-- Display name of client id, active or not; nil when unknown.
function M.nameOf(r, id)
  local client = r.clients[id]
  return client and client.name
end

-- The token of the token-bound reservation a request from client id carrying token holds,
-- else nil: what a commit it makes records as its owner.
function M.heldToken(r, id, token)
  if r.holder and r.holder.token and holds(r, id, token) then return r.holder.token end
  return nil
end

-- Active clients other than id.
function M.others(r, id, now)
  local list = {}
  for _, client in ipairs(M.active(r, now)) do
    if client.id ~= id then list[#list + 1] = client end
  end
  return list
end

-- "Claude", "Claude and Codex", "Claude, Codex and Gemini".
function M.joinNames(clients)
  local names = {}
  for i, client in ipairs(clients) do names[i] = client.name end
  if #names <= 1 then return names[1] or "" end
  return table.concat(names, ", ", 1, #names - 1) .. " and " .. names[#names]
end

-- writeReservation.status(r, now)
-- For the VERSION reply: { assistants = {{id, name, baseName, lastSeenSeconds, holdsReservation}...},
-- reservation = {id, name, job, startedAt (HH:MM), automatic, secondsLeft} or nil }.
function M.status(r, now)
  local result = { assistants = {} }
  for i, client in ipairs(M.active(r, now)) do
    result.assistants[i] = { id = client.id, name = client.name, baseName = client.baseName,
      lastSeenSeconds = now - client.lastSeen,
      holdsReservation = r.holder ~= nil and r.holder.id == client.id }
  end
  if r.holder then
    result.reservation = { id = r.holder.id, name = holderClient(r).name, baseName = holderClient(r).baseName,
      job = r.holder.job,
      startedAt = clock(r.holder.startedAt), automatic = r.holder.automatic, secondsLeft = M.secondsLeft(r, now) }
  end
  return result
end

-- Status-label line naming the connected assistants and the holder; nil with one assistant
-- and no reservation, so the dialog looks as before.
function M.dialogLine(r, now)
  local active = M.active(r, now)
  if #active < 2 and not r.holder then return nil end
  local line = "Assistants: " .. M.joinNames(active)
  if r.holder then
    line = line .. ". " .. holderClient(r).name .. " holds writing: " .. r.holder.job
  end
  return line
end

-- The Session log entry for a reservation event.
function M.logText(e)
  local span = " (" .. (e.job or "") .. ", from " .. clock(e.startedAt) .. ")"
  if e.kind == "handedOver" then
    return e.name .. " restarted and kept writing" .. span
  elseif e.kind == "reserved" then
    if e.automatic then
      return "writing held for " .. e.name .. " to finish its work in progress (" .. e.joinedName .. " joined)"
    end
    return e.name .. " reserved writing: " .. e.job
  elseif e.kind == "released" then
    return e.name .. " released writing" .. span
  elseif e.kind == "ended" then
    return "automatic hold for " .. e.name .. " ended" .. span .. ": " .. e.reason
  end
  return e.name .. "'s write reservation was interrupted" .. span .. ": " .. e.reason
end

return M
