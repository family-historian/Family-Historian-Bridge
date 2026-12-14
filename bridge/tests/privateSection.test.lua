-- Standalone tests for privateSection.lua. Run with: lua bridge/tests/privateSection.test.lua

package.path = package.path .. ';' .. arg[0]:match("(.*[/\\])") .. '../?.lua'
local privateSection = require('privateSection')

local failures = 0

local function check(condition, label)
  if condition then
    print(string.format('PASS %s', label))
  else
    failures = failures + 1
    print(string.format('FAIL %s', label))
  end
end

local out, removed = privateSection.strip('Plain text, nothing private.')
check(out == 'Plain text, nothing private.' and removed == false, 'text with no Private section comes back unchanged, not flagged')

out, removed = privateSection.strip('Public. [[Private rumour.]] More.')
check(out == 'Public.  More.' and removed == true, 'a Private section is removed with its brackets, replaced with nothing')

out, removed = privateSection.strip('[[a]]one [[b]]two[[c]]')
check(out == 'one two' and removed == true, 'every Private section is removed')

out, removed = privateSection.strip('Keep <b>this</b> [[drop <b>bold</b> and <rec=I1,Ann> link]] end')
check(out == 'Keep <b>this</b>  end' and removed == true, 'markup inside a Private section goes with it')

out, removed = privateSection.strip('Before [[never closed, all of this goes')
check(out == 'Before ' and removed == true, 'an unclosed [[ removes everything to the end (fail closed)')

out, removed = privateSection.strip('Line one\n[[secret\nover two lines]]\nLine three')
check(out == 'Line one\n\nLine three' and removed == true, 'a Private section spanning lines is removed')

out, removed = privateSection.strip('A lone ]] is not a section')
check(out == 'A lone ]] is not a section' and removed == false, 'a closing ]] without an opening [[ is left alone')

out, removed = privateSection.strip('<b>x [[y</b> z]] w')
check(out == '<b>x  w' and removed == true, 'a Private section that cuts across a tag is removed as text, leaving the opening tag unbalanced')

out, removed = privateSection.strip('')
check(out == '' and removed == false, 'empty text')

check(privateSection.contains('x [[y]]') == true, 'contains: true when the text has a [[')
check(privateSection.contains('x [[y') == true, 'contains: true for an unclosed [[ too')
check(privateSection.contains('x y ]]') == false, 'contains: false without a [[')
check(privateSection.contains(nil) == false, 'contains: false for nil')

if failures > 0 then
  print(string.format('\n%d assertion(s) failed', failures))
  os.exit(1)
else
  print('\nAll assertions passed')
  os.exit(0)
end
