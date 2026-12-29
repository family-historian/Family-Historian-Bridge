-- Session's stack of FH commits, kept in step with FH's own undo stack so a bounded number
-- can be rolled back newest-first. Pure bookkeeping: the rollback primitive is injected, so
-- this is testable outside FH.
--
-- Entry kinds:
--   "run"           -- a committed read-write run_lua call. Counts as a user-visible commit
--                      and takes the next serial.
--   "connectorNote" -- a commit of the AI Connector's own Session note entries ("undone
--                      commit N", write reservation events). Occupies a slot in FH's stack
--                      but is invisible to callers: it is popped along with the run commits
--                      beneath it, never counted or numbered. Holds lines, every such entry
--                      then in the note (cumulative, oldest first), because rolling it back
--                      removes them all from the note.
--
-- Serials are monotonic for the Session: undoing a commit never frees its number.

local M = {}

function M.new()
  return { entries = {}, serial = 0 }
end

-- Number the next "run" commit will carry.
function M.nextSerial(stack)
  return stack.serial + 1
end

-- commitStack.push(stack, kind, info)
-- info: run: { actions = {string...}, createdNote = bool, client = id, token = token }; connectorNote:
-- { lines = {entry...} }. client is the id of the assistant whose request made the commit; token
-- the token-bound write reservation that request held, if any. Together they are its owner.
-- Returns the serial for "run", nil for "connectorNote".
function M.push(stack, kind, info)
  local entry = { kind = kind }
  if kind == "run" then
    stack.serial = stack.serial + 1
    entry.serial = stack.serial
    entry.actions = info and info.actions or {}
    entry.createdNote = info and info.createdNote or false
    entry.client = info and info.client
    entry.token = info and info.token
  else
    entry.lines = info and info.lines or {}
  end
  stack.entries[#stack.entries + 1] = entry
  return entry.serial
end

-- Number of user-visible ("run") commits still on the stack.
function M.userCount(stack)
  local n = 0
  for _, entry in ipairs(stack.entries) do
    if entry.kind == "run" then n = n + 1 end
  end
  return n
end

local function remainingSerials(stack)
  local list = {}
  for _, entry in ipairs(stack.entries) do
    if entry.kind == "run" then list[#list + 1] = entry.serial end
  end
  return list
end

-- commitStack.undo(stack, n, rollback, ownership)
-- Rolls back the newest n "run" commits (plus any "connectorNote" commits above them), one
-- rollback() call per stack entry, newest first. rollback() must return FH's remaining
-- commit count (nil is tolerated and skips the cross-check).
--
-- Returns { undone = {{commit, actions}...} newest first, remaining = {serial...},
-- remainingCount, connectorNotesPopped, noteCreationUndone, lostLines, keptLines }. lostLines
-- are the "undone" note entries rolled back along with popped connectorNote commits, oldest first,
-- for the caller to write again; keptLines are those still in the note (held by the newest
-- connectorNote left on the stack). On refusal or failure returns
-- the same fields (reflecting what was actually undone) plus error; incomplete = true when
-- FH was already touched. FH cannot take back a rollback, so a halt mid-way leaves the
-- earlier steps undone and reports them.
-- ownership (optional): { client = asker's id, token = asker's reservation token, othersActive =
-- bool, nameOf = function(id) -> display name or nil }. Undo is refused, before any rollback, when
-- any of the newest n commits isn't the asker's; ownUndoable then says how many of the newest
-- commits are. A commit made under a token is the asker's only with that token, whoever is
-- connected; one made without is the asker's from the same client id, or from any while no other
-- assistant is active. Succession never transfers ownership: a restarted assistant has a new id.
function M.undo(stack, n, rollback, ownership)
  local result = { undone = {}, connectorNotesPopped = 0, noteCreationUndone = false, lostLines = {}, keptLines = {} }
  local newestPoppedNote

  local function finish()
    local surviving
    for i = #stack.entries, 1, -1 do
      if stack.entries[i].kind == "connectorNote" then surviving = stack.entries[i] break end
    end
    local kept = surviving and surviving.lines or {}
    for i, entry in ipairs(kept) do result.keptLines[i] = entry end
    for i = #kept + 1, newestPoppedNote and #newestPoppedNote.lines or 0 do
      result.lostLines[#result.lostLines + 1] = newestPoppedNote.lines[i]
    end
    result.remaining = remainingSerials(stack)
    result.remainingCount = #result.remaining
    return result
  end

  if type(n) ~= "number" or n < 1 or n % 1 ~= 0 then
    result.error = "count must be a whole number of at least 1"
    return finish()
  end
  local available = M.userCount(stack)
  if n > available then
    result.error = "cannot undo " .. n .. " commit(s): this Session has only " .. available ..
      " commit(s) that can be undone. Nothing was changed."
    return finish()
  end

  if ownership then
    local seen, ownUndoable, blocker = 0, nil, nil
    for i = #stack.entries, 1, -1 do
      local entry = stack.entries[i]
      if entry.kind == "run" then
        seen = seen + 1
        local mine
        if entry.token then
          mine = ownership.token == entry.token
        else
          mine = not entry.client or entry.client == ownership.client or not ownership.othersActive
        end
        if not mine then
          ownUndoable = seen - 1
          blocker = { serial = entry.serial, token = entry.token ~= nil,
            name = entry.client and ownership.nameOf(entry.client) or "another assistant" }
          break
        end
        if seen >= n then break end
      end
    end
    if blocker then
      result.ownUndoable = ownUndoable
      result.error = "cannot undo " .. n .. " commit(s): commit " .. blocker.serial .. " was made " ..
        (blocker.token and "under another write reservation" or ("by " .. blocker.name)) ..
        ", and undo only steps back your own changes. " ..
        (blocker.token and "If you made it, pass the \"reservation\" token write_reservation gave you. " or "") ..
        (ownUndoable == 0 and "The newest commit is not yours" or ("Only the newest " .. ownUndoable .. " commit(s) are yours")) ..
        ". Nothing was changed."
      return finish()
    end
  end

  local runsUndone = 0
  while runsUndone < n do
    local entry = stack.entries[#stack.entries]
    local ok, remaining = pcall(rollback)
    if not ok then
      result.error = "rollback failed: " .. tostring(remaining)
      result.incomplete = true  -- a throwing primitive leaves FH state unknown
      return finish()
    end
    stack.entries[#stack.entries] = nil
    if entry.kind == "run" then
      runsUndone = runsUndone + 1
      result.undone[#result.undone + 1] = { commit = entry.serial, actions = entry.actions }
      if entry.createdNote then result.noteCreationUndone = true end
    else
      result.connectorNotesPopped = result.connectorNotesPopped + 1
      newestPoppedNote = newestPoppedNote or entry
    end
    if type(remaining) == "number" and remaining ~= #stack.entries then
      result.error = "FH's remaining commit count (" .. remaining .. ") and the Bridge's (" ..
        #stack.entries .. ") disagree after this step; stopped. Check the project before continuing."
      result.incomplete = true
      return finish()
    end
  end
  return finish()
end

-- commitStack.connectorLines(stack)
-- The Connector's own entries the Session note holds now (the newest connectorNote's lines), so
-- a new connectorNote commit can record them plus its own.
function M.connectorLines(stack)
  for i = #stack.entries, 1, -1 do
    if stack.entries[i].kind == "connectorNote" then
      local copy = {}
      for j, line in ipairs(stack.entries[i].lines) do copy[j] = line end
      return copy
    end
  end
  return {}
end

-- commitStack.connectorNoteLines(result)
-- From an undo() result: the "undone" entries to write to the Session note now (those lost with
-- popped connectorNote commits, then this undo's own) and the full list the note then holds, for the
-- new connectorNote commit to record.
function M.connectorNoteLines(result)
  local toWrite, noteLines = {}, {}
  for _, entry in ipairs(result.lostLines) do toWrite[#toWrite + 1] = entry end
  for _, entry in ipairs(result.undone) do toWrite[#toWrite + 1] = entry end
  for _, entry in ipairs(result.keptLines) do noteLines[#noteLines + 1] = entry end
  for _, entry in ipairs(toWrite) do noteLines[#noteLines + 1] = entry end
  return toWrite, noteLines
end

return M
