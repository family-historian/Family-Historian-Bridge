-- Execution-instruction watchdog. FH's Lua is single-threaded and shares its thread with
-- FH itself (see the handover doc's findings) — an accidental infinite loop in a
-- Claude-authored script would otherwise hang FH with no recovery path, since even the
-- Bridge's own Stop button lives on that same thread. debug.sethook's count-mask fires
-- the hook every N VM instructions regardless of what the script is doing, so it
-- interrupts even a tight loop with no function calls of its own to intercept.
--
-- INSTRUCTION_LIMIT is a rough budget, not a precise cost model — tune it if real
-- queries (once the Bridge exposes FH's own read API) start tripping it legitimately.

local M = {}

M.INSTRUCTION_LIMIT = 50000000
local HOOK_GRANULARITY = 1000 -- how many VM instructions elapse between hook calls
local OVERRUN_MESSAGE = 'exceeded the instruction limit (possible infinite loop)'
local SCRIPT_OVERRUN_MESSAGE = 'exceeded the instruction limit for one script: an endless loop, or too much work -- '
  .. 'split whole-project helper calls (findText, findExistingSources, ...) across several scripts'
local HELPER_OVERRUN_MESSAGE = 'exceeded the instruction limit for one helper call (the project may be too large '
  .. 'for this query)'
local scriptInstructions -- counter of the running script's own hook, nil outside start()/stop()
local helperInstructions -- counter of the running callWithOwnLimit call's hook, nil outside one

-- Wall-clock limit for one script, kept under the server's 30 s client timeout so a runaway
-- call ends (and frees FH's thread) before the client gives up. The instruction count alone
-- does not bound time: most of a whole-project walk is spent inside FH API calls, which add
-- few Lua instructions. The hook still fires between those calls, so the deadline is checked
-- there; a single API call that itself runs longer than the limit cannot be interrupted.
M.TIME_LIMIT_SECONDS = 25
M.now = os.time -- replaceable by tests
local scriptDeadline -- os.time value the running script must finish by, nil outside start()/stop()
local TIME_OVERRUN_MESSAGE = 'took too long: stopped after the time limit so the Bridge stays responsive. Narrow '
  .. 'the query, or split whole-project helper calls (findText, findExistingSources, ...) across several scripts'

-- Raises message at `level` when the script's deadline has passed.
local function checkDeadline(message, level)
  if scriptDeadline and M.now() >= scriptDeadline then
    error(message, level)
  end
end

-- The fraction (0..1+) of its own instruction limit the running helper call has used, or nil
-- outside callWithOwnLimit. Lets a batching helper stop before the limit aborts it.
function M.helperInstructionFraction()
  if not helperInstructions then return nil end
  return helperInstructions() / M.INSTRUCTION_LIMIT
end

-- The seconds left before the script's deadline, or nil outside start()/stop(). Helpers that can
-- stop early (findText's batches) use it to leave room to answer.
function M.secondsLeft()
  if not scriptDeadline then return nil end
  return scriptDeadline - M.now()
end

-- Installs a count hook that raises message (at error level `level`) once more than limit VM
-- instructions have run, and again every HOOK_GRANULARITY instructions after that. Returns a
-- function giving the instructions counted so far, to the nearest HOOK_GRANULARITY.
local function installCountingHook(limit, message, level, timeMessage)
  local hookCalls = 0
  local maxHookCalls = math.floor(limit / HOOK_GRANULARITY)
  debug.sethook(function()
    hookCalls = hookCalls + 1
    if hookCalls > maxHookCalls then
      error(message, level)
    end
    if timeMessage then checkDeadline(timeMessage, level) end
  end, '', HOOK_GRANULARITY)
  return function() return hookCalls * HOOK_GRANULARITY end
end

-- Installs a count-hook that raises an error once INSTRUCTION_LIMIT VM instructions have
-- elapsed since this call. Must be paired with a stop() call after the protected
-- execution (success or failure) so the hook doesn't leak into unrelated code running on
-- the same thread afterward.
function M.start()
  scriptDeadline = M.now() + M.TIME_LIMIT_SECONDS
  scriptInstructions = installCountingHook(M.INSTRUCTION_LIMIT, 'script aborted: ' .. SCRIPT_OVERRUN_MESSAGE, 1,
    'script aborted: ' .. TIME_OVERRUN_MESSAGE)
end

function M.stop()
  scriptInstructions = nil
  scriptDeadline = nil
  debug.sethook()
end

-- Runs fn(...) with a full INSTRUCTION_LIMIT of its own, so its instructions are not charged
-- to the script's count and a runaway fn is still stopped. Whatever hook was installed is
-- paused meanwhile and put back with its count unchanged. Errors propagate unchanged (level 0
-- for the overrun, so the message carries no watchdog.lua position); returns fn's results.
function M.callWithOwnLimit(fn, ...)
  -- A script already past its own limit gets no fresh one for its helpers.
  if scriptInstructions and scriptInstructions() > M.INSTRUCTION_LIMIT then
    error('script aborted: ' .. SCRIPT_OVERRUN_MESSAGE, 0)
  end
  checkDeadline('script aborted: ' .. TIME_OVERRUN_MESSAGE, 0)
  local hook, mask, count = debug.gethook()
  local outerHelperInstructions = helperInstructions
  helperInstructions = installCountingHook(M.INSTRUCTION_LIMIT, 'aborted: ' .. HELPER_OVERRUN_MESSAGE, 0,
    'aborted: ' .. TIME_OVERRUN_MESSAGE)
  local results = table.pack(pcall(fn, ...))
  helperInstructions = outerHelperInstructions
  if hook then
    debug.sethook(hook, mask, count)
  else
    debug.sethook()
  end
  if not results[1] then error(results[2], 0) end
  return table.unpack(results, 2, results.n)
end

-- A budget for pcallWithBudget: total instructions shared by every call on it, at most cap
-- for any one call.
function M.newBudget(total, cap)
  return { remaining = total, cap = cap }
end

-- Runs fn(...) under pcall with a budget of its own, so a loop in fn fails fn alone. Needed
-- because start()'s hook, once past its limit, raises again every HOOK_GRANULARITY
-- instructions, so a caught overrun still sinks the rest of the script. Whatever hook was
-- installed is paused meanwhile and put back with its count unchanged.
-- budget (from newBudget): fn may use up to its cap, or what remains if that's less, and what
-- it uses (to the nearest HOOK_GRANULARITY, at least one) is taken off what remains, so
-- several calls can share one budget.
-- Returns pcall's results.
function M.pcallWithBudget(budget, fn, ...)
  local hook, mask, count = debug.gethook()
  -- Level 0: the position would be this file's, which in the bundled plugin is a long path
  -- into the .fh_lua and tells the user nothing about their module.
  local used = installCountingHook(math.min(budget.remaining, budget.cap), 'aborted: ' .. OVERRUN_MESSAGE, 0,
    'aborted: ' .. TIME_OVERRUN_MESSAGE)
  local results = table.pack(pcall(fn, ...))
  if hook then
    debug.sethook(hook, mask, count)
  else
    debug.sethook()
  end
  -- Only after the hook is swapped back: once fn has overrun, this hook raises on its next tick.
  -- At least one granule, or a call shorter than that would cost nothing however often it ran.
  budget.remaining = math.max(0, budget.remaining - math.max(used(), HOOK_GRANULARITY))
  return table.unpack(results, 1, results.n)
end

return M
