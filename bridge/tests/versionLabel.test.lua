-- Standalone tests for versionLabel.lua. Run with: lua bridge/tests/versionLabel.test.lua
-- Pure formatting -- no FH/socket/iup dependency.

package.path = package.path .. ';' .. arg[0]:match("(.*[/\\])") .. '../?.lua'
local versionLabel = require('versionLabel')

local failures = 0

local function check(condition, label)
  if condition then
    print(string.format('PASS %s', label))
  else
    failures = failures + 1
    print(string.format('FAIL %s', label))
  end
end

check(versionLabel.format('2.5.0', '2026-12-10') == 'Version 2.5.0, 10 Dec 2026', 'version and date format together')
check(versionLabel.format('2.5.0', '2026-12-10', '16:58') == 'Version 2.5.0, 10 Dec 2026 16:58',
  'the build time follows the date, so a new dev build is recognisable')
check(versionLabel.format('2.5.0', '2026-12-10', 'soon') == 'Version 2.5.0, 10 Dec 2026', 'a malformed time is left out')
check(versionLabel.format('2.5.0', '2026-01-05') == 'Version 2.5.0, 5 Jan 2026', 'the day has no leading zero')
check(versionLabel.format('2.5.0', nil) == 'Version 2.5.0', 'a missing date is left out')
check(versionLabel.format('2.5.0', '10/12/2026') == 'Version 2.5.0', 'a malformed date is left out')
check(versionLabel.format('2.5.0', '2026-13-01') == 'Version 2.5.0', 'an out-of-range month is left out')
check(versionLabel.format(nil, '2026-12-10') == 'Version unknown, 10 Dec 2026', 'a missing version reads unknown')

if failures > 0 then os.exit(1) end
print('All versionLabel tests passed')
