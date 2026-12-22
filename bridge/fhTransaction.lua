-- FH's commit/rollback primitives, wrapped so the Bridge never undoes a commit by accident.
-- Every Bridge call to FH's commit and rollback functions goes through here.
--
-- Live-verified on FH 8.0.6 (docs/INTERNAL-commit-rollback-plan.md): the rollback function discards
-- uncommitted changes when there are any, but with none it steps back the newest commit.
-- Both primitives return the number of commits held for this plugin load, which spans
-- Bridge Sessions (Stop/Start does not reset it).

local M = {}

-- FH's commit count for this plugin load, as the primitives last reported it.
local count = 0
-- count when the current Session started: commits below it belong to earlier Sessions.
local sessionBase = 0

local function follow(remaining)
  if type(remaining) == "number" then count = remaining end
end

-- Commits the pending changes. Returns FH's commit count; raises if the commit function does.
function M.commit()
  local n = fhCommit()
  if type(n) == "number" then count = n else count = count + 1 end
  return count
end

-- Discards uncommitted changes without ever stepping back a commit. A scratch NOTE record
-- is created first so something is always pending; the rollback removes it with the rest.
-- Returns true, or false and a reason when FH's state can no longer be trusted: the
-- sentinel could not be created, the rollback threw, or it still stepped back a commit.
function M.discardPending()
  local created, sentinel = pcall(fhCreateItem, "NOTE")
  if not created or sentinel == nil or sentinel:IsNull() then
    return false, "could not create the rollback sentinel record" ..
      (created and "" or (": " .. tostring(sentinel)))
  end
  local before = count
  local rolledBack, remaining = pcall(fhRollback)
  if not rolledBack then
    return false, "rollback failed: " .. tostring(remaining)
  end
  follow(remaining)
  if type(remaining) == "number" and remaining < before then
    return false, "the rollback stepped back a committed change (FH reports " .. remaining ..
      " commits, expected " .. before .. ")"
  end
  return true
end

-- Marks the start of a Bridge Session, so stepBack can report this Session's commits.
function M.startSession()
  sessionBase = count
end

-- Steps back the newest commit, for undo_commits. Returns the commits left in this Session
-- (FH's remaining count less the earlier Sessions'), or the rollback function's own
-- non-numeric return; raises if the rollback function does.
function M.stepBack()
  local remaining = fhRollback()
  if type(remaining) ~= "number" then
    count = math.max(count - 1, 0)
    return remaining
  end
  follow(remaining)
  return remaining - sessionBase
end

-- FH's commit count for this plugin load.
function M.count()
  return count
end

return M
