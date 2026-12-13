-- fhBridge.findExistingSources: "does this source already exist, and where is it cited?".
-- Read-only; wired into both access modes.

local util = require('discoveryUtil')
local familyHelper = require('familyHelper')
local sourceHelper = require('sourceHelper')

local M = {}

local eachRecord, childText = util.eachRecord, util.childText

-- One entry {ptr, owner} per visible citation of source: the citation and its owning record.
-- Citations owned by a hidden record are not listed; their number is returned second. What a
-- caller reports about each entry is built by describeCitations, only for sources that match.
local function citationsOf(sourPtr)
  local entries, omitted = {}, 0
  for _, citPtr in ipairs(fhGetRecordLinks(sourPtr)) do
    if fhGetTag(citPtr) == "SOUR" then
      local owner = fhNewItemPtr()
      owner:MoveToRecordItem(citPtr)
      if familyHelper.recordVisible(owner) then
        entries[#entries + 1] = { ptr = citPtr:Clone(), owner = owner }
      else
        omitted = omitted + 1
      end
    end
  end
  return entries, omitted
end

-- {owner = {tag, qualifiedId, text}, fact, page} per entry: the owning record, the fact it sits
-- on (the record's direct child the citation hangs under; nil for a whole-record citation) and
-- its page.
local function describeCitations(entries)
  local out = {}
  for _, e in ipairs(entries) do
    local ancestors = util.ancestorTags(e.ptr, e.owner)
    out[#out + 1] = {
      owner = { tag = fhGetTag(e.owner), qualifiedId = fhGetQualifiedRecordId(e.owner), text = fhGetDisplayText(e.owner) },
      fact = ancestors[#ancestors],
      page = childText(e.ptr, "PAGE"),
    }
  end
  return out
end

local function sortedFields(fields)
  local codes = {}
  for code in pairs(fields) do codes[#codes + 1] = code end
  table.sort(codes)
  return codes
end

local function repositoryName(sourPtr)
  local link = fhNewItemPtr()
  link:MoveTo(sourPtr, "~.REPO")
  local repo = link:IsNotNull() and fhGetValueAsLink(link)
  if not repo or repo:IsNull() then return nil end
  return childText(repo, "NAME") or fhGetDisplayText(repo)
end

-- Where in the source the matcher hits: its title, populated template fields, repository
-- name and its citations' template fields, as {field, value} in that order.
local function matchesOf(sourPtr, title, repository, citations, matches)
  local hits = {}
  if matches(title) then hits[#hits + 1] = { field = "title", value = title } end
  local fields = sourceHelper.getPopulatedTemplateFields(sourPtr)
  for _, code in ipairs(sortedFields(fields)) do
    if matches(tostring(fields[code])) then hits[#hits + 1] = { field = code, value = fields[code] } end
  end
  if repository and matches(repository) then hits[#hits + 1] = { field = "repository", value = repository } end
  for _, citation in ipairs(citations) do
    local citationFields = sourceHelper.getCitationTemplateFields(citation.ptr, sourPtr)
    for _, code in ipairs(sortedFields(citationFields)) do
      if matches(tostring(citationFields[code])) then
        hits[#hits + 1] = { field = "citation " .. code, value = citationFields[code] }
      end
    end
  end
  return hits
end

-- Validates options.cursor ({tag, id} as returned in nextCursor).
local function validatedCursor(options)
  local cursor = options.cursor
  if cursor == nil then return nil end
  if type(cursor) ~= "table" or cursor.tag ~= "SOUR" or type(cursor.id) ~= "number" or cursor.id % 1 ~= 0 then
    error("findExistingSources: options.cursor must be the nextCursor of an earlier findExistingSources call", 0)
  end
  return { tag = "SOUR", id = cursor.id }
end

-- findExistingSources(query, options)
-- query: a literal phrase (>= 3 characters), case-insensitive, also compared with letters and
-- digits only so reference/URL punctuation does not matter. nil is allowed when
-- options.citedBy is given.
-- options: {limit = 30 (1..100), offset = 0, citedBy = qualified id of a person or family;
-- only sources cited by that record or its facts, cursor = a nextCursor from an earlier call}.
--
-- A call stops before the next source once it has offset + limit hits, or after about 12 s, and
-- then reports complete = false with a nextCursor ({tag, id}, the first source not yet
-- searched). To page, call again with options.cursor = nextCursor (same query and citedBy);
-- offset must then be 0, and offset without a cursor skips hits from the project start.
-- totalMatches counts this call's hits.
--
-- Returns {matches, totalMatches, offset, hasMore, complete, nextCursor?}; each match is
-- {qualifiedId, title, repository, matchedOn = {{field, value}}, citations = {{owner, fact, page}},
-- omittedCitations}. Citations owned by a hidden record are omitted and counted. While
-- nextCursor is set, hasMore is true.
function M.findExistingSources(query, options)
  options = util.requireOptionsTable("findExistingSources", options, '{limit = 30, offset = 0, citedBy = "I5"}', { "limit", "offset", "citedBy", "cursor" })
  local limit = util.integerOption("findExistingSources", options, "limit", util.DEFAULT_LIMIT, 1, util.MAX_LIMIT)
  local offset = util.integerOption("findExistingSources", options, "offset", 0, 0)
  local citedBy = options.citedBy
  local cursor = validatedCursor(options)
  if cursor and offset > 0 then
    error("findExistingSources: use offset 0 with options.cursor -- nextCursor already starts after the last hit returned", 0)
  end
  if query == nil and citedBy == nil then
    error("findExistingSources: give a query phrase, options.citedBy, or both", 0)
  end
  local matches = query ~= nil and util.matcherFor(util.validatedQuery("findExistingSources", query)) or nil

  local citedByPtr
  if citedBy ~= nil then
    local ok, resolved = pcall(familyHelper.resolvePointer, citedBy)
    if not ok then error("findExistingSources: options.citedBy " .. tostring(citedBy) .. ": " .. tostring(resolved), 0) end
    citedByPtr = resolved
  end

  -- A source's citations are listed only when matching or citedBy needs them, and a hit's
  -- citation details are built only for the returned page: listing a source's citations is
  -- the dominant cost of a walk.
  local citedById = citedByPtr and fhGetQualifiedRecordId(citedByPtr)
  local hits = {}
  local timeUp = util.newShouldStop()
  local nextCursor = eachRecord("SOUR", function(sour)
    local needCitations = citedByPtr ~= nil or (matches ~= nil and sourceHelper.hasCitationTemplateFields(sour))
    local citations, omitted
    if needCitations then
      citations, omitted = citationsOf(sour)
      if citedByPtr then
        if not familyHelper.recordVisible(citedByPtr) then return end
        local cited = false
        for _, c in ipairs(citations) do
          if fhGetQualifiedRecordId(c.owner) == citedById then cited = true end
        end
        if not cited then return end
      end
    end
    local title = fhGetDisplayText(sour)
    local repository = repositoryName(sour)
    local matchedOn = {}
    if matches then
      matchedOn = matchesOf(sour, title, repository, citations or {}, matches)
      if #matchedOn == 0 then return end
    end
    hits[#hits + 1] = {
      ptr = sour:Clone(),
      qualifiedId = fhGetQualifiedRecordId(sour),
      title = title,
      repository = repository,
      matchedOn = matchedOn,
      citations = citations,
      omitted = omitted,
    }
  end, { cursor = cursor, shouldStop = function() return #hits >= offset + limit or timeUp() end })
  local result = util.page(hits, limit, offset)
  for i, hit in ipairs(result.matches) do
    local citations, omitted = hit.citations, hit.omitted
    if not citations then citations, omitted = citationsOf(hit.ptr) end
    result.matches[i] = {
      qualifiedId = hit.qualifiedId,
      title = hit.title,
      repository = hit.repository,
      matchedOn = hit.matchedOn,
      citations = describeCitations(citations),
      omittedCitations = omitted,
    }
  end
  result.hasMore = nextCursor ~= nil
  result.complete = nextCursor == nil
  result.nextCursor = nextCursor
  return result
end

return M
