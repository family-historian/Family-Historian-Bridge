-- Name matching shared by findByNames and findCandidates: word-set containment over NAME:FULL,
-- with optional approximate (edit distance / Soundex) matching. Calls the real fh* globals
-- only in namesOf.

local utf8Fold = require('utf8Fold')
local approxMatch = require('approxMatch')

local M = {}

-- ASCII-whitespace-separated words, unchanged case (%s/%S are locale-dependent: under cp1250
-- byte 0xA0 counts as a space and would split UTF-8 sequences such as Р or à). Callers that don't already have a lowercased
-- string in hand should use splitWordsLower below instead.
function M.splitWords(s)
  local words = {}
  for w in tostring(s):gmatch("[^ \t\r\n\f\v]+") do
    table.insert(words, w)
  end
  return words
end

-- Lowercased whitespace-separated words, for word-set containment.
function M.splitWordsLower(s)
  local words = {}
  for w in tostring(s):gmatch("[^ \t\r\n\f\v]+") do
    table.insert(words, utf8Fold.lower(w))
  end
  return words
end

-- true iff q is not a usable query entry: not a string, or blank/whitespace-only (which would
-- split to zero words and vacuously match everyone).
function M.isBlankQuery(q)
  return type(q) ~= "string" or q:match("^[ \t\r\n\f\v]*$") ~= nil
end

M.KIND_RANK = { literal = 0, edit = 1, soundex = 2 }
local KIND_RANK = M.KIND_RANK

-- Word-set containment test for one query against one candidate text: every word in
-- queryWords must match, case-insensitively, as an exact whole word in nameWords or (unless
-- exactMatch) a substring anywhere in nameFullLower. With approximate, a word that fails both
-- may still match a name-word by bounded edit distance or Soundex (approxMatch.classify).
-- Returns matched (bool), exactCount (query words that matched a whole name-word exactly, the
-- ranking signal), kind ("literal", "edit" or "soundex": the weakest word's) and editTotal
-- (summed distance of the approximate words, 0 for literal).
function M.matchQuery(queryWords, nameFullLower, nameWords, exactMatch, approximate)
  local exactCount, kind, editTotal = 0, "literal", 0
  for _, qWord in ipairs(queryWords) do
    local isExact = false
    for _, nWord in ipairs(nameWords) do
      if nWord == qWord then
        isExact = true
        break
      end
    end
    local isSubstring = not isExact and not exactMatch and nameFullLower:find(qWord, 1, true) ~= nil
    if isExact then
      exactCount = exactCount + 1
    elseif not isSubstring then
      local bestKind, bestDist
      if approximate then
        for _, nWord in ipairs(nameWords) do
          local k, d = approxMatch.classify(qWord, nWord)
          if k and (not bestKind or KIND_RANK[k] < KIND_RANK[bestKind]
              or (k == bestKind and d < bestDist)) then
            bestKind, bestDist = k, d
          end
        end
      end
      if not bestKind then
        return false, 0, "literal", 0
      end
      if KIND_RANK[bestKind] > KIND_RANK[kind] then kind = bestKind end
      editTotal = editTotal + bestDist
    end
  end
  return true, exactCount, kind, editTotal
end

-- Ranking order for two matches (tables with kind, exactCount, editTotal, lengthDelta):
-- literal before edit before soundex, then more exact words, then smaller summed edit distance,
-- then length closer to the query.
function M.betterMatch(a, b)
  if a.kind ~= b.kind then return KIND_RANK[a.kind] < KIND_RANK[b.kind] end
  if a.exactCount ~= b.exactCount then return a.exactCount > b.exactCount end
  if a.editTotal ~= b.editTotal then return a.editTotal < b.editTotal end
  return a.lengthDelta < b.lengthDelta
end

-- Every NAME on an Individual record, in record order (the first is the primary): a list of
-- {text, lower, words, alternative}, text being NAME:FULL.
function M.namesOf(ptr)
  local names = {}
  local nameItem = fhNewItemPtr()
  nameItem:MoveToFirstChildItem(ptr)
  while nameItem:IsNotNull() do
    if fhGetTag(nameItem) == "NAME" then
      local full = fhGetItemText(nameItem, "~:FULL")
      local lower = utf8Fold.lower(full)
      table.insert(names, {
        text = full, lower = lower, words = M.splitWords(lower), -- already lowercase; avoids re-lowering per word
        alternative = #names > 0,
      })
    end
    nameItem:MoveNext()
  end
  return names
end

-- Best match of a prepared query (words, raw) against a list of names (namesOf): the match
-- table {name, exactCount, kind, editTotal, lengthDelta} of the best-matching NAME, or nil.
-- Ties keep the earlier (primary-first) name.
function M.bestNameMatch(words, raw, names, exactMatch, approximate)
  local best
  for _, n in ipairs(names) do
    local matched, exactCount, kind, editTotal = M.matchQuery(words, n.lower, n.words, exactMatch, approximate)
    if matched then
      local cand = {
        name = n, exactCount = exactCount, kind = kind, editTotal = editTotal,
        lengthDelta = math.abs(#n.text - #raw),
      }
      if not best or M.betterMatch(cand, best) then best = cand end
    end
  end
  return best
end

return M
