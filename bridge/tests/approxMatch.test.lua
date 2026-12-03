-- Standalone tests for approxMatch.lua. Run with: lua bridge/tests/approxMatch.test.lua

package.path = package.path .. ';' .. arg[0]:match("(.*[/\\])") .. '../?.lua'
local am = require('approxMatch')

local failures = 0

local function assertEqual(actual, expected, label)
  if actual ~= expected then
    failures = failures + 1
    print(string.format('FAIL %s: expected %s, got %s', label, tostring(expected), tostring(actual)))
  else
    print(string.format('PASS %s', label))
  end
end

-- Soundex reference values
assertEqual(am.soundex('robert'), 'R163', 'soundex robert')
assertEqual(am.soundex('rupert'), 'R163', 'soundex rupert')
assertEqual(am.soundex('rubin'), 'R150', 'soundex rubin')
assertEqual(am.soundex('ashcraft'), 'A261', 'soundex h does not separate equal codes')
assertEqual(am.soundex('tymczak'), 'T522', 'soundex tymczak')
assertEqual(am.soundex('pfister'), 'P236', 'soundex pfister')
assertEqual(am.soundex('honeyman'), 'H555', 'soundex honeyman')
assertEqual(am.soundex('struppe'), am.soundex('stroup'), 'soundex struppe = stroup')
assertEqual(am.soundex('krieger'), 'K626', 'soundex krieger')
assertEqual(am.soundex('krier'), 'K660', 'soundex krier')
assertEqual(am.soundex('thérèse'), 'T620', 'soundex folds accents')
assertEqual(am.soundex('gębal'), am.soundex('gebal'), 'soundex Polish ę = e')
assertEqual(am.soundex('ПЕТРОВ'), nil, 'soundex of Cyrillic is nil')
assertEqual(am.soundex(''), nil, 'soundex of empty is nil')

-- Edit distance
assertEqual(am.editDistanceWithin('krieger', 'krier', 2), 2, 'krieger -> krier is 2')
assertEqual(am.editDistanceWithin('krieger', 'krier', 1), nil, 'krieger -> krier exceeds 1')
assertEqual(am.editDistanceWithin('smith', 'smyth', 1), 1, 'substitution')
assertEqual(am.editDistanceWithin('smith', 'simth', 1), 1, 'adjacent swap counts as one edit')
assertEqual(am.editDistanceWithin('smith', 'smit', 1), 1, 'deletion')
assertEqual(am.editDistanceWithin('smith', 'smith', 1), 0, 'identical')
assertEqual(am.editDistanceWithin('gębal', 'gebal', 1), 1, 'one code point, not two bytes')
assertEqual(am.editDistanceWithin('abc', 'abcdefg', 2), nil, 'length gap beyond bound')
assertEqual(am.editDistanceWithin('', 'ab', 2), 2, 'empty vs two')

-- Allowed edits by word length
assertEqual(am.maxEdits(2), 0, 'two letters: no approximation')
assertEqual(am.maxEdits(3), 1, 'three letters: 1')
assertEqual(am.maxEdits(5), 1, 'five letters: 1')
assertEqual(am.maxEdits(6), 2, 'six letters: 2')

-- classify
local kind, dist = am.classify('krieger', 'krier')
assertEqual(kind, 'edit', 'krieger ~ krier is edit')
assertEqual(dist, 2, 'krieger ~ krier distance')
assertEqual((am.classify('struppe', 'stroup')), 'soundex', 'struppe ~ stroup is 3 edits apart, caught by soundex')
assertEqual((am.classify('smith', 'smyth')), 'edit', 'smith ~ smyth is one edit')
assertEqual((am.classify('smith', 'smythe')), 'soundex', 'smith ~ smythe is 2 edits on a 5-letter word, caught by soundex')
assertEqual((am.classify('jo', 'joe')), nil, 'two-letter word is never approximated')
assertEqual((am.classify('mccarthy', 'macarthy')), 'edit', 'mccarthy ~ macarthy')
assertEqual((am.classify('cohen', 'kuhn')), nil, 'unrelated names do not match')
assertEqual((am.classify('catherine', 'katherine')), 'edit', 'catherine ~ katherine')
assertEqual((am.classify('stuart', 'steward')), 'soundex', 'stuart ~ steward is soundex only')

if failures > 0 then
  print(failures .. ' failure(s)')
  os.exit(1)
end
print('All assertions passed')
