-- Standalone tests for watchdog.lua. Run with: lua bridge/tests/watchdog.test.lua
-- Pure Lua debug.sethook behavior — no FH dependency (the VM instruction-counting hook
-- works identically in a plain lua interpreter as it does inside FH's embedded Lua 5.3).

package.path = package.path .. ';' .. arg[0]:match("(.*[/\\])") .. '../?.lua'
local watchdog = require('watchdog')

local failures = 0

local function check(condition, label)
  if condition then
    print(string.format('PASS %s', label))
  else
    failures = failures + 1
    print(string.format('FAIL %s', label))
  end
end

-- A fast, bounded script must complete normally under the watchdog.
watchdog.start()
local ok1, result1 = pcall(function()
  local sum = 0
  for i = 1, 1000 do
    sum = sum + i
  end
  return sum
end)
watchdog.stop()
check(ok1 and result1 == 500500, 'bounded loop completes normally under the watchdog')

-- An unbounded loop must be aborted, not left to run forever.
local savedLimit = watchdog.INSTRUCTION_LIMIT
watchdog.INSTRUCTION_LIMIT = 10000 -- keep the test itself fast
watchdog.start()
local startClock = os.clock()
local ok2, err2 = pcall(function()
  while true do end
end)
local elapsed = os.clock() - startClock
watchdog.stop()
watchdog.INSTRUCTION_LIMIT = savedLimit

check(ok2 == false, 'infinite loop is aborted rather than hanging')
check(tostring(err2):find('instruction limit', 1, true) ~= nil, 'abort error names the instruction limit')
check(elapsed < 5, 'infinite loop is aborted quickly, not after a long wall-clock delay')

-- The hook must not leak into code running after stop() — a plain, unhooked script
-- after a previous watchdog run must not carry over any instruction count.
local ok3, result3 = pcall(function()
  local sum = 0
  for i = 1, 1000 do
    sum = sum + i
  end
  return sum
end)
check(ok3 and result3 == 500500, 'code after stop() runs unaffected by a prior watchdog run')

-- pcallWithBudget(): a loop inside it fails only itself, and the outer watchdog carries on with its
-- own count, neither tripped by the inner loop nor reset by it.
watchdog.INSTRUCTION_LIMIT = 200000
watchdog.start()
local innerBudget = watchdog.newBudget(10000, 10000)
local okInner, errInner = watchdog.pcallWithBudget(innerBudget, function() while true do end end)
local okAfter, after = pcall(function()
  local sum = 0
  for i = 1, 1000 do sum = sum + i end
  return sum
end)
local okValue, a, b = watchdog.pcallWithBudget(watchdog.newBudget(10000, 10000), function(x, y) return x + y, 'second' end, 2, 3)
local shared = watchdog.newBudget(30000, 30000)
local okFirst = watchdog.pcallWithBudget(shared, function() for _ = 1, 4000 do end end)
local afterFirst = shared.remaining
local okSecond = watchdog.pcallWithBudget(shared, function() while true do end end)
local okThird, errThird = watchdog.pcallWithBudget(shared, function() for _ = 1, 4000 do end end)
local okOuter, errOuter = pcall(function() while true do end end)
watchdog.stop()
watchdog.INSTRUCTION_LIMIT = savedLimit
local capped = watchdog.newBudget(30000, 10000)
watchdog.start()
local okCapped = watchdog.pcallWithBudget(capped, function() while true do end end)
watchdog.stop()
check(okCapped == false and capped.remaining >= 19000 and capped.remaining <= 20000,
  'cap limits one call, and only what that call used comes off the shared budget')
local tiny = watchdog.newBudget(5000, 5000)
for _ = 1, 3 do watchdog.pcallWithBudget(tiny, function() return 1 end) end
check(tiny.remaining == 2000, 'every call costs at least one granule, so even very short calls use the budget up')
check(innerBudget.remaining == 0, 'an overrun uses up the whole budget')
check(okFirst and afterFirst < 30000 and afterFirst > 0, 'a call that finishes takes what it used off a shared budget')
check(okSecond == false and shared.remaining == 0, 'a loop uses up what is left of a shared budget')
check(okThird == false and tostring(errThird):find('instruction limit', 1, true) ~= nil,
  'once a shared budget is spent, the next call on it fails straight away')
check(okInner == false and tostring(errInner):find('instruction limit', 1, true) ~= nil,
  'pcallWithBudget aborts a loop inside it')
check(tostring(errInner):sub(1, 8) == 'aborted:', 'pcallWithBudget\'s abort message carries no watchdog.lua position')
check(okAfter and after == 500500, 'after an overrun inside pcallWithBudget, the rest of the script still runs')
check(okValue and a == 5 and b == 'second', 'pcallWithBudget passes arguments in and every result out')
check(okOuter == false and tostring(errOuter):find('instruction limit', 1, true) ~= nil,
  'the outer watchdog is restored and still bounds the script')
check(debug.gethook() == nil, 'stop() after pcallWithBudget leaves no hook behind')

-- callWithOwnLimit(): a helper's own instructions are not charged to the script, and a runaway
-- helper is still stopped by a limit of its own.
watchdog.INSTRUCTION_LIMIT = 100000
watchdog.start()
local function burn(n) for _ = 1, n do end end
local okOwn1 = pcall(watchdog.callWithOwnLimit, burn, 60000)
local okOwn2, ownValue = pcall(watchdog.callWithOwnLimit, function(x) burn(60000) return x end, 'kept')
local okScriptAfter = pcall(burn, 20000)
local okRunaway, errRunaway = pcall(watchdog.callWithOwnLimit, function() while true do end end)
local okAfterRunaway = pcall(burn, 20000)
local okScriptLoop, errScriptLoop = pcall(function() while true do end end)
watchdog.stop()
watchdog.INSTRUCTION_LIMIT = savedLimit
check(okOwn1 and okOwn2 and ownValue == 'kept',
  'two helper calls that each use most of the limit both finish, and results pass through')
check(okScriptAfter, 'the script keeps only what its own code used after helper calls')
check(okRunaway == false and tostring(errRunaway):find('instruction limit', 1, true) ~= nil,
  'a runaway helper is aborted by its own limit')
check(okAfterRunaway, 'after a runaway helper aborts, the script can carry on')
check(okScriptLoop == false and tostring(errScriptLoop):find('instruction limit', 1, true) ~= nil,
  'the script-level watchdog is restored and still bounds the script')
check(debug.gethook() == nil, 'stop() after callWithOwnLimit leaves no hook behind')
check(select(2, pcall(watchdog.callWithOwnLimit, function() error({ code = 7 }) end)).code == 7,
  'a non-string error from the helper is rethrown unchanged')

-- The script-level abort message no longer says only "possible infinite loop".
watchdog.INSTRUCTION_LIMIT = 10000
watchdog.start()
local _, scriptMsg = pcall(function() while true do end end)
watchdog.stop()
watchdog.INSTRUCTION_LIMIT = savedLimit
check(tostring(scriptMsg):find('split', 1, true) ~= nil and tostring(scriptMsg):find('helper', 1, true) ~= nil,
  'the script abort message tells the reader to split whole-project helper calls across scripts')

-- A helper called after the script itself has overrun does not get a fresh limit.
watchdog.INSTRUCTION_LIMIT = 10000
watchdog.start()
pcall(function() while true do end end)
local okLate, errLate = pcall(watchdog.callWithOwnLimit, function() return 'ran' end)
watchdog.stop()
watchdog.INSTRUCTION_LIMIT = savedLimit
check(okLate == false and tostring(errLate):find('instruction limit', 1, true) ~= nil,
  'a helper call after the script has already overrun is refused, not given a fresh limit')
check(select(2, pcall(watchdog.callWithOwnLimit, function() return 'ran' end)) == 'ran',
  'with no watchdog running, callWithOwnLimit just calls through')

watchdog.INSTRUCTION_LIMIT = 10000
local _, helperMsg = pcall(watchdog.callWithOwnLimit, function() while true do end end)
watchdog.INSTRUCTION_LIMIT = savedLimit
check(tostring(helperMsg):find('infinite loop', 1, true) == nil, 'the helper abort message does not suggest an infinite loop')

-- Wall-clock time limit (issue #193): a fake clock that advances with every call, so the
-- hook's deadline check trips without the test waiting.
do
  local realNow = watchdog.now
  local fake = 1000
  watchdog.now = function() fake = fake + 1; return fake end
  watchdog.TIME_LIMIT_SECONDS = 5
  watchdog.start()
  local okTime, errTime = pcall(function() while true do end end)
  watchdog.stop()
  check(okTime == false and tostring(errTime):find('took too long', 1, true) ~= nil,
    'a script running past the time limit is aborted with a took-too-long message')
  check(tostring(errTime):find('script aborted', 1, true) ~= nil, 'the script-level time abort says the script was aborted')
  check(watchdog.secondsLeft() == nil, 'secondsLeft is nil outside start()/stop()')

  fake = 1000
  watchdog.TIME_LIMIT_SECONDS = 1000000
  watchdog.start()
  check(watchdog.secondsLeft() ~= nil and watchdog.secondsLeft() > 0, 'secondsLeft is positive inside a run')
  local okHelperTime, errHelperTime = pcall(watchdog.callWithOwnLimit, function() watchdog.TIME_LIMIT_SECONDS = 0 end)
  watchdog.stop()
  check(okHelperTime, 'a helper under the time limit completes')

  -- A helper runaway past the deadline stops with the helper message and the script can carry on
  -- only up to the same deadline.
  fake = 1000
  watchdog.TIME_LIMIT_SECONDS = 5
  watchdog.start()
  local okHelper, errHelper = pcall(watchdog.callWithOwnLimit, function() while true do end end)
  local okAfterDeadline = pcall(function() local n = 0; for _ = 1, 100000 do n = n + 1 end end)
  watchdog.stop()
  check(okHelper == false and tostring(errHelper):find('took too long', 1, true) ~= nil,
    'a helper still running at the deadline is aborted with the took-too-long message')
  check(okAfterDeadline == false, 'once the deadline has passed the script itself is stopped at its next hook tick')
  check(debug.gethook() == nil, 'stop() after a time-limit abort leaves no hook behind')
  watchdog.now = realNow
  watchdog.TIME_LIMIT_SECONDS = 25
end

-- helperInstructionFraction (issue #193): nil outside a helper call, rising inside one.
do
  check(watchdog.helperInstructionFraction() == nil, 'helperInstructionFraction is nil outside a helper call')
  local early, late
  watchdog.callWithOwnLimit(function()
    early = watchdog.helperInstructionFraction()
    for _ = 1, 2000000 do end
    late = watchdog.helperInstructionFraction()
  end)
  check(early ~= nil and late ~= nil and late > early and late < 1, 'helperInstructionFraction grows with the helper\'s own work')
  check(watchdog.helperInstructionFraction() == nil, 'helperInstructionFraction is nil again after the helper returns')
end

if failures > 0 then
  print(string.format('\n%d assertion(s) failed', failures))
  os.exit(1)
else
  print('\nAll assertions passed')
  os.exit(0)
end
