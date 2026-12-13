-- fhBridge.findText: free-text search over note text, research notes, citation transcriptions
-- and source titles ("where have I already recorded this reference?").

local utf8Fold = require('utf8Fold')
local familyHelper = require('familyHelper')
local discoveryUtil = require('discoveryUtil')
local personEventsHelper = require('personEventsHelper')
local watchdog = require('watchdog')

local M = {}

local EXCERPT_CONTEXT = 80
local MIN_QUERY_LENGTH = 3
local DEFAULT_LIMIT = 30
local MAX_LIMIT = 100
-- One findText call searches for at most this long, and stops sooner when the script's own
-- time limit or the helper's instruction limit is near, so a large project is searched in
-- batches the caller resumes with the returned cursor.
local SEARCH_SECONDS = 12
local RESERVE_SECONDS = 5
local INSTRUCTION_FRACTION = 0.6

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

-- Climbs from item to record. Returns the ancestor that is a direct child of record (a fact),
-- or nil when item hangs straight off the record; and whether item sits under a witness link
-- (_SHAR) to a hidden person, whose notes and citations describe that person.
local function placeOf(item, record)
  local current, underHiddenWitness = item:Clone(), false
  while true do
    if fhGetTag(current) == "_SHAR" then
      local person = fhGetValueAsLink(current)
      if person and person:IsNotNull() and not familyHelper.recordVisible(person) then underHiddenWitness = true end
    end
    local parent = fhNewItemPtr()
    parent:MoveToParentItem(current)
    if parent:IsNull() or parent:IsSame(record) then
      return (not current:IsSame(item)) and current or nil, underHiddenWitness
    end
    current = parent
  end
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
      if familyHelper.recordVisible(owner) then table.insert(owners, recordDescriptor(owner)) end
    end
  end
  return owners, linked
end

-- Plain text of a rich text field; text in [[private]] spans only while Private visibility is "all".
-- Raw text with no markup ("<", "&") and no private span ("[[") already is the plain text, so
-- only the rest pays for a rich text object.
local function richText(ptr)
  local raw = fhGetValueAsText(ptr) or ""
  if not (raw:find("<", 1, true) or raw:find("&", 1, true) or raw:find("[[", 1, true)) then return raw end
  local includePrivate = familyHelper.getPrivacySettings().privateVisibility == "all"
  return fhGetValueAsRichText(ptr):GetPlainText(includePrivate, true)
end

-- The record types searched, in order, for the wanted fields: one segment per record type.
-- A resume cursor names a segment by its record tag and a record id inside it, so the order
-- must stay fixed for a given field set.
local function searchSegments(wanted)
  local segments = {}
  if wanted.note or wanted.transcription then
    for _, tag in ipairs(ITEM_RECORD_TAGS) do segments[#segments + 1] = { tag = tag, kind = "items" } end
  elseif wanted.sourceTitle then
    segments[#segments + 1] = { tag = "SOUR", kind = "titles" }
  end
  for _, spec in ipairs({ { "NOTE", "note" }, { "_RNOT", "researchNote" } }) do
    if wanted[spec[2]] then segments[#segments + 1] = { tag = spec[1], kind = "text", field = spec[2] } end
  end
  return segments
end

-- A pointer at the first record of tag with an id of at least id (the first record when id is
-- nil): a record deleted between two batches does not break the resume.
local function firstRecordFrom(tag, id)
  local record = fhNewItemPtr()
  if id then
    record:MoveToRecordById(tag, id)
    if record:IsNotNull() then return record end
  end
  record:MoveToFirstRecord(tag)
  while id and record:IsNotNull() and fhGetRecordId(record) < id do record:MoveNext() end
  return record
end

-- Calls found(field, getText, record, fact, owners) for every searchable text of a wanted
-- field on a visible record, in record-type, record then tree order. getText is a function,
-- so an unwanted field is never read. owners, given only for a shared Note or Research Note,
-- is a function returning its visible linked records and whether any record links to it;
-- found calls it only on a match.
--
-- Items are walked with MoveNextSpecial (records and fields of one type, depth first); a
-- hidden record is skipped whole by MoveNext, which steps to the next record.
--
-- Batching: resume = { cursor = {tag, id} | nil, shouldStop = function | nil }. The walk starts
-- at the cursor's record, and stops before a record once shouldStop() is true (never before
-- the first record, so every call makes progress). Returns the cursor of the first record not
-- searched, or nil when the walk finished.
local function eachText(wanted, found, resume)
  resume = resume or {}
  local segments = searchSegments(wanted)
  local startAt = 1
  if resume.cursor then
    for i, segment in ipairs(segments) do
      if segment.tag == resume.cursor.tag then startAt = i end
    end
  end
  local searched = 0
  -- True when the walk must stop before the record the caller is about to start.
  local function stopBefore(record, tag)
    if searched > 0 and resume.shouldStop and resume.shouldStop() then
      return { tag = tag, id = fhGetRecordId(record) }
    end
    searched = searched + 1
  end

  for index = startAt, #segments do
    local segment = segments[index]
    local recordTag = segment.tag
    local fromId = (index == startAt and resume.cursor) and resume.cursor.id or nil
    local item = firstRecordFrom(recordTag, fromId)
    if segment.kind == "items" then
      local record
      while item:IsNotNull() do
        if not fhHasParentItem(item) then
          local stopped = stopBefore(item, recordTag)
          if stopped then return stopped end
          record = item:Clone()
          if familyHelper.recordVisible(record) then
            if recordTag == "SOUR" and wanted.sourceTitle then
              found("sourceTitle", function() return fhGetItemText(record, "~.TITL") end, record)
            end
            item:MoveNextSpecial()
          else
            item:MoveNext()
          end
        else
          local tag = fhGetTag(item)
          local text
          if tag == "NOTE2" and wanted.note then
            text = item
          elseif tag == "SOUR" and wanted.transcription then
            text = fhNewItemPtr()
            text:MoveTo(item, "~.DATA.TEXT")
            if text:IsNull() then text = nil end
          end
          if text then
            local fact, hidden = placeOf(item, record)
            if not hidden then
              found(tag == "NOTE2" and "note" or "transcription", function() return richText(text) end, record, fact)
            end
          end
          item:MoveNextSpecial()
        end
      end
    else
      while item:IsNotNull() do
        local stopped = stopBefore(item, recordTag)
        if stopped then return stopped end
        if segment.kind == "titles" then
          if familyHelper.recordVisible(item) then
            local record = item:Clone()
            found("sourceTitle", function() return fhGetItemText(record, "~.TITL") end, record)
          end
        else
          local text = fhNewItemPtr()
          text:MoveTo(item, "~.TEXT")
          if text:IsNotNull() then
            local record = item:Clone()
            found(segment.field, function() return richText(text) end, record, nil, function() return linkedOwners(record) end)
          end
        end
        item:MoveNext()
      end
    end
  end
  return nil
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

-- Validates options.cursor ({tag, id} as returned in nextCursor) against the searched record types.
local function validatedCursor(options, wanted)
  local cursor = options.cursor
  if cursor == nil then return nil end
  local valid = type(cursor) == "table" and type(cursor.id) == "number" and cursor.id == math.floor(cursor.id)
  if valid then
    valid = false
    for _, segment in ipairs(searchSegments(wanted)) do
      if segment.tag == cursor.tag then valid = true end
    end
  end
  if not valid then
    error("findText: options.cursor must be the nextCursor of an earlier findText call with the same fields")
  end
  return { tag = cursor.tag, id = cursor.id }
end

-- True once this call has searched long enough: its own time budget is spent, the script's
-- time limit is near, or the helper has used most of its instruction limit.
local function newShouldStop()
  local started = watchdog.now()
  return function()
    if watchdog.now() - started >= SEARCH_SECONDS then return true end
    local left = watchdog.secondsLeft()
    if left and left < RESERVE_SECONDS then return true end
    local used = watchdog.helperInstructionFraction()
    return used ~= nil and used > INSTRUCTION_FRACTION
  end
end

-- findText(query, options): query is a string, or a list of strings answered in one walk of
-- the project. options: {limit = 30 (1..100), offset = 0, fields = a subset of note,
-- researchNote, transcription, sourceTitle, cursor = a nextCursor from an earlier call}. Each
-- query is one literal phrase, matched case-insensitively against plain text.
--
-- A large project is searched in batches: one call stops after about SEARCH_SECONDS and reports
-- complete = false with a nextCursor ({tag, id}, the first record not yet searched). Call again
-- with options.cursor = nextCursor (same query and fields) to continue. offset/limit page the
-- hits found in that one call; totalMatches counts only those, a lower bound for the project.
--
-- Returns one {matches, totalMatches, offset, hasMore, complete, nextCursor?, scope = {fields}}
-- per query (the bare result for a string query, a list for a list). match = {record, field,
-- excerpt, locator?, linkedFrom?}: locator is the fact's locator when the text sits on a fact;
-- linkedFrom lists the records a shared Note or Research Note is linked from. While nextCursor
-- is set, totalMatches counts only the batch searched so far and hasMore is true.
function M.findText(query, options)
  options = options or {}
  if type(options) ~= "table" then
    error("findText: options must be a table like {limit = 30, offset = 0, fields = {\"note\"}}")
  end
  discoveryUtil.requireKnownOptions("findText", options, { "limit", "offset", "fields", "cursor" })
  local queries, isList = query, true
  if type(query) ~= "table" then queries, isList = { query }, false end
  if #queries == 0 then error("findText: query must be a string or a list of strings") end
  local needles = {}
  for i, q in ipairs(queries) do needles[i] = utf8Fold.lower(validatedQuery(q)) end
  local limit = integerOption(options, "limit", DEFAULT_LIMIT, 1, MAX_LIMIT)
  local offset = integerOption(options, "offset", 0, 0)
  local fieldList, wanted = validatedFields(options)
  local cursor = validatedCursor(options, wanted)

  local hits = {}
  for i = 1, #needles do hits[i] = {} end
  local nextCursor = eachText(wanted, function(field, getText, record, fact, owners)
    local text = getText()
    local folded = utf8Fold.lower(text)
    -- Folding can change a text's byte length (e.g. a capital I with dot), which would shift
    -- the hit's position; the excerpt then comes from the folded text.
    local shown = #folded == #text and text or folded
    local linkedFrom, resolved
    for i, needle in ipairs(needles) do
      local from, to = folded:find(needle, 1, true)
      if from then
        if owners and not resolved then
          local linked
          linkedFrom, linked = owners()
          resolved = true
          -- A shared note linked only from hidden records is not searched.
          if #linkedFrom == 0 and linked then return end
        end
        local match = { record = recordDescriptor(record), field = field, excerpt = excerptOf(shown, from, to) }
        if fact then match.locator = personEventsHelper.locatorFor(fact, record) end
        if linkedFrom and #linkedFrom > 0 then match.linkedFrom = linkedFrom end
        table.insert(hits[i], match)
      end
    end
  end, { cursor = cursor, shouldStop = newShouldStop() })

  local results = {}
  for i = 1, #needles do
    local page = {}
    local last = math.min(offset + limit, #hits[i])
    for n = offset + 1, last do page[#page + 1] = hits[i][n] end
    results[i] = {
      matches = page,
      totalMatches = #hits[i],
      offset = offset,
      hasMore = last < #hits[i] or nextCursor ~= nil,
      complete = nextCursor == nil,
      nextCursor = nextCursor,
      scope = { fields = fieldList },
    }
  end
  return isList and results or results[1]
end

return M
