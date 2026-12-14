-- Standalone tests for sessionPolicy.lua. Run with: lua bridge/tests/sessionPolicy.test.lua
-- Pure decisions -- no FH/socket/iup dependency.

package.path = package.path .. ';' .. arg[0]:match("(.*[/\\])") .. '../?.lua'
local sessionPolicy = require('sessionPolicy')

local failures = 0

local function check(condition, label)
  if condition then
    print(string.format('PASS %s', label))
  else
    failures = failures + 1
    print(string.format('FAIL %s', label))
  end
end

-- statusColorForMode

check(sessionPolicy.statusColorForMode('read-write') == sessionPolicy.STATUS_COLOR_READWRITE,
  'read-write mode gets the read-write colour')
check(sessionPolicy.statusColorForMode('read-only') == sessionPolicy.STATUS_COLOR_READONLY,
  'read-only mode gets the read-only colour')
check(sessionPolicy.statusColorForMode(nil) == sessionPolicy.STATUS_COLOR_READONLY,
  'an unrecognized/missing mode falls back to the read-only colour, not read-write')

check(sessionPolicy.STATUS_COLOR_STOPPED == '240 240 240', 'STATUS_COLOR_STOPPED is the documented grey')
check(sessionPolicy.STATUS_COLOR_READONLY == '212 237 218', 'STATUS_COLOR_READONLY is the documented green')
check(sessionPolicy.STATUS_COLOR_READWRITE == '255 243 205', 'STATUS_COLOR_READWRITE is the documented amber')
check(sessionPolicy.STATUS_COLOR_ERROR == '248 215 218', 'STATUS_COLOR_ERROR is the documented red')

-- shouldAutoStopForIdle

check(sessionPolicy.shouldAutoStopForIdle(nil, 900, 1000) == false,
  'no auto-stop when no Session is running (lastActivityTime nil)')
check(sessionPolicy.shouldAutoStopForIdle(100, 900, 500) == false,
  'no auto-stop while comfortably under the idle timeout')
check(sessionPolicy.shouldAutoStopForIdle(100, 900, 1000) == false,
  'no auto-stop at exactly the idle timeout boundary (strictly greater-than, not >=)')
check(sessionPolicy.shouldAutoStopForIdle(100, 900, 1001) == true,
  'auto-stop fires the instant elapsed time exceeds the idle timeout')

-- shouldConfirmBeforeExit (ADR 0020)

check(sessionPolicy.shouldConfirmBeforeExit(false, 100, 105, 10) == false,
  'no confirm prompt when no Session is running, regardless of lastRequestHandledTime')
check(sessionPolicy.shouldConfirmBeforeExit(true, nil, 105, 10) == false,
  'no confirm prompt when no request has been handled yet (Start-then-immediately-Exit)')
check(sessionPolicy.shouldConfirmBeforeExit(true, 100, 105, 10) == true,
  'confirm prompt fires when a Session is running and the last request was handled recently')
check(sessionPolicy.shouldConfirmBeforeExit(true, 100, 110, 10) == false,
  'no confirm prompt at exactly the confirm-window boundary (strictly less-than, not <=)')
check(sessionPolicy.shouldConfirmBeforeExit(true, 100, 111, 10) == false,
  'no confirm prompt once the last request is older than the confirm window')

-- changesAppliedMarker

check(sessionPolicy.changesAppliedMarker(0) == nil, 'no marker before any committed call')
check(sessionPolicy.changesAppliedMarker(nil) == nil, 'no marker for a missing count')
check(sessionPolicy.changesAppliedMarker(1) == '1 change applied this Session - not saved to the project',
  'singular wording for one committed call')
check(sessionPolicy.changesAppliedMarker(3) == '3 changes applied this Session - not saved to the project',
  'plural wording for several committed calls')

-- Privacy levels (Settings dialog dropdowns)

local levels = sessionPolicy.PRIVACY_LEVELS
check(#levels == 3, 'three Privacy levels')
check(levels[1].value == 'all' and levels[1].label == 'Full access', 'first option is Full access (all)')
check(levels[2].value == 'nameOnly' and levels[2].label == 'Name and sex only', 'second option is Name and sex only (nameOnly)')
check(levels[3].value == 'exclude' and levels[3].label == 'Hidden completely', 'third option is Hidden completely (exclude)')

check(sessionPolicy.privacyLevelIndex('all') == 1, 'all is dropdown position 1')
check(sessionPolicy.privacyLevelIndex('nameOnly') == 2, 'nameOnly is dropdown position 2')
check(sessionPolicy.privacyLevelIndex('exclude') == 3, 'exclude is dropdown position 3')
check(sessionPolicy.privacyLevelIndex(nil) == 1, 'a missing value shows Full access')
check(sessionPolicy.privacyLevelIndex('bogus') == 1, 'an unknown value shows Full access')

check(sessionPolicy.privacyLevelValue('1') == 'all', 'dropdown VALUE "1" reads as all')
check(sessionPolicy.privacyLevelValue('2') == 'nameOnly', 'dropdown VALUE "2" reads as nameOnly')
check(sessionPolicy.privacyLevelValue('3') == 'exclude', 'dropdown VALUE "3" reads as exclude')
check(sessionPolicy.privacyLevelValue('0') == 'all', 'no selection (VALUE "0") reads as all')
check(sessionPolicy.privacyLevelValue(nil) == 'all', 'a missing VALUE reads as all')

check(sessionPolicy.privacyLevelDescription('all') ==
  'The assistant can see everything about these people, and change them in a Read-write session.',
  'Full access description')
check(sessionPolicy.privacyLevelDescription('nameOnly') ==
  "The assistant sees only their name and sex, and can't change them.",
  'Name and sex only description')
check(sessionPolicy.privacyLevelDescription('exclude') ==
  "The assistant can't see these people at all, or change them.",
  'Hidden completely description')
check(sessionPolicy.privacyLevelDescription('bogus') == sessionPolicy.privacyLevelDescription('all'),
  'an unknown value describes Full access, matching what the dropdown shows')

if failures > 0 then
  print(string.format('\n%d assertion(s) failed', failures))
  os.exit(1)
else
  print('\nAll assertions passed')
  os.exit(0)
end
