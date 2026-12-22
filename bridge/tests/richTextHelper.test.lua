-- Standalone tests for richTextHelper.lua. Run with: lua bridge/tests/richTextHelper.test.lua
-- No FH/socket dependency. Builds a small fake pointer + fake RichText object, scoped
-- narrowly to only what richTextHelper.lua actually calls: fhGetValueAsRichText,
-- fhNewRichText, fhSetValueAsRichText, fhGetQualifiedRecordId, and the RichText object's
-- own GetText/SetText methods. Unlike sourceHelper.test.lua/sessionLogHelper.test.lua, the
-- fake RichText here models GetText()'s 4-return-value shape (sText, bRich, tblRecLinks,
-- tblCitations) directly as canned per-scenario fixtures, since richTextHelper.lua's own
-- logic (index->qualifiedId text substitution, the citation-count guard) is what's under
-- test here -- not FH's own SetText/GetText engine.

package.path = package.path .. ';' .. arg[0]:match("(.*[/\\])") .. '../?.lua'
  .. ';' .. arg[0]:match("(.*[/\\])") .. '?.lua'

local t = require('testHelpers').new()
local check, contains = t.check, t.contains

------------------------------------------------------------------
-- Fake pointer: identified by name; IsNull()/IsNotNull() driven by an explicit flag so a
-- "Null pointer" (a real, still-present linked-record slot per GetText()'s own docs) can be
-- modelled distinctly from a genuinely absent Lua value.
------------------------------------------------------------------

local PtrMethods = {}
PtrMethods.__index = PtrMethods

local function newPtr(name, isNull)
  return setmetatable({ name = name, null = isNull or false }, PtrMethods)
end

-- A pointer's "current node" when it's mid-child-walk (see MoveToFirstChildItem below) --
-- nil for every plain field/owner pointer (the ordinary case throughout this file), which
-- falls back to the .name/.null identity above.
local function currentChildNode(ptr)
  return ptr.list and ptr.list[ptr.index]
end

function PtrMethods:IsNull()
  if self.list then return currentChildNode(self) == nil end
  return self.null
end

function PtrMethods:IsNotNull()
  return not self:IsNull()
end

-- Needed only for familyHelper.recordVisibility's _FLGS walk: parentPtr is
-- either an "owner" record pointer (its own .children, set by MoveToRecordItem below) or a
-- _FLGS node reached via a previous MoveToFirstChildItem call (its .children field, found
-- via currentChildNode) -- mirrors factHelper.test.lua/sessionLogHelper.test.lua's own.
function PtrMethods:MoveToFirstChildItem(parentPtr)
  local node = currentChildNode(parentPtr)
  self.list = (node and node.children) or parentPtr.children or {}
  self.index = 1
end

function PtrMethods:MoveNext()
  self.index = self.index + 1
end

-- Needed only for richTextHelper.lua's own Exclude check: ptrRef is a
-- rich-text field pointer, optionally carrying a .owner fixture ({ name, children }
-- describing the Individual record it belongs to) set per-test below. No .owner set (every
-- fixture without one) climbs to a generic non-INDI owner, so recordVisibility trivially
-- returns "all" for it, same as today.
function PtrMethods:MoveToRecordItem(ptrRef)
  -- Idempotent on a pointer that is already an owner record (carries .children), as the
  -- real call is on a record -- recordVisibility climbs again from the owner it is handed.
  local owner = ptrRef.owner or (ptrRef.children and ptrRef) or { name = 'owner-record' }
  self.list = nil
  self.index = nil
  self.name = owner.name
  self.children = owner.children
  self.null = false
end

-- Positioned on a child node that carries a .field fixture pointer, Clone() hands back that
-- pointer, so the rich-text fixtures keyed by it stay reachable from a walked-to child.
function PtrMethods:Clone()
  local node = currentChildNode(self)
  if node and node.field then return node.field end
  return newPtr(self.name, self.null)
end

fhNewItemPtr = function() return newPtr('unset-ptr', false) end

local nullFieldPtr = newPtr('null-field', true)

------------------------------------------------------------------
-- Fake RichText object: GetText() returns a canned fixture (set via .fixture), SetText()
-- records what it was called with so setTftfText's own commit call can be inspected.
------------------------------------------------------------------

local RichTextMethods = {}
RichTextMethods.__index = RichTextMethods

local setTextCalls = {}

local function newFakeRichText(fixture)
  return setmetatable({ fixture = fixture }, RichTextMethods)
end

function RichTextMethods:GetText()
  local f = self.fixture
  return f.sText, f.bRich, f.tblRecLinks, f.tblCitations
end

function RichTextMethods:SetText(text, bIsRich, bTFTF)
  table.insert(setTextCalls, { text = text, bIsRich = bIsRich, bTFTF = bTFTF, obj = self })
end

------------------------------------------------------------------
-- Fake globals: one field pointer -> one fixture, resolved by fhGetValueAsRichText;
-- fhGetQualifiedRecordId resolves a linked pointer to its qualified id by name.
------------------------------------------------------------------

local fixturesByFieldPtr = {}

fhGetValueAsRichText = function(ptr)
  return newFakeRichText(fixturesByFieldPtr[ptr])
end

fhGetQualifiedRecordId = function(ptr)
  return ptr.name
end

-- Used by setTftfText's own write-result error message to name
-- which field a failed write targeted (ptr.name, the ordinary case), and by
-- familyHelper.recordVisibility's _FLGS walk to read a child/flag node's own
-- tag once MoveToFirstChildItem has positioned ptr onto one (currentChildNode(ptr) ~= nil).
fhGetTag = function(ptr)
  local node = currentChildNode(ptr)
  if node then return node.tag end
  return ptr.name
end

-- Write-result failure injection: set true immediately before
-- the one call a fixture wants to fail; self-resets after firing once.
local forceNextWriteFailure = false

local setValueAsRichTextCalls = {}
fhSetValueAsRichText = function(ptr, richTextObj)
  table.insert(setValueAsRichTextCalls, { ptr = ptr, richText = richTextObj })
  if forceNextWriteFailure then
    forceNextWriteFailure = false
    return false
  end
  return true
end

fhNewRichText = function()
  return newFakeRichText({})
end

-- fhCreateItem fake: records the call and returns a fresh empty rich-text field, so setNote's
-- create path has something real to write into.
local createItemCalls = {}
fhCreateItem = function(tag, parent)
  local created = newPtr('created-' .. tag)
  fixturesByFieldPtr[created] = { sText = '', bRich = true, tblRecLinks = nil, tblCitations = nil }
  table.insert(createItemCalls, { tag = tag, parent = parent, ptr = created })
  return created
end

local richTextHelper = require('richTextHelper')

------------------------------------------------------------------
-- getTftfText: rich text with record links, no citations -- converts every index-based
-- <rec=N,...> reference to a self-contained <rec=QualifiedId,...> one.
------------------------------------------------------------------

local fieldA = newPtr('field-A')
local linkedI1 = newPtr('I1')
local linkedI2 = newPtr('I2')
fixturesByFieldPtr[fieldA] = {
  sText = '* First item <rec=1,"Anthony Edward MUNRO",auto>\n* Second item <rec=2,"Julia Amanda FISH",auto>',
  bRich = true,
  tblRecLinks = { [1] = linkedI1, [2] = linkedI2 },
  tblCitations = nil,
}

local resultA = richTextHelper.getTftfText(fieldA)
check(resultA.editable == true, 'a rich-text field with record links and no citations is reported editable')
check(resultA.text == '* First item <rec=I1,"Anthony Edward MUNRO",auto>\n* Second item <rec=I2,"Julia Amanda FISH",auto>',
  'every index-based <rec=N,...> reference is rewritten to a self-contained <rec=QualifiedId,...> one')

------------------------------------------------------------------
-- getTftfText: the same record referenced twice (two different <rec=N,...> tags sharing
-- one table index) converts both occurrences correctly, not just the first.
------------------------------------------------------------------

local fieldRepeated = newPtr('field-repeated')
fixturesByFieldPtr[fieldRepeated] = {
  sText = 'See <rec=1,"my father",text> -- also <rec=1,"John Smith",auto>.',
  bRich = true,
  tblRecLinks = { [1] = linkedI1 },
  tblCitations = nil,
}
local resultRepeated = richTextHelper.getTftfText(fieldRepeated)
check(resultRepeated.text == 'See <rec=I1,"my father",text> -- also <rec=I1,"John Smith",auto>.',
  'two <rec=1,...> tags sharing one table index both convert, not just the first occurrence')

------------------------------------------------------------------
-- getTftfText: no digit-prefix collision -- index 1 must not also match inside <rec=10,...>
------------------------------------------------------------------

local fieldCollision = newPtr('field-collision')
local linked10 = newPtr('I99')
fixturesByFieldPtr[fieldCollision] = {
  sText = '<rec=1,"one",auto> and <rec=10,"ten",auto>',
  bRich = true,
  tblRecLinks = { [1] = linkedI1, [10] = linked10 },
  tblCitations = nil,
}
local resultCollision = richTextHelper.getTftfText(fieldCollision)
check(resultCollision.text == '<rec=I1,"one",auto> and <rec=I99,"ten",auto>',
  'index 1 does not also rewrite inside <rec=10,...> -- both resolve to their own distinct qualified id')

------------------------------------------------------------------
-- getTftfText: a Null linked pointer (target record since deleted) is left as its original
-- numeric index rather than guessed at or crashing.
------------------------------------------------------------------

local fieldDangling = newPtr('field-dangling')
local danglingLink = newPtr('gone', true)
fixturesByFieldPtr[fieldDangling] = {
  sText = 'Mentions <rec=1,"deleted record",auto> here.',
  bRich = true,
  tblRecLinks = { [1] = danglingLink },
  tblCitations = nil,
}
local resultDangling = richTextHelper.getTftfText(fieldDangling)
check(resultDangling.text == 'Mentions <rec=1,"deleted record",auto> here.',
  'a Null linked pointer is left as its original numeric index, not guessed at or crashed on')
check(resultDangling.editable == true, 'a dangling link alone does not block editability -- only citations do')

------------------------------------------------------------------
-- getTftfText: rich text with no record links at all -- text passes through unchanged.
------------------------------------------------------------------

local fieldPlainRich = newPtr('field-plain-rich')
fixturesByFieldPtr[fieldPlainRich] = {
  sText = '<b>Just styled text</b>, no links.',
  bRich = true,
  tblRecLinks = nil,
  tblCitations = nil,
}
local resultPlainRich = richTextHelper.getTftfText(fieldPlainRich)
check(resultPlainRich.editable == true and resultPlainRich.text == '<b>Just styled text</b>, no links.',
  'rich text with no record links passes through unchanged and stays editable')

------------------------------------------------------------------
-- getTftfText: a genuinely plain-text (not rich) field passes through unchanged too.
------------------------------------------------------------------

local fieldPlain = newPtr('field-plain')
fixturesByFieldPtr[fieldPlain] = {
  sText = 'Just an ordinary string.',
  bRich = false,
  tblRecLinks = nil,
  tblCitations = nil,
}
local resultPlain = richTextHelper.getTftfText(fieldPlain)
check(resultPlain.editable == true and resultPlain.text == 'Just an ordinary string.',
  'a plain-text (non-rich) field is already valid tFTF and passes through unchanged')

------------------------------------------------------------------
-- getTftfText: citation guard -- a field with embedded citations is reported NOT editable,
-- with a reason naming the count, and the (unsafe) original text is still surfaced for
-- inspection rather than withheld.
------------------------------------------------------------------

local fieldCited = newPtr('field-cited')
local sourCitation = newPtr('SOUR-citation-1')
fixturesByFieldPtr[fieldCited] = {
  sText = 'Some text with a citation<cit=1>',
  bRich = true,
  tblRecLinks = nil,
  tblCitations = { [1] = sourCitation },
}
local resultCited = richTextHelper.getTftfText(fieldCited)
check(resultCited.editable == false, 'a field with an embedded citation is reported not editable')
check(contains(resultCited.reason, '1'), 'the reason names the citation count')
check(contains(resultCited.reason, 'citation'), 'the reason mentions citations specifically')
check(resultCited.text == 'Some text with a citation<cit=1>', 'the original (unsafe-to-rewrite) text is still surfaced for inspection')

------------------------------------------------------------------
-- getTftfText: invalid pointer
------------------------------------------------------------------

local okNilPtr, errNilPtr = pcall(richTextHelper.getTftfText, nil)
check(okNilPtr == false, 'getTftfText rejects a nil ptr')
check(contains(errNilPtr, 'ptr'), 'the nil-ptr error names ptr specifically')

local okNullPtr = pcall(richTextHelper.getTftfText, nullFieldPtr)
check(okNullPtr == false, 'getTftfText rejects a non-nil but IsNull() ptr')

local okStringPtr, errStringPtr = pcall(richTextHelper.getTftfText, "not a pointer")
check(okStringPtr == false, 'getTftfText rejects a wrong-typed (string) ptr rather than a raw Lua crash')
check(contains(errStringPtr, 'must point to'), 'the error is getTftfText\'s own message, not a raw "attempt to call a nil value (method \'IsNull\')" crash')

------------------------------------------------------------------
-- setTftfText: happy path -- no existing citations, commits via a fresh RichText object's
-- SetText(text, true, true), then fhSetValueAsRichText onto the target field.
------------------------------------------------------------------

local fieldWrite = newPtr('field-write')
fixturesByFieldPtr[fieldWrite] = {
  sText = 'old content',
  bRich = false,
  tblRecLinks = nil,
  tblCitations = nil,
}

local setTextCallCountBefore = #setTextCalls
local setValueCallCountBefore = #setValueAsRichTextCalls
richTextHelper.setTftfText(fieldWrite, '* New item <rec=I1,"Someone",auto>')

check(#setTextCalls == setTextCallCountBefore + 1, 'setTftfText calls SetText exactly once')
local lastSetText = setTextCalls[#setTextCalls]
check(lastSetText.text == '* New item <rec=I1,"Someone",auto>', 'SetText is called with the exact text passed in')
check(lastSetText.bIsRich == true and lastSetText.bTFTF == true, 'SetText is called in tFTF mode (bIsRich=true, bTFTF=true)')

check(#setValueAsRichTextCalls == setValueCallCountBefore + 1, 'setTftfText calls fhSetValueAsRichText exactly once')
local lastSetValue = setValueAsRichTextCalls[#setValueAsRichTextCalls]
check(lastSetValue.ptr == fieldWrite, 'fhSetValueAsRichText targets the field pointer passed in')
check(lastSetValue.richText == lastSetText.obj, 'fhSetValueAsRichText is called with the same object SetText was just called on')

------------------------------------------------------------------
-- setTftfText: citation guard fires at write time too (not just whatever getTftfText saw
-- earlier) -- and critically, neither SetText nor fhSetValueAsRichText is ever called when
-- it rejects, so a rejected call can never partially write.
------------------------------------------------------------------

local fieldCitedWrite = newPtr('field-cited-write')
fixturesByFieldPtr[fieldCitedWrite] = {
  sText = 'has a citation<cit=1>',
  bRich = true,
  tblRecLinks = nil,
  tblCitations = { [1] = sourCitation },
}

local setTextCallCountBeforeReject = #setTextCalls
local setValueCallCountBeforeReject = #setValueAsRichTextCalls
local okCitedWrite, errCitedWrite = pcall(richTextHelper.setTftfText, fieldCitedWrite, 'replacement text')

check(okCitedWrite == false, 'setTftfText refuses to rewrite a field that currently has citations')
check(contains(errCitedWrite, 'citation'), 'the rejection names citations specifically')
check(#setTextCalls == setTextCallCountBeforeReject, 'a rejected setTftfText call never calls SetText')
check(#setValueAsRichTextCalls == setValueCallCountBeforeReject, 'a rejected setTftfText call never calls fhSetValueAsRichText')

------------------------------------------------------------------
-- setTftfText: invalid arguments are rejected before any write, same never-partially-writes
-- guarantee as the citation guard above.
------------------------------------------------------------------

local setTextCallCountBeforeInvalid = #setTextCalls
local setValueCallCountBeforeInvalid = #setValueAsRichTextCalls

local okNilPtrWrite, errNilPtrWrite = pcall(richTextHelper.setTftfText, nil, 'text')
check(okNilPtrWrite == false, 'setTftfText rejects a nil ptr')
check(contains(errNilPtrWrite, 'ptr'), 'the nil-ptr error names ptr specifically')

local okBoolPtrWrite, errBoolPtrWrite = pcall(richTextHelper.setTftfText, true, 'text')
check(okBoolPtrWrite == false, 'setTftfText rejects a wrong-typed (boolean) ptr rather than a raw Lua crash')
check(contains(errBoolPtrWrite, 'must point to'), 'the error is setTftfText\'s own message, not a raw "attempt to index a boolean value" crash')

local okNonStringText, errNonStringText = pcall(richTextHelper.setTftfText, fieldWrite, 123)
check(okNonStringText == false, 'setTftfText rejects a non-string text argument')
check(contains(errNonStringText, 'text'), 'the non-string-text error names text specifically')

check(#setTextCalls == setTextCallCountBeforeInvalid, 'none of the invalid calls above ever called SetText')
check(#setValueAsRichTextCalls == setValueCallCountBeforeInvalid, 'none of the invalid calls above ever called fhSetValueAsRichText')

------------------------------------------------------------------
-- validateSetTftfText: the pure validation half, exported so sandbox.lua can run it
-- untracked before arming the write tracker. Never writes, even on
-- success.
------------------------------------------------------------------

local setTextCallCountBeforeValidateOnly = #setTextCalls
local setValueCallCountBeforeValidateOnly = #setValueAsRichTextCalls

local okValidateOnly = pcall(richTextHelper.validateSetTftfText, fieldWrite, 'some text')
check(okValidateOnly == true, 'validateSetTftfText succeeds silently on valid input')
check(#setTextCalls == setTextCallCountBeforeValidateOnly, 'validateSetTftfText never calls SetText, even on success')
check(#setValueAsRichTextCalls == setValueCallCountBeforeValidateOnly, 'validateSetTftfText never calls fhSetValueAsRichText, even on success')

local okValidateOnlyCited = pcall(richTextHelper.validateSetTftfText, fieldCitedWrite, 'some text')
check(okValidateOnlyCited == false, 'validateSetTftfText rejects a citation-bearing field, same as setTftfText')

local okValidateOnlyBadType, errValidateOnlyBadType = pcall(richTextHelper.validateSetTftfText, 99, 'some text')
check(okValidateOnlyBadType == false, 'validateSetTftfText rejects a wrong-typed (number) ptr too, same as setTftfText')
check(contains(errValidateOnlyBadType, 'must point to'), 'the rejection is validateSetTftfText\'s own message, not a raw "attempt to index a number value" crash')
check(contains(errValidateOnlyBadType, '99'), 'the rejection names the actual value given')

------------------------------------------------------------------
-- Write-result check: a bOK=false from fhSetValueAsRichText
-- now raises via familyHelper.checkWrite instead of being silently discarded.
-- checkWrite itself is unit-tested directly in familyHelper.test.lua -- this just proves
-- setTftfText is wired to it.
------------------------------------------------------------------

local fieldWriteFailure = newPtr('field-write-failure')
fixturesByFieldPtr[fieldWriteFailure] = {
  sText = 'old content',
  bRich = false,
  tblRecLinks = nil,
  tblCitations = nil,
}

forceNextWriteFailure = true
local okWriteFail, errWriteFail = pcall(richTextHelper.setTftfText, fieldWriteFailure, 'replacement text')
check(okWriteFail == false, 'setTftfText raises when fhSetValueAsRichText itself fails')
check(contains(errWriteFail, 'setTftfText'), 'the failure names the function')
check(contains(errWriteFail, 'field-write-failure'), 'the failure names the target field (via fhGetTag)')

------------------------------------------------------------------
-- setTftfText/validateSetTftfText: an Excluded Individual's own record blocks the write --
-- ptr is always a field, never the record itself, so this climbs to the owning record via
-- MoveToRecordItem first.
------------------------------------------------------------------

local familyHelper = require('familyHelper')

local fieldOnExcluded = newPtr('field-on-excluded')
fieldOnExcluded.owner = {
  name = 'INDI',  -- recordVisibility only walks _FLGS on a tag == "INDI" owner
  children = {
    { tag = '_FLGS', children = { { tag = '__PRIVATE', children = {} } } },
  },
}
fixturesByFieldPtr[fieldOnExcluded] = {
  sText = 'old content',
  bRich = false,
  tblRecLinks = nil,
  tblCitations = nil,
}

familyHelper.setPrivacySettings({ privateVisibility = 'exclude', livingVisibility = 'all' })

local setTextCallCountBeforeExcluded = #setTextCalls
local okExcludedWrite, errExcludedWrite = pcall(richTextHelper.setTftfText, fieldOnExcluded, 'replacement text')
check(okExcludedWrite == false, 'setTftfText raises when the field\'s owning Individual is Excluded')
check(contains(errExcludedWrite, 'hidden completely'), 'the error names the Hidden completely reason')
check(#setTextCalls == setTextCallCountBeforeExcluded, 'a rejected setTftfText call never calls SetText')

local okValidateExcluded = pcall(richTextHelper.validateSetTftfText, fieldOnExcluded, 'some text')
check(okValidateExcluded == false, 'validateSetTftfText rejects the same Excluded field, same as setTftfText')

local okReadExcluded, errReadExcluded = pcall(richTextHelper.getTftfText, fieldOnExcluded)
check(okReadExcluded == false and contains(errReadExcluded, 'Privacy settings'),
  'getTftfText refuses a field whose owning Individual is Excluded')

familyHelper.setPrivacySettings({ privateVisibility = 'nameOnly', livingVisibility = 'all' })
local okReadNameOnly, errReadNameOnly = pcall(richTextHelper.getTftfText, fieldOnExcluded)
check(okReadNameOnly == false and contains(errReadNameOnly, 'Privacy settings'),
  'getTftfText refuses a Name Only owner too: only the name is visible, not notes')

familyHelper.setPrivacySettings(nil)
local okReadAll, readAll = pcall(richTextHelper.getTftfText, fieldOnExcluded)
check(okReadAll and readAll.text == 'old content', 'getTftfText reads the same field once Visibility is "all"')

-- The same field pointer, unchanged, succeeds again once Visibility is back to "all" --
-- proves the block is driven by the Session setting, not something baked into the fixture.
local okAfterReset = pcall(richTextHelper.validateSetTftfText, fieldOnExcluded, 'some text')
check(okAfterReset == true, 'the same field is no longer blocked once privateVisibility is back to "all"')

------------------------------------------------------------------
-- setNote: sets the inline NOTE2 note on a record, fact or citation -- creates it when there
-- is none, replaces its text when there is exactly one, refuses when there are several.
------------------------------------------------------------------

local function noteField(name, fixture)
  local field = newPtr(name)
  fixturesByFieldPtr[field] = fixture or { sText = 'old note', bRich = true, tblRecLinks = nil, tblCitations = nil }
  return field
end

do
  local factNoNote = newPtr('fact-no-note')
  factNoNote.children = { { tag = 'DATE', children = {} } }
  local createsBefore, writesBefore = #createItemCalls, #setValueAsRichTextCalls
  richTextHelper.setNote(factNoNote, 'A new inline note')
  check(#createItemCalls == createsBefore + 1 and createItemCalls[#createItemCalls].tag == 'NOTE2'
    and createItemCalls[#createItemCalls].parent == factNoNote,
    'setNote creates a NOTE2 under the target when it has none')
  check(#setValueAsRichTextCalls == writesBefore + 1
    and setValueAsRichTextCalls[#setValueAsRichTextCalls].ptr == createItemCalls[#createItemCalls].ptr
    and setTextCalls[#setTextCalls].text == 'A new inline note',
    'setNote writes the text into the NOTE2 it just created')

  local existing = noteField('existing-note')
  local factOneNote = newPtr('fact-one-note')
  factOneNote.children = { { tag = 'DATE', children = {} }, { tag = 'NOTE2', children = {}, field = existing } }
  createsBefore, writesBefore = #createItemCalls, #setValueAsRichTextCalls
  richTextHelper.setNote(factOneNote, 'Replacement text')
  check(#createItemCalls == createsBefore, 'setNote creates nothing when the target already has a NOTE2')
  check(#setValueAsRichTextCalls == writesBefore + 1
    and setValueAsRichTextCalls[#setValueAsRichTextCalls].ptr == existing
    and setTextCalls[#setTextCalls].text == 'Replacement text',
    'setNote replaces the text of the one existing NOTE2')

  local noteLinkOnly = newPtr('fact-link-note-only')
  noteLinkOnly.children = { { tag = 'NOTE', children = {}, field = noteField('shared-note-link') } }
  createsBefore = #createItemCalls
  richTextHelper.setNote(noteLinkOnly, 'Inline beside a shared note')
  check(#createItemCalls == createsBefore + 1 and createItemCalls[#createItemCalls].tag == 'NOTE2',
    'a NOTE (shared note link) is not mistaken for an inline note: setNote still creates a NOTE2')

  local factTwoNotes = newPtr('fact-two-notes')
  factTwoNotes.children = {
    { tag = 'NOTE2', children = {}, field = noteField('first-note') },
    { tag = 'NOTE2', children = {}, field = noteField('second-note') },
  }
  createsBefore, writesBefore = #createItemCalls, #setValueAsRichTextCalls
  local okTwo, errTwo = pcall(richTextHelper.setNote, factTwoNotes, 'Which one?')
  check(okTwo == false and contains(errTwo, '2'), 'setNote refuses when there are several NOTE2 notes, naming the count')
  check(#createItemCalls == createsBefore and #setValueAsRichTextCalls == writesBefore,
    'a refused setNote writes and creates nothing')

  local cited = noteField('cited-note', { sText = 'cited', bRich = true, tblRecLinks = nil, tblCitations = { [1] = {} } })
  local factCited = newPtr('fact-cited-note')
  factCited.children = { { tag = 'NOTE2', children = {}, field = cited } }
  writesBefore = #setValueAsRichTextCalls
  local okCited, errCited = pcall(richTextHelper.setNote, factCited, 'discard the citation?')
  check(okCited == false and contains(errCited, 'citation'), 'setNote refuses to replace a note that has embedded citations')
  check(#setValueAsRichTextCalls == writesBefore, 'a citation-bearing note is left untouched')

  local okNilPtrNote = pcall(richTextHelper.setNote, nil, 'text')
  check(okNilPtrNote == false, 'setNote rejects a nil ptr')
  local okBadText = pcall(richTextHelper.setNote, factNoNote, 123)
  check(okBadText == false, 'setNote rejects a non-string text')

  local okValidateNote = pcall(richTextHelper.validateSetNote, factTwoNotes, 'text')
  check(okValidateNote == false, 'validateSetNote rejects what setNote rejects, without writing')

  local excludedFact = newPtr('fact-on-excluded')
  excludedFact.children = {}
  excludedFact.owner = { name = 'INDI', children = { { tag = '_FLGS', children = { { tag = '__PRIVATE', children = {} } } } } }
  familyHelper.setPrivacySettings({ privateVisibility = 'exclude', livingVisibility = 'all' })
  local okExcludedNote, errExcludedNote = pcall(richTextHelper.setNote, excludedFact, 'text')
  check(okExcludedNote == false and contains(errExcludedNote, 'hidden completely'), 'setNote raises when the owning Individual is Excluded')
  familyHelper.setPrivacySettings(nil)
end

do
  local fieldOnNameOnly = newPtr('field-on-name-only')
  fieldOnNameOnly.owner = {
    name = 'INDI',
    children = { { tag = '_FLGS', children = { { tag = '__LIVING', children = {} } } } },
  }
  fixturesByFieldPtr[fieldOnNameOnly] = { sText = 'old content', bRich = false }
  familyHelper.setPrivacySettings({ privateVisibility = 'all', livingVisibility = 'nameOnly' })
  local before = #setTextCalls
  local okSet, errSet = pcall(richTextHelper.setTftfText, fieldOnNameOnly, 'replacement')
  local okNote, errNote = pcall(richTextHelper.setNote, fieldOnNameOnly, 'replacement')
  familyHelper.setPrivacySettings(nil)
  check(not okSet and contains(errSet, 'name and sex'), 'setTftfText refuses a field owned by a Name Only Individual')
  check(not okNote and contains(errNote, 'name and sex'), 'setNote refuses a field owned by a Name Only Individual')
  check(#setTextCalls == before, 'a refused write never calls SetText')
end

-- Private sections: while the Private level is restricted, reads strip them and writes are refused.
do
  local sourceText = newPtr('source-text-with-private')
  sourceText.owner = { name = 'SOUR', children = {} }
  fixturesByFieldPtr[sourceText] = { sText = 'Public <b>part</b>. [[Private <b>bit</b>.]] End.', bRich = true }
  local inlineOwner = newPtr('fact-with-private-note')
  inlineOwner.owner = { name = 'SOUR', children = {} }
  local inlineNote = noteField('inline-note-with-private', { sText = 'Note [[secret]] text', bRich = false })
  inlineNote.owner = inlineOwner.owner
  inlineOwner.children = { { tag = 'NOTE2', children = {}, field = inlineNote } }

  familyHelper.setPrivacySettings({ privateVisibility = 'nameOnly', livingVisibility = 'all' })
  local okRead, read = pcall(richTextHelper.getTftfText, sourceText)
  check(okRead and read.text == 'Public <b>part</b>.  End.', 'getTftfText returns the field with its Private section removed')
  check(okRead and read.privateTextRemoved == true, 'getTftfText flags that Private text was removed')
  check(okRead and read.editable == false and contains(read.reason, 'Private section'), 'getTftfText marks the field not editable, saying why')
  local before = #setTextCalls
  local okSet, errSet = pcall(richTextHelper.setTftfText, sourceText, 'Public part. End.')
  check(not okSet and contains(errSet, 'Private section'), 'setTftfText refuses a field that holds a Private section')
  check(not okSet and contains(errSet, 'setTftfText: '), 'a direct setTftfText refusal names setTftfText')
  local okNote, errNote = pcall(richTextHelper.setNote, inlineOwner, 'replacement')
  check(not okNote and contains(errNote, 'Private section'), 'setNote refuses to replace an inline note that holds a Private section')
  check(not okNote and contains(errNote, 'setNote: ') and not contains(errNote, 'setTftfText'),
    'the setNote refusal names setNote, not the setTftfText it delegates to')
  check(#setTextCalls == before, 'refused Private-section writes never call SetText')

  familyHelper.setPrivacySettings(nil)
  local okFull, full = pcall(richTextHelper.getTftfText, sourceText)
  check(okFull and full.text == 'Public <b>part</b>. [[Private <b>bit</b>.]] End.' and full.privateTextRemoved == nil and full.editable == true,
    'under Full access getTftfText returns the Private section, unflagged and editable')
  check(pcall(richTextHelper.validateSetTftfText, sourceText, 'x') == true, 'under Full access the field can be written')
end

t.report()
