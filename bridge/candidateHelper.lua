-- Candidate search: find Individuals matching combined criteria (name, dates, place, spouse,
-- father, mother). Each criterion reports match / unknown / conflict and only a conflict
-- eliminates, so missing data never rules a candidate out. Calls the real fh* globals directly
-- (not sandboxed); sandbox.lua wires it through as fhBridge.findCandidates.

local M = {}

local familyHelper = require('familyHelper')
local nameMatch = require('nameMatch')
local utf8Fold = require('utf8Fold')

local DEFAULT_LIMIT = 30
local MAX_LIMIT = 100

local CRITERIA = { name = true, dates = true, place = true, spouse = true, father = true, mother = true }
local OPTIONS = { limit = true, offset = true, exactMatch = true, approximate = true, requireMatch = true }

-- Child tags of an Individual or Family that are never Facts.
local NOT_A_FACT = {
  NAME = true, SEX = true, FAMC = true, FAMS = true, HUSB = true, WIFE = true, CHIL = true,
  _FLGS = true, NOTE = true, NOTE2 = true, SOUR = true, OBJE = true, REFN = true,
  CHAN = true, _UPD = true, _CREA = true, _UID = true, RIN = true, -- record bookkeeping, not events
}

-- A whole number of sane size: rejects fractions, NaN and infinities.
local function isInteger(n)
  return type(n) == "number" and n == math.floor(n) and math.abs(n) < 1e9
end

local function validateCriteria(criteria)
  if type(criteria) ~= "table" then
    error("findCandidates: criteria must be a table like {name = \"John Smith\", place = \"Cardiff\"}")
  end
  local count = 0
  for key, value in pairs(criteria) do
    if not CRITERIA[key] then
      error("findCandidates: unknown criterion '" .. tostring(key) .. "' -- valid criteria are name, dates, place, spouse, father, mother")
    end
    count = count + 1
    if key == "dates" then
      if type(value) ~= "table" then
        error("findCandidates: dates must be a table like {from = 1900, to = 1910} (years)")
      end
      for k in pairs(value) do
        if k ~= "from" and k ~= "to" then
          error("findCandidates: dates has unknown key '" .. tostring(k) .. "' -- use from and to")
        end
      end
      if value.from == nil and value.to == nil then
        error("findCandidates: dates needs from, to, or both")
      end
      if (value.from ~= nil and not isInteger(value.from)) or (value.to ~= nil and not isInteger(value.to)) then
        error("findCandidates: dates.from and dates.to must be whole years")
      end
      if value.from and value.to and value.from > value.to then
        error("findCandidates: dates.from must not be after dates.to")
      end
    elseif nameMatch.isBlankQuery(value) then
      error("findCandidates: " .. key .. " must be a non-blank string")
    end
  end
  if count == 0 then
    error("findCandidates: give at least one criterion (name, dates, place, spouse, father, mother)")
  end
end

local function validateOptions(options)
  if options ~= nil and type(options) ~= "table" then
    error("findCandidates: options must be a table like {limit = 30, offset = 0, exactMatch = false, approximate = false, requireMatch = false}")
  end
  options = options or {}
  for key in pairs(options) do
    if not OPTIONS[key] then
      error("findCandidates: unknown option '" .. tostring(key) .. "' -- valid options are limit, offset, exactMatch, approximate, requireMatch")
    end
  end
  local limit = options.limit == nil and DEFAULT_LIMIT or options.limit
  local offset = options.offset == nil and 0 or options.offset
  if not isInteger(limit) or limit < 1 or limit > MAX_LIMIT then
    error("findCandidates: options.limit must be an integer from 1 to " .. MAX_LIMIT)
  end
  if not isInteger(offset) or offset < 0 then
    error("findCandidates: options.offset must be an integer of 0 or more")
  end
  for _, key in ipairs({ "exactMatch", "approximate", "requireMatch" }) do
    if options[key] ~= nil and type(options[key]) ~= "boolean" then
      error("findCandidates: options." .. key .. " must be a boolean")
    end
  end
  return limit, offset, options.exactMatch or false, options.approximate or false, options.requireMatch or false
end

-- The first and last year of a Date item's value (a range or period spans both), or nil when
-- the fact has no date or FH has no interpreted year for it (a phrase).
local function yearRange(fact, scratch)
  scratch:MoveTo(fact, "~.DATE")
  if scratch:IsNull() then return nil end
  local dt = fhGetValueAsDate(scratch)
  if dt == nil or dt:IsNull() then return nil end
  local pt1 = dt:GetDatePt1()
  if pt1:IsNull() then return nil end
  local y1 = pt1:GetYear()
  if not y1 or y1 == 0 then return nil end
  local y2 = y1
  local pt2 = dt:GetDatePt2()
  if not pt2:IsNull() then
    local y = pt2:GetYear()
    if y and y ~= 0 then y2 = y end
  end
  if y2 < y1 then y1, y2 = y2, y1 end
  return y1, y2
end

-- Appends the Facts directly under ownerPtr (an Individual or Family) to facts.
local function collectFacts(ownerPtr, origin, facts, scratch)
  local child = fhNewItemPtr()
  child:MoveToFirstChildItem(ownerPtr)
  while child:IsNotNull() do
    local tag = fhGetTag(child)
    if not NOT_A_FACT[tag] then
      local place = fhGetItemText(child, "~.PLAC")
      local address = fhGetItemText(child, "~.ADDR")
      local y1, y2 = yearRange(child, scratch)
      if place ~= "" or address ~= "" or y1 then
        table.insert(facts, {
          tag = tag, origin = origin, place = place, address = address,
          date = fhGetItemText(child, "~.DATE"), y1 = y1, y2 = y2,
        })
      end
    end
    child:MoveNext()
  end
end

-- true unless the Family has a spouse other than selfId whose Visibility is below "all": that
-- family's facts (a marriage date and place) describe the hidden spouse as much as this person.
local function familyIsVisible(fam, selfId)
  local member = fhNewItemPtr()
  member:MoveToFirstChildItem(fam)
  while member:IsNotNull() do
    local tag = fhGetTag(member)
    if tag == "HUSB" or tag == "WIFE" then
      local person = fhGetValueAsLink(member)
      if person and person:IsNotNull() and fhGetQualifiedRecordId(person) ~= selfId
          and familyHelper.recordVisibility(person) ~= "all" then
        return false
      end
    end
    member:MoveNext()
  end
  return true
end

-- Every dated or placed Fact of the Individual, plus those of Families they are a spouse in
-- (unless another spouse is hidden by Visibility).
local function factsOf(indiPtr, scratch)
  local facts = {}
  collectFacts(indiPtr, "individual", facts, scratch)
  local selfId = fhGetQualifiedRecordId(indiPtr)
  local link = fhNewItemPtr()
  link:MoveToFirstChildItem(indiPtr)
  while link:IsNotNull() do
    if fhGetTag(link) == "FAMS" then
      local fam = fhGetValueAsLink(link)
      if fam and fam:IsNotNull() and familyIsVisible(fam, selfId) then
        collectFacts(fam, "family", facts, scratch)
      end
    end
    link:MoveNext()
  end
  return facts
end

-- The Individuals linked from the Families the person belongs to through famTag (FAMS: as a
-- spouse; FAMC: as a child) by relTags (HUSB/WIFE), excluding the person themselves.
local function relatives(indiPtr, famTag, relTags)
  local selfId = fhGetQualifiedRecordId(indiPtr)
  local found = {}
  local link = fhNewItemPtr()
  local member = fhNewItemPtr()
  link:MoveToFirstChildItem(indiPtr)
  while link:IsNotNull() do
    if fhGetTag(link) == famTag then
      local fam = fhGetValueAsLink(link)
      if fam and fam:IsNotNull() then
        member:MoveToFirstChildItem(fam)
        while member:IsNotNull() do
          if relTags[fhGetTag(member)] then
            local person = fhGetValueAsLink(member)
            if person and person:IsNotNull() and fhGetQualifiedRecordId(person) ~= selfId then
              table.insert(found, person:Clone())
            end
          end
          member:MoveNext()
        end
      end
    end
    link:MoveNext()
  end
  return found
end

-- "unknown" when the person has no relative of that kind we may look at, "match" when one's
-- name matches the query, else "conflict". Hidden relatives are never examined.
local function relativeStatus(people, q, exactMatch, approximate)
  local examined = false
  for _, person in ipairs(people) do
    if familyHelper.recordVisibility(person) == "all" then
      examined = true
      if nameMatch.bestNameMatch(q.words, q.raw, nameMatch.namesOf(person), exactMatch, approximate) then
        return "match"
      end
    end
  end
  return examined and "conflict" or "unknown"
end

local function prepare(text)
  return { raw = text, words = nameMatch.splitWordsLower(text) }
end

-- Place criterion over the facts: status plus the facts whose place or address matched.
local function placeStatus(facts, q, exactMatch, approximate)
  local hits, anyPlace = {}, false
  for _, f in ipairs(facts) do
    if f.place ~= "" or f.address ~= "" then
      anyPlace = true
      local text = utf8Fold.lower(f.place .. " " .. f.address)
      if nameMatch.matchQuery(q.words, text, nameMatch.splitWords(text), exactMatch, approximate) then
        hits[f] = true
      end
    end
  end
  if next(hits) then return "match", hits end
  return anyPlace and "conflict" or "unknown", hits
end

local function overlaps(y1, y2, from, to)
  return (to == nil or y1 <= to) and (from == nil or y2 >= from)
end

-- Dates criterion: a dated fact overlaps the range, or the birth-to-death span does.
local function dateStatus(facts, range)
  local hits, anyDated = {}, false
  local birth, death
  for _, f in ipairs(facts) do
    if f.y1 then
      anyDated = true
      if overlaps(f.y1, f.y2, range.from, range.to) then hits[f] = true end
      if f.origin == "individual" and f.tag == "BIRT" and not birth then birth = f end
      if f.origin == "individual" and f.tag == "DEAT" and not death then death = f end
    end
  end
  local lifespan = false
  if not next(hits) and birth and death and overlaps(birth.y1, death.y2, range.from, range.to) then
    hits[birth], hits[death] = true, true
    lifespan = true
  end
  if next(hits) then return "match", hits, lifespan end
  return anyDated and "conflict" or "unknown", hits, false
end

local function describeFacts(facts, placeHits, dateHits, lifespan)
  local out = {}
  for _, f in ipairs(facts) do
    local byPlace, byDate = placeHits[f], dateHits[f]
    if byPlace or byDate then
      local hit = (byPlace and byDate) and "both" or (byPlace and "place") or (lifespan and "lifespan" or "date")
      local entry = { tag = f.tag, origin = f.origin, hit = hit }
      if f.date ~= "" then entry.date = f.date end
      if f.place ~= "" then entry.place = f.place end
      if f.address ~= "" then entry.address = f.address end
      table.insert(out, entry)
    end
  end
  return out
end

-- Orders candidates: name match quality first (kind, exact words, edit distance: not mere
-- length difference), then more criteria at "match" rather than "unknown", then name length
-- closest to the query, then record order.
local function better(a, b)
  local an, bn = a.name, b.name
  if an and bn then
    if an.kind ~= bn.kind then return nameMatch.KIND_RANK[an.kind] < nameMatch.KIND_RANK[bn.kind] end
    if an.exactCount ~= bn.exactCount then return an.exactCount > bn.exactCount end
    if an.editTotal ~= bn.editTotal then return an.editTotal < bn.editTotal end
  end
  if a.matchCount ~= b.matchCount then return a.matchCount > b.matchCount end
  if an and bn and an.lengthDelta ~= bn.lengthDelta then return an.lengthDelta < bn.lengthDelta end
  return a.walkIndex < b.walkIndex
end

-- fhBridge.findCandidates(criteria, options)
-- criteria: {name, dates = {from, to}, place, spouse, father, mother}, all optional, at least one
-- required. name/spouse/father/mother use findByNames' word-set rules (any NAME on the person);
-- place matches the place and address text of any fact on the person or on a Family they are a
-- spouse in; dates (whole years, inclusive) match a dated fact overlapping the range or a
-- birth-to-death span overlapping it. options: limit (1-100, default 30), offset, exactMatch,
-- approximate -- whole-call scope, as for findByNames -- and requireMatch (default false): drop
-- people whose every criterion is "unknown", so a place-only or dates-only search does not list
-- everyone with no recorded place or date.
--
-- Each criterion is "match", "unknown" (no data to judge by) or "conflict" (data present, does
-- not match); a conflict eliminates the person, unknown never does. Place or dates given: people
-- below "all" Visibility are skipped entirely (criteria could otherwise confirm hidden data);
-- name alone behaves as findByNames does.
--
-- Returns {matches, totalMatches, offset, hasMore, conflicts}: conflicts counts the people each
-- criterion eliminated; criteria are judged in the order name, spouse, father, mother, place,
-- dates and a person is counted once, under the first that conflicts. Each visible match is the usual descriptor plus lifeDates, criteria (the
-- status of each criterion given), matchedName and matchKind (name given), and matchedFacts
-- ({tag, origin, hit, date, place, address}; hit is "place", "date", "both" or "lifespan").
function M.findCandidates(criteria, options)
  validateCriteria(criteria)
  local limit, offset, exactMatch, approximate, requireMatch = validateOptions(options)

  local nameQ = criteria.name and prepare(criteria.name)
  local placeQ = criteria.place and prepare(criteria.place)
  local spouseQ = criteria.spouse and prepare(criteria.spouse)
  local fatherQ = criteria.father and prepare(criteria.father)
  local motherQ = criteria.mother and prepare(criteria.mother)
  local range = criteria.dates
  local criteriaCount = 0
  for _ in pairs(criteria) do criteriaCount = criteriaCount + 1 end
  local nameOnly = criteria.name ~= nil and criteriaCount == 1

  local results, conflicts = {}, {}
  local scratch = fhNewItemPtr()
  local ptr = fhNewItemPtr()
  ptr:MoveToFirstRecord("INDI")
  local walkIndex = 0
  while ptr:IsNotNull() do
    walkIndex = walkIndex + 1
    local level = familyHelper.recordVisibility(ptr)
    if nameOnly or level == "all" then
      local status, nameBest = {}, nil
      local eliminated = false
      local function judge(key, value)
        status[key] = value
        if value == "conflict" then
          conflicts[key] = (conflicts[key] or 0) + 1
          eliminated = true
        end
      end

      if nameQ then
        nameBest = nameMatch.bestNameMatch(nameQ.words, nameQ.raw, nameMatch.namesOf(ptr), exactMatch, approximate)
        judge("name", nameBest and "match" or "conflict")
      end
      if not eliminated and spouseQ then
        judge("spouse", relativeStatus(relatives(ptr, "FAMS", { HUSB = true, WIFE = true }), spouseQ, exactMatch, approximate))
      end
      if not eliminated and fatherQ then
        judge("father", relativeStatus(relatives(ptr, "FAMC", { HUSB = true }), fatherQ, exactMatch, approximate))
      end
      if not eliminated and motherQ then
        judge("mother", relativeStatus(relatives(ptr, "FAMC", { WIFE = true }), motherQ, exactMatch, approximate))
      end

      local placeHits, dateHits, lifespan, facts = {}, {}, false, nil
      if not eliminated and (placeQ or range) then
        facts = factsOf(ptr, scratch)
        if placeQ then
          local st, hits = placeStatus(facts, placeQ, exactMatch, approximate)
          placeHits = hits
          judge("place", st)
        end
        if range and not eliminated then
          local st, hits, span = dateStatus(facts, range)
          dateHits, lifespan = hits, span
          judge("dates", st)
        end
      end

      local matchCount = 0
      for _, v in pairs(status) do
        if v == "match" then matchCount = matchCount + 1 end
      end
      if requireMatch and matchCount == 0 then eliminated = true end

      if not eliminated then
        local descriptor = familyHelper.indiDescriptor(ptr)
        if level == "all" then
          descriptor.lifeDates = familyHelper.lifeDatesFor(ptr)
          descriptor.criteria = status
          if nameBest then
            descriptor.matchedName = { text = nameBest.name.text, alternative = nameBest.name.alternative }
            if approximate then descriptor.matchKind = nameBest.kind end
          end
          if facts then
            local shown = describeFacts(facts, placeHits, dateHits, lifespan)
            if #shown > 0 then descriptor.matchedFacts = shown end
          end
        end
        table.insert(results, { descriptor = descriptor, name = nameBest, matchCount = matchCount, walkIndex = walkIndex })
      end
    end
    ptr:MoveNext()
  end

  table.sort(results, better)
  local totalMatches = #results
  local matches = {}
  local last = math.min(offset + limit, totalMatches)
  for i = offset + 1, last do
    matches[#matches + 1] = results[i].descriptor
  end
  return { matches = matches, totalMatches = totalMatches, offset = offset, hasMore = last < totalMatches, conflicts = conflicts }
end

return M
