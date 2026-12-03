-- Session's stack of FH commits, kept in step with FH's own undo stack so a bounded number
-- can be rolled back newest-first. Pure bookkeeping: the rollback primitive is injected, so
-- this is testable outside FH.
--
-- Entry kinds:
--   "run"      -- a committed read-write run_lua call. Counts as a user-visible commit and
--                 takes the next serial.
--   "undoNote" -- the commit that appends an "undone commit N" entry to the Session note.
--                 Occupies a slot in FH's stack but is invisible to callers: it is popped
--                 along with the run commits beneath it, never counted or numbered.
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
-- info (run only): { actions = {string...}, createdNote = bool }. Returns the serial for
-- "run", nil for "undoNote".
function M.push(stack, kind, info)
  local entry = { kind = kind }
  if kind == "run" then
    stack.serial = stack.serial + 1
    entry.serial = stack.serial
    entry.actions = info and info.actions or {}
    entry.createdNote = info and info.createdNote or false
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

-- commitStack.undo(stack, n, rollback)
-- Rolls back the newest n "run" commits (plus any "undoNote" commits above them), one
-- rollback() call per stack entry, newest first. rollback() must return FH's remaining
-- commit count (nil is tolerated and skips the cross-check).
--
-- Returns { undone = {{commit, actions}...} newest first, remaining = {serial...},
-- remainingCount, undoNotesPopped, noteCreationUndone }. On refusal or failure returns
-- the same fields (reflecting what was actually undone) plus error; incomplete = true when
-- FH was already touched. FH cannot take back a rollback, so a halt mid-way leaves the
-- earlier steps undone and reports them.
function M.undo(stack, n, rollback)
  local result = { undone = {}, undoNotesPopped = 0, noteCreationUndone = false }

  local function finish()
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
      result.undoNotesPopped = result.undoNotesPopped + 1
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

return M
