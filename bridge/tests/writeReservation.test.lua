-- Standalone tests for writeReservation.lua. Run with: lua bridge/tests/writeReservation.test.lua
-- Pure policy: time is passed in, no FH or socket dependency.

package.path = package.path .. ';' .. arg[0]:match("(.*[/\\])") .. '?.lua;' .. arg[0]:match("(.*[/\\])") .. '../?.lua'
local wr = require('writeReservation')
local t = require('testHelpers').new()
local check, contains = t.check, t.contains

local T0 = 1000000

-- one assistant: nothing blocked, nothing reserved
local r = wr.new()
wr.touch(r, 'a', 'Claude', T0)
check(#wr.active(r, T0) == 1, 'a client seen once is active')
check(wr.writeRefusal(r, 'a', T0) == nil, 'with one assistant, writing is never refused')
check(#wr.active(r, T0 + wr.ACTIVE_SECONDS + 1) == 0, 'a client silent past the active window is no longer active')

-- two assistants, nobody holding: writing needs the reservation
r = wr.new()
wr.touch(r, 'a', 'Claude', T0)
wr.touch(r, 'b', 'Codex', T0 + 10)
local refusal = wr.writeRefusal(r, 'a', T0 + 10)
check(contains(refusal, 'Codex') and contains(refusal, 'write_reservation'),
  'with two active and no holder, a write is refused, naming the other and how to reserve')
check(wr.writeRefusal(r, 'a', T0 + 10 + wr.ACTIVE_SECONDS + 1) == nil,
  'once the other has gone quiet past the active window, writing is free again')

-- reserve / release
r = wr.new()
wr.touch(r, 'a', 'Claude', T0)
wr.touch(r, 'b', 'Codex', T0)
local event, err = wr.reserve(r, 'a', 'merge duplicate Smiths', T0 + 5)
check(err == nil and event.kind == 'reserved' and event.name == 'Claude' and event.job == 'merge duplicate Smiths',
  'reserve succeeds and reports who reserved what')
check(wr.writeRefusal(r, 'a', T0 + 5) == nil, 'the holder may write')
refusal = wr.writeRefusal(r, 'b', T0 + 5)
check(contains(refusal, 'Claude') and contains(refusal, 'merge duplicate Smiths'),
  'the non-holder is refused, naming the holder and its job')
event, err = wr.reserve(r, 'b', 'fix places', T0 + 6)
check(event == nil and contains(err, 'Claude') and contains(err, 'merge duplicate Smiths'),
  'a second reserve fails with the holder and job')
event, err = wr.release(r, 'b', T0 + 7)
check(event == nil and err ~= nil, 'only the holder can release')
event = wr.release(r, 'a', T0 + 8)
check(event and event.kind == 'released' and event.job == 'merge duplicate Smiths', 'the holder releases')
event = wr.reserve(r, 'b', 'fix places', T0 + 9)
check(event and event.name == 'Codex', 'after release the other can reserve')
check(wr.reserve(r, 'b', 'fix places and dates', T0 + 10).job == 'fix places and dates',
  'the holder reserving again just updates the job')

-- two clients with the same name are told apart
r = wr.new()
wr.touch(r, 'a', 'Claude', T0)
wr.touch(r, 'b', 'Claude', T0)
check(r.clients.a.name == 'Claude' and r.clients.b.name == 'Claude (2)',
  'a second client with the same name gets a number')

-- lease: an explicit reservation ends after the holder's silence
r = wr.new()
wr.touch(r, 'a', 'Claude', T0)
wr.touch(r, 'b', 'Codex', T0)
wr.reserve(r, 'a', 'job', T0)
check(wr.expire(r, T0 + wr.LEASE_SECONDS) == nil, 'the lease has not run out at exactly its length')
wr.touch(r, 'a', 'Claude', T0 + 200)
check(wr.expire(r, T0 + wr.LEASE_SECONDS + 1) == nil, 'a request from the holder renews the lease')
event = wr.expire(r, T0 + 200 + wr.LEASE_SECONDS + 1)
check(event and event.kind == 'interrupted' and contains(event.reason, '5 minutes'),
  'an explicit reservation whose holder goes silent is logged as interrupted')
check(r.holder == nil, 'and is released')

-- automatic hold for the assistant already mid-job
r = wr.new()
wr.touch(r, 'a', 'Claude', T0)
wr.recordCommit(r, 'a', T0 + 30)
event = wr.touch(r, 'b', 'Codex', T0 + 60)
check(event and event.kind == 'reserved' and event.automatic and event.name == 'Claude'
  and event.joinedName == 'Codex', 'a newcomer joining while another has just committed gives that one an automatic hold')
check(wr.writeRefusal(r, 'a', T0 + 60) == nil, 'the automatic holder keeps writing')
check(contains(wr.writeRefusal(r, 'b', T0 + 60), 'Claude'), 'the newcomer is refused, naming the holder')
check(wr.expire(r, T0 + 30 + wr.AUTO_HOLD_SECONDS) == nil, 'the automatic hold lasts its silence window')
event = wr.expire(r, T0 + 30 + wr.AUTO_HOLD_SECONDS + 1)
check(event and event.kind == 'ended', 'an automatic hold with no write since it started just ends')

r = wr.new()
wr.touch(r, 'a', 'Claude', T0)
wr.recordCommit(r, 'a', T0 + 30)
wr.touch(r, 'b', 'Codex', T0 + 60)
wr.touch(r, 'a', 'Claude', T0 + 70)
wr.recordCommit(r, 'a', T0 + 70)
event = wr.expire(r, T0 + 70 + wr.AUTO_HOLD_SECONDS + 1)
check(event and event.kind == 'interrupted', 'an automatic hold whose holder wrote during it is logged as interrupted')

r = wr.new()
wr.touch(r, 'a', 'Claude', T0)
wr.recordCommit(r, 'a', T0)
check(wr.touch(r, 'b', 'Codex', T0 + wr.AUTO_HOLD_SECONDS + 1) == nil and r.holder == nil,
  'nobody gets an automatic hold when the first assistant has not committed recently')
check(wr.touch(r, 'b', 'Codex', T0 + 200) == nil, 'a returning client does not trigger a hold')

-- Stop while held
r = wr.new()
wr.touch(r, 'a', 'Claude', T0)
wr.reserve(r, 'a', 'job', T0)
event = wr.endSession(r, 'the Session stopped')
check(event and event.kind == 'interrupted' and event.reason == 'the Session stopped' and r.holder == nil,
  'ending the Session interrupts the reservation')
check(wr.endSession(wr.new(), 'x') == nil, 'ending a Session with no reservation logs nothing')

-- status, log text and dialog line
r = wr.new()
wr.touch(r, 'a', 'Claude', T0)
check(wr.dialogLine(r, T0) == nil, 'with one assistant the dialog shows nothing new')
wr.touch(r, 'b', 'Codex', T0 + 20)
wr.reserve(r, 'b', 'fix places', T0 + 30)
local status = wr.status(r, T0 + 40)
check(#status.assistants == 2 and status.assistants[1].id == 'a' and status.assistants[1].lastSeenSeconds == 40
  and status.assistants[2].holdsReservation == true and status.assistants[1].holdsReservation == false,
  'status lists the active assistants, when each was last seen and who holds writing')
check(status.reservation.id == 'b' and status.reservation.name == 'Codex' and status.reservation.job == 'fix places'
  and status.reservation.automatic == false and status.reservation.secondsLeft == wr.LEASE_SECONDS - 10,
  'status reports the reservation and how long its lease has left')
check(wr.status(wr.new(), T0).reservation == nil, 'with nobody holding, status has no reservation')
local line = wr.dialogLine(r, T0 + 40)
check(contains(line, 'Claude') and contains(line, 'Codex holds writing') and contains(line, 'fix places'),
  'the dialog line names the assistants and the holder')
check(contains(wr.logText({ kind = 'reserved', name = 'Codex', job = 'fix places', startedAt = T0 }), 'Codex reserved writing: fix places'),
  'a reservation is logged with holder and job')
check(contains(wr.logText({ kind = 'reserved', name = 'Claude', automatic = true, joinedName = 'Codex', startedAt = T0 }), 'Codex joined'),
  'an automatic hold is logged with who joined')
check(contains(wr.logText({ kind = 'interrupted', name = 'Codex', job = 'fix places', startedAt = T0, reason = 'the Session stopped' }), 'the Session stopped'),
  'an interruption is logged with its reason')
check(contains(wr.logText({ kind = 'released', name = 'Codex', job = 'fix places', startedAt = T0 }), 'Codex released writing'),
  'a release is logged')

-- a client's later name replaces its first (describe_project may arrive with the MCP client's name)
r = wr.new()
wr.touch(r, 'a', 'claude-ai', T0)
wr.touch(r, 'b', 'Claude', T0)
wr.touch(r, 'a', 'Claude', T0 + 1)
check(r.clients.a.name == 'Claude (2)' and r.clients.b.name == 'Claude', 'a renamed client is still told apart')
wr.touch(r, 'a', nil, T0 + 2)
check(r.clients.a.name == 'Claude (2)', 'a request with no name keeps the name')

-- a restarted assistant (new id, same name) is not held back by its silent predecessor
r = wr.new()
wr.touch(r, 'old', 'Claude', T0)
wr.recordCommit(r, 'old', T0 + 10)
check(wr.touch(r, 'new', 'Claude', T0 + 40) == nil and r.holder == nil,
  'a newcomer with the same name gives its predecessor no automatic hold')
check(wr.writeRefusal(r, 'new', T0 + 40) == nil, 'the restarted assistant can write, as with one assistant')
check(wr.activeName(r, 'old', T0 + 40, 'new') == nil, 'nor does its predecessor block its undo')
check(#wr.others(r, 'new', T0 + 40) == 0, 'and the predecessor is not counted as another assistant')
local st = wr.status(r, T0 + 50)
check(#st.assistants == 1 and st.assistants[1].id == 'new' and st.assistants[1].baseName == 'Claude',
  'status leaves the predecessor out, and gives each assistant its base name')
wr.touch(r, 'old', 'Claude', T0 + 60)
check(contains(wr.writeRefusal(r, 'new', T0 + 60), 'write_reservation'),
  'once the predecessor makes a request it is a second assistant again')

check(wr.dialogLine(r, T0 + 60) ~= nil, 'the dialog lists both once both are making requests')
r = wr.new()
wr.touch(r, 'old', 'Claude', T0)
wr.touch(r, 'new', 'Claude', T0 + 40)
check(wr.dialogLine(r, T0 + 40) == nil, 'a silent predecessor is not shown as a second assistant')

-- a silent same-name holder does not block the restarted assistant
r = wr.new()
wr.touch(r, 'old', 'Claude', T0)
wr.touch(r, 'codex', 'Codex', T0)
wr.reserve(r, 'old', 'job', T0)
wr.touch(r, 'new', 'Claude', T0 + 30)
check(not contains(wr.writeRefusal(r, 'new', T0 + 30), 'Writing is reserved by Claude'),
  'a reservation held by the silent predecessor is not held against its successor')
check(contains(wr.writeRefusal(r, 'codex', T0 + 30), 'Writing is reserved by Claude'),
  'but still holds against other assistants until it ends')

-- a resumed subagent comes back as a new process: its predecessor is hidden from everyone and
-- hands it the reservation
r = wr.new()
wr.touch(r, 'a1', 'Worker A', T0)
wr.touch(r, 'b1', 'Worker B', T0)
wr.reserve(r, 'a1', 'job A', T0 + 5)
local handedOver = wr.touch(r, 'a2', 'Worker A', T0 + 60)
check(r.holder.id == 'a2' and r.holder.job == 'job A', 'a successor takes over its predecessor\'s reservation')
check(handedOver and handedOver.kind == 'handedOver' and wr.logText(handedOver) ==
  'Worker A restarted and kept writing (job A, from ' .. os.date('%H:%M', T0 + 5) .. ')',
  'and the handover is logged')
check(wr.writeRefusal(r, 'a2', T0 + 60) == nil, 'and may write')
check(wr.release(r, 'a2', T0 + 61) ~= nil, 'and release it')
local othersOfB = wr.others(r, 'b1', T0 + 61)
check(#othersOfB == 1 and othersOfB[1].id == 'a2', 'another assistant sees only the successor')
check(#wr.status(r, T0 + 61).assistants == 2, 'the VERSION status leaves the predecessor out')
check(wr.activeName(r, 'a1', T0 + 61) == nil, 'and the predecessor\'s commits block nobody\'s undo')

-- a successor's name ignores its predecessors: no " (2)" after each resume
r = wr.new()
wr.touch(r, 'a1', 'Worker A', T0)
wr.touch(r, 'a2', 'Worker A', T0 + 60)
wr.touch(r, 'a3', 'Worker A', T0 + 120)
check(r.clients.a3.name == 'Worker A', 'a resumed assistant keeps its plain name')
wr.touch(r, 'a2', 'Worker A', T0 + 121)
check(r.clients.a2.name == 'Worker A (2)' and r.clients.a3.name == 'Worker A',
  'but an older one making a request again runs side by side, and is told apart')

-- activeName, for undo's owner check
r = wr.new()
wr.touch(r, 'a', 'Claude', T0)
wr.touch(r, 'b', 'Codex', T0 + 100)
check(wr.activeName(r, 'b', T0 + 100) == 'Codex', 'activeName names an active client')
check(wr.activeName(r, 'a', T0 + wr.ACTIVE_SECONDS + 1) == nil, 'activeName is nil for a client no longer active')
check(wr.activeName(r, 'zzz', T0) == nil, 'activeName is nil for an unknown client')

t.report()
