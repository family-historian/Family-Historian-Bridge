-- fhBridge.findExistingSources: "does this source already exist, and where is it cited?".
-- Read-only; wired into both access modes.

local util = require('discoveryUtil')
local familyHelper = require('familyHelper')
local sourceHelper = require('sourceHelper')

local M = {}

local eachRecord, childText = util.eachRecord, util.childText

-- One entry per visible citation of source: the owning record, the fact it sits on (the
-- record's direct child the citation hangs under; nil for a whole-record citation) and its
-- page. Citations owned by a hidden record are not listed; their number is returned second.
local function citationsOf(sourPtr)
  local entries, omitted = {}, 0
  for _, citPtr in ipairs(fhGetRecordLinks(sourPtr)) do
    local owner = fhNewItemPtr()
    owner:MoveToRecordItem(citPtr)
    if fhGetTag(citPtr) ~= "SOUR" then
      -- not a citation (e.g. an OBJE link): skip
    elseif not familyHelper.recordVisible(owner) then
      omitted = omitted + 1
    else
      local ancestors = util.ancestorTags(citPtr, owner)
      entries[#entries + 1] = {
        ptr = citPtr:Clone(),
        owner = { tag = fhGetTag(owner), qualifiedId = fhGetQualifiedRecordId(owner), text = fhGetDisplayText(owner) },
        fact = ancestors[#ancestors],
        page = childText(citPtr, "PAGE"),
      }
    end
  end
  return entries, omitted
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

local function publicCitations(entries)
  local out = {}
  for _, e in ipairs(entries) do out[#out + 1] = { owner = e.owner, fact = e.fact, page = e.page } end
  return out
end

-- findExistingSources(query, options)
-- query: a literal phrase (>= 3 characters), case-insensitive, also compared with letters and
-- digits only so reference/URL punctuation does not matter. nil is allowed when
-- options.citedBy is given.
-- options: {limit = 30 (1..100), offset = 0, citedBy = qualified id of a person or family;
-- only sources cited by that record or its facts}.
-- Returns {matches, totalMatches, offset, hasMore}; each match is {qualifiedId, title,
-- repository, matchedOn = {{field, value}}, citations = {{owner, fact, page}},
-- omittedCitations}. Citations owned by a hidden record are omitted and counted.
function M.findExistingSources(query, options)
  options = util.requireOptionsTable("findExistingSources", options, '{limit = 30, offset = 0, citedBy = "I5"}', { "limit", "offset", "citedBy" })
  local limit = util.integerOption("findExistingSources", options, "limit", util.DEFAULT_LIMIT, 1, util.MAX_LIMIT)
  local offset = util.integerOption("findExistingSources", options, "offset", 0, 0)
  local citedBy = options.citedBy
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

  local hits = {}
  eachRecord("SOUR", function(sour)
    local title = fhGetDisplayText(sour)
    local citations, omitted = citationsOf(sour)
    if citedByPtr then
      if not familyHelper.recordVisible(citedByPtr) then return end
      local cited = false
      for _, c in ipairs(citations) do
        if c.owner.qualifiedId == fhGetQualifiedRecordId(citedByPtr) then cited = true end
      end
      if not cited then return end
    end
    local repository = repositoryName(sour)
    local matchedOn = {}
    if matches then
      matchedOn = matchesOf(sour, title, repository, citations, matches)
      if #matchedOn == 0 then return end
    end
    hits[#hits + 1] = {
      qualifiedId = fhGetQualifiedRecordId(sour),
      title = title,
      repository = repository,
      matchedOn = matchedOn,
      citations = publicCitations(citations),
      omittedCitations = omitted,
    }
  end)
  return util.page(hits, limit, offset)
end

return M
