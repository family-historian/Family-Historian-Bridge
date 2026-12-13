-- Standalone tests for textSearchHelper.lua. Run with: lua bridge/tests/textSearchHelper.test.lua
-- No FH/socket dependency. Fakes only what textSearchHelper touches: an in-memory record/item
-- tree (nodes with tag, children, parent, value, valueType, display, plainText), the item
-- pointer methods (MoveNextSpecial included) and the fh* globals it calls.

package.path = package.path .. ';' .. arg[0]:match("(.*[/\\])") .. '../?.lua'
  .. ';' .. arg[0]:match("(.*[/\\])") .. '?.lua'

local t = require('testHelpers').new()
local check, contains = t.check, t.contains

local recordsByTag
local nextId

local function resetTree()
  recordsByTag = {}
  nextId = 1
end

local QUALIFIED_ID_PREFIX = { INDI = "I", FAM = "F", SOUR = "S", OBJE = "O", NOTE = "N", _RNOT = "E", REPO = "R", _PLAC = "P" }

local PtrMethods = {}
PtrMethods.__index = PtrMethods

local function newPtr()
  return setmetatable({ node = nil, list = nil, index = nil }, PtrMethods)
end

local function ptrFor(node)
  local ptr = newPtr()
  ptr.node = node
  return ptr
end

function PtrMethods:IsNull() return self.node == nil end
function PtrMethods:IsNotNull() return self.node ~= nil end

function PtrMethods:MoveToFirstRecord(tag)
  self.list = recordsByTag[tag] or {}
  self.index = 1
  self.node = self.list[1]
end

function PtrMethods:MoveToRecordById(tag, id)
  self.list, self.index, self.node = recordsByTag[tag] or {}, nil, nil
  for i, record in ipairs(self.list) do
    if record.id == id then self.index, self.node = i, record end
  end
end

function PtrMethods:MoveTo(parentPtr, dataReference)
  local tag = dataReference:match("^~%.(.+)$")
  assert(tag, "fake MoveTo only supports '~.TAG' data references, got: " .. tostring(dataReference))
  local node = parentPtr.node
  self.node, self.list, self.index = nil, nil, nil
  for part in tag:gmatch("[^.]+") do
    local found
    for _, child in ipairs((node and node.children) or {}) do
      if child.tag == part then found = child break end
    end
    node = found
  end
  self.node = node
end

function PtrMethods:MoveToRecordItem(ptrRef)
  local node = ptrRef.node
  while node and node.parent do node = node.parent end
  self.node, self.list, self.index = node, nil, nil
end

function PtrMethods:MoveToParentItem(ptrRef)
  self.node = ptrRef.node and ptrRef.node.parent
  self.list, self.index = nil, nil
end

function PtrMethods:MoveToFirstChildItem(parentPtr)
  local children = (parentPtr.node and parentPtr.node.children) or {}
  self.list, self.index, self.node = children, 1, children[1]
end

function PtrMethods:MoveNext()
  if not self.list then self.node = nil return end
  self.index = self.index + 1
  self.node = self.list[self.index]
end

-- Depth first through one record type's records and fields, as FH documents MoveNextSpecial.
function PtrMethods:MoveNextSpecial()
  local node = self.node
  if not node then return end
  if node.children and #node.children > 0 then
    self.list, self.index, self.node = node.children, 1, node.children[1]
    return
  end
  while node do
    local list = node.parent and node.parent.children or recordsByTag[node.tag]
    for i, sibling in ipairs(list) do
      if sibling == node and list[i + 1] then
        self.list, self.index, self.node = list, i + 1, list[i + 1]
        return
      end
    end
    node = node.parent
  end
  self.node, self.list, self.index = nil, nil, nil
end

function PtrMethods:IsSame(other) return self.node ~= nil and self.node == other.node end

function PtrMethods:Clone()
  local copy = newPtr()
  copy.list, copy.index, copy.node = self.list, self.index, self.node
  return copy
end

fhNewItemPtr = newPtr
fhGetTag = function(ptr) return ptr.node and ptr.node.tag end
fhHasParentItem = function(ptr) return ptr.node ~= nil and ptr.node.parent ~= nil end
fhGetRecordId = function(ptr) return ptr.node and ptr.node.id end
fhGetQualifiedRecordId = function(ptr)
  local node = ptr.node
  if not node or not node.id then return "" end
  return (QUALIFIED_ID_PREFIX[node.tag] or "?") .. tostring(node.id)
end
fhGetValueAsLink = function(ptr)
  local node = ptr.node
  if not node or node.valueType ~= "link" then return newPtr() end
  return ptrFor(node.value)
end
fhGetDisplayText = function(ptr)
  local node = ptr.node
  if not node then return "" end
  if node.display then return node.display end
  return type(node.value) == "string" and node.value or ""
end
-- A rich text node's raw text keeps its [[private]] spans, as FH's does.
fhGetValueAsText = function(ptr)
  local node = ptr.node
  if node and node.valueType == "richtext" then return node.plainText or "" end
  return (node and type(node.value) == "string" and node.value) or ""
end
fhGetItemText = function(ptr, dataReference)
  if dataReference == "~" then return type(ptr.node and ptr.node.value) == "string" and ptr.node.value or "" end
  local tag = dataReference:match("^~%.(.+)$")
  for _, child in ipairs((ptr.node and ptr.node.children) or {}) do
    if child.tag == tag then return child.value or "" end
  end
  return ""
end
-- GetPlainText(bIncPrivate, bRemBrackets) as FH documents it: private spans are [[...]].
fhGetValueAsRichText = function(ptr)
  return {
    GetPlainText = function(_, incPrivate, remBrackets)
      local text = (ptr.node and ptr.node.plainText) or ""
      if incPrivate == false then
        text = text:gsub("%[%[.-%]%]", "")
      elseif remBrackets then
        text = text:gsub("%[%[(.-)%]%]", "%1")
      end
      return text
    end,
  }
end
-- Items that link to the record ptr names: every link node anywhere in the tree.
fhGetRecordLinks = function(ptr)
  local links = {}
  local function walk(node)
    if node.valueType == "link" and node.value == ptr.node then table.insert(links, ptrFor(node)) end
    for _, child in ipairs(node.children or {}) do walk(child) end
  end
  for _, records in pairs(recordsByTag) do
    for _, record in ipairs(records) do walk(record) end
  end
  return links
end

local familyHelper = require('familyHelper')
local textSearchHelper = require('textSearchHelper')

------------------------------------------------------------------
-- Fixture helpers
------------------------------------------------------------------

local function newRecord(tag, display)
  local node = { tag = tag, id = nextId, children = {}, display = display }
  nextId = nextId + 1
  recordsByTag[tag] = recordsByTag[tag] or {}
  table.insert(recordsByTag[tag], node)
  return node
end

local function addChild(parent, tag, fields)
  local child = { tag = tag, children = {}, parent = parent }
  for k, v in pairs(fields or {}) do child[k] = v end
  table.insert(parent.children, child)
  return child
end

local function addText(parent, tag, value)
  return addChild(parent, tag, { valueType = "text", value = value })
end

local function addRich(parent, tag, plainText)
  return addChild(parent, tag, { valueType = "richtext", plainText = plainText })
end

local function addLink(parent, tag, target)
  return addChild(parent, tag, { valueType = "link", value = target })
end

local function newIndi(name) return newRecord("INDI", name) end

local function newFamily(husb, wife, display)
  local fam = newRecord("FAM", display)
  if husb then addLink(fam, "HUSB", husb) addLink(husb, "FAMS", fam) end
  if wife then addLink(fam, "WIFE", wife) addLink(wife, "FAMS", fam) end
  return fam
end

local function addFact(owner, tag, display, date)
  local fact = addChild(owner, tag, { display = display })
  if date then addText(fact, "DATE", date) end
  return fact
end

local function addFlag(indi, flagTag)
  local flgs
  for _, child in ipairs(indi.children) do
    if child.tag == "_FLGS" then flgs = child end
  end
  if not flgs then flgs = addChild(indi, "_FLGS") end
  addChild(flgs, flagTag)
end

local function setVisibility(private, living)
  familyHelper.setPrivacySettings({ privateVisibility = private, livingVisibility = living })
end

------------------------------------------------------------------
-- Slice 1: a phrase in an inline note
------------------------------------------------------------------

resetTree()
setVisibility("all", "all")

local anne = newIndi("Anne ADAMS")
addRich(anne, "NOTE2", "Appears in census RG11/1234 with her sister.")

local found = textSearchHelper.findText("rg11/1234")

check(found.totalMatches == 1 and #found.matches == 1, 'a phrase in an inline note is found, whatever its case')
check(found.matches[1].record.qualifiedId == "I" .. anne.id and found.matches[1].record.text == "Anne ADAMS",
  'a match names the owning record')
check(found.matches[1].field == "note", 'a note hit reports the note field')
check(found.matches[1].excerpt == "Appears in census RG11/1234 with her sister.",
  'a short note is excerpted whole')
check(found.hasMore == false and found.offset == 0, 'a first page reports offset 0 and no more')

------------------------------------------------------------------
-- Slice 2: transcription, source title, shared note, research note
------------------------------------------------------------------

resetTree()
setVisibility("all", "all")

local bert = newIndi("Bert BAKER")
local birth = addFact(bert, "BIRT", "Born 2 Feb 1880", "2 Feb 1880")
local register = newRecord("SOUR", "Parish register of Selby")
addText(register, "TITL", "Parish register of Selby")
local cite = addLink(birth, "SOUR", register)
local transcript = addChild(cite, "DATA")
addRich(transcript, "TEXT", "Bertram son of William, baptised 2 Mar 1880, folio 7 entry 33.")
local shared = newRecord("NOTE", "Baker family notes")
addRich(shared, "TEXT", "Folio 7 is damaged in the lower margin.")
addLink(bert, "NOTE", shared)
local research = newRecord("_RNOT", "Research log")
addRich(research, "TEXT", "Searched folio 7 again, nothing new.")

local folio = textSearchHelper.findText("FOLIO 7")
local byField = {}
for _, m in ipairs(folio.matches) do byField[m.field] = m end

check(folio.totalMatches == 3, 'a phrase is found in a transcription, a shared note and a research note')
check(byField.transcription and byField.transcription.record.qualifiedId == "I" .. bert.id,
  'a transcription hit is owned by the citing record')
check(byField.transcription and byField.transcription.locator
  and byField.transcription.locator.owner == "I" .. bert.id and byField.transcription.locator.tag == "BIRT",
  'a transcription on a fact carries that fact\'s locator')
check(byField.transcription and contains(byField.transcription.excerpt, "folio 7 entry 33"),
  'an excerpt shows the text around the hit')
check(byField.note and byField.note.record.qualifiedId == "N" .. shared.id,
  'a shared note hit names the Note record')
check(byField.note and byField.note.linkedFrom and byField.note.linkedFrom[1].qualifiedId == "I" .. bert.id,
  'a shared note hit lists the records it is linked from')
check(byField.researchNote and byField.researchNote.record.qualifiedId == "E" .. research.id,
  'a research note hit names the research note record')

local title = textSearchHelper.findText("parish register")
check(title.totalMatches == 1 and title.matches[1].field == "sourceTitle"
  and title.matches[1].record.qualifiedId == "S" .. register.id,
  'a source title hit names the Source record')
check(title.matches[1].excerpt == "Parish register of Selby", 'a source title excerpt is the whole title')

------------------------------------------------------------------
-- Slice 3: query shapes, options, paging
------------------------------------------------------------------

local function raises(fn, fragment)
  local ok, err = pcall(fn)
  return not ok and contains(tostring(err), fragment)
end

check(raises(function() textSearchHelper.findText("ab") end, "at least 3 characters"),
  'a query under 3 characters is refused')
check(raises(function() textSearchHelper.findText("  ab  ") end, "at least 3 characters"),
  'the minimum length counts the trimmed query')
check(raises(function() textSearchHelper.findText(42) end, "query"), 'a non-string query is refused')
check(raises(function() textSearchHelper.findText({ "folio", 7 }) end, "query"), 'a non-string entry in a query list is refused')
check(raises(function() textSearchHelper.findText("folio", { limit = 0 }) end, "options.limit"), 'a limit under 1 is refused')
check(raises(function() textSearchHelper.findText("folio", { limit = 101 }) end, "options.limit"), 'a limit over 100 is refused')
check(raises(function() textSearchHelper.findText("folio", { offset = -1 }) end, "options.offset"), 'a negative offset is refused')
check(raises(function() textSearchHelper.findText("folio", { fields = { "nonsense" } }) end, "nonsense"),
  'an unknown field name is refused and named')
check(raises(function() textSearchHelper.findText("folio", { fields = {} }) end, "options.fields"), 'an empty field list is refused')

local both = textSearchHelper.findText({ "folio 7", "parish register", "no such phrase" })
check(#both == 3 and both[1].totalMatches == 3 and both[2].totalMatches == 1 and both[3].totalMatches == 0,
  'a list of queries gives one result each, in order, empty ones kept')

local narrowed = textSearchHelper.findText("folio 7", { fields = { "transcription", "researchNote" } })
check(narrowed.totalMatches == 2, 'options.fields restricts the search to those fields')
check(narrowed.scope.fields[1] == "transcription" and narrowed.scope.fields[2] == "researchNote" and #narrowed.scope.fields == 2,
  'the result echoes the fields searched')
local allFields = textSearchHelper.findText("folio 7").scope.fields
check(#allFields == 4 and allFields[1] == "note" and allFields[2] == "researchNote"
  and allFields[3] == "transcription" and allFields[4] == "sourceTitle", 'with no options every field is searched, and echoed')

local page1 = textSearchHelper.findText("folio 7", { limit = 2 })
local page2 = textSearchHelper.findText("folio 7", { limit = 2, cursor = page1.nextCursor })
check(#page1.matches == 2 and page1.totalMatches == 2 and page1.hasMore == true and page1.offset == 0,
  'a first page stops once it holds limit matches, with hasMore')
check(#page2.matches == 1 and page2.hasMore == false and page2.complete == true,
  'nextCursor continues after the last match returned and ends the listing')
check(select(1, pcall(textSearchHelper.findText, "folio 7", { limit = 2, offset = 2, cursor = page1.nextCursor })) == false,
  'offset with a cursor is an error')
check(page2.matches[1].record.qualifiedId == textSearchHelper.findText("folio 7").matches[3].record.qualifiedId,
  'paging is stable: pages are slices of one fixed order')

------------------------------------------------------------------
-- Slice 4: Visibility
------------------------------------------------------------------

resetTree()
setVisibility("all", "all")

local vera = newIndi("Vera VISIBLE")
local hank = newIndi("Hank HIDDEN")
addFlag(hank, "__PRIVATE")
local union = newFamily(vera, hank, "Vera VISIBLE and Hank HIDDEN")
local vera2 = newIndi("Vera SOLO")

addRich(vera, "NOTE2", "Lodger at 12 Mill Lane in 1901.")
addRich(hank, "NOTE2", "Lodger at 14 Mill Lane in 1901.")
local hankBirth = addFact(hank, "BIRT", "Born 1870", "1870")
addRich(hankBirth, "NOTE2", "Lodger born at the mill.")
addRich(union, "NOTE2", "Lodger rented the cottage to them.")
addRich(vera2, "NOTE2", "Lodger with the Solo family.")
local mixedNote = newRecord("NOTE", "Mixed note")
addRich(mixedNote, "TEXT", "Lodger list, shared.")
addLink(vera, "NOTE", mixedNote)
addLink(hank, "NOTE", mixedNote)
local hiddenOnlyNote = newRecord("NOTE", "Hidden note")
addRich(hiddenOnlyNote, "TEXT", "Lodger list, hidden only.")
addLink(hank, "NOTE", hiddenOnlyNote)
local looseNote = newRecord("NOTE", "Loose note")
addRich(looseNote, "TEXT", "Lodger list, unlinked.")

local function idsOf(result)
  local ids = {}
  for _, m in ipairs(result.matches) do ids[#ids + 1] = m.record.qualifiedId end
  return table.concat(ids, ",")
end

local everyone = textSearchHelper.findText("lodger")
check(everyone.totalMatches == 8, 'with nothing hidden every record is searched')

setVisibility("exclude", "all")
local hidden = textSearchHelper.findText("lodger")
check(hidden.totalMatches == 4, 'hits on a hidden Individual, its facts, a Family with a hidden spouse and a note linked only from hidden records are skipped')
check(not contains(idsOf(hidden), "I" .. hank.id) and not contains(idsOf(hidden), "F" .. union.id),
  'a hidden Individual and the Family it belongs to never appear')
check(#hidden.matches == hidden.totalMatches, 'skipped hits are not counted in totalMatches')
local mixed
for _, m in ipairs(hidden.matches) do if m.record.qualifiedId == "N" .. mixedNote.id then mixed = m end end
check(mixed and #mixed.linkedFrom == 1 and mixed.linkedFrom[1].qualifiedId == "I" .. vera.id,
  'a shared note lists only its visible linked records')
local loose
for _, m in ipairs(hidden.matches) do if m.record.qualifiedId == "N" .. looseNote.id then loose = m end end
check(loose ~= nil and loose.linkedFrom == nil, 'an unlinked note stays visible with no linkedFrom')

setVisibility("nameOnly", "all")
check(textSearchHelper.findText("lodger").totalMatches == 4, 'a Name Only Individual is hidden like an Excluded one')

setVisibility("all", "all")
addRich(vera, "NOTE2", "Census: [[see RG11/9 for the scandal]] only.")
check(textSearchHelper.findText("RG11/9").totalMatches == 1, 'a private span is searched when Private visibility is all')
check(not contains(textSearchHelper.findText("RG11/9").matches[1].excerpt, "[["), 'an excerpt drops the span brackets')
setVisibility("exclude", "all")
check(textSearchHelper.findText("RG11/9").totalMatches == 0, 'a private span is not searched when Private visibility is restricted')
check(textSearchHelper.findText("census").matches[1].excerpt == "Census:  only.", 'an excerpt never shows private span text')

-- Transcriptions: once per citation; source titles are always visible.
resetTree()
setVisibility("exclude", "exclude")
local src = newRecord("SOUR", "Hidden's source")
addText(src, "TITL", "Hidden's source")
local pubBirth = addFact(newIndi("Pub PUBLIC"), "BIRT", "Born", "1900")
local pubCite = addLink(pubBirth, "SOUR", src)
addRich(addChild(pubCite, "DATA"), "TEXT", "Entry 5 on the register page.")
local secret = newIndi("Sam SECRET")
addFlag(secret, "__PRIVATE")
local secretBirth = addFact(secret, "BIRT", "Born", "1901")
local secretCite = addLink(secretBirth, "SOUR", src)
addRich(addChild(secretCite, "DATA"), "TEXT", "Entry 6 on the register page.")
local pubDeath = addFact(recordsByTag.INDI[1], "DEAT", "Died", "1950")
local pubCite2 = addLink(pubDeath, "SOUR", src)
addRich(addChild(pubCite2, "DATA"), "TEXT", "Entry 7 on the register page.")

local transcripts = textSearchHelper.findText("register page")
check(transcripts.totalMatches == 2 and transcripts.matches[1].field == "transcription",
  'a transcription is returned once per visible citation, a hidden citer\'s skipped')
check(textSearchHelper.findText("hidden's source").totalMatches == 1, 'a source title stays visible however its citers are hidden')

------------------------------------------------------------------
-- Review fixes: excerpts stay valid UTF-8; hidden witnesses' notes stay hidden
------------------------------------------------------------------

resetTree()
setVisibility("all", "all")
local uni = newIndi("Una UNICODE")
addRich(uni, "NOTE2", string.rep("€", 100) .. "needle" .. string.rep("€", 100))
local uniFound = textSearchHelper.findText("needle")
check(uniFound.totalMatches == 1 and utf8.len(uniFound.matches[1].excerpt) ~= nil,
  'an excerpt cut inside multibyte text is still valid UTF-8')

resetTree()
setVisibility("exclude", "all")
local host = newIndi("Hosta HOST")
local ghost = newIndi("Gus GHOST")
addFlag(ghost, "__PRIVATE")
local wedding = addFact(host, "MARR", "Married", "1920")
local shar = addLink(wedding, "_SHAR", ghost)
addRich(shar, "NOTE2", "Witness remark about the marquee.")
addRich(wedding, "NOTE2", "Wedding remark about the marquee.")
local marquee = textSearchHelper.findText("marquee")
check(marquee.totalMatches == 1 and marquee.matches[1].excerpt == "Wedding remark about the marquee.",
  'a note on a witness link to a hidden person is skipped, the fact\'s own note kept')

-- a witness link whose target cannot be resolved (FH gives no pointer) must not abort the search
resetTree()
setVisibility("all", "all")
local lone = newIndi("Lone LINK")
local lonelyFact = addFact(lone, "MARR", "Married", "1930")
local brokenShar = addLink(lonelyFact, "_SHAR", newIndi("Gone GONE"))
addRich(brokenShar, "NOTE2", "Remark about the pavilion.")
local realGetLink = fhGetValueAsLink
fhGetValueAsLink = function(ptr) if ptr.node and ptr.node.tag == "_SHAR" then return nil end return realGetLink(ptr) end
local okBroken, brokenResult = pcall(textSearchHelper.findText, "pavilion")
fhGetValueAsLink = realGetLink
check(okBroken == true and brokenResult.totalMatches == 1, "a witness link with no resolvable target does not abort findText")

do
  local ok, err = pcall(textSearchHelper.findText, "parish register", { limt = 3 })
  check(not ok and contains(tostring(err), "unknown option 'limt'") and contains(tostring(err), "limit, offset, fields"),
    "findText: an unknown option key errors, naming it and listing the valid ones")
end

do
  resetTree()
  setVisibility("all", "all")
  local host = newIndi("Wilma WITNESS-HOST")
  local guest = newIndi("Gus HIDDEN-GUEST")
  addFlag(guest, "__PRIVATE")
  local census = addFact(host, "CENS", "Census 1881", "1881")
  local share = addLink(census, "_SHAR", guest)
  addRich(share, "NOTE2", "Boarder noted as visiting.")
  addRich(census, "NOTE2", "Boarder count: two.")
  check(textSearchHelper.findText("boarder").totalMatches == 2, 'a note under a witness link is searched when the witness is visible')
  setVisibility("exclude", "all")
  local result = textSearchHelper.findText("boarder")
  check(result.totalMatches == 1 and contains(result.matches[1].excerpt, "count"),
    'a note under a witness link to a hidden person is skipped; its fact keeps its own note')
  setVisibility("all", "all")
end

-- Batching (issue #193): a fake clock that advances one second per reading makes a call stop
-- after SEARCH_SECONDS records; nextCursor resumes where it stopped.
do
  local watchdog = require('watchdog')
  local realNow = watchdog.now
  local clock = 0
  watchdog.now = function() clock = clock + 1; return clock end
  resetTree()
  setVisibility("all", "all")
  local expected = {}
  for n = 1, 40 do
    local indi = newIndi("Person " .. n)
    addRich(indi, "NOTE2", "Batchneedle number " .. n)
    expected[#expected + 1] = indi.id
  end
  local filler = newIndi("Nothing here")
  local seen, batches, last = {}, 0, nil
  local options = { fields = { "note" }, limit = 100 }
  repeat
    batches = batches + 1
    last = textSearchHelper.findText("batchneedle", options)
    for _, match in ipairs(last.matches) do seen[#seen + 1] = match.record.id end
    options = { fields = { "note" }, limit = 100, cursor = last.nextCursor }
  until last.complete or batches > 20
  check(batches > 1 and last.complete == true and last.nextCursor == nil, 'a large search finishes in several batches, the last one complete')
  check(#seen == 40, 'every hit is found exactly once across the batches')
  table.sort(seen)
  local sameOrder = true
  for i2, id in ipairs(expected) do if seen[i2] ~= id then sameOrder = false end end
  check(sameOrder, 'no record is skipped or repeated at a batch boundary')

  clock = 0
  local first = textSearchHelper.findText("batchneedle", { fields = { "note" } })
  check(first.complete == false and first.nextCursor and first.nextCursor.tag == "INDI" and type(first.nextCursor.id) == "number",
    'an interrupted search reports complete = false and a {tag, id} nextCursor')
  check(first.totalMatches < 40, 'totalMatches counts only the hits found in that call')

  -- A record deleted between two batches does not break the resume.
  local cursorId = first.nextCursor.id
  for i2, record in ipairs(recordsByTag.INDI) do
    if record.id == cursorId then table.remove(recordsByTag.INDI, i2) break end
  end
  local resumed = textSearchHelper.findText("batchneedle", { fields = { "note" }, cursor = first.nextCursor })
  check(#resumed.matches > 0 and resumed.matches[1].record.id > cursorId, 'resuming at a deleted record continues from the next one')

  check(not pcall(textSearchHelper.findText, "batchneedle", { cursor = "x" }), 'a non-table cursor is rejected')
  local okBadTag, errBadTag = pcall(textSearchHelper.findText, "batchneedle", { cursor = { tag = "_RNOT", id = 1 }, fields = { "note" } })
  check(not okBadTag and contains(errBadTag, "cursor"), 'a cursor for a record type that is not searched is rejected, naming the option')

  -- A page that fills mid-record keeps the record's other hits, so the cursor loses none.
  watchdog.now = function() return 1 end
  resetTree()
  local twice = newIndi("Twice")
  addRich(twice, "NOTE2", "Pagefull one")
  addRich(twice, "NOTE2", "Pagefull two")
  local once = newIndi("Once")
  addRich(once, "NOTE2", "Pagefull three")
  local full1 = textSearchHelper.findText("pagefull", { fields = { "note" }, limit = 1 })
  check(#full1.matches == 2 and full1.nextCursor and full1.nextCursor.id == once.id,
    'a page runs past limit to hold every hit of its last record')
  local full2 = textSearchHelper.findText("pagefull", { fields = { "note" }, limit = 1, cursor = full1.nextCursor })
  check(#full2.matches == 1 and full2.complete == true, 'the next page starts at the following record')

  -- An uninterrupted search is complete, with no cursor.
  watchdog.now = function() return 1 end
  resetTree()
  newIndi("Solo")
  local done = textSearchHelper.findText("anything")
  check(done.complete == true and done.nextCursor == nil, 'a search that finishes in time is complete with no nextCursor')
  watchdog.now = realNow
end

t.report()
