-- Standalone tests for commitStack.lua. Run with: lua bridge/tests/commitStack.test.lua
-- Pure bookkeeping -- the rollback primitive is injected, no FH dependency.

package.path = package.path .. ';' .. arg[0]:match("(.*[/\\])") .. '../?.lua'
local commitStack = require('commitStack')

local failures = 0

local function check(condition, label)
  if condition then
    print(string.format('PASS %s', label))
  else
    failures = failures + 1
    print(string.format('FAIL %s', label))
  end
end

-- A fake rollback that mimics FH: each call pops one commit and returns the count left.
local function fakeFh(count)
  local fh = { count = count, calls = 0 }
  fh.rollback = function()
    fh.calls = fh.calls + 1
    if fh.count > 0 then fh.count = fh.count - 1 end
    return fh.count
  end
  return fh
end

local function stackOfRuns(n)
  local s = commitStack.new()
  for i = 1, n do
    commitStack.push(s, 'run', { actions = { 'action ' .. i } })
  end
  return s
end

-- bookkeeping
local s = commitStack.new()
check(commitStack.userCount(s) == 0, 'a new stack has no commits')
check(commitStack.nextSerial(s) == 1, 'the first pending commit is labelled 1')
local serial = commitStack.push(s, 'run', { actions = { 'a' } })
check(serial == 1 and commitStack.userCount(s) == 1 and commitStack.nextSerial(s) == 2,
  'a pushed run commit takes the next serial and counts as one user commit')
check(commitStack.push(s, 'connectorNote', {}) == nil, 'an connectorNote entry takes no serial')
check(commitStack.userCount(s) == 1, 'an connectorNote entry does not count as a user commit')

-- undo 1 of 3
s = stackOfRuns(3)
local fh = fakeFh(3)
local r = commitStack.undo(s, 1, fh.rollback)
check(r.error == nil, 'undo 1 succeeds')
check(fh.calls == 1, 'undo 1 rolls back exactly once')
check(#r.undone == 1 and r.undone[1].commit == 3, 'undo 1 reports commit 3 as undone')
check(r.undone[1].actions[1] == 'action 3', 'the undone commit carries its logged actions')
check(r.remainingCount == 2 and r.remaining[1] == 1 and r.remaining[2] == 2, 'commits 1 and 2 remain')
check(commitStack.userCount(s) == 2, 'the stack drops to 2 user commits')

-- undo K newest first
s = stackOfRuns(4)
fh = fakeFh(4)
r = commitStack.undo(s, 3, fh.rollback)
check(fh.calls == 3, 'undo 3 rolls back three times')
check(#r.undone == 3 and r.undone[1].commit == 4 and r.undone[2].commit == 3 and r.undone[3].commit == 2,
  'undo 3 reports commits newest first')
check(r.remainingCount == 1 and r.remaining[1] == 1, 'only commit 1 remains')

-- cap
s = stackOfRuns(2)
fh = fakeFh(2)
r = commitStack.undo(s, 3, fh.rollback)
check(r.error ~= nil and r.error:find('2') ~= nil, 'undo beyond the commit count is refused, naming the count')
check(fh.calls == 0, 'a refused undo never calls rollback')
check(commitStack.userCount(s) == 2, 'a refused undo leaves the stack alone')

s = commitStack.new()
r = commitStack.undo(s, 1, fakeFh(0).rollback)
check(r.error ~= nil, 'undo with no commits is refused')

-- bad n
for _, bad in ipairs({ 0, -1, 1.5 }) do
  r = commitStack.undo(stackOfRuns(2), bad, fakeFh(2).rollback)
  check(r.error ~= nil, 'undo count ' .. tostring(bad) .. ' is refused')
end

-- cross-check mismatch
s = stackOfRuns(3)
r = commitStack.undo(s, 2, function() return 7 end)
check(r.error ~= nil and r.error:find('disagree') ~= nil, 'a rollback return that disagrees with our count is reported')
check(r.incomplete == true, 'a mismatch marks the undo incomplete')
check(#r.undone == 1, 'a mismatch halts after the first step')

-- rollback throws
s = stackOfRuns(2)
r = commitStack.undo(s, 2, function() error('boom') end)
check(r.error ~= nil and r.incomplete == true and #r.undone == 0, 'a throwing rollback halts with nothing undone')
check(commitStack.userCount(s) == 2, 'a throwing rollback leaves the stack alone')

-- nil return from rollback skips the cross-check
s = stackOfRuns(2)
r = commitStack.undo(s, 1, function() end)
check(r.error == nil, 'a rollback that returns nothing is not treated as a mismatch')

-- connectorNote entries are popped alongside, not counted
s = stackOfRuns(3)
commitStack.push(s, 'connectorNote', {})
fh = fakeFh(4)
r = commitStack.undo(s, 1, fh.rollback)
check(fh.calls == 2, 'undo 1 also rolls back the undo-note commit sitting above the newest run commit')
check(#r.undone == 1 and r.undone[1].commit == 3, 'only the run commit is reported as undone')
check(r.connectorNotesPopped == 1, 'the popped undo-note commit is counted separately')
check(r.remainingCount == 2, 'two user commits remain')

-- a run commit that created the note
s = commitStack.new()
commitStack.push(s, 'run', { actions = { 'x' }, createdNote = true })
commitStack.push(s, 'run', { actions = { 'y' } })
r = commitStack.undo(s, 1, fakeFh(2).rollback)
check(r.noteCreationUndone == false, 'undoing a later commit leaves the note')
r = commitStack.undo(s, 1, fakeFh(1).rollback)
check(r.noteCreationUndone == true, 'undoing the commit that created the note reports it')

-- undo lines lost when an undo-note commit is rolled back with the runs beneath it (issue #189)
local function line(n) return { commit = n, actions = { 'a' .. n }, time = '10:0' .. n } end
s = stackOfRuns(5)
local first = commitStack.undo(s, 1, fakeFh(5).rollback)
commitStack.push(s, 'connectorNote', { lines = { line(5) } })
check(first.lostLines ~= nil and #first.lostLines == 0 and #first.keptLines == 0,
  'an undo with no undo-note commit above it has nothing to re-write and nothing kept')
r = commitStack.undo(s, 2, fakeFh(5).rollback)
check(r.connectorNotesPopped == 1 and #r.lostLines == 1 and r.lostLines[1].commit == 5,
  'the undo lines rolled back with a popped undo-note commit are reported for re-writing')
check(#r.keptLines == 0, 'with no undo-note commit left on the stack, none are kept')
commitStack.push(s, 'connectorNote', { lines = { line(5), line(4), line(3) } })

-- a surviving undo-note commit below keeps its lines; only the newer ones are lost
s = stackOfRuns(2)
commitStack.undo(s, 1, fakeFh(2).rollback)
commitStack.push(s, 'connectorNote', { lines = { line(2) } })
commitStack.push(s, 'run', { actions = { 'three' } })
commitStack.push(s, 'run', { actions = { 'four' } })
commitStack.undo(s, 1, fakeFh(4).rollback)
commitStack.push(s, 'connectorNote', { lines = { line(2), line(4) } })
r = commitStack.undo(s, 1, fakeFh(4).rollback)
check(r.connectorNotesPopped == 1 and #r.lostLines == 1 and r.lostLines[1].commit == 4 and #r.keptLines == 1 and r.keptLines[1].commit == 2,
  'with an older undo-note commit surviving, only the lines newer than it are re-written')

-- the whole undo -> undo -> commit -> undo sequence keeps every "undone" line (issue #189)
do
  local function lineNumbers(list)
    local out = {}
    for _, entry in ipairs(list) do out[#out + 1] = entry.commit end
    return table.concat(out, ',')
  end
  local st = stackOfRuns(5)
  local note = {}  -- "undone" lines in the Session note, as the note itself would hold them
  local function undoAndLog(n)
    local res = commitStack.undo(st, n, fakeFh(#st.entries).rollback)
    local toWrite, noteLines = commitStack.connectorNoteLines(res)
    -- FH's rollback removed the lines the popped undo-note commits had written
    note = {}
    for _, entry in ipairs(res.keptLines) do note[#note + 1] = entry end
    for _, entry in ipairs(toWrite) do note[#note + 1] = entry end
    commitStack.push(st, 'connectorNote', { lines = noteLines })
    return res
  end
  undoAndLog(1)
  check(lineNumbers(note) == '5', 'after undoing commit 5 the note lists it')
  undoAndLog(2)
  check(lineNumbers(note) == '5,4,3', 'a later undo writes the earlier undone line again, ahead of its own')
  commitStack.push(st, 'run', { actions = { 'six' } })
  undoAndLog(3)
  check(lineNumbers(note) == '5,4,3,6,2,1', 'undoing every commit still leaves all the undone lines')
  check(commitStack.nextSerial(st) == 7, 'commit numbers are not reused')
end

-- undo steps back only the asker's own commits: a token-bound commit needs its token; a
-- token-less one its client id, unless no other assistant is active
local function ownedStack(owners)
  local st = commitStack.new()
  for i, owner in ipairs(owners) do
    local client, token = owner:match('^([^:]+):?(.*)$')
    commitStack.push(st, 'run', { actions = { 'action ' .. i }, client = client, token = token ~= '' and token or nil })
  end
  return st
end
local names = { b = 'Codex', old = 'Build A' }
local function asker(client, token, othersActive)
  return { client = client, token = token, othersActive = othersActive, nameOf = function(id) return names[id] end }
end

s = ownedStack({ 'a', 'b', 'a', 'a' })
fh = fakeFh(4)
r = commitStack.undo(s, 3, fh.rollback, asker('a', nil, true))
check(r.error ~= nil and r.error:find('Codex', 1, true) and r.error:find('2', 1, true) and fh.calls == 0,
  'undo reaching another assistant\'s commit is refused before any rollback, naming it and the asker\'s own count')
check(r.ownUndoable == 2 and commitStack.userCount(s) == 4, 'the refusal reports how many newest commits are the asker\'s and changes nothing')
check(not r.error:find('still connected', 1, true), 'and no longer says the owner is still connected')
r = commitStack.undo(s, 2, fh.rollback, asker('a', nil, true))
check(r.error == nil and #r.undone == 2 and fh.calls == 2, 'undoing only the asker\'s own newest commits goes ahead')

s = ownedStack({ 'old' })
r = commitStack.undo(s, 1, fakeFh(1).rollback, asker('b', nil, true))
check(r.error ~= nil and r.error:find('Build A', 1, true),
  'a restarted assistant\'s earlier commit is not undoable by another while anyone else is active')

s = ownedStack({ 'old', 'a' })
r = commitStack.undo(s, 2, fakeFh(2).rollback, asker('a', nil, false))
check(r.error == nil and #r.undone == 2, 'with no other assistant active, a token-less commit by any client id is undoable')

s = ownedStack({ 'old:tok-a' })
r = commitStack.undo(s, 1, fakeFh(1).rollback, asker('new', 'tok-a', true))
check(r.error == nil and #r.undone == 1, 'a token-bound commit is undoable by its token from another client id')

s = ownedStack({ 'old:tok-a' })
r = commitStack.undo(s, 1, fakeFh(1).rollback, asker('new', nil, false))
check(r.error ~= nil and r.error:find('another write reservation', 1, true) and r.error:find('token', 1, true),
  'a token-bound commit needs its token even with no other assistant active, and the refusal says to pass it')
r = commitStack.undo(s, 1, fakeFh(1).rollback, asker('old', 'tok-b', false))
check(r.error ~= nil, 'and a different token does not do, even from the same client id')

s = ownedStack({ 'b', 'a' })
r = commitStack.undo(s, 2, fakeFh(2).rollback)
check(r.error == nil and #r.undone == 2, 'without ownership options undo behaves as before')

-- connector note entries: the lines the note holds now, for a reservation entry with no undo
s = commitStack.new()
check(#commitStack.connectorLines(s) == 0, 'a stack with no connector note has no connector lines')
commitStack.push(s, 'run', {})
commitStack.push(s, 'connectorNote', { lines = { { text = 'Codex reserved writing: x' } } })
commitStack.push(s, 'run', {})
check(#commitStack.connectorLines(s) == 1 and commitStack.connectorLines(s)[1].text == 'Codex reserved writing: x',
  'connectorLines returns the newest connector note\'s lines')
r = commitStack.undo(s, 2, fakeFh(3).rollback)
check(#r.lostLines == 1 and r.lostLines[1].text == 'Codex reserved writing: x',
  'a reservation entry popped by an undo is returned to be written again')

-- serials stay monotonic after an undo
s = stackOfRuns(2)
commitStack.undo(s, 1, fakeFh(2).rollback)
check(commitStack.nextSerial(s) == 3, 'serials never reuse an undone commit number')

if failures > 0 then
  print(string.format('\n%d assertion(s) failed', failures))
  os.exit(1)
else
  print('\nAll assertions passed')
  os.exit(0)
end
