-- Approximate word matching for findByNames: bounded edit distance and Soundex. Pure Lua, no
-- FH calls. Inputs are single words already case-folded with utf8Fold.lower.

local M = {}

-- Code points of s; falls back to bytes for invalid UTF-8 so a bad name never raises.
local function codepoints(s)
  local out = {}
  if utf8.len(s) then
    for _, cp in utf8.codes(s) do out[#out + 1] = cp end
  else
    for i = 1, #s do out[i] = s:byte(i) end
  end
  return out
end

-- Edits allowed for a word of n letters: none for 1-2 letters (too short to approximate),
-- 1 up to 5 letters, 2 above.
function M.maxEdits(n)
  if n <= 2 then return 0 end
  if n <= 5 then return 1 end
  return 2
end

-- Damerau-Levenshtein (optimal string alignment: insert, delete, substitute, swap adjacent) over
-- code points, bounded by maxEdits. Returns the distance, or nil when it exceeds maxEdits. Exits
-- early on a length gap or when a whole row exceeds the bound.
function M.editDistanceWithin(a, b, maxEdits)
  local x, y = codepoints(a), codepoints(b)
  local n, m = #x, #y
  if math.abs(n - m) > maxEdits then return nil end
  if n == 0 then return m <= maxEdits and m or nil end
  if m == 0 then return n <= maxEdits and n or nil end
  local prev2, prev, cur = nil, {}, {}
  for j = 0, m do prev[j] = j end
  for i = 1, n do
    cur[0] = i
    local rowMin = i
    for j = 1, m do
      local cost = (x[i] == y[j]) and 0 or 1
      local d = math.min(prev[j] + 1, cur[j - 1] + 1, prev[j - 1] + cost)
      if i > 1 and j > 1 and x[i] == y[j - 1] and x[i - 1] == y[j] then
        d = math.min(d, prev2[j - 2] + 1)
      end
      cur[j] = d
      if d < rowMin then rowMin = d end
    end
    if rowMin > maxEdits then return nil end
    prev2, prev, cur = prev, cur, (prev2 or {})
  end
  local d = prev[m]
  if d <= maxEdits then return d end
  return nil
end

-- Accented Latin letter -> base ASCII letter(s), so Soundex sees "thérèse" as "therese".
local BASE = {}
do
  local groups = {
    a = "àáâãäåāăą", c = "çćĉċč", d = "ďđ", e = "èéêëēĕėęě", g = "ĝğġģ", h = "ĥħ",
    i = "ìíîïĩīĭįı", j = "ĵ", k = "ķ", l = "ĺļľŀł", n = "ñńņňŉ", o = "òóôõöøōŏő",
    r = "ŕŗř", s = "śŝşš", t = "ţťŧ", u = "ùúûüũūŭůűų", w = "ŵ", y = "ýÿŷ", z = "źżž",
  }
  for letter, chars in pairs(groups) do
    for _, cp in utf8.codes(chars) do BASE[cp] = letter end
  end
  BASE[0xDF] = "ss" -- ß
  BASE[0xE6] = "ae" -- æ
  BASE[0x153] = "oe" -- œ
end

local SOUNDEX_CODE = {}
for letters, digit in pairs({ bfpv = "1", cgjkqsxz = "2", dt = "3", l = "4", mn = "5", r = "6" }) do
  for c in letters:gmatch(".") do SOUNDEX_CODE[c] = digit end
end

-- Standard American Soundex (first letter, then up to three digits; h and w do not separate
-- equal codes, vowels do). Returns nil when the word has no Latin letters to encode.
function M.soundex(word)
  local letters = {}
  for _, cp in ipairs(codepoints(word)) do
    if cp >= 0x61 and cp <= 0x7A then
      letters[#letters + 1] = string.char(cp)
    elseif BASE[cp] then
      for c in BASE[cp]:gmatch(".") do letters[#letters + 1] = c end
    end
  end
  if #letters == 0 then return nil end
  local out = letters[1]:upper()
  local last = SOUNDEX_CODE[letters[1]]
  for i = 2, #letters do
    local c = letters[i]
    local code = SOUNDEX_CODE[c]
    if code then
      if code ~= last then
        out = out .. code
        if #out == 4 then break end
      end
      last = code
    elseif c ~= "h" and c ~= "w" then
      last = nil -- a vowel (or y) lets the same code repeat
    end
  end
  return out .. string.rep("0", 4 - #out)
end

-- How qWord approximates nWord when they differ: "edit" (with the distance) when within the
-- bounded edit distance, else "soundex" when both have the same Soundex code, else nil. qWord
-- must be at least three code points.
function M.classify(qWord, nWord)
  local n = #codepoints(qWord)
  local maxEdits = M.maxEdits(n)
  if maxEdits == 0 then return nil end
  local d = M.editDistanceWithin(qWord, nWord, maxEdits)
  if d then return "edit", d end
  local sq = M.soundex(qWord)
  if sq and sq == M.soundex(nWord) then return "soundex", maxEdits + 1 end
  return nil
end

return M
