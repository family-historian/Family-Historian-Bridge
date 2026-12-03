-- fhBridge.findText: free-text search over note text, research notes, citation transcriptions
-- and source titles ("where have I already recorded this reference?").

local utf8Fold = require('utf8Fold')
local familyHelper = require('familyHelper')
local personEventsHelper = require('personEventsHelper')

local M = {}

local EXCERPT_CONTEXT = 80
local MIN_QUERY_LENGTH = 3
local DEFAULT_LIMIT = 30
local MAX_LIMIT = 100

-- The searchable fields, in the order scope.fields reports them.
local FIELD_NAMES = { "note", "researchNote", "transcription", "sourceTitle" }

-- Record types carrying inline notes (NOTE2) and citations, in result order.
local ITEM_RECORD_TAGS = { "INDI", "FAM", "SOUR", "OBJE", "REPO", "_PLAC" }

local function recordDescriptor(ptr)
  return { id = fhGetRecordId(ptr), qualifiedId = fhGetQualifiedRecordId(ptr), text = fhGetDisplayText(ptr) }
end

local function isContinuationByte(text, position)
  local byte = text:byte(position)
  return byte ~= nil and byte >= 0x80 and byte <= 0xBF
end

-- The text around the first hit: up to EXCERPT_CONTEXT bytes either side, "..." where cut.
-- Cut points move inward to a character boundary, so multibyte text is never split.
local function excerptOf(text, from, to)
  local first = math.max(1, from - EXCERPT_CONTEXT)
  while first < from and isContinuationByte(text, first) do first = first + 1 end
  local last = math.min(#text, to + EXCERPT_CONTEXT)
  while last > to and isContinuationByte(text, last + 1) do last = last - 1 end
  return (first > 1 and "..." or "") .. text:sub(first, last) .. (last < #text and "..." or "")
end

-- Calls visit(item) for every descendant of ptr, depth first. When visit returns false the
-- item's own children are skipped.
local function eachItem(ptr, visit)
  local child = fhNewItemPtr()
  child:MoveToFirstChildItem(ptr)
  while child:IsNotNull() do
    if visit(child) ~= false then eachItem(child, visit) end
    child:MoveNext()
  end
end

-- The ancestor of item that is a direct child of record (a fact), or nil when item hangs
-- straight off the record.
local function factOf(item, record)
  local current = item:Clone()
  while true do
    local parent = fhNewItemPtr()
    parent:MoveToParentItem(current)
    if parent:IsNull() or parent:IsSame(record) then
      return current:IsSame(item) and nil or current
    end
    current = parent
  end
end

-- False when the Session's Visibility hides the record: an Individual below "all", or a Family
-- with a spouse below "all". Any other record type carries no Record Flags.
local function recordVisible(record)
  local tag = fhGetTag(record)
  if tag == "INDI" then
    return familyHelper.recordVisibility(record) == "all"
  elseif tag == "FAM" then
    for _, spouseTag in ipairs({ "HUSB", "WIFE" }) do
      local spouse = fhNewItemPtr()
      spouse:MoveTo(record, "~." .. spouseTag)
      local target = spouse:IsNotNull() and fhGetValueAsLink(spouse)
      if target and target:IsNotNull() and familyHelper.recordVisibility(target) ~= "all" then
        return false
      end
    end
  end
  return true
end

-- The visible records linking to record, one descriptor each, and whether any record links to
-- it at all.
local function linkedOwners(record)
  local owners, seen, linked = {}, {}, false
  for _, link in ipairs(fhGetRecordLinks(record)) do
    local owner = fhNewItemPtr()
    owner:MoveToRecordItem(link)
    local qualifiedId = fhGetQualifiedRecordId(owner)
    if not seen[qualifiedId] then
      seen[qualifiedId] = true
      linked = true
      if recordVisible(owner) then table.insert(owners, recordDescriptor(owner)) end
    end
  end
  return owners, linked
end

-- Plain text of a rich text field; text in [[private]] spans only while Private visibility is "all".
local function richText(ptr)
  local includePrivate = familyHelper.getPrivacySettings().privateVisibility == "all"
  return fhGetValueAsRichText(ptr):GetPlainText(includePrivate, true)
end

local function eachRecord(tag, visit)
  local record = fhNewItemPtr()
  record:MoveToFirstRecord(tag)
  while record:IsNotNull() do
    visit(record)
    record:MoveNext()
  end
end

-- Calls found(field, getText, record, fact, linkedFrom) for every searchable text of a wanted
-- field on a visible record, in record-type, record then tree order. getText is a function,
-- so an unwanted field is never read. A shared Note or Research Note linked only from hidden
-- records is skipped; linkedFrom lists its visible linked records.
local function eachText(wanted, found)
  for _, recordTag in ipairs(ITEM_RECORD_TAGS) do
    eachRecord(recordTag, function(record)
      if not recordVisible(record) then return end
      if recordTag == "SOUR" and wanted.sourceTitle then
        found("sourceTitle", function() return fhGetItemText(record, "~.TITL") end, record)
      end
      if not (wanted.note or wanted.transcription) then return end
      eachItem(record, function(item)
        local tag = fhGetTag(item)
        if tag == "_SHAR" then
          -- A witness link: what hangs off it describes the linked person.
          local person = fhGetValueAsLink(item)
          if person:IsNotNull() and not recordVisible(person) then return false end
        end
        if tag == "NOTE2" and wanted.note then
          found("note", function() return richText(item) end, record, factOf(item, record))
        elseif tag == "SOUR" and wanted.transcription then
          local transcription = fhNewItemPtr()
          transcription:MoveTo(item, "~.DATA.TEXT")
          if transcription:IsNotNull() then
            found("transcription", function() return richText(transcription) end, record, factOf(item, record))
          end
        end
      end)
    end)
  end

  for _, spec in ipairs({ { "NOTE", "note" }, { "_RNOT", "researchNote" } }) do
    if wanted[spec[2]] then
      eachRecord(spec[1], function(record)
        local text = fhNewItemPtr()
        text:MoveTo(record, "~.TEXT")
        if text:IsNotNull() then
          local owners, linked = linkedOwners(record)
          if #owners > 0 or not linked then
            found(spec[2], function() return richText(text) end, record, nil, owners)
          end
        end
      end)
    end
  end
end

local function validatedQuery(query)
  if type(query) ~= "string" then
    error("findText: query must be a string or a list of strings")
  end
  local trimmed = query:match("^%s*(.-)%s*$")
  if (utf8.len(trimmed) or #trimmed) < MIN_QUERY_LENGTH then
    error("findText: each query must be at least " .. MIN_QUERY_LENGTH .. " characters; use a more specific phrase")
  end
  return trimmed
end

local function integerOption(options, name, default, min, max)
  local value = options[name]
  if value == nil then return default end
  if type(value) ~= "number" or value ~= math.floor(value) or value < min or (max and value > max) then
    error("findText: options." .. name .. " must be an integer from " .. min .. (max and (" to " .. max) or " up"))
  end
  return value
end

-- Returns the fields to search as an ordered list and a set.
local function validatedFields(options)
  if options.fields == nil then
    local wanted = {}
    for _, name in ipairs(FIELD_NAMES) do wanted[name] = true end
    return FIELD_NAMES, wanted
  end
  if type(options.fields) ~= "table" or #options.fields == 0 then
    error("findText: options.fields must be a non-empty list of: " .. table.concat(FIELD_NAMES, ", "))
  end
  local known, requested, ordered = {}, {}, {}
  for _, name in ipairs(FIELD_NAMES) do known[name] = true end
  for _, name in ipairs(options.fields) do
    if not known[name] then
      error("findText: unknown field '" .. tostring(name) .. "' in options.fields; fields are: " .. table.concat(FIELD_NAMES, ", "))
    end
    if not requested[name] then
      requested[name] = true
      table.insert(ordered, name)
    end
  end
  return ordered, requested
end

-- findText(query, options): query is a string, or a list of strings answered in one walk of
-- the project. options: {limit = 30 (1..100), offset = 0, fields = a subset of note,
-- researchNote, transcription, sourceTitle}. Each query is one literal phrase, matched
-- case-insensitively against plain text.
--
-- Returns one {matches, totalMatches, offset, hasMore, scope = {fields}} per query (the bare
-- result for a string query, a list for a list). match = {record, field, excerpt, locator?,
-- linkedFrom?}: locator is the fact's locator when the text sits on a fact; linkedFrom lists
-- the records a shared Note or Research Note is linked from.
function M.findText(query, options)
  options = options or {}
  if type(options) ~= "table" then
    error("findText: options must be a table like {limit = 30, offset = 0, fields = {\"note\"}}")
  end
  local queries, isList = query, true
  if type(query) ~= "table" then queries, isList = { query }, false end
  if #queries == 0 then error("findText: query must be a string or a list of strings") end
  local needles = {}
  for i, q in ipairs(queries) do needles[i] = utf8Fold.lower(validatedQuery(q)) end
  local limit = integerOption(options, "limit", DEFAULT_LIMIT, 1, MAX_LIMIT)
  local offset = integerOption(options, "offset", 0, 0)
  local fieldList, wanted = validatedFields(options)

  local hits = {}
  for i = 1, #needles do hits[i] = {} end
  eachText(wanted, function(field, getText, record, fact, linkedFrom)
    local text = getText()
    local folded = utf8Fold.lower(text)
    -- Folding can change a text's byte length (e.g. a capital I with dot), which would shift
    -- the hit's position; the excerpt then comes from the folded text.
    local shown = #folded == #text and text or folded
    for i, needle in ipairs(needles) do
      local from, to = folded:find(needle, 1, true)
      if from then
        local match = { record = recordDescriptor(record), field = field, excerpt = excerptOf(shown, from, to) }
        if fact then match.locator = personEventsHelper.locatorFor(fact, record) end
        if linkedFrom and #linkedFrom > 0 then match.linkedFrom = linkedFrom end
        table.insert(hits[i], match)
      end
    end
  end)

  local results = {}
  for i = 1, #needles do
    local page = {}
    local last = math.min(offset + limit, #hits[i])
    for n = offset + 1, last do page[#page + 1] = hits[i][n] end
    results[i] = {
      matches = page,
      totalMatches = #hits[i],
      offset = offset,
      hasMore = last < #hits[i],
      scope = { fields = fieldList },
    }
  end
  return isList and results or results[1]
end

return M
