-- Standalone tests for runScript.lua. Run with: lua bridge/tests/runScript.test.lua
-- No FH/socket/iup dependency — exercises the full compile/execute/encode path a
-- run_lua request goes through, minus the socket framing (covered manually — see the
-- spec's Testing Decisions).

package.path = package.path .. ';' .. arg[0]:match("(.*[/\\])") .. '../?.lua'
  .. ';' .. arg[0]:match("(.*[/\\])") .. '?.lua'
local runScript = require('runScript')
local testHelpers = require('testHelpers')

local failures = 0

local function check(condition, label)
  if condition then
    print(string.format('PASS %s', label))
  else
    failures = failures + 1
    print(string.format('FAIL %s', label))
  end
end

local function contains(haystack, needle)
  return haystack:find(needle, 1, true) ~= nil
end

-- Sandbox construction is now fallible (it requires fhUtils, an FH-shipped module not
-- resolvable on this plain-lua test process's package.path) — a build failure must
-- surface as a JSON error, not crash the caller, same as a compile/runtime error does.
local buildFailure = runScript.run('return 1')
check(contains(buildFailure, '"error"') and contains(buildFailure, 'fhUtils'),
  'a sandbox construction failure (e.g. missing fhUtils) surfaces as a JSON error, not a crash')

-- Stub fhUtils via package.loaded so require('fhUtils') inside sandbox.build() resolves
-- without a real FH install, the same mechanism it'll use for real inside FH. Needed as a
-- prerequisite for every assertion below, not something under test itself. createIndi is
-- included so the send-then-rethrow tests further down have a real write path to call
-- through fhu (sandbox.lua's write tracker, issue #15, only fires on an actual call).
-- Fake FH transaction state, modelling the live-verified primitives: a write leaves a
-- pending change (unless writesApply is false, as when FH declines a write); rollback
-- discards pending changes, or with none steps back the newest commit.
local fakeCommits, fakePending, writesApply = 0, false, true
local sentinelTags = {}
local livePtr = { IsNull = function() return false end }

package.loaded.fhUtils = {
  records = function(tag) end,
  createIndi = function(sName)
    if writesApply then fakePending = true end
    return 'indi:' .. tostring(sName)
  end,
}

-- sourceHelper/sessionLogHelper (require('sourceHelper')/require('sessionLogHelper') inside
-- sandbox.build()) are this project's own modules, not FH-shipped -- resolvable for real via
-- package.path, but their real implementations call further real fh* globals this plain-lua
-- test process doesn't stub. Stub via package.loaded the same way fhUtils is stubbed above,
-- needed as a prerequisite for the write-then-log tests further down, which
-- exercise fhBridge.logActivity as the one avenue to flip tracker.logged. validate* stubs
-- are always-succeeding no-ops, same "independent of the real module's own
-- behavior" reasoning as the mutate stubs beside them -- sandbox.lua's validatedTrackedWrite/
-- validatedTrackedLog now call these before the real mutate function, and the fixture scripts
-- below pass a plain 'ptr' string (not a real Item Pointer with :IsNull()), which the real
-- validateLogActivity/validateCiteSource would reject -- that rejection path is covered by
-- sourceHelper.test.lua/sessionLogHelper.test.lua instead, this file is only testing
-- runScript.lua's own pre-scan/rollback/backstop behavior.
package.loaded.sourceHelper = {
  validateCreateSourceFromTemplate = function() end,
  createSourceFromTemplate = function() end,
  validateCiteSource = function() end,
  citeSource = function() end,
}
package.loaded.sessionLogHelper = {
  validateLogActivity = function() end,
  logActivity = function(ptrRecord, action) return 'logged:' .. tostring(action) end,
}

-- Commit/rollback stubs: bare identifiers, the same ones runScript.lua calls
-- for real inside FH. Permitted as bare identifiers in test code per
-- docs/INTERNAL-commit-rollback-plan.md's naming rule -- never named in comment prose,
-- including this one (see this file's own assertions below for what each stub is used to
-- prove). Call counts and throw-forcing are reset before each test that cares about them; a
-- test that doesn't reset them is asserting against whatever the previous test left behind,
-- so every fixture below resets first.
local fhCommitCalls = 0
local fhRollbackCalls = 0
local forceCommitThrow = false
local forceRollbackThrow = false

local function resetCommitRollbackStubs()
  fhCommitCalls = 0
  fhRollbackCalls = 0
  forceCommitThrow = false
  forceRollbackThrow = false
  writesApply = true
  sentinelTags = {}
end

fhCommit = function()
  fhCommitCalls = fhCommitCalls + 1
  if forceCommitThrow then
    error('commit stub forced failure')
  end
  fakeCommits = fakeCommits + 1
  fakePending = false
  return fakeCommits
end

fhRollback = function()
  fhRollbackCalls = fhRollbackCalls + 1
  if forceRollbackThrow then
    error('rollback stub forced failure')
  end
  if fakePending then
    fakePending = false
  elseif fakeCommits > 0 then
    fakeCommits = fakeCommits - 1
  end
  return fakeCommits
end

-- The rollback sentinel: runScript creates a scratch record before rolling back.
local function defaultCreateItem(tag)
  sentinelTags[#sentinelTags + 1] = tag
  fakePending = true
  return livePtr
end
fhCreateItem = defaultCreateItem

check(runScript.run('return {ok=true}') == '{"ok":true}', 'trivial script returns encoded result')
check(runScript.run('return 42') == '42', 'script returning a bare number')
check(runScript.run('return nil') == 'null', 'script returning nil')
check(runScript.run('') == 'null', 'empty script (implicit nil return)')

local compileErr = runScript.run('this is not valid lua (')
check(contains(compileErr, '"error"') and contains(compileErr, 'failed to compile'), 'syntax error surfaces as a compile error')

local runtimeErr = runScript.run("error('boom')")
check(contains(runtimeErr, '"error"') and contains(runtimeErr, 'boom'), 'runtime error surfaces the error message')

local sandboxedAway = runScript.run("return os.execute('echo hi')")
check(contains(sandboxedAway, '"error"') and contains(sandboxedAway, 'nil value'),
  'calling a sandboxed-away function (os.execute) fails as calling nil, not silently succeeding')

local usesAllowed = runScript.run("return { doubled = 21 * 2, greeting = string.upper('hi') }")
check(contains(usesAllowed, '"doubled":42') and contains(usesAllowed, '"greeting":"HI"'),
  'script can use allowlisted math/string operations')

for _, mode in ipairs({ 'read-only', 'read-write' }) do
  check(runScript.run("return assert(7, 'unused')", mode) == '7', 'assert passes its value through (' .. mode .. ')')
  local failed = runScript.run("assert(false, 'pointer was null')", mode)
  check(contains(failed, '"error"') and contains(failed, 'pointer was null'), 'a failing assert raises its message (' .. mode .. ')')
end

-- Integration-level watchdog check, using the real default INSTRUCTION_LIMIT (not
-- lowered, unlike watchdog.test.lua's own unit tests) — proves the wiring in runScript
-- itself, not just watchdog.lua in isolation. Bounded by this file's own wall-clock
-- check, plus the caller's process-level timeout as a hard backstop.
local watchdogStart = os.clock()
local runaway = runScript.run('while true do end')
local watchdogElapsed = os.clock() - watchdogStart
check(contains(runaway, '"error"') and contains(runaway, 'instruction limit'),
  'an infinite-loop script is aborted with a JSON error instead of hanging')
check(watchdogElapsed < 10, 'the watchdog aborts within a bounded wall-clock time')

-- A normal script run immediately after a watchdog abort must be unaffected — proves
-- the hook is cleared, not just that the aborted script itself terminated.
check(runScript.run('return 99') == '99', 'a normal script after a watchdog abort still runs correctly')

-- Access mode plumbing: run() accepts and forwards an accessMode argument to
-- sandbox.build(). Read-write additionally grants the full write API — see
-- sandbox.test.lua for that allowlist's own present/absent assertions; here we only check
-- that both modes still behave identically for the basics every script can use.
check(runScript.run('return {ok=true}', 'read-write') == '{"ok":true}',
  'accessMode is accepted and forwarded without changing behavior (read-write)')
check(runScript.run('return {ok=true}', 'read-only') == '{"ok":true}',
  'accessMode is accepted and forwarded without changing behavior (explicit read-only)')
check(runScript.run("return os.execute('echo hi')", 'read-write'):find('"error"', 1, true) ~= nil,
  'a read-write run still cannot reach a permanently-excluded function (os.execute)')

-- Rollback-first, rethrow-as-fallback (issue #133, supersedes issue #15/docs/adr/0005 as
-- the primary path): a write-mode runtime error after a tracked write attempts a rollback
-- of everything written so far. When that succeeds, the Session survives -- a normal JSON
-- error response, no writeSessionRolledBack hint, no rethrow (the caller just resubmits).
-- ADR 0005's send-then-rethrow mechanism becomes a fallback of last resort, exercised only
-- when the rollback attempt itself throws (covered further down). A write-mode script that
-- errors without ever calling a write function has nothing to roll back, so it behaves the
-- same as read-only. Read-only never has anything to undo at all, so it never returns a
-- non-nil transaction result either way.
do
  resetCommitRollbackStubs()
  -- Includes a logActivity mention/call so this passes the write-then-log pre-scan (issue
  -- #43) and reaches the runtime error the way it did before that enforcement existed --
  -- this test is about the rollback-first mechanism, not the pre-scan itself.
  local response, rethrow, transactionResult = runScript.run(
    "fhu.createIndi('X'); fhBridge.logActivity('ptr', 'created X'); error('boom')", 'read-write')
  check(contains(response, '"error"') and contains(response, 'boom'),
    'write-mode runtime error after a tracked write still sends a normal JSON error response')
  check(not contains(response, 'writeSessionRolledBack'),
    'a successful rollback carries no writeSessionRolledBack hint -- the Session survives, nothing for FH\'s own auto-undo to do')
  check(rethrow == nil, 'a successful rollback returns no second value -- nothing to re-raise, the plugin stays alive')
  check(transactionResult == 'rolledback', 'a successful rollback reports "rolledback" as the third return value')
  check(fhRollbackCalls == 1, 'the rollback primitive is called exactly once')
  check(fhCommitCalls == 0, 'the rollback path never calls the commit primitive -- rollback alone undoes record creation on FH 8.0.0.12+')
end

do
  resetCommitRollbackStubs()
  local response, _, transactionResult = runScript.run(
    "fhu.createIndi('X'); fhBridge.logActivity('ptr', 'created X'); assert(false, 'pointer was null')", 'read-write')
  check(contains(response, 'pointer was null') and transactionResult == 'rolledback' and fhRollbackCalls == 1,
    'a failed assert after a write rolls the call back like any other error')
end

-- Rollback-throws fallback: when the rollback attempt itself throws, tree
-- state can't be trusted any more, so this falls back to ADR 0005's original
-- send-then-rethrow behavior -- ending the whole plugin so FH's own auto-undo can act.
do
  resetCommitRollbackStubs()
  forceRollbackThrow = true
  local response, rethrow, transactionResult = runScript.run(
    "fhu.createIndi('X'); fhBridge.logActivity('ptr', 'created X'); error('boom')", 'read-write')
  check(contains(response, '"error"') and contains(response, 'boom'),
    'a failed rollback attempt still sends a normal JSON error response')
  check(contains(response, '"writeSessionRolledBack":true'),
    'a failed rollback attempt falls back to the writeSessionRolledBack hint (ADR 0005)')
  check(rethrow ~= nil, 'a failed rollback attempt returns a non-nil second value to re-raise, ending the plugin')
  check(transactionResult == nil, 'the ADR-0005 fallback reports no transaction result (the rethrow path is what matters)')
  check(fhRollbackCalls == 1, 'the rollback primitive was attempted exactly once before falling back')
end

do
  resetCommitRollbackStubs()
  local response, rethrow, transactionResult = runScript.run("error('boom')", 'read-write')
  check(contains(response, '"error"') and contains(response, 'boom'),
    'write-mode runtime error with no prior write still sends a normal JSON error response')
  check(not contains(response, 'writeSessionRolledBack'),
    'write-mode runtime error with no prior write carries no writeSessionRolledBack hint (nothing was written)')
  check(rethrow == nil, 'write-mode runtime error with no prior write returns no second value (nothing to undo)')
  check(transactionResult == nil, 'write-mode runtime error with no prior write reports no transaction result')
  check(fhRollbackCalls == 0, 'the rollback primitive is never called when nothing was written')
end

-- A failed script whose tracked write FH declined has nothing pending. A bare rollback would
-- then step back the previous script's commit; the sentinel stops that.
do
  resetCommitRollbackStubs()
  runScript.run("fhu.createIndi('A'); fhBridge.logActivity('ptr', 'created A'); return 1", 'read-write')
  local committedBefore = fakeCommits
  writesApply = false
  local unlogged, rethrowU, resultU = runScript.run(
    "fhu.createIndi('B'); if false then fhBridge.logActivity('ptr', 'never') end; return 1", 'read-write')
  check(contains(unlogged, 'without logging') and resultU == 'rolledback' and rethrowU == nil,
    'an unlogged write whose change never reached FH is still refused and rolled back')
  check(fakeCommits == committedBefore, 'that rollback keeps the earlier commit')
  local errored, rethrowE, resultE = runScript.run(
    "fhu.createIndi('C'); fhBridge.logActivity('ptr', 'created C'); error('boom')", 'read-write')
  check(contains(errored, 'boom') and resultE == 'rolledback' and rethrowE == nil and fakeCommits == committedBefore,
    'a script error after a declined write also keeps the earlier commit')
  check(#sentinelTags == 2 and sentinelTags[1] == 'NOTE', 'each rollback creates a NOTE sentinel first')

  writesApply = true
  runScript.run("fhu.createIndi('D'); fhBridge.logActivity('ptr', 'created D'); error('boom')", 'read-write')
  check(fakeCommits == committedBefore and not fakePending,
    'a failed script with a real write has only that write undone')
end

-- If the sentinel cannot be created, FH's state is not safe to roll back: end the plugin
-- (ADR 0005) rather than risk stepping back a commit.
do
  resetCommitRollbackStubs()
  fhCreateItem = function() return { IsNull = function() return true end } end
  local response, rethrow, transactionResult = runScript.run(
    "fhu.createIndi('X'); fhBridge.logActivity('ptr', 'created X'); error('boom')", 'read-write')
  check(contains(response, '"writeSessionRolledBack":true') and rethrow ~= nil and transactionResult == nil,
    'a failed sentinel falls back to ending the plugin')
  check(fhRollbackCalls == 0, 'no rollback is attempted without a sentinel')
  fhCreateItem = defaultCreateItem
end

do
  local response, rethrow = runScript.run("error('boom')", 'read-only')
  check(contains(response, '"error"') and contains(response, 'boom'),
    'read-only runtime error still sends a normal JSON error response')
  check(not contains(response, 'writeSessionRolledBack'),
    'read-only runtime error response carries no writeSessionRolledBack hint')
  check(rethrow == nil, 'read-only runtime error returns no second value (nothing to undo)')
end

do
  local _, rethrow = runScript.run("error('boom')")
  check(rethrow == nil, 'a runtime error with no accessMode argument (defaults read-only) returns no second value')
end

-- A compile error or sandbox-build failure means the script never executed at all, so
-- there's nothing a write could have partially done -- these never rethrow even in
-- read-write, unlike a runtime error from a script that started running.
do
  local response, rethrow = runScript.run('this is not valid lua (', 'read-write')
  check(contains(response, 'failed to compile'), 'a compile error is still reported as such in write mode')
  check(rethrow == nil, 'a compile error never rethrows, even in write mode (the script never ran)')
end

-- Write-then-log enforcement (issue #43, docs/adr/0012): static pre-scan plus a runtime
-- backstop, so a script that writes without logging is rejected before it ever runs when
-- the sandbox can tell from the source alone, and via the ADR 0005 rethrow/auto-undo
-- mechanism when it can't.

-- Read-only script containing a write-name call: rejected before execution, clear
-- message, no rethrow value (same treatment as today's compile-error path).
do
  local response, rethrow = runScript.run("fhu.createIndi('X')", 'read-only')
  check(contains(response, '"error"') and contains(response, 'createIndi') and contains(response, 'Read-only'),
    'read-only script calling a write-capable function is rejected before execution with a clear message')
  check(rethrow == nil, 'a read-only pre-scan rejection returns no second value')

  -- a read-write Session's assistant that may not write now (write reservations) runs Read-only,
  -- and a write in its script is refused before it runs, with the reason
  local blocked = runScript.run("fhu.createIndi('X')", 'read-write', nil, nil, 'Writing is reserved by Codex for "x".')
  check(contains(blocked, 'createIndi') and contains(blocked, 'Nothing was run') and contains(blocked, 'Writing is reserved by Codex')
    and not contains(blocked, 'Read-only mode'),
    'a write by an assistant that may not write is refused with the reservation reason')
  check(runScript.run("return 1 + 1", 'read-write', nil, nil, 'Writing is reserved by Codex.') == '2',
    'that assistant can still read')
  check(contains(runScript.run("error('no write helper here')", 'read-write', nil, nil, 'Writing is reserved by Codex.'),
    'Writing is reserved by Codex'), 'a runtime error from such a script also gives the reason, since a write helper fails there')
  local failed = runScript.run("error('bad field')", 'read-write', nil, nil,
    'Codex is also connected to this project, so writing needs the reservation. Call write_reservation first.')
  check(contains(failed, 'bad field') and contains(failed, 'ran Read-only') and contains(failed, 'Call write_reservation')
    and not contains(failed, 'Nothing was run'), 'but it does not claim the script never ran')
end

-- Read-write script containing a write-name call with no logActivity mention: rejected
-- before execution, clear message, no rethrow value.
do
  local response, rethrow = runScript.run("fhu.createIndi('X')", 'read-write')
  check(contains(response, '"error"') and contains(response, 'createIndi') and contains(response, 'logActivity'),
    'read-write script calling a write-capable function with no logActivity mention is rejected before execution')
  check(not contains(response, 'writeSessionRolledBack'),
    'a pre-scan rejection carries no writeSessionRolledBack hint (nothing executed, nothing to roll back)')
  check(rethrow == nil, 'a pre-scan rejection returns no second value (nothing executed)')
end

-- Read-write script containing both a write-name call and a logActivity mention: the
-- pre-scan doesn't block a legitimate script, and it completes normally (real write
-- followed by a real logActivity call, so the runtime backstop passes too).
check(contains(
  runScript.run("fhu.createIndi('X'); fhBridge.logActivity('ptr', 'created X'); return {ok=true}", 'read-write'),
  '"ok":true'),
  'a read-write script that both writes and logs passes the pre-scan and runs normally')

-- A write-capable name that appears only in a comment or a string literal is not a call:
-- the write-name pre-scan reads the script with those stripped.
local function refusedAsWrite(script, mode)
  local response = runScript.run(script, mode)
  return contains(response, 'write-capable')
end

-- fhGetFlagTag / fhGetFactTag are lookups unless bCreateIfNone is true; read-only guards that
-- at runtime, so the pre-scan must not refuse the script outright.
check(not refusedAsWrite("return fhGetFlagTag('Private', false)", 'read-only'),
  'read-only pre-scan lets fhGetFlagTag through; the runtime guard handles bCreateIfNone')
check(not refusedAsWrite("return fhGetFactTag('Birth', 'Event', 'INDI', false)", 'read-only'),
  'read-only pre-scan lets fhGetFactTag through; the runtime guard handles bCreateIfNone')
check(not refusedAsWrite("return fhGetFlagTag('Private', false)", 'read-write'),
  'read-write pre-scan lets a fhGetFlagTag lookup through without logActivity')
check(not refusedAsWrite("return fhGetFactTag('Birth', 'Event', 'INDI', false)", 'read-write'),
  'read-write pre-scan lets a fhGetFactTag lookup through without logActivity')
check(refusedAsWrite("return fhGetFlagTag('X', false), fhu.createIndi('Y')", 'read-only'),
  'read-only pre-scan still refuses a real write alongside fhGetFlagTag')

check(not refusedAsWrite("-- later we will call createFact here\nreturn 1", 'read-only'),
  'a write-capable name in a line comment does not trip the read-only pre-scan')
check(not refusedAsWrite("return 'see fhCreateItem docs'", 'read-only'),
  'a write-capable name in a string literal does not trip the read-only pre-scan')
check(not refusedAsWrite("--[==[ fhCreateItem\ncreateFact ]==]\nreturn 1", 'read-only'),
  'a write-capable name in a long-bracket comment does not trip the read-only pre-scan')
check(not refusedAsWrite("return [[fhCreateItem]]", 'read-only'),
  'a write-capable name in a long-bracket string does not trip the read-only pre-scan')
check(not refusedAsWrite("return 'it\\'s fhCreateItem'", 'read-only'),
  'a write-capable name after an escaped quote inside a string does not trip the read-only pre-scan')
check(refusedAsWrite("return 'a' .. tostring(fhCreateItem('X'))", 'read-only'),
  'a real write-capable call after a string literal is still refused')
check(refusedAsWrite("local s = '--'\nfhu.createIndi(s)", 'read-only'),
  'a string containing dashes does not hide a following real write-capable call as a comment')

check(not refusedAsWrite("return 'unterminated fhCreateItem\n", 'read-only'),
  'a write-capable name in an unterminated string (ends at the line break) does not trip the read-only pre-scan')
check(refusedAsWrite("return 'unterminated\nfhu.createIndi('X')", 'read-only'),
  'a real write-capable call on the line after an unterminated string is still refused')

-- The leading-dot scan still reads string contents: it is the one pre-scan that needs them.
check(contains(runScript.run("return fhGetItemText(ptr, '.DATE')", 'read-only'), 'leading dot'),
  'stripping comments and strings for the write-name scan leaves the leading-dot scan reading literals')

-- A logActivity mention in a comment does not satisfy the read-write "must log" check.
check(refusedAsWrite("-- fhBridge.logActivity\nfhu.createIndi('X')", 'read-write'),
  'a logActivity mention in a comment does not satisfy the read-write pre-scan')

-- Read-write script that calls a write function but logActivity's only appearance in the
-- source never actually executes (dead code): passes the pre-scan (the text is present),
-- but is caught by the post-run backstop.
do
  resetCommitRollbackStubs()
  local response, rethrow, transactionResult = runScript.run(
    "fhu.createIndi('X'); if false then fhBridge.logActivity('ptr', 'never runs') end",
    'read-write')
  check(contains(response, '"error"') and contains(response, 'logActivity'),
    'a write with only dead-code logActivity passes the pre-scan but is caught by the runtime backstop')
  check(not contains(response, 'writeSessionRolledBack'),
    'the runtime backstop attempts a rollback first -- a successful one carries no writeSessionRolledBack hint')
  check(rethrow == nil, 'a successful rollback from the runtime backstop returns no second value -- the plugin stays alive')
  check(transactionResult == 'rolledback', 'the runtime backstop reports "rolledback" on a successful rollback')
  check(fhRollbackCalls == 1, 'the runtime backstop attempts the rollback primitive exactly once')
end

-- Read-write script that calls only fhBridge.logActivity (no other write call): completes
-- normally, no backstop error -- proves tracker.wrote and tracker.logged both flip from
-- the same call and don't false-positive against each other.
resetCommitRollbackStubs()
check(contains(runScript.run("fhBridge.logActivity('ptr', 'reminder'); return {ok=true}", 'read-write'), '"ok":true'),
  'a script that only calls fhBridge.logActivity (no other write) completes normally with no backstop error')

-- Read-write script that batches several writes and a single logActivity call at the end:
-- passes, proving the backstop requires "logging happened," not "logging happened once
-- per write."
check(contains(runScript.run(
  "fhu.createIndi('A'); fhu.createIndi('B'); fhu.createIndi('C'); fhBridge.logActivity('ptr', 'created A, B, C'); return {ok=true}",
  'read-write'), '"ok":true'),
  'a script that batches several writes with a single trailing logActivity call completes normally')

-- Commit-on-success: a successful write-mode call with a tracked write
-- commits exactly once, after the script runs, and reports "committed" as the third
-- return value.
do
  resetCommitRollbackStubs()
  local response, rethrow, transactionResult = runScript.run(
    "fhu.createIndi('X'); fhBridge.logActivity('ptr', 'created X'); return {ok=true}", 'read-write')
  check(contains(response, '"ok":true'), 'a successful write-mode call still returns the script\'s own result')
  check(fhCommitCalls == 1, 'a successful write-mode call with a tracked write commits exactly once')
  check(rethrow == nil, 'a successful commit returns no second value')
  check(transactionResult == 'committed', 'a successful write-mode call reports "committed" as the third return value')
end

-- Encode failure after a successful commit: the write already committed by
-- the time the script's own return value turns out to be unencodable, so the caller still
-- needs to know via transactionResult, even though the response itself reports an error.
do
  resetCommitRollbackStubs()
  local response, rethrow, transactionResult = runScript.run(
    "fhu.createIndi('X'); fhBridge.logActivity('ptr', 'created X'); return math.floor", 'read-write')
  check(contains(response, '"error"') and contains(response, 'failed to encode result'),
    'a script returning an unencodable value after a successful write reports an encode error')
  check(fhCommitCalls == 1, 'the commit still happens before the encode failure is discovered')
  check(rethrow == nil, 'an encode failure after a successful commit is not a rethrow case')
  check(transactionResult == 'committed',
    'the caller still learns the write was committed, even though the response itself is an error')
end

-- No commit when nothing was written: a successful call that never triggers
-- the write tracker (read-only, or a read-write call that only reads) never calls commit.
do
  resetCommitRollbackStubs()
  local response, _, transactionResult = runScript.run('return {ok=true}', 'read-write')
  check(contains(response, '"ok":true'), 'a read-write call with nothing written still returns the script\'s own result')
  check(fhCommitCalls == 0, 'commit is never called when the write tracker never fired')
  check(transactionResult == nil, 'a call with nothing written reports no transaction result')
end

-- Commit-throws fallback: symmetric with the rollback-throws case above -- if
-- the commit primitive itself throws after a successful script run, tree state can't be
-- trusted any more, so this falls back to ADR 0005's plugin-ending path too.
do
  resetCommitRollbackStubs()
  forceCommitThrow = true
  local response, rethrow, transactionResult = runScript.run(
    "fhu.createIndi('X'); fhBridge.logActivity('ptr', 'created X'); return {ok=true}", 'read-write')
  check(contains(response, '"error"'), 'a failed commit attempt reports a JSON error, not the script\'s own result')
  check(contains(response, '"writeSessionRolledBack":true'),
    'a failed commit attempt falls back to the writeSessionRolledBack hint (ADR 0005)')
  check(rethrow ~= nil, 'a failed commit attempt returns a non-nil second value to re-raise, ending the plugin')
  check(transactionResult == nil, 'the ADR-0005 fallback reports no transaction result')
end

-- Watchdog abort after a tracked write: a runaway script is still a runtime
-- error via pcall, so it goes through the same rollback-first path as any other write-mode
-- runtime error, not a separate mechanism.
do
  resetCommitRollbackStubs()
  local response, rethrow, transactionResult = runScript.run(
    "fhu.createIndi('X'); fhBridge.logActivity('ptr', 'created X'); while true do end", 'read-write')
  check(contains(response, '"error"') and contains(response, 'instruction limit'),
    'a watchdog abort after a tracked write still reports the instruction-limit error')
  check(not contains(response, 'writeSessionRolledBack'),
    'a watchdog abort after a tracked write attempts a rollback first, same as any other runtime error')
  check(rethrow == nil, 'a successful rollback after a watchdog abort returns no second value -- the plugin stays alive')
  check(transactionResult == 'rolledback', 'a watchdog abort after a tracked write reports "rolledback" on a successful rollback')
end

-- Unrecognized-fh*-global pre-scan (issue #81, docs/adr/0022): rejects a script calling a
-- bare fh* global this sandbox doesn't recognize, before it ever runs -- the real incident
-- was fhGetQualifiedId (guessed), a typo for fhGetQualifiedRecordId (the real, allowlisted
-- name).
do
  local response, rethrow = runScript.run("return fhGetQualifiedId(newest)", 'read-only')
  check(contains(response, '"error"') and contains(response, 'unrecognized') and contains(response, 'fhGetQualifiedId'),
    'a script calling a genuine typo\'d/unknown fh* name is rejected before execution with a clear message')
  check(rethrow == nil, 'an unrecognized-fh*-call rejection returns no second value (nothing executed)')
end

-- A known-but-permanently-excluded name (sandbox.EXCLUDED_FH_GLOBAL_REASONS) gets the
-- specific reason, not the generic "unrecognized" message -- distinguishes a typo from a
-- deliberate exclusion.
do
  local response = runScript.run("return fhShellExecute('calc.exe')", 'read-only')
  check(contains(response, '"error"') and contains(response, 'fhShellExecute') and contains(response, 'not supported over run_lua'),
    'a script calling a known-but-excluded fh* name gets the specific exclusion reason')
  check(not contains(response, 'unrecognized'),
    'a known-but-excluded name is not also reported as unrecognized')
end

-- A script calling only known-good bare fh* names is unaffected by the new check. This
-- plain-lua test process doesn't stub every individual fh* global the way sandbox.test.lua
-- does (out of scope for a runScript-level test), so fhBeginsWithVowel resolves to nil here
-- and the call still fails -- but as an ordinary "attempt to call a nil value" runtime
-- error, exactly like the existing os.execute ("sandboxed-away") check above, proving the
-- pre-scan itself let it through rather than rejecting it as unrecognized.
do
  local response = runScript.run("return fhBeginsWithVowel('Anne')")
  check(not contains(response, 'unrecognized'),
    'a script calling only a known-good fh* name is not rejected by the pre-scan')
  check(contains(response, 'nil value'),
    'the known-good name reaches execution and fails only because this plain-lua test process has no real fhBeginsWithVowel global stubbed')
end

-- A name appearing only inside a comment/string doesn't false-positive -- documenting the
-- pre-scan's known text-heuristic limitation (same limitation preScanViolation already has,
-- issue #43): it looks for an identifier-boundary match immediately followed by '(', so a
-- bare mention with no call paren (e.g. inside a string, with no trailing parenthesis) is
-- not flagged. A name followed by '(' *inside* a string literal WOULD still false-positive,
-- same as preScanViolation -- not exercised here since it isn't this check's job to be a
-- real parser, just to fast-fail the common case.
check(not contains(runScript.run("return 'mentions fhGetQualifiedId but never calls it'"), '"error"'),
  'a fh*-prefixed name with no trailing call paren (e.g. mentioned in a string) does not false-positive')

-- Report-both (2026-08-08 grilling session follow-up): a script tripping both the
-- write-violation pre-scan and the unrecognized-fh*-call pre-scan in the same run gets both
-- messages, concatenated into the single existing `error` string -- not just the first hit.
do
  local response = runScript.run("fhu.createIndi('X'); return fhGetQualifiedId(newest)", 'read-only')
  check(contains(response, '"error"') and contains(response, 'createIndi') and contains(response, 'Read-only')
    and contains(response, 'unrecognized') and contains(response, 'fhGetQualifiedId'),
    'a script tripping both pre-scans in the same run reports both violations, not just the first')
end

-- Bare-leading-dot Data Reference pre-scan (issue #103, docs/adr/0023): rejects a script
-- passing a literal Data Reference string starting with a bare '.' (neither the '~'-relative
-- form nor a full record-level-tag path) to any of the four call shapes that accept one --
-- MoveTo doesn't error on this, it silently leaves the pointer Null (same for
-- fhGetItemPtr); fhGetItemText/fhGetDisplayText silently return "" instead. The real
-- incident: child:MoveTo(otherPtr, '.DATE') (missing the leading '~') never errored, just
-- left datePtr Null forever, so the loop that checked datePtr:IsNotNull() never matched.
do
  local response, rethrow = runScript.run("child:MoveTo(otherPtr, '.DATE')", 'read-only')
  check(contains(response, '"error"') and contains(response, 'MoveTo') and contains(response, 'leading dot'),
    'a literal bare-leading-dot MoveTo data reference is rejected before execution')
  check(rethrow == nil, 'a bare-leading-dot pre-scan rejection returns no second value (nothing executed)')
end

check(contains(runScript.run("return fhGetItemText(ptr, '.DATE')"), 'leading dot'),
  'fhGetItemText with a literal bare-leading-dot data reference is rejected')
check(contains(runScript.run("return fhGetDisplayText(ptr, '.BIRT')"), 'leading dot'),
  'fhGetDisplayText with a literal bare-leading-dot data reference is rejected')
check(contains(runScript.run("return fhGetItemPtr(ptr, '.TEXT')"), 'leading dot'),
  'fhGetItemPtr with a literal bare-leading-dot data reference is rejected')

-- A '~'-relative reference (the correct form) never trips the check -- reaches execution
-- and fails only because this plain-lua test process has no real MoveTo/fhNewItemPtr
-- stubbed, same "reaches execution" proof style as the known-good-fh*-name test above.
check(not contains(runScript.run("child:MoveTo(otherPtr, '~.DATE')"), 'leading dot'),
  'a correct ~-relative MoveTo data reference does not trip the leading-dot check')

-- A full record-level-tag path (no '~', no leading dot) is the other valid form and must
-- not trip the check either.
check(not contains(runScript.run("return fhGetItemText(ptr, 'INDI.BIRT.DATE')"), 'leading dot'),
  'a full record-level-tag path data reference does not trip the leading-dot check')

-- MoveToFirstChildItem/MoveToFirstRecord/etc. share the "MoveTo" prefix but are entirely
-- different methods with no Data Reference argument at all -- the pattern requires "MoveTo"
-- immediately followed by "(", so these never match.
check(not contains(runScript.run("child:MoveToFirstChildItem(parentPtr, '.FLGS')"), 'leading dot'),
  'MoveToFirstChildItem is not mistaken for MoveTo by the leading-dot check')

-- The match is confined to one line: a correct MoveTo earlier in a script must not pair
-- with an unrelated dot-leading literal (a '. ' separator) in a later call.
check(not contains(runScript.run("local p = fhNewItemPtr()\np:MoveTo(p, '~.DATE')\nlocal parts = {'a','b'}\nreturn table.concat(parts, '. ')", 'read-only'), 'leading dot'),
  'a dot-leading literal in a later call is not paired with an earlier correct MoveTo')
check(contains(runScript.run("local p = fhNewItemPtr()\np:MoveTo(fhGetItemPtr(p, '~.X'), '.DATE')", 'read-only'), 'leading dot'),
  'a bare-leading-dot MoveTo whose first argument contains its own call is still rejected')

-- Known text-heuristic limitation, same as every other pre-scan here: a data reference
-- built into a variable first, rather than passed as a literal, isn't caught.
check(not contains(runScript.run("local ref = '.DATE'; child:MoveTo(otherPtr, ref)"), 'leading dot'),
  'a bare-leading-dot data reference built into a variable first does not false-positive (known limitation)')

-- Report-both: a script tripping both the leading-dot check and the unrecognized-fh*-call
-- pre-scan in the same run gets both messages, same "report everything at once" policy as
-- every other pre-scan pairing.
do
  local response = runScript.run("fhGetItemText(ptr, '.DATE'); return fhGetQualifiedId(newest)", 'read-only')
  check(contains(response, 'leading dot') and contains(response, 'unrecognized') and contains(response, 'fhGetQualifiedId'),
    'a script tripping both the leading-dot check and the unrecognized-fh*-call pre-scan reports both violations')
end

-- privacySettings forwarding: M.run passes its third argument through to
-- sandbox.build, which calls the real familyHelper.setPrivacySettings -- checked via
-- familyHelper's own getPrivacySettings accessor since privacySettings isn't part of a
-- run_lua script's own return value. familyHelper.lua is a real project module (not
-- FH-shipped), so it's resolvable via package.path without any stub.
do
  local familyHelper = require('familyHelper')
  runScript.run('return 1', 'read-only', { privateVisibility = 'exclude', livingVisibility = 'nameOnly' })
  local settings = familyHelper.getPrivacySettings()
  check(settings.privateVisibility == 'exclude' and settings.livingVisibility == 'nameOnly',
    'M.run forwards its privacySettings argument through sandbox.build to familyHelper.setPrivacySettings')

  runScript.run('return 1', 'read-only')
  local defaulted = familyHelper.getPrivacySettings()
  check(defaulted.privateVisibility == 'all' and defaulted.livingVisibility == 'all',
    'M.run with no privacySettings argument defaults to unfiltered "all"/"all"')
end

-- Restricted Visibility is enforced by the sandbox env (ADR 0047), not a text pre-scan: raw
-- reads and fhu raise a Visibility error, and naming MoveToFirstRecord is no longer rejected.
do
  local restricted = { privateVisibility = 'exclude', livingVisibility = 'all' }
  local raw = runScript.run("return fhGetItemText(nil, '~.NAME')", 'read-only', restricted)
  check(contains(raw, '"error"') and contains(raw, 'fhGetItemText is unavailable') and contains(raw, 'fhBridge'),
    'a raw read under restricted Visibility fails with the Visibility error, pointing at fhBridge')

  local viaFhu = runScript.run("for p in fhu.records('INDI') do end", 'read-only', restricted)
  check(contains(viaFhu, 'fhu.records is unavailable'), 'fhu under restricted Visibility fails with the Visibility error')

  check(not contains(runScript.run("ptr:MoveToFirstRecord('INDI')", 'read-only', restricted), 'Privacy settings'),
    'naming MoveToFirstRecord is not rejected: pointer navigation alone reads nothing')

  -- No fhBeginsWithVowel stub in this file, so it fails as a nil call -- but not as blocked.
  check(not contains(runScript.run("return fhBeginsWithVowel('Anne')", 'read-only', restricted), 'unavailable'),
    'functions on the restricted allowlist are not blocked')
end

-- User project modules: require() end to end through a real sandbox env, with fhLoadTextFile
-- and fhFileUtils faked (testHelpers.fakeFhFiles) over an in-memory project folder.
do
  local folder = 'P\\Plugin Data\\AI Connector\\modules'
  local fake = testHelpers.fakeFhFiles()
  local files = {}
  fake.files = setmetatable({}, { __index = function(_, path)
    return files[path:sub(#folder + 2):match('^(.+)%.lua$') or '']
  end })
  fake.folders[folder] = function()
    local out = {}
    for name, text in pairs(files) do table.insert(out, { path = folder .. '\\' .. name .. '.lua', size = #text }) end
    return out
  end
  local modules = { folder = folder }
  local function run(script, mode, privacy)
    return runScript.run(script, mode or 'read-only', privacy, modules)
  end

  files.helpers = 'local M = {}\nfunction M.double(n) return n * 2 end\nreturn M'
  check(run("return require('helpers').double(21)") == '42', 'a script can require a module and call it')
  check(run("return require('helpers') == require('helpers')") == 'true',
    'a module loads once per call; a second require returns the same table')

  files.envcheck = 'return { hasFhu = fhu ~= nil, noOs = os.execute == nil, noIo = io == nil }'
  local envResult = run("return require('envcheck')")
  check(contains(envResult, '"hasFhu":true') and contains(envResult, '"noOs":true') and contains(envResult, '"noIo":true'),
    'a module runs in the script\'s own sandbox env, with no more access than the script')

  files.counter = 'calls = (calls or 0) + 1\nreturn calls'
  check(run("return require('counter')") == '1' and run("return require('counter')") == '1',
    'module state does not survive between run_lua calls')

  files.writer = 'local M = {}\nfunction M.read() return "read ok" end\n' ..
    'function M.write(p) local i = fhCreateItem("NOTE2", p) end\nreturn M'
  check(run("return require('writer').read()") == '"read ok"',
    'a module containing write calls still loads in Read-only, so its read helpers work')
  local roWrite = run("return require('writer').write('ptr')")
  check(contains(roWrite, '"error"') and contains(roWrite, 'nil value'),
    'a module\'s write call fails in Read-only, since the Read-only env has no write functions')

  fhCreateItem = function(tag) fakePending = true; return livePtr end
  resetCommitRollbackStubs()
  local unlogged = run("require('writer').write('ptr'); return 'done'", 'read-write')
  check(contains(unlogged, 'without logging') and fhRollbackCalls == 1,
    'a module write without logActivity is rolled back by the runtime backstop')

  files.loggedwriter = 'local M = {}\nfunction M.write(p) fhCreateItem("NOTE2", p); fhBridge.logActivity(p, "wrote") end\nreturn M'
  resetCommitRollbackStubs()
  local logged = run("require('loggedwriter').write('ptr'); return 'done'", 'read-write')
  check(logged == '"done"' and fhCommitCalls == 1, 'a module write that logs is committed like the script\'s own')
  fhCreateItem = defaultCreateItem

  files.typo = 'return fhGetItemTxt(nil, "~")'
  local typo = run("return require('typo')")
  check(contains(typo, 'typo.lua') and contains(typo, 'unrecognized function fhGetItemTxt'),
    'the unrecognised-fh* pre-scan applies to module text and names the module')

  files.dotref = 'local p = fhNewItemPtr()\np:MoveTo(p, ".DATE")\nreturn 1'
  check(contains(run("return require('dotref')"), 'dotref.lua'), 'the leading-dot data-reference pre-scan applies to module text')

  files.walker = 'return fhGetItemText(nil, "~.NAME")'
  check(contains(run("return require('walker')", 'read-only', { privateVisibility = 'exclude', livingVisibility = 'all' }), 'fhGetItemText is unavailable'),
    'a module compiled against a restricted env gets the same Visibility block as the script')

  files.thrower = 'local x = 1\nerror("module failed here")'
  check(contains(run("return require('thrower')"), 'thrower.lua:2: module failed here'),
    'a runtime error in a module reports the module file and line')

  check(contains(run("return require('nowhere')"), 'no module nowhere in P\\\\Plugin Data'),
    'a missing module names the folder it looked in')
  check(contains(run("local a = 1\n\nlocal m = require('nowhere')\nreturn m"), ']:3: require: no module nowhere'),
    'a require error gives the script line that asked (lost only for `return require(...)`, a tail call)')
  files.outer = 'local x = 1\nlocal inner = require("nowhere")\nreturn inner'
  check(contains(run("local m = require('outer')\nreturn m"), 'outer.lua:2: require: no module nowhere'),
    'a require error inside a module gives that module\'s file and line')

  files.spinner = 'while true do end'
  check(contains(run("return require('spinner')"), 'instruction limit'), 'the watchdog bounds module code too')

  local listing = run("return fhBridge.listModules()")
  check(contains(listing, '"name":"helpers"') and contains(listing, '"folder":"P'),
    'fhBridge.listModules reports the installed modules and the folder')
  check(contains(listing, '"exports":["double"]'),
    'fhBridge.listModules loads each module through the script\'s own require and reports its exports')
  check(contains(listing, '"loaded":false') and contains(listing, 'thrower.lua:2'),
    'fhBridge.listModules reports a module that fails to load, without failing the listing')
  check(contains(listing, 'aborted: exceeded the instruction limit') and contains(listing, '"exports":["double"]'),
    'a module that loops fails its own listing entry on its own budget; the others still load, in any order')
  resetCommitRollbackStubs()
  local rwListing = run("return fhBridge.listModules()", 'read-write')
  check(contains(rwListing, '"name":"helpers"') and not contains(rwListing, '"loaded"') and not contains(rwListing, 'instruction limit'),
    'in a Read-write Session fhBridge.listModules lists without loading any module')
  local looped = run("for _ = 1, 5 do fhBridge.listModules() end\nreturn fhBridge.listModules()")
  check(contains(looped, 'budget is spent'),
    'a script that lists over and over shares one listing budget per call, so a looping module can\'t outrun it')
  files.selflister = 'local listing = fhBridge.listModules()\n' ..
    'return { count = #listing.modules, anyLoaded = listing.modules[1].loaded ~= nil }'
  local selfListed = run("local r = require('selflister')\nreturn r")
  check(contains(selfListed, '"anyLoaded":false') and not contains(selfListed, 'requires itself'),
    'a module that lists while it is loading gets names only, not a false "requires itself" for itself')

  files.uses_helpers = 'local h = require("helpers")\nreturn { quad = function(n) return h.double(h.double(n)) end }'
  check(run("return require('uses_helpers').quad(5)") == '20', 'a module can require another module end to end')

  local survived = run("local ok, err = pcall(require, 'thrower')\n" ..
    "local _, again = pcall(require, 'thrower')\n" ..
    "return { ok = ok, err = tostring(err), again = tostring(again), after = require('helpers').double(4) }")
  check(contains(survived, '"ok":false') and contains(survived, 'thrower.lua:2') and contains(survived, '"after":8'),
    'a broken module fails only its require: a script that catches the error carries on')
  check(contains(survived, '"again":"thrower.lua:2') and not contains(survived, 'requires itself'),
    'requiring a broken module a second time reports its own error again, not a false "requires itself"')

  check(contains(runScript.run("return require('helpers')", 'read-only'), 'not available'),
    'without a modules argument, require says user project modules are unavailable')

  local restricted = { privateVisibility = 'exclude', livingVisibility = 'all' }
  local describeStyle = runScript.run("return fhBridge.listModules()", 'read-only', nil,
    { folder = folder, sessionVisibility = restricted })
  local openStyle = runScript.run("return fhBridge.listModules()", 'read-only', nil, { folder = folder })
  check(contains(describeStyle, '"name":"walker"') and not contains(describeStyle, '"loaded"')
      and contains(openStyle, '"loaded"'),
    'an unfiltered env (describe_project) lists a restricted Session\'s modules by name only, without loading them')

  fake.restore()
end

-- Project folder first, then the user's folder, through the real FH-backed reader.
do
  local fake = testHelpers.fakeFhFiles()
  fake.files = {
    ['P\\house.lua'] = 'return "project house"',
    ['U\\house.lua'] = 'return "user house"',
    ['U\\common.lua'] = 'return "user common"',
  }
  local both = { folder = 'P', userFolder = 'U' }
  check(runScript.run("return require('house')", 'read-only', nil, both) == '"project house"',
    'a project module overrides a user one of the same name')
  check(runScript.run("return require('common')", 'read-only', nil, both) == '"user common"',
    'a module only in the user folder is found there')
  check(runScript.run("return require('common')", 'read-only', nil, { userFolder = 'U' }) == '"user common"',
    'user modules load with no project folder at all')
  check(contains(runScript.run("return require('absent')", 'read-only', nil, both), 'no module absent in P or U'),
    'a missing module names both folders searched')
  fake.restore()
end

if failures > 0 then
  print(string.format('\n%d assertion(s) failed', failures))
  os.exit(1)
else
  print('\nAll assertions passed')
  os.exit(0)
end
