-- Shared pieces of the read-only discovery helpers (findExistingSources, findMedia,
-- auditMedia): query validation, identifier-normalised matching, option checks and paging.

local utf8Fold = require('utf8Fold')
local watchdog = require('watchdog')

local M = {}

M.DEFAULT_LIMIT = 30
M.MAX_LIMIT = 100
M.MIN_QUERY_LENGTH = 3

-- A whole-project walk is done in batches: one call searches for at most SEARCH_SECONDS, and
-- stops sooner when the script's own time limit or the helper's instruction limit is near.
local SEARCH_SECONDS = 12
local RESERVE_SECONDS = 5
local INSTRUCTION_FRACTION = 0.6

-- A pointer at the first record of tag with an id of at least id (the first record when id is
-- nil): a record deleted between two batches does not break the resume.
function M.firstRecordFrom(tag, id)
  local record = fhNewItemPtr()
  if id then
    record:MoveToRecordById(tag, id)
    if record:IsNotNull() then return record end
  end
  record:MoveToFirstRecord(tag)
  while id and record:IsNotNull() and fhGetRecordId(record) < id do record:MoveNext() end
  return record
end

-- A function that is true once this call has searched long enough: its own time budget is
-- spent, the script's time limit is near, or the helper has used most of its instruction limit.
function M.newShouldStop()
  local started = watchdog.now()
  return function()
    if watchdog.now() - started >= SEARCH_SECONDS then return true end
    local left = watchdog.secondsLeft()
    if left and left < RESERVE_SECONDS then return true end
    local used = watchdog.helperInstructionFraction()
    return used ~= nil and used > INSTRUCTION_FRACTION
  end
end

-- Calls visit(record) for each record of tag in id order. resume = {cursor = {tag, id} | nil,
-- shouldStop = function | nil}: the walk starts at the cursor's record and stops before a record
-- once shouldStop() is true (never before the first, so every call makes progress). Returns the
-- cursor of the first record not visited, or nil when the walk finished.
function M.eachRecord(tag, visit, resume)
  resume = resume or {}
  local record = M.firstRecordFrom(tag, resume.cursor and resume.cursor.id)
  local visited = 0
  while record:IsNotNull() do
    if visited > 0 and resume.shouldStop and resume.shouldStop() then
      return { tag = tag, id = fhGetRecordId(record) }
    end
    visited = visited + 1
    visit(record)
    record:MoveNext()
  end
end

-- Text of ptr's direct child tagged tag, or nil when absent or empty.
function M.childText(ptr, tag)
  local child = fhNewItemPtr()
  child:MoveTo(ptr, "~." .. tag)
  if child:IsNull() then return nil end
  local text = fhGetValueAsText(child)
  return text ~= "" and text or nil
end

-- Tags of item's ancestors below its owning record, nearest first; the last one is the
-- record's direct child (the Fact the item sits under). Empty for a record-level item.
function M.ancestorTags(item, owner)
  local tags = {}
  local current = item:Clone()
  local parent = fhNewItemPtr()
  parent:MoveToParentItem(current)
  while parent:IsNotNull() and not parent:IsSame(owner) do
    tags[#tags + 1] = fhGetTag(parent)
    current:MoveToParentItem(current)
    parent:MoveToParentItem(current)
  end
  return tags
end

-- Lower-cased text with a leading scheme, "www." and everything but letters and digits
-- removed, so "BRO 12/3a" and "bro-12-3A", or a URL with or without scheme/slash, compare equal.
function M.normalised(text)
  local folded = utf8Fold.lower(text)
  folded = folded:gsub("^%a[%w+.-]*://", ""):gsub("^www%.", "")
  return (folded:gsub("[^%w\128-\255]", ""))
end

function M.validatedQuery(callerName, query)
  if type(query) ~= "string" then
    error(callerName .. ": query must be a string", 0)
  end
  local trimmed = query:match("^%s*(.-)%s*$")
  if #trimmed < M.MIN_QUERY_LENGTH then
    error(callerName .. ": query must be at least " .. M.MIN_QUERY_LENGTH .. " characters after trimming", 0)
  end
  return trimmed
end

-- A matcher for one query: true when value contains the phrase, or its identifier-normalised
-- form contains the normalised phrase.
function M.matcherFor(query)
  local needle = utf8Fold.lower(query)
  local normalisedNeedle = M.normalised(query)
  local useNormalised = #normalisedNeedle >= M.MIN_QUERY_LENGTH
  return function(value)
    if utf8Fold.lower(value):find(needle, 1, true) then return true end
    return useNormalised and M.normalised(value):find(normalisedNeedle, 1, true) ~= nil
  end
end

function M.integerOption(callerName, options, name, default, min, max)
  local value = options[name]
  if value == nil then return default end
  if type(value) ~= "number" or value % 1 ~= 0 or value < min or (max and value > max) then
    error(callerName .. ": options." .. name .. " must be an integer " .. min .. (max and (".." .. max) or " or more"), 0)
  end
  return value
end

-- Raises when options has a key not in validKeys (an array of names), naming it and listing the
-- valid ones.
function M.requireKnownOptions(callerName, options, validKeys)
  local valid = {}
  for _, name in ipairs(validKeys) do valid[name] = true end
  for key in pairs(options) do
    if not valid[key] then
      error(callerName .. ": unknown option '" .. tostring(key) .. "' -- valid options are "
        .. table.concat(validKeys, ", "), 0)
    end
  end
end

-- validKeys, when given, is checked with requireKnownOptions.
function M.requireOptionsTable(callerName, options, example, validKeys)
  if options ~= nil and type(options) ~= "table" then
    error(callerName .. ": options must be a table like " .. example, 0)
  end
  options = options or {}
  if validKeys then M.requireKnownOptions(callerName, options, validKeys) end
  return options
end

function M.page(list, limit, offset)
  local out = {}
  for n = offset + 1, math.min(offset + limit, #list) do out[#out + 1] = list[n] end
  return { matches = out, totalMatches = #list, offset = offset, hasMore = offset + #out < #list }
end

return M
