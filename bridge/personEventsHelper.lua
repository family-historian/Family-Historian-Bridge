-- Person-centred view of recorded events. Calls the real fh* globals directly (not
-- sandboxed); sandbox.lua wires it through as fhBridge.getPersonEvents.

local M = {}

local familyHelper = require('familyHelper')
local sourceHelper = require('sourceHelper')

-- opts key -> fhIndGetFactList parameter, in call order, with each flag's default.
local OPTION_FLAGS = {
  { key = "witness", default = true },
  { key = "timeline", default = false },
  { key = "timelinePrefsOnly", default = false },
  { key = "narrative", default = false },
  { key = "resolveExclusions", default = false },
  { key = "excludePrivate", default = false },
  { key = "excludeRejected", default = true },
}

local OPTION_NAMES = {}
local KNOWN_OPTIONS = {}
for _, flag in ipairs(OPTION_FLAGS) do
  table.insert(OPTION_NAMES, flag.key)
  KNOWN_OPTIONS[flag.key] = true
end

local function factListFlags(opts)
  opts = opts or {}
  for key in pairs(opts) do
    if not KNOWN_OPTIONS[key] then
      error("getPersonEvents: unknown option '" .. tostring(key) .. "' -- valid options are " ..
        table.concat(OPTION_NAMES, ", "))
    end
  end
  local flags = {}
  for i, flag in ipairs(OPTION_FLAGS) do
    local value = opts[flag.key]
    if value == nil then
      value = flag.default
    elseif type(value) ~= "boolean" then
      error("getPersonEvents: option '" .. flag.key .. "' must be true or false, got " .. type(value))
    end
    flags[i] = value
  end
  return flags
end

local function childrenWithTag(ptr, tag)
  local found = {}
  local child = fhNewItemPtr()
  child:MoveToFirstChildItem(ptr)
  while child:IsNotNull() do
    if fhGetTag(child) == tag then
      table.insert(found, child:Clone())
    end
    child:MoveNext()
  end
  return found
end

-- Calls visit(linkItem, targetPtr) for each child of ptr tagged tag whose link resolves.
local function eachLinkedTarget(ptr, tag, visit)
  for _, link in ipairs(childrenWithTag(ptr, tag)) do
    local target = fhGetValueAsLink(link)
    if target and target:IsNotNull() then
      visit(link, target)
    end
  end
end

local function recordOf(ptr)
  local record = fhNewItemPtr()
  record:MoveToRecordItem(ptr)
  return record
end

local function personDescriptor(ptr)
  return { id = fhGetRecordId(ptr), qualifiedId = fhGetQualifiedRecordId(ptr), text = fhGetDisplayText(ptr) }
end

-- The people a fact is about: the owning Individual, or both spouses of the owning Family.
local function principalsOf(owner)
  if fhGetTag(owner) == "INDI" then
    return { owner:Clone() }
  end
  local principals = {}
  for _, tag in ipairs({ "HUSB", "WIFE" }) do
    eachLinkedTarget(owner, tag, function(_, target) table.insert(principals, target) end)
  end
  return principals
end

local function isSpouseOf(familyPtr, personQualifiedId)
  for _, principal in ipairs(principalsOf(familyPtr)) do
    if fhGetQualifiedRecordId(principal) == personQualifiedId then
      return true
    end
  end
  return false
end

-- { text, privateTextRemoved? } for a rich-text field, Private sections removed while restricted.
local function noteEntry(field)
  local text, removed = familyHelper.visiblePlainText(fhGetValueAsRichText(field))
  return { text = text, privateTextRemoved = removed or nil }
end

local function noteTexts(ptr)
  local notes = {}
  for _, note in ipairs(childrenWithTag(ptr, "NOTE2")) do
    table.insert(notes, noteEntry(note))
  end
  eachLinkedTarget(ptr, "NOTE", function(_, record)
    local text = fhNewItemPtr()
    text:MoveTo(record, "~.TEXT")
    local entry = text:IsNotNull() and noteEntry(text) or { text = "" }
    entry.qualifiedId = fhGetQualifiedRecordId(record)
    table.insert(notes, entry)
  end)
  return notes
end

local function citationsOf(fact)
  local citations = {}
  eachLinkedTarget(fact, "SOUR", function(link, source)
    local citation = {
      qualifiedId = fhGetQualifiedRecordId(source),
      title = fhGetDisplayText(source),
      page = fhGetItemText(link, "~.PAGE"),
    }
    local fields = sourceHelper.getCitationTemplateFields(link, source)
    if next(fields) then
      citation.fields = fields
    end
    table.insert(citations, citation)
  end)
  return citations
end

local function mediaOf(fact)
  local media = {}
  eachLinkedTarget(fact, "OBJE", function(_, item)
    table.insert(media, { qualifiedId = fhGetQualifiedRecordId(item), name = fhGetDisplayText(item) })
  end)
  return media
end

-- 1-based position of item among parent's children with the same tag, or nil.
local function positionAmongSameTag(parent, item)
  for position, child in ipairs(childrenWithTag(parent, fhGetTag(item))) do
    if child:IsSame(item) then
      return position
    end
  end
  return nil
end

-- The text a locator re-checks before trusting its index.
local function factFingerprint(fact)
  return {
    date = fhGetItemText(fact, "~.DATE"),
    place = fhGetItemText(fact, "~.PLAC"),
    value = fhGetValueAsText(fact),
  }
end

local FINGERPRINT_KEYS = { "date", "place", "value" }

-- Locator for a fact (and, for a witness entry, the person's _SHAR link on it); nil when
-- the fact can't be found among its owner's children.
local function locatorFor(fact, owner, witnessLink)
  local index = positionAmongSameTag(owner, fact)
  if not index then
    return nil
  end
  local locator = { owner = fhGetQualifiedRecordId(owner), tag = fhGetTag(fact), index = index, match = factFingerprint(fact) }
  if witnessLink then
    local witnessIndex = positionAmongSameTag(fact, witnessLink)
    if not witnessIndex then
      return nil
    end
    locator.witness = { index = witnessIndex, role = fhGetItemText(witnessLink, "~.ROLE") }
  end
  return locator
end

M.locatorFor = locatorFor

-- "own", "family" or "witness" for a fact-list item, "timeline" for a close relative's fact
-- when includeTimeline, else nil (the item is not part of this person's involvement).
local function classifyInvolvement(witnessLink, owner, subjectId, includeTimeline)
  if witnessLink then
    return "witness"
  elseif fhGetQualifiedRecordId(owner) == subjectId then
    return "own"
  elseif fhGetTag(owner) == "FAM" and isSpouseOf(owner, subjectId) then
    return "family"
  end
  return includeTimeline and "timeline" or nil
end

-- Describes one fact-list item for subjectId, or returns nil when it is not part of the
-- person's involvement, or nil, "hidden" when visibility hides it entirely. Hidden means:
-- an Excluded principal hides the whole entry; a Name Only principal on a witnessed or
-- timeline fact leaves involvement, role and names with no fact detail. The subject's own
-- and family facts keep their detail even when a spouse is Name Only.
local function describeEntry(item, subjectId, includeTimeline)
  if fhGetTag(item) == "_SHAN" then
    return nil
  end
  local witnessLink = fhGetTag(item) == "_SHAR" and item or nil
  local fact = item
  if witnessLink then
    fact = fhNewItemPtr()
    fact:MoveToParentItem(witnessLink)
  end
  local owner = recordOf(fact)

  local involvement = classifyInvolvement(witnessLink, owner, subjectId, includeTimeline)
  if not involvement then
    return nil
  end

  local principals = principalsOf(owner)
  local detailVisible = true
  local anyRestricted = false
  for _, principal in ipairs(principals) do
    local level = familyHelper.recordVisibility(principal)
    if level == "exclude" then
      return nil, "hidden"
    elseif level == "nameOnly" then
      anyRestricted = true
      if involvement == "witness" or involvement == "timeline" then
        detailVisible = false
      end
    end
  end

  local entry = { involvement = involvement, owner = fhGetQualifiedRecordId(owner), principals = {} }
  for i, principal in ipairs(principals) do
    entry.principals[i] = personDescriptor(principal)
  end
  if witnessLink then
    entry.role = fhGetItemText(witnessLink, "~.ROLE")
  end
  if not detailVisible then
    entry.detailWithheld = true
    return entry
  end

  entry.tag = fhGetTag(fact)
  if not anyRestricted then
    entry.locator = locatorFor(fact, owner, witnessLink)
  end
  entry.text = fhGetDisplayText(fact)
  entry.date = fhGetItemText(fact, "~.DATE")
  entry.place = fhGetItemText(fact, "~.PLAC")
  entry.notes = noteTexts(fact)
  entry.citations = citationsOf(fact)
  entry.media = mediaOf(fact)
  if witnessLink then
    entry.participantNotes = noteTexts(witnessLink)
  end
  return entry
end

-- personEventsHelper.getPersonEvents(ptrIndividual, opts)
-- ptrIndividual: live pointer or qualified id string for an Individual record. Returns, in
-- chronological order, one entry per event the person is recorded as involved in:
-- involvement "own" (a Fact on their record), "family" (a Fact on a Family they are a
-- spouse of), "timeline" (a close relative's Fact, opts.timeline only) or "witness" (a
-- linked participant on a Shared Fact owned by someone else, with its ROLE).
--
-- An entry is { involvement, owner (qualified id of the owning record), principals (each
-- { id, qualifiedId, text }), role (witness only), tag, text, date, place, notes,
-- citations, media, participantNotes (witness only) }. A free-text witness and a name in a
-- note are never matched to the person. A fact has no id of its own, so an entry names the
-- record that owns it (owner) and carries a locator (see getFactByLocator); the locator is
-- left off when a principal is Name Only. citations[i].fields holds the citation-specific
-- template fields populated on that citation.
--
-- Returns { entries, scope }. scope echoes what shaped the list: options (the resolved opts,
-- e.g. excludeRejected = true means rejected facts are not listed), subjectNameOnly (true:
-- entries is empty because the person is Name Only), hiddenEntries (count of facts left
-- out because a principal is Excluded -- a count only, no detail) and detailWithheldEntries
-- (count of entries kept with involvement/role/names only, each flagged detailWithheld).
--
-- opts (all optional booleans) pass straight to fhIndGetFactList: witness (true),
-- timeline (false), timelinePrefsOnly (false), narrative (false), resolveExclusions
-- (false), excludePrivate (false), excludeRejected (true). Unknown options raise.
--
-- Visibility: an Excluded subject raises; a Name Only subject has no events; a fact with
-- an Excluded principal is left out; a witnessed or timeline fact whose principal is Name
-- Only keeps involvement, role, owner and names and drops everything else. Order is
-- fhIndGetFactList's own (chronological).
function M.getPersonEvents(ptrIndividual, opts)
  ptrIndividual = familyHelper.resolvePointer(ptrIndividual)
  local problem = familyHelper.pointerProblem(ptrIndividual)
  if problem then
    error("getPersonEvents: ptrIndividual must point to an Individual record" .. problem)
  end
  if fhGetTag(ptrIndividual) ~= "INDI" then
    error("getPersonEvents: ptrIndividual must point to an Individual record, got a '" ..
      tostring(fhGetTag(ptrIndividual)) .. "' item")
  end
  local flags = factListFlags(opts)

  local scope = { options = {}, subjectNameOnly = false, hiddenEntries = 0, detailWithheldEntries = 0 }
  for i, flag in ipairs(OPTION_FLAGS) do
    scope.options[flag.key] = flags[i]
  end

  local level = familyHelper.recordVisibility(ptrIndividual)
  if level == "exclude" then
    error("getPersonEvents: this Individual is hidden completely by the Session's Privacy settings. Don't retrieve this person's data by another route.")
  elseif level == "nameOnly" then
    scope.subjectNameOnly = true
    return { entries = {}, scope = scope }
  end

  local subjectId = fhGetQualifiedRecordId(ptrIndividual)
  local entries = {}
  for _, item in ipairs(fhIndGetFactList(ptrIndividual, table.unpack(flags))) do
    local entry, why = describeEntry(item, subjectId, flags[2])
    if entry then
      table.insert(entries, entry)
      if entry.detailWithheld then
        scope.detailWithheldEntries = scope.detailWithheldEntries + 1
      end
    elseif why == "hidden" then
      scope.hiddenEntries = scope.hiddenEntries + 1
    end
  end
  return { entries = entries, scope = scope }
end

-- personEventsHelper.getFactByLocator(locator)
-- locator: an entry's locator from getPersonEvents -- { owner, tag, index, match = {date,
-- place, value}, witness = {index, role} (witness entries only) }. Goes straight to the
-- index-th child of owner with that tag (no search), then raises unless its DATE, PLAC and
-- value text equal match (and the witness link's ROLE equals witness.role), so a record
-- edited since the listing fails loudly rather than returning the wrong fact.
--
-- Returns a pointer on the fact, plus the person's witness link pointer when
-- locator.witness is set. Read-only. Raises if any principal of the owner is Excluded or
-- Name Only.
function M.getFactByLocator(locator)
  if type(locator) ~= "table" then
    error("getFactByLocator: locator must be a table, as returned on a getPersonEvents entry")
  end
  if type(locator.owner) ~= "string" or type(locator.tag) ~= "string" or locator.tag == "" then
    error("getFactByLocator: locator needs string owner and tag")
  end
  if math.type(locator.index) ~= "integer" or locator.index < 1 then
    error("getFactByLocator: locator.index must be a positive integer")
  end
  if type(locator.match) ~= "table" then
    error("getFactByLocator: locator.match must be a table")
  end
  for _, key in ipairs(FINGERPRINT_KEYS) do
    if type(locator.match[key]) ~= "string" then
      error("getFactByLocator: locator.match." .. key .. " must be a string")
    end
  end
  if locator.witness ~= nil and (type(locator.witness) ~= "table" or math.type(locator.witness.index) ~= "integer"
      or locator.witness.index < 1 or type(locator.witness.role) ~= "string") then
    error("getFactByLocator: locator.witness must be { index (positive integer), role (string) }")
  end

  local owner = familyHelper.resolvePointer(locator.owner)
  local problem = familyHelper.pointerProblem(owner)
  if problem then
    error("getFactByLocator: owner '" .. locator.owner .. "' is not a record" .. problem)
  end
  local ownerTag = fhGetTag(owner)
  if ownerTag ~= "INDI" and ownerTag ~= "FAM" then
    error("getFactByLocator: owner must be an Individual or Family record, got a '" .. tostring(ownerTag) .. "'")
  end
  for _, principal in ipairs(principalsOf(owner)) do
    if familyHelper.recordVisibility(principal) ~= "all" then
      error("getFactByLocator: this fact's details are hidden by the Session's Privacy settings. Don't retrieve them by another route.")
    end
  end

  local label = locator.tag .. " #" .. locator.index .. " on " .. locator.owner
  local fact = childrenWithTag(owner, locator.tag)[locator.index]
  if not fact then
    error("getFactByLocator: " .. label .. " does not exist -- the record has changed since the locator was issued")
  end
  local actual = factFingerprint(fact)
  for _, key in ipairs(FINGERPRINT_KEYS) do
    if actual[key] ~= locator.match[key] then
      error("getFactByLocator: " .. label .. " no longer matches the locator (" .. key .. " is '" ..
        actual[key] .. "', expected '" .. locator.match[key] .. "') -- the record has changed since the locator was issued")
    end
  end
  if not locator.witness then
    return fact
  end

  local link = childrenWithTag(fact, "_SHAR")[locator.witness.index]
  if not link or fhGetItemText(link, "~.ROLE") ~= locator.witness.role then
    error("getFactByLocator: witness #" .. locator.witness.index .. " on " .. label ..
      " no longer matches the locator -- the record has changed since the locator was issued")
  end
  local witness = fhGetValueAsLink(link)
  if witness and witness:IsNotNull() and familyHelper.recordVisibility(witness) ~= "all" then
    error("getFactByLocator: this witness is hidden by the Session's Privacy settings. Don't retrieve their details by another route.")
  end
  return fact, link
end

return M
