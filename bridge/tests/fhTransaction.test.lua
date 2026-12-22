-- Standalone tests for fhTransaction.lua. Run with: lua bridge/tests/fhTransaction.test.lua
-- The fake FH below models the live-verified rollback behaviour: rollback discards
-- uncommitted changes when there are any, and otherwise steps back the newest commit. Both
-- primitives return the number of commits this plugin load holds.

package.path = package.path .. ';' .. arg[0]:match("(.*[/\\])") .. '../?.lua'
  .. ';' .. arg[0]:match("(.*[/\\])") .. '?.lua'

local t = require('testHelpers').new()
local check, contains = t.check, t.contains

local commits, pending, rollbackCalls, created = 0, false, 0, {}
local ignorePending, rollbackThrows, createFails = false, false, false

local function reset(n)
  commits, pending, rollbackCalls, created = n or 0, false, 0, {}
  ignorePending, rollbackThrows, createFails = false, false, false
end

local nullPtr = { IsNull = function() return true end }
local livePtr = { IsNull = function() return false end }

fhCommit = function()
  commits = commits + 1
  pending = false
  return commits
end
fhRollback = function()
  rollbackCalls = rollbackCalls + 1
  if rollbackThrows then error('rollback failed in FH') end
  if pending and not ignorePending then
    pending = false
  elseif commits > 0 then
    commits = commits - 1
    pending = false
  end
  return commits
end
fhCreateItem = function(tag)
  if createFails then return nullPtr end
  created[#created + 1] = tag
  pending = true
  return livePtr
end
local function realWrite() pending = true end

local fhTransaction = require('fhTransaction')

------------------------------------------------------------------
-- commit keeps FH's count for the plugin load
------------------------------------------------------------------
reset()
check(fhTransaction.commit() == 1 and fhTransaction.commit() == 2, 'commit returns FH\'s commit count')
check(fhTransaction.count() == 2, 'count reports the commits FH holds')

------------------------------------------------------------------
-- discardPending never steps back a commit
------------------------------------------------------------------
reset(); fhTransaction.commit(); fhTransaction.commit()
local ok, err = fhTransaction.discardPending()
check(ok == true and err == nil, 'with nothing pending, discardPending succeeds')
check(commits == 2, 'with nothing pending, no commit is stepped back')
check(#created == 1 and created[1] == 'NOTE', 'a sentinel NOTE record is created before the rollback')
check(not pending, 'the sentinel itself is rolled back')

reset(); fhTransaction.commit(); fhTransaction.commit()
realWrite()
check(fhTransaction.discardPending() == true and commits == 2 and not pending,
  'with a real pending change, only the pending change is discarded')
check(rollbackCalls == 1, 'exactly one rollback call')

reset(); fhTransaction.commit()
createFails = true
local okC, errC = fhTransaction.discardPending()
check(okC == false and contains(errC, 'sentinel') and rollbackCalls == 0,
  'if the sentinel cannot be created, nothing is rolled back and the failure is reported')

reset(); fhTransaction.commit()
realWrite()
rollbackThrows = true
local okT, errT = fhTransaction.discardPending()
check(okT == false and contains(errT, 'rollback failed in FH'), 'a throwing rollback is reported, not raised')

reset(); fhTransaction.commit(); fhTransaction.commit()
ignorePending = true
local okS, errS = fhTransaction.discardPending()
check(okS == false and contains(errS, 'stepped back'), 'a rollback that still steps back a commit is detected and reported')
check(fhTransaction.count() == 1, 'count follows FH after a detected step-back')

------------------------------------------------------------------
-- stepBack undoes the newest commit (undo_commits)
------------------------------------------------------------------
reset(); fhTransaction.commit()
fhTransaction.startSession(); fhTransaction.commit(); fhTransaction.commit()
check(fhTransaction.stepBack() == 1 and commits == 2, 'stepBack undoes one commit and returns what this Session has left')
check(fhTransaction.count() == 2, 'count follows a stepBack')

-- FH counts commits for the whole plugin load, but a Session's own commit list starts empty
-- at Start: stepBack reports the commits left in this Session.
reset(); fhTransaction.commit(); fhTransaction.commit()
fhTransaction.startSession()
fhTransaction.commit()
check(fhTransaction.stepBack() == 0 and commits == 2,
  'after a restart, stepBack counts only this Session\'s commits as remaining')

t.report()
