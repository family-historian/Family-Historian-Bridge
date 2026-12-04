-- Shared pieces of the read-only discovery helpers (findExistingSources, findMedia,
-- auditMedia): query validation, identifier-normalised matching, option checks and paging.

local utf8Fold = require('utf8Fold')

local M = {}

M.DEFAULT_LIMIT = 30
M.MAX_LIMIT = 100
M.MIN_QUERY_LENGTH = 3

function M.eachRecord(tag, visit)
  local record = fhNewItemPtr()
  record:MoveToFirstRecord(tag)
  while record:IsNotNull() do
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
