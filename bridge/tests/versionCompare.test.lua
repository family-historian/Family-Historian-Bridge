-- Standalone tests for versionCompare.lua. Run with: lua bridge/tests/versionCompare.test.lua
-- Pure string/number comparison — no FH/socket/iup dependency.

package.path = package.path .. ';' .. arg[0]:match("(.*[/\\])") .. '../?.lua'
local versionCompare = require('versionCompare')

local failures = 0

local function check(condition, label)
  if condition then
    print(string.format('PASS %s', label))
  else
    failures = failures + 1
    print(string.format('FAIL %s', label))
  end
end

check(versionCompare.compare("0.4.0", "0.4.0") == "match", 'identical versions match')
check(versionCompare.compare("2.5.0", "2.5.1") == "match", 'a patch-only difference is ignored')
check(versionCompare.compare("2.5.3", "2.5.1") == "match", 'a patch-only difference is ignored in either direction')
check(versionCompare.compare("2.4.0", "2.5.0") == "block", 'a Bridge older at minor blocks')
check(versionCompare.compare("2.6.0", "2.5.0") == "warn", 'a Bridge newer at minor only warns')
check(versionCompare.compare("1.9.0", "2.0.0") == "block", 'a Bridge older at major blocks')
check(versionCompare.compare("2.0.0", "1.9.9") == "warn", 'a Bridge newer at major only warns')

check(versionCompare.compare("garbage", "0.4.0") == "warn",
  'an unparseable bridge version cannot be judged for severity, so it only warns')
check(versionCompare.compare("0.4.0", "garbage") == "warn",
  'an unparseable server version cannot be judged for severity, so it only warns')

if failures > 0 then
  print(string.format('\n%d assertion(s) failed', failures))
  os.exit(1)
else
  print('\nAll assertions passed')
  os.exit(0)
end
