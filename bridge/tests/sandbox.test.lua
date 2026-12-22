-- Standalone tests for sandbox.lua. Run with: lua bridge/tests/sandbox.test.lua
-- Pure table inspection — no FH/socket/iup dependency. Verifies both halves of the
-- allowlist: the basics are present, and nothing dangerous leaked in by accident.

package.path = package.path .. ';' .. arg[0]:match("(.*[/\\])") .. '../?.lua'
  .. ';' .. arg[0]:match("(.*[/\\])") .. '?.lua'
local testHelpers = require('testHelpers')
local sandbox = require('sandbox')

local failures = 0

local function check(condition, label)
  if condition then
    print(string.format('PASS %s', label))
  else
    failures = failures + 1
    print(string.format('FAIL %s', label))
  end
end

-- FH installs its read primitives as globals in the real host process; stand in with
-- dummies here so the test can verify sandbox.build() wires them through by reference,
-- without needing a real FH.
fhNewItemPtr = function() end
fhGetItemText = function() end
fhGetDisplayText = function() end
fhGetContextInfo = function() end
fhGetAppVersion = function() end
fhGetTag = function() end
fhCallBuiltInFunction = function() end
fhGetValueAsLink = function() end

-- Batch-populated read-only surface (2026-07-29 grilling session) — same stand-in
-- treatment as above.
fhNewAge = function() end
fhNewDate = function() end
fhNewDatePt = function() end
fhNewRichText = function() end
fhNewSection = function() end
fhGetCurrentRecordSel = function() end
fhGetCurrentPropertyBoxRecord = function() end
fhGetDataClass = function() end
fhGetDataList = function() end
fhGetFactTypeInfo = function() end
fhGetGedcomInfo = function() end
fhGetItemPtr = function() end
fhGetLabelledText = function() end
fhGetQualifiedRecordId = function() end
fhGetRecordId = function() end
fhGetRecordTypeCount = function() end
fhGetRecordTypeTag = function() end
fhGetTypeInfo = function() end
fhGetValueAsAge = function() end
fhGetValueAsDate = function() end
fhGetValueAsInteger = function() end
fhGetValueAsRichText = function() end
fhGetValueAsText = function() end
fhGetValueType = function() end
fhGetMetafieldDefinition = function() end
fhGetMetafieldShortcut = function() end
fhGetMetafieldType = function() end
fhHasChildItem = function() end
fhHasNextSibItem = function() end
fhHasParentItem = function() end
fhHasPrevSibItem = function() end
fhIsAttribute = function() end
fhIsEvent = function() end
fhIsFact = function() end
fhIsHidden = function() end
fhIsUDF = function() end
fhIsValidDataRef = function() end
fhConvertANSItoUTF8 = function() end
fhConvertUTF8toANSI = function() end
fhGetStringEncoding = function() end
fhIsConversionLossFlagSet = function() end
fhIndGetFactList = function() end
fhIndGetName = function() end
fhSrcIsAutoTitleEnabled = function() end
fhGetNarrSentence = function() end
fhGetNarrSentenceTemplate = function() end
fhFtfEncode = function() end
fhFtfParamEncode = function() end
fhGetNamedList = function() end
fhGetNamedListByIndex = function() end
fhGetNamedListCount = function() end
fhBeginsWithVowel = function() end
fhGetRecordLinks = function() end

-- Read-write write API: stubbed the same way as the read-only surface above,
-- so the read-write assertions below (present, by reference) and the read-only exclusion
-- assertions further down (absent) each prove something real, rather than either passing
-- vacuously.
fhSetLabelledText = function() end
fhSetValueAsAge = function() end
fhSetValueAsDate = function() end
fhSetValueAsInteger = function() end
fhSetValueAsLink = function() end
fhSetValueAsRichText = function() end
fhSetValueAsText = function() end

-- Excluded-from-Read-only functions: stubbed as if FH provides them (it does), so the
-- read-only absence assertions below actually prove sandbox.build() declines to wire
-- them through under read-only, rather than passing vacuously because the global itself
-- doesn't exist in this plain-lua process. Also part of the read-write write API above.
fhCreateItem = function(tag) return 'created:' .. tostring(tag) end
fhDeleteItem = function() end
fhMoveItemAfter = function() end
fhMoveItemBefore = function() end
fhSrcEnableAutoTitle = function() end
-- Recording stubs, not no-ops: the guarded-forwarding assertions below need to
-- prove the real function actually ran with the original arguments, not just that some
-- function was called.
fhGetFactTag = function(strFactName, strFactType, strRecTag, bCreateIfNone)
  return 'facttag:' .. tostring(strFactName) .. ':' .. tostring(strFactType) .. ':' .. tostring(strRecTag) .. ':' .. tostring(bCreateIfNone)
end
fhGetFlagTag = function(strFlagName, bCreateIfNone, bFactFlag)
  return 'flagtag:' .. tostring(strFlagName) .. ':' .. tostring(bCreateIfNone) .. ':' .. tostring(bFactFlag)
end
fhSetStringEncoding = function() end
fhSetConversionLossFlag = function() end
fhShellExecute = function() end
fhLoadTextFile = function() end
fhSaveTextFile = function() end
fhGetIniFileValue = function() end
fhSetIniFileValue = function() end
fhGetClipboardData = function() end
fhSleep = function() end
fhOverridePreference = function() end
fhMessageBox = function() end
fhDisplayRichTextBox = function() end
fhPromptUserForDate = function() end
fhPromptUserForRecordSel = function() end
fhPromptUserForRichText = function() end
fhUpdateDisplay = function() end
fhOutputResultSetColumn = function() end
fhOutputResultSetTitles = function() end
fhOutputNote = function() end
fhGetValueAsBlob = function() end
fhSetValueAsBlob = function() end
fhGetPluginDataFileName = function() end
fhExhibitResponsiveness = function() end
fhInitialise = function() end

-- fhUtils ships with FH and isn't resolvable via package.path in this plain-lua test
-- process; register a stub as a real Lua module so require('fhUtils') inside
-- sandbox.build() resolves it via package.loaded, the same mechanism it'll use for real
-- inside FH. Includes one stub per fhu write method (issue #15/#22 — found by reading
-- fhUtils.lua's actual source, not just the help corpus) so the read-only absence checks
-- and read-write wrapping checks below each prove something real, not vacuous nils.
-- createIndi additionally records its call and returns an identifiable value, to prove
-- the read-write proxy actually forwards through to the real function and its arguments,
-- not just that a callable of some kind is present.
local fhuCalls = {}

-- Modal-dialog and filesystem-writing fhu methods: stubbed as recording
-- functions, not no-ops, so the "never forwarded" assertions below prove something real
-- -- if the proxy ever slipped and called through to one of these, fhuCalls would show
-- it, rather than the test passing vacuously because the stub does nothing anyway.
local function recordingStub(name, retVal)
  return function(...)
    table.insert(fhuCalls, { name, ... })
    return retVal
  end
end

local fakeFhu = {
  records = function(tag) end,
  createIndi = function(sName, sSex)
    table.insert(fhuCalls, { 'createIndi', sName, sSex })
    return 'indi:' .. tostring(sName)
  end,
  addFamilyAsChild = function() end,
  addFamilyAsSpouse = function() end,
  addWitness = function() end,
  createFact = function() end,
  createFamilyAsChild = function() end,
  createFamilyAsSpouse = function() end,
  createUpdateFact = recordingStub('createUpdateFact', true),
  createUpdateItem = function() end,
  createTextFromSource = function() end,
  getParam = recordingStub('getParam', 'param-value'),
  pickIndividualPrompt = recordingStub('pickIndividualPrompt', 'picked-indi'),
  yes = recordingStub('yes', true),
  saveOptions = recordingStub('saveOptions', true),
  loadOptions = recordingStub('loadOptions', {}),
  resetOptions = recordingStub('resetOptions', true),
  stripCommas = function(s, sQuestion, sTitle, hParent)
    table.insert(fhuCalls, { 'stripCommas', s, sQuestion, sTitle, hParent })
    return 'stripped:' .. tostring(s)
  end,
}
package.loaded.fhUtils = fakeFhu

-- sourceHelper.lua ships as a sibling module in this project (unlike fhUtils),
-- but is stubbed the same way here so this test stays a pure allowlist check, independent
-- of sourceHelper.lua's own behavior (covered by sourceHelper.test.lua). citeSource
-- returns an identifiable value for the same forwarding-proof reason as fakeFhu.createIndi
-- above. validateCreateSourceFromTemplate/validateCiteSource record into
-- helperCallLog (below) and raise when their first argument is the sentinel string 'BAD',
-- so the validatedTrackedWrite/validatedTrackedLog tests further down can prove both
-- ordering (validate runs before mutate) and the actual regression fix (a rejected
-- validate call never reaches mutate, and never flips the tracker).
local helperCallLog = {}
local fakeSourceHelper = {
  validateCreateSourceFromTemplate = function(templateNameOrId, fields)
    table.insert(helperCallLog, { 'validateCreateSourceFromTemplate', templateNameOrId })
    if templateNameOrId == 'BAD' then error('validateCreateSourceFromTemplate rejected it') end
  end,
  createSourceFromTemplate = function(templateNameOrId, fields)
    table.insert(helperCallLog, { 'createSourceFromTemplate', templateNameOrId })
    return 'created:' .. tostring(templateNameOrId)
  end,
  validateCiteSource = function(ptrTarget, sourceNameOrId)
    table.insert(helperCallLog, { 'validateCiteSource', ptrTarget })
    if ptrTarget == 'BAD' then error('validateCiteSource rejected it') end
  end,
  citeSource = function(ptrTarget, sourceNameOrId)
    table.insert(helperCallLog, { 'citeSource', ptrTarget })
    return 'cited:' .. tostring(sourceNameOrId)
  end,
  findSources = function(templateNameOrId, fieldFilters) return 'foundsources:' .. tostring(templateNameOrId) end,
  getPopulatedTemplateFields = function(sourPtr) return 'populatedfields:' .. tostring(sourPtr) end,
  getTemplateFieldCensus = function(templateNameOrId) return 'fieldcensus:' .. tostring(templateNameOrId) end,
}
package.loaded.sourceHelper = fakeSourceHelper

-- sessionLogHelper.lua is stubbed the same way, for the same reason: this test
-- stays a pure allowlist check, independent of sessionLogHelper.lua's own behavior (covered
-- by sessionLogHelper.test.lua). logActivity returns an identifiable value for the same
-- forwarding-proof reason as fakeSourceHelper.citeSource above. validateLogActivity (issue
-- #97) records into the same helperCallLog and raises on the 'BAD' sentinel, same as above.
local fakeSessionLogHelper = {
  validateLogActivity = function(ptrRecord, action, media)
    table.insert(helperCallLog, { 'validateLogActivity', ptrRecord })
    if ptrRecord == 'BAD' then error('validateLogActivity rejected it') end
  end,
  logActivity = function(ptrRecord, action)
    table.insert(helperCallLog, { 'logActivity', ptrRecord })
    return 'logged:' .. tostring(action)
  end,
}
package.loaded.sessionLogHelper = fakeSessionLogHelper

-- richTextHelper.lua (issue #107, docs/adr/0025) is stubbed the same way: getTftfText is
-- a pure read (present under both access modes, like findSources); validateSetTftfText/
-- setTftfText follow the same validate-then-mutate shape as
-- createSourceFromTemplate/citeSource/logActivity above, recording into the same
-- helperCallLog and rejecting on the same 'BAD' sentinel.
local fakeRichTextHelper = {
  getTftfText = function(ptr) return { text = 'tftf:' .. tostring(ptr), editable = true } end,
  validateSetTftfText = function(ptr, text)
    table.insert(helperCallLog, { 'validateSetTftfText', ptr })
    if ptr == 'BAD' then error('validateSetTftfText rejected it') end
  end,
  setTftfText = function(ptr, text)
    table.insert(helperCallLog, { 'setTftfText', ptr })
    return 'settftf:' .. tostring(ptr)
  end,
  validateSetNote = function(ptr, text)
    table.insert(helperCallLog, { 'validateSetNote', ptr })
    if ptr == 'BAD' then error('validateSetNote rejected it') end
  end,
  setNote = function(ptr, text)
    table.insert(helperCallLog, { 'setNote', ptr })
    return 'setnote:' .. tostring(ptr)
  end,
}
package.loaded.richTextHelper = fakeRichTextHelper

-- noteEditHelper.lua: getNote is a pure read; validateEditNote/
-- editNote follow the same validate-then-mutate shape as setTftfText above.
local fakeNoteEditHelper = {
  getNote = function(ptr) return { text = 'note:' .. tostring(ptr), editable = true } end,
  validateEditNote = function(ptr, edits, opts)
    table.insert(helperCallLog, { 'validateEditNote', ptr })
    if ptr == 'BAD' then error('validateEditNote rejected it') end
  end,
  editNote = function(ptr, edits, opts)
    table.insert(helperCallLog, { 'editNote', ptr })
    return 'editnote:' .. tostring(ptr)
  end,
}
package.loaded.noteEditHelper = fakeNoteEditHelper

-- sourceDiscoveryHelper/mediaHelper: five pure reads, plus linkMedia in the validate-then-
-- mutate shape of editNote above.
local fakeSourceDiscoveryHelper = { findExistingSources = function() return 'findexistingsources' end }
package.loaded.sourceDiscoveryHelper = fakeSourceDiscoveryHelper
local fakeMediaHelper = {
  findMedia = function() return 'findmedia' end,
  auditMedia = function() return 'auditmedia' end,
  hashMediaFiles = function() return 'hashmediafiles' end,
  findMediaByContent = function() return 'findmediabycontent' end,
  validateLinkMedia = function(ptr)
    table.insert(helperCallLog, { 'validateLinkMedia', ptr })
    if ptr == 'BAD' then error('validateLinkMedia rejected it') end
  end,
  linkMedia = function(ptr)
    table.insert(helperCallLog, { 'linkMedia', ptr })
    return 'linkmedia:' .. tostring(ptr)
  end,
}
package.loaded.mediaHelper = fakeMediaHelper

-- familyHelper.lua (family/detail query helpers) is stubbed the same way, for the same
-- reason: this test stays a pure allowlist check, independent of familyHelper.lua's own
-- behavior (covered by familyHelper.test.lua). Every stub returns an identifiable value
-- for the same forwarding-proof reason as fakeSourceHelper.citeSource above.
local fakePersonEventsHelper = {
  getPersonEvents = function(ptr, opts) return 'getpersonevents' end,
  getFactByLocator = function(locator) return 'getfactbylocator' end,
}
package.loaded.personEventsHelper = fakePersonEventsHelper

local fakeCandidateHelper = {
  findCandidates = function(criteria, options) return 'findcandidates' end,
}
package.loaded.candidateHelper = fakeCandidateHelper

local fakeTextSearchHelper = {
  findText = function(query, options) return 'findtext' end,
}
package.loaded.textSearchHelper = fakeTextSearchHelper

local fakeFamilyHelper = {
  -- setPrivacySettings: sandbox.build calls this unconditionally before
  -- building env.fhBridge -- a fake missing it would fail every scenario in this file with
  -- an unrelated "attempt to call a nil value" error, not a useful assertion failure.
  setPrivacySettings = function(settings) end,
  getFamilyGroup = function(ptr, type) return 'familygroup:' .. tostring(type) end,
  getAllDetails = function(ptr) return 'alldetails' end,
  getAncestors = function(ptr, maxGenerations) return 'ancestors:' .. tostring(maxGenerations) end,
  getDescendants = function(ptr, maxGenerations, dnaLine) return 'descendants:' .. tostring(maxGenerations) .. ':' .. tostring(dnaLine) end,
  findByNames = function(query, exactMatch) return 'findbynames:' .. tostring(query) .. ':' .. tostring(exactMatch) end,
  getFactsByTag = function(ptr, tags) return 'factsbytag:' .. tostring(tags) end,
  findFact = function(ptr, tag, match) return 'findfact:' .. tostring(tag) end,
}
package.loaded.familyHelper = fakeFamilyHelper

-- factHelper.lua is stubbed the same way, for the same reason: this test
-- stays a pure allowlist check, independent of factHelper.lua's own behavior (covered by
-- factHelper.test.lua). validateCreateFact/createFact's fake signatures match the real
-- module's own (ptrRecord, sTag, sPlace, dtDate) positional order deliberately -- this
-- test proves sandbox.lua's own wiring/gating is correct, not factHelper.lua's internal
-- argument handling (a real positional mismatch there was live-caught and is covered by
-- factHelper.test.lua's own dedicated regression test instead).
local fakeFactHelper = {
  validateCreateFact = function(ptrRecord, sTag, sPlace, dtDate)
    table.insert(helperCallLog, { 'validateCreateFact', ptrRecord })
    if ptrRecord == 'BAD' then error('validateCreateFact rejected it') end
  end,
  createFact = function(ptrRecord, sTag, sPlace, dtDate)
    table.insert(helperCallLog, { 'createFact', ptrRecord })
    return 'fact:' .. tostring(ptrRecord) .. ':' .. tostring(sTag)
  end,
}
package.loaded.factHelper = fakeFactHelper

local fakeWitnessRoleHelper = {
  getDefinedRoles = function(tag, kind) return 'definedroles:' .. tostring(tag) end,
  getUsedRoles = function(tag, kind, options) return 'usedroles:' .. tostring(tag) end,
  validateAddWitnessChecked = function(ptrFact, witness, role)
    table.insert(helperCallLog, { 'validateAddWitnessChecked', ptrFact })
    if ptrFact == 'BAD' then error('validateAddWitnessChecked rejected it') end
    return { existing = ptrFact == 'DUPLICATE' }
  end,
  addWitnessChecked = function(ptrFact, witness, role)
    table.insert(helperCallLog, { 'addWitnessChecked', ptrFact })
    return 'witness:' .. tostring(ptrFact) .. ':' .. tostring(role)
  end,
}
package.loaded.witnessRoleHelper = fakeWitnessRoleHelper

-- Read-only fhBridge helpers are wrapped (each call gets its own instruction limit), so a
-- wrapper is not the helper itself: prove it calls through, with arguments and result.
local function forwards(wrapped, fake, name)
  local original = fake[name]
  local seen
  fake[name] = function(...) seen = { ... } return 'via:' .. name end
  local ok, result = pcall(wrapped, 'a', 'b')
  fake[name] = original
  return type(wrapped) == 'function' and ok and result == 'via:' .. name and seen[1] == 'a' and seen[2] == 'b'
end

local env, tracker = sandbox.build()

-- Allowed basics are present and are the real thing (not stand-ins).
check(env.string == string, 'string library present')
check(env.table == table, 'table library present')
check(env.math == math, 'math library present')
check(env.pairs == pairs, 'pairs present')
check(env.ipairs == ipairs, 'ipairs present')
check(env.tostring == tostring, 'tostring present')
check(env.tonumber == tonumber, 'tonumber present')
check(env.pcall == pcall, 'pcall present')
check(env.error == error, 'error present (pure control flow, same risk profile as pcall)')
check(env.assert == assert, 'assert present (same risk profile as error)')
do
  local v, msg = env.assert(true, 'x')
  check(v == true and msg == 'x', 'a passing assert returns all its arguments')
end
check(env.type == type, 'type present')
check(type(env.os) == 'table' and type(env.os.date) == 'function', 'os.date present')

-- FH's read-side primitives (raw record-iteration/field-read functions installed as
-- globals by FH's own Lua host) are wired through by reference, not reimplemented.
-- MoveToFirstRecord/MoveNext/IsNull are deliberately NOT wired here even though an
-- earlier ticket's allowlist listed them: FH exposes them only as colon-methods on the
-- pointer object fhNewItemPtr() returns (ptr:MoveToFirstRecord(tag)), never as free
-- globals, so copying a same-named global into env would only ever copy nil. Confirmed
-- against a real FH project — see #7.
check(env.fhNewItemPtr == fhNewItemPtr, 'fhNewItemPtr present')
check(env.fhGetItemText == fhGetItemText, 'fhGetItemText present')
check(env.fhGetDisplayText == fhGetDisplayText, 'fhGetDisplayText present')
check(env.fhGetContextInfo == fhGetContextInfo, 'fhGetContextInfo present')
check(env.fhGetAppVersion == fhGetAppVersion, 'fhGetAppVersion present')
check(env.fhGetTag == fhGetTag, 'fhGetTag present (needed to tell Facts apart from FAMC/FAMS/NAME/NOTE/OBJE children when walking an Individual\'s child items)')
check(env.fhCallBuiltInFunction == fhCallBuiltInFunction, 'fhCallBuiltInFunction present (needed to call FH\'s built-in report functions, e.g. FactSentence, Lifedates, from a script)')
check(env.fhGetValueAsLink == fhGetValueAsLink, 'fhGetValueAsLink present (needed to resolve a FAMS/FAMC link field to the linked Family/Individual record pointer)')

-- Batch-populated read-only surface: every remaining side-effect-free FH function,
-- wired through by reference exactly like the entries above.
check(env.fhNewAge == fhNewAge, 'fhNewAge present')
check(env.fhNewDate == fhNewDate, 'fhNewDate present')
check(env.fhNewDatePt == fhNewDatePt, 'fhNewDatePt present')
check(env.fhNewRichText == fhNewRichText, 'fhNewRichText present')
check(env.fhNewSection == fhNewSection, 'fhNewSection present')
check(env.fhGetCurrentRecordSel == fhGetCurrentRecordSel, 'fhGetCurrentRecordSel present')
check(env.fhGetCurrentPropertyBoxRecord == fhGetCurrentPropertyBoxRecord, 'fhGetCurrentPropertyBoxRecord present')
check(env.fhGetDataClass == fhGetDataClass, 'fhGetDataClass present')
check(env.fhGetDataList == fhGetDataList, 'fhGetDataList present')
check(env.fhGetFactTypeInfo == fhGetFactTypeInfo, 'fhGetFactTypeInfo present')
check(env.fhGetGedcomInfo == fhGetGedcomInfo, 'fhGetGedcomInfo present')
check(env.fhGetItemPtr == fhGetItemPtr, 'fhGetItemPtr present')
check(env.fhGetLabelledText == fhGetLabelledText, 'fhGetLabelledText present')
check(env.fhGetQualifiedRecordId == fhGetQualifiedRecordId, 'fhGetQualifiedRecordId present')
check(env.fhGetRecordId == fhGetRecordId, 'fhGetRecordId present')
check(env.fhGetRecordTypeCount == fhGetRecordTypeCount, 'fhGetRecordTypeCount present')
check(env.fhGetRecordTypeTag == fhGetRecordTypeTag, 'fhGetRecordTypeTag present')
check(env.fhGetTypeInfo == fhGetTypeInfo, 'fhGetTypeInfo present')
check(env.fhGetValueAsAge == fhGetValueAsAge, 'fhGetValueAsAge present')
check(env.fhGetValueAsDate == fhGetValueAsDate, 'fhGetValueAsDate present')
check(env.fhGetValueAsInteger == fhGetValueAsInteger, 'fhGetValueAsInteger present')
check(env.fhGetValueAsRichText == fhGetValueAsRichText, 'fhGetValueAsRichText present')
check(env.fhGetValueAsText == fhGetValueAsText, 'fhGetValueAsText present')
check(env.fhGetValueType == fhGetValueType, 'fhGetValueType present')
check(env.fhGetMetafieldDefinition == fhGetMetafieldDefinition, 'fhGetMetafieldDefinition present')
check(env.fhGetMetafieldShortcut == fhGetMetafieldShortcut, 'fhGetMetafieldShortcut present')
check(env.fhGetMetafieldType == fhGetMetafieldType, 'fhGetMetafieldType present')
check(env.fhHasChildItem == fhHasChildItem, 'fhHasChildItem present')
check(env.fhHasNextSibItem == fhHasNextSibItem, 'fhHasNextSibItem present')
check(env.fhHasParentItem == fhHasParentItem, 'fhHasParentItem present')
check(env.fhHasPrevSibItem == fhHasPrevSibItem, 'fhHasPrevSibItem present')
check(env.fhIsAttribute == fhIsAttribute, 'fhIsAttribute present')
check(env.fhIsEvent == fhIsEvent, 'fhIsEvent present')
check(env.fhIsFact == fhIsFact, 'fhIsFact present')
check(env.fhIsHidden == fhIsHidden, 'fhIsHidden present')
check(env.fhIsUDF == fhIsUDF, 'fhIsUDF present')
check(env.fhIsValidDataRef == fhIsValidDataRef, 'fhIsValidDataRef present')
check(env.fhConvertANSItoUTF8 == fhConvertANSItoUTF8, 'fhConvertANSItoUTF8 present')
check(env.fhConvertUTF8toANSI == fhConvertUTF8toANSI, 'fhConvertUTF8toANSI present')
check(env.fhGetStringEncoding == fhGetStringEncoding, 'fhGetStringEncoding present')
check(env.fhIsConversionLossFlagSet == fhIsConversionLossFlagSet, 'fhIsConversionLossFlagSet present')
check(env.fhIndGetFactList == fhIndGetFactList, 'fhIndGetFactList present')
check(env.fhIndGetName == fhIndGetName, 'fhIndGetName present')
check(env.fhSrcIsAutoTitleEnabled == fhSrcIsAutoTitleEnabled, 'fhSrcIsAutoTitleEnabled present')
check(env.fhGetNarrSentence == fhGetNarrSentence, 'fhGetNarrSentence present')
check(env.fhGetNarrSentenceTemplate == fhGetNarrSentenceTemplate, 'fhGetNarrSentenceTemplate present')
check(env.fhFtfEncode == fhFtfEncode, 'fhFtfEncode present')
check(env.fhFtfParamEncode == fhFtfParamEncode, 'fhFtfParamEncode present')
check(env.fhGetNamedList == fhGetNamedList, 'fhGetNamedList present')
check(env.fhGetNamedListByIndex == fhGetNamedListByIndex, 'fhGetNamedListByIndex present')
check(env.fhGetNamedListCount == fhGetNamedListCount, 'fhGetNamedListCount present')
check(env.fhBeginsWithVowel == fhBeginsWithVowel, 'fhBeginsWithVowel present')
check(env.fhGetRecordLinks == fhGetRecordLinks, 'fhGetRecordLinks present (issue #134)')

-- fhUtils (require('fhUtils')) is present via a proxy, not the raw module — its
-- non-write methods (e.g. records) are still the real thing, by reference.
check(env.fhu ~= fakeFhu, 'fhu is a proxy, not the raw fhUtils module')
check(env.fhu.records == fakeFhu.records, 'fhu.records (non-write) present by reference')

-- fhu's write methods (issue #15/#22) are absent under read-only, same treatment as the
-- raw fh* write primitives below — fhu bypasses env and calls the real globals directly,
-- so without this proxy gate a Read-only Session could write for real via fhu.createIndi.
check(env.fhu.createIndi == nil, 'fhu.createIndi absent under read-only')
check(env.fhu.addFamilyAsChild == nil, 'fhu.addFamilyAsChild absent under read-only')
check(env.fhu.addFamilyAsSpouse == nil, 'fhu.addFamilyAsSpouse absent under read-only')
check(env.fhu.addWitness == nil, 'fhu.addWitness absent under read-only')
check(env.fhu.createFact == nil, 'fhu.createFact absent under read-only')
check(env.fhu.createFamilyAsChild == nil, 'fhu.createFamilyAsChild absent under read-only')
check(env.fhu.createFamilyAsSpouse == nil, 'fhu.createFamilyAsSpouse absent under read-only')
-- createUpdateFact is the one exception: NOT nil even under read-only, because it's also
-- one of the modal-dialog methods (it calls getParam internally) -- that check takes
-- priority over write-gating, so it's present as an error-raising wrapper instead of a
-- silent nil, same as under read-write. Covered fully (both modes, error message content,
-- tracker behavior) further down in this file, alongside the other unsupported methods.
check(type(env.fhu.createUpdateFact) == 'function' and env.fhu.createUpdateFact ~= fakeFhu.createUpdateFact, 'fhu.createUpdateFact present under read-only, but as the unsupported-error wrapper, not the raw function')
check(env.fhu.createUpdateItem == nil, 'fhu.createUpdateItem absent under read-only')
check(env.fhu.createTextFromSource == nil, 'fhu.createTextFromSource absent under read-only (undocumented in the help corpus, found by reading fhUtils.lua itself — issue #22)')

-- fhBridge is present under read-only too, but only with its read-only members
-- (familyHelper.lua, plus sourceHelper.lua's findSources -- issue #65) —
-- sourceHelper.lua's createSourceFromTemplate/citeSource and sessionLogHelper.lua's
-- logActivity call real fh* write globals directly, so those stay gated to read-write,
-- same as fhCreateItem/fhSetValueAsLink below.
check(type(env.fhBridge) == 'table', 'fhBridge present under read-only (family/detail query helpers call only read primitives)')
check(forwards(env.fhBridge.getFamilyGroup, fakeFamilyHelper, 'getFamilyGroup'), 'fhBridge.getFamilyGroup present under read-only, forwarded (not tracked-write, unlike sourceHelper/sessionLogHelper\'s write members)')
check(forwards(env.fhBridge.getAllDetails, fakeFamilyHelper, 'getAllDetails'), 'fhBridge.getAllDetails present under read-only, forwarded')
check(forwards(env.fhBridge.getAncestors, fakeFamilyHelper, 'getAncestors'), 'fhBridge.getAncestors present under read-only, forwarded')
check(forwards(env.fhBridge.getDescendants, fakeFamilyHelper, 'getDescendants'), 'fhBridge.getDescendants present under read-only, forwarded')
check(forwards(env.fhBridge.findByNames, fakeFamilyHelper, 'findByNames'), 'fhBridge.findByNames present under read-only, forwarded')
check(forwards(env.fhBridge.getFactsByTag, fakeFamilyHelper, 'getFactsByTag'), 'fhBridge.getFactsByTag present under read-only, forwarded')
check(forwards(env.fhBridge.findFact, fakeFamilyHelper, 'findFact'), 'fhBridge.findFact present under read-only, forwarded')
check(forwards(env.fhBridge.getPersonEvents, fakePersonEventsHelper, 'getPersonEvents'), 'fhBridge.getPersonEvents present under read-only, forwarded')
check(forwards(env.fhBridge.getFactByLocator, fakePersonEventsHelper, 'getFactByLocator'), 'fhBridge.getFactByLocator present under read-only, forwarded')
check(forwards(env.fhBridge.getDefinedRoles, fakeWitnessRoleHelper, 'getDefinedRoles'), 'fhBridge.getDefinedRoles present under read-only, forwarded')
check(forwards(env.fhBridge.getUsedRoles, fakeWitnessRoleHelper, 'getUsedRoles'), 'fhBridge.getUsedRoles present under read-only, forwarded')
check(env.fhBridge.addWitnessChecked == nil, 'fhBridge.addWitnessChecked absent under read-only (writes through the real fhUtils.addWitness)')
check(forwards(env.fhBridge.findCandidates, fakeCandidateHelper, 'findCandidates'), 'fhBridge.findCandidates present under read-only, forwarded')
check(forwards(env.fhBridge.findText, fakeTextSearchHelper, 'findText'), 'fhBridge.findText present under read-only, forwarded')
check(forwards(env.fhBridge.findSources, fakeSourceHelper, 'findSources'), 'fhBridge.findSources present under read-only, forwarded (a pure read, unlike sourceHelper.lua\'s other two members)')
check(forwards(env.fhBridge.getPopulatedTemplateFields, fakeSourceHelper, 'getPopulatedTemplateFields'), 'fhBridge.getPopulatedTemplateFields present under read-only, forwarded (issue #73 -- a pure read, same as findSources)')
check(forwards(env.fhBridge.getTemplateFieldCensus, fakeSourceHelper, 'getTemplateFieldCensus'), 'fhBridge.getTemplateFieldCensus present under read-only, forwarded (issue #74 -- a pure read, same as findSources/getPopulatedTemplateFields)')
check(forwards(env.fhBridge.getTftfText, fakeRichTextHelper, 'getTftfText'), 'fhBridge.getTftfText present under read-only, forwarded (issue #107 -- a pure read, same as findSources)')
check(forwards(env.fhBridge.getNote, fakeNoteEditHelper, 'getNote'), 'fhBridge.getNote present under read-only, forwarded (a pure read)')
check(env.fhBridge.editNote == nil, 'fhBridge.editNote absent under read-only (writes through the real fhSetValueAsRichText)')
check(forwards(env.fhBridge.findExistingSources, fakeSourceDiscoveryHelper, 'findExistingSources'), 'fhBridge.findExistingSources present under read-only, forwarded')
for _, name in ipairs({ 'findMedia', 'auditMedia', 'hashMediaFiles', 'findMediaByContent' }) do
  check(forwards(env.fhBridge[name], fakeMediaHelper, name), 'fhBridge.' .. name .. ' present under read-only, forwarded')
end
check(env.fhBridge.linkMedia == nil, 'fhBridge.linkMedia absent under read-only (creates an OBJE link)')
check(env.fhBridge.createSourceFromTemplate == nil, 'fhBridge.createSourceFromTemplate absent under read-only (calls real fh* write globals directly — must not be reachable without the write gate)')
check(env.fhBridge.citeSource == nil, 'fhBridge.citeSource absent under read-only')
check(env.fhBridge.logActivity == nil, 'fhBridge.logActivity absent under read-only')
check(env.fhBridge.setTftfText == nil, 'fhBridge.setTftfText absent under read-only (calls the real fhSetValueAsRichText write global directly — must not be reachable without the write gate)')
check(env.fhBridge.setNote == nil, 'fhBridge.setNote absent under read-only (creates and writes a NOTE2 item)')
check(env.fhBridge.createFact == nil, 'fhBridge.createFact absent under read-only (calls the real fhUtils.createFact write path directly — must not be reachable without the write gate)')

-- fhBridge.clock: a sub-second timer, read-only so present in both modes.
check(type(env.fhBridge.clock) == 'function', 'fhBridge.clock present under read-only')
do
  local a = env.fhBridge.clock()
  local b = env.fhBridge.clock()
  check(type(a) == 'number' and b >= a, 'fhBridge.clock returns a non-decreasing number of seconds')
end
check(env.os == nil or env.os.clock == nil, 'os.clock stays hidden from scripts; fhBridge.clock is the only timer')

-- fhBridge.listModules: read-only, so present in both modes; with no modules
-- table it reports that there is no folder rather than erroring.
check(type(env.fhBridge.listModules) == 'function', 'fhBridge.listModules present under read-only')
check(env.fhBridge.listModules().folder == nil and env.fhBridge.listModules().error ~= nil,
  'fhBridge.listModules without a modules folder reports an error instead of raising one')
do
  local fake = testHelpers.fakeFhFiles()
  fake.folders.F = { { path = 'F\\house.lua', size = 3 } }
  local envMods = sandbox.build('read-only', nil, { folder = 'F' })
  local listing = envMods.fhBridge.listModules()
  check(listing.folder == 'F' and listing.modules[1].name == 'house', 'fhBridge.listModules lists the folder sandbox.build was given')

  -- runScript attaches the real require to the modules table after sandbox.build; these
  -- tests put a fake there instead.
  local loads = {}
  local roMods = { folder = 'F', require = function(name) table.insert(loads, 'ro:' .. name); return {} end }
  local roEnv = sandbox.build('read-only', nil, roMods)
  check(roEnv.fhBridge.listModules().modules[1].loaded == true and loads[1] == 'ro:house',
    'in read-only, listModules loads each module through the require runScript attached')
  roEnv.require = function() error('the script\'s own require should never be used for a listing') end
  check(roEnv.fhBridge.listModules().modules[1].loaded == true,
    'a script that rebinds its own require doesn\'t change what the listing loads through')
  local rwMods = { folder = 'F', require = function(name) table.insert(loads, 'rw:' .. name); return {} end }
  local rwListing = sandbox.build('read-write', nil, rwMods).fhBridge.listModules()
  check(#loads == 2 and rwListing.modules[1].name == 'house' and rwListing.modules[1].loaded == nil,
    'in Read-write, listModules lists without loading, so a listing never runs module code that writes')

  -- describe_project's env is unfiltered; for a restricted Session its listing must not run
  -- module code, which would get raw access the Session's own env blocks (ADR 0047).
  local restricted = { privateVisibility = 'exclude', livingVisibility = 'all' }
  local describeLoads = 0
  local describeMods = { folder = 'F', sessionVisibility = restricted,
    require = function() describeLoads = describeLoads + 1; return {} end }
  local describeListing = sandbox.build('read-only', nil, describeMods).fhBridge.listModules()
  check(describeLoads == 0 and describeListing.modules[1].name == 'house' and describeListing.modules[1].loaded == nil,
    'an unfiltered env lists a restricted Session\'s modules by name only, loading none')
  local openMods = { folder = 'F', sessionVisibility = { privateVisibility = 'all', livingVisibility = 'all' },
    require = function() describeLoads = describeLoads + 1; return {} end }
  sandbox.build('read-only', nil, openMods).fhBridge.listModules()
  check(describeLoads == 1, 'an unfiltered env still loads modules for an unrestricted Session')
  local restrictedMods = { folder = 'F', sessionVisibility = restricted,
    require = function() describeLoads = describeLoads + 1; return {} end }
  sandbox.build('read-only', restricted, restrictedMods).fhBridge.listModules()
  check(describeLoads == 2, 'a restricted env (run_lua) loads modules, since they compile against that same env')

  local nestedLoads, innerListing = 0, nil
  local nestMods = { folder = 'F' }
  local nestEnv = sandbox.build('read-only', nil, nestMods)
  nestMods.require = function()
    nestedLoads = nestedLoads + 1
    innerListing = nestEnv.fhBridge.listModules()
    return {}
  end
  nestEnv.fhBridge.listModules()
  check(nestedLoads == 1 and innerListing.modules[1].loaded == nil,
    'a module that lists while being loaded for a listing gets names only, loading nothing again')
  fake.restore()
end

-- Write tracker: present on every build(), starts false, independent of
-- accessMode (a read-only script can never flip it, since it has no write functions).
check(type(tracker) == 'table' and tracker.wrote == false, 'read-only build returns a tracker with wrote = false')

-- Write-then-log tracker (issue #43, docs/adr/0012): tracker.logged starts false
-- alongside tracker.wrote, same independence-from-accessMode reasoning.
check(tracker.logged == false, 'read-only build returns a tracker with logged = false')

-- Combined write-name set: exported alongside M.build so runScript.lua's
-- static pre-scan reuses this exact list rather than a second, driftable copy. Checked as
-- a set-membership regression guard, not by exact list identity, so the list order (or a
-- future new write primitive being appended) doesn't make this test brittle.
do
  local nameSet = {}
  for _, name in ipairs(sandbox.WRITE_NAMES) do
    nameSet[name] = true
  end
  check(nameSet['fhSetLabelledText'] == true, 'WRITE_NAMES includes fhSetLabelledText (from WRITE_PRIMITIVE_NAMES)')
  check(nameSet['fhCreateItem'] == true, 'WRITE_NAMES includes fhCreateItem (from WRITE_PRIMITIVE_NAMES)')
  check(nameSet['fhGetFactTag'] == true, 'WRITE_NAMES includes fhGetFactTag (from WRITE_PRIMITIVE_NAMES)')
  check(nameSet['createIndi'] == true, 'WRITE_NAMES includes createIndi (from FHU_WRITE_METHOD_NAMES)')
  check(nameSet['createTextFromSource'] == true, 'WRITE_NAMES includes createTextFromSource (from FHU_WRITE_METHOD_NAMES)')
  check(nameSet['addWitness'] == true, 'WRITE_NAMES includes addWitness (from FHU_WRITE_METHOD_NAMES)')
end

-- Mode-independent known-fh*-global set: exported alongside M.build so
-- runScript.lua's unrecognized-fh*-call pre-scan reuses this exact list rather than a
-- second, driftable copy. Checked as set membership, not exact list identity, same
-- regression-guard style as the WRITE_NAMES check above.
do
  local nameSet = {}
  for _, name in ipairs(sandbox.KNOWN_FH_GLOBAL_NAMES) do
    nameSet[name] = true
  end
  check(nameSet['fhGetQualifiedRecordId'] == true, 'KNOWN_FH_GLOBAL_NAMES includes fhGetQualifiedRecordId (read-only)')
  check(nameSet['fhBeginsWithVowel'] == true, 'KNOWN_FH_GLOBAL_NAMES includes fhBeginsWithVowel (read-only)')
  check(nameSet['fhCreateItem'] == true, 'KNOWN_FH_GLOBAL_NAMES includes fhCreateItem (from WRITE_PRIMITIVE_NAMES, mode-independent)')
  check(nameSet['fhSetValueAsLink'] == true, 'KNOWN_FH_GLOBAL_NAMES includes fhSetValueAsLink (from WRITE_PRIMITIVE_NAMES, mode-independent)')
  check(nameSet['fhGetFactTag'] == true, 'KNOWN_FH_GLOBAL_NAMES includes fhGetFactTag exactly once despite appearing in both source lists')
  check(nameSet['fhGetQualifiedId'] == nil, 'KNOWN_FH_GLOBAL_NAMES does not include the guessed/hallucinated fhGetQualifiedId (the real incident behind issue #81)')
  check(nameSet['fhGetRecordLinks'] == true, 'KNOWN_FH_GLOBAL_NAMES includes fhGetRecordLinks (read-only, issue #134)')
end

-- Excluded-fh*-global reasons: a sample from each prose category, proving the
-- table exists with real reason text rather than just names -- runScript.test.lua covers
-- the reject-before-execution behavior end to end.
check(sandbox.EXCLUDED_FH_GLOBAL_REASONS['fhShellExecute'] ~= nil, 'EXCLUDED_FH_GLOBAL_REASONS has a reason for fhShellExecute')
check(sandbox.EXCLUDED_FH_GLOBAL_REASONS['fhMessageBox'] ~= nil, 'EXCLUDED_FH_GLOBAL_REASONS has a reason for fhMessageBox')
check(sandbox.EXCLUDED_FH_GLOBAL_REASONS['fhSleep'] ~= nil, 'EXCLUDED_FH_GLOBAL_REASONS has a reason for fhSleep')
check(sandbox.EXCLUDED_FH_GLOBAL_REASONS['fhGetQualifiedRecordId'] == nil, 'EXCLUDED_FH_GLOBAL_REASONS has no entry for a genuinely known-good function')
check(sandbox.EXCLUDED_FH_GLOBAL_REASONS['fhOutputNote'] ~= nil, 'EXCLUDED_FH_GLOBAL_REASONS has a reason for fhOutputNote (issue #134)')

-- Dangerous globals must be absent — the whole point of an allowlist sandbox.
check(env.os.execute == nil, 'os.execute absent')
check(env.os.remove == nil, 'os.remove absent')
check(env.os.exit == nil, 'os.exit absent')
check(env.os.rename == nil, 'os.rename absent')
check(env.io == nil, 'io library absent')
check(env.require == nil, 'require absent')
check(env.dofile == nil, 'dofile absent')
check(env.loadfile == nil, 'loadfile absent')
check(env.load == nil, 'load absent (script cannot load further arbitrary code)')
check(env.rawset == nil, 'rawset absent')
check(env.rawget == nil, 'rawget absent')
check(env.setmetatable == nil, 'setmetatable absent')
check(env.getmetatable == nil, 'getmetatable absent')
check(env.debug == nil, 'debug library absent')
check(env.package == nil, 'package library absent')
check(env._G == nil, '_G absent (no back-door to the real global table)')

-- Excluded FH functions must be absent too, despite being stubbed as available globals
-- above (real FH provides all of these) — read/read-write sandbox policy agreed
-- 2026-07-29, see issue #9 and sandbox.lua's own comment for the full rationale.
check(env.fhCreateItem == nil, 'fhCreateItem absent (mutates the GEDCOM tree, not fhSet-named but write nonetheless — reserved for Read-write)')
check(env.fhDeleteItem == nil, 'fhDeleteItem absent (mutates the GEDCOM tree — reserved for Read-write)')
check(env.fhMoveItemAfter == nil, 'fhMoveItemAfter absent (mutates the GEDCOM tree — reserved for Read-write)')
check(env.fhMoveItemBefore == nil, 'fhMoveItemBefore absent (mutates the GEDCOM tree — reserved for Read-write)')
check(env.fhSrcEnableAutoTitle == nil, 'fhSrcEnableAutoTitle absent (mutates a Source record\'s flag — reserved for Read-write)')
-- fhGetFactTag/fhGetFlagTag: unlike the rest of WRITE_PRIMITIVE_NAMES, these are
-- NOT entirely excluded from Read-only — each has a genuine pure-lookup branch
-- (bCreateIfNone = false/nil) that returns an existing tag (or "" if not found) with no
-- possible mutation, per FH's own docs (fhGetFlagTag.htm, fhGetFactTag.htm). Guarded like
-- fhu.stripCommas above: forward through on the safe branch, raise a clear error on the
-- write-capable one (bCreateIfNone = true).
check(type(env.fhGetFactTag) == 'function' and env.fhGetFactTag ~= fhGetFactTag, 'fhGetFactTag present under read-only, but as the guarded wrapper, not the raw function')
check(env.fhGetFactTag('Birth', 'Event', 'INDI', false) == 'facttag:Birth:Event:INDI:false', 'read-only fhGetFactTag forwards through on the safe bCreateIfNone = false branch')
check(env.fhGetFactTag('Birth', 'Event', 'INDI') == 'facttag:Birth:Event:INDI:nil', 'read-only fhGetFactTag forwards through when bCreateIfNone is omitted (nil, same as false)')
do
  local ok, err = pcall(env.fhGetFactTag, 'Hobby', 'Attribute', 'INDI', true)
  check(not ok, 'read-only fhGetFactTag raises when bCreateIfNone = true')
  check(type(err) == 'string' and err:find('fhGetFactTag', 1, true) ~= nil and err:find('bCreateIfNone', 1, true) ~= nil,
    'read-only fhGetFactTag error message names the function and bCreateIfNone')
end

check(type(env.fhGetFlagTag) == 'function' and env.fhGetFlagTag ~= fhGetFlagTag, 'fhGetFlagTag present under read-only, but as the guarded wrapper, not the raw function')
check(env.fhGetFlagTag('Living', false) == 'flagtag:Living:false:nil', 'read-only fhGetFlagTag forwards through on the safe bCreateIfNone = false branch')
check(env.fhGetFlagTag('Living') == 'flagtag:Living:nil:nil', 'read-only fhGetFlagTag forwards through when bCreateIfNone is omitted (nil, same as false)')
check(env.fhGetFlagTag('Preferred', false, true) == 'flagtag:Preferred:false:true', 'read-only fhGetFlagTag forwards its optional bFactFlag argument through too')
do
  local ok, err = pcall(env.fhGetFlagTag, 'Important', true)
  check(not ok, 'read-only fhGetFlagTag raises when bCreateIfNone = true')
  check(type(err) == 'string' and err:find('fhGetFlagTag', 1, true) ~= nil and err:find('bCreateIfNone', 1, true) ~= nil,
    'read-only fhGetFlagTag error message names the function and bCreateIfNone')
end
check(env.fhSetLabelledText == nil, 'fhSetLabelledText absent under read-only (reserved for Read-write)')
check(env.fhSetValueAsAge == nil, 'fhSetValueAsAge absent under read-only (reserved for Read-write)')
check(env.fhSetValueAsDate == nil, 'fhSetValueAsDate absent under read-only (reserved for Read-write)')
check(env.fhSetValueAsInteger == nil, 'fhSetValueAsInteger absent under read-only (reserved for Read-write)')
check(env.fhSetValueAsLink == nil, 'fhSetValueAsLink absent under read-only (reserved for Read-write)')
check(env.fhSetValueAsRichText == nil, 'fhSetValueAsRichText absent under read-only (reserved for Read-write)')
check(env.fhSetValueAsText == nil, 'fhSetValueAsText absent under read-only (reserved for Read-write)')
check(env.fhSetStringEncoding == nil, 'fhSetStringEncoding absent (mutates app/session state, not tree data — permanently excluded, not a Read-write concern)')
check(env.fhSetConversionLossFlag == nil, 'fhSetConversionLossFlag absent (same app-state concern as fhSetStringEncoding)')
check(env.fhShellExecute == nil, 'fhShellExecute absent (launches arbitrary programs — permanently excluded)')
check(env.fhLoadTextFile == nil, 'fhLoadTextFile absent (arbitrary-path filesystem read — permanently excluded; user-guide.md promises scripts never touch the filesystem)')
check(env.fhSaveTextFile == nil, 'fhSaveTextFile absent (arbitrary-path filesystem write — permanently excluded)')
check(env.fhGetIniFileValue == nil, 'fhGetIniFileValue absent (arbitrary-path filesystem read — permanently excluded)')
check(env.fhSetIniFileValue == nil, 'fhSetIniFileValue absent (arbitrary-path filesystem write — permanently excluded)')
check(env.fhGetClipboardData == nil, 'fhGetClipboardData absent (OS clipboard, unrelated to tree data and privacy-sensitive — permanently excluded)')
check(env.fhSleep == nil, 'fhSleep absent (blocks without executing Lua VM instructions, so watchdog.lua\'s debug.sethook count-hook cannot interrupt it)')
check(env.fhOverridePreference == nil, 'fhOverridePreference absent (mutates an app-wide preference, not tree data — permanently excluded)')
check(env.fhMessageBox == nil, 'fhMessageBox absent (UI-interactive, incompatible with the headless script->JSON-return model)')
check(env.fhDisplayRichTextBox == nil, 'fhDisplayRichTextBox absent (same UI-interactive concern)')
check(env.fhPromptUserForDate == nil, 'fhPromptUserForDate absent (blocks on user input nobody is expected to give mid-script)')
check(env.fhPromptUserForRecordSel == nil, 'fhPromptUserForRecordSel absent (same blocking-UI concern)')
check(env.fhPromptUserForRichText == nil, 'fhPromptUserForRichText absent (same blocking-UI concern)')
check(env.fhUpdateDisplay == nil, 'fhUpdateDisplay absent (UI side effect with no return value run_lua would ever see)')
check(env.fhOutputResultSetColumn == nil, 'fhOutputResultSetColumn absent (writes to FH\'s own Query Window; run_lua only reads a script\'s `return` value, so this is invisible to Claude)')
check(env.fhOutputResultSetTitles == nil, 'fhOutputResultSetTitles absent (same Query Window concern as fhOutputResultSetColumn)')
check(env.fhOutputNote == nil, 'fhOutputNote absent (writes to FH\'s own Note Window; run_lua only reads a script\'s `return` value, so this is invisible to Claude — issue #134)')
check(env.fhGetValueAsBlob == nil, 'fhGetValueAsBlob absent (writes an attached media file to an arbitrary local path — permanently excluded; rare enough to just block per 2026-07-29 discussion)')
check(env.fhSetValueAsBlob == nil, 'fhSetValueAsBlob absent (reads an arbitrary local file to attach as media — same rationale as fhGetValueAsBlob)')
check(env.fhGetPluginDataFileName == nil, 'fhGetPluginDataFileName absent (returns a filesystem path; inert without the excluded Load/Save functions, and needlessly discloses internal paths)')
check(env.fhExhibitResponsiveness == nil, 'fhExhibitResponsiveness absent (pumps the Windows message queue mid-script, which could reintroduce UI reentrancy the watchdog design didn\'t account for)')
check(env.fhInitialise == nil, 'fhInitialise absent (plugin bootstrap entry point, not applicable to a per-script sandbox)')

-- Two separate build() calls must not share a mutable env table.
local env2 = sandbox.build()
env2.string = nil
check(env.string == string, 'each build() call returns an independent env table')

-- Access mode plumbing + write API: build() accepts an accessMode
-- argument, threaded through from the bridge dialog's toggle. "read-write" carries every
-- read-only capability plus the full write API, granted all at once. Every write primitive
-- is now wrapped (issue #15, to track whether a script actually wrote before erroring), so
-- these are functional forwarding checks instead of reference-identity checks — proving
-- the wrapper still calls through to the real function with the same arguments/return.
local envReadWrite, trackerReadWrite = sandbox.build("read-write")
check(envReadWrite.string == string, 'read-write build still has the read-only basics')
check(envReadWrite.fhGetItemText == fhGetItemText, 'read-write build still has read-only FH primitives')
check(type(envReadWrite.fhSetLabelledText) == 'function' and envReadWrite.fhSetLabelledText ~= fhSetLabelledText, 'read-write build includes a wrapped fhSetLabelledText')
check(type(envReadWrite.fhSetValueAsAge) == 'function', 'read-write build includes a wrapped fhSetValueAsAge')
check(type(envReadWrite.fhSetValueAsDate) == 'function', 'read-write build includes a wrapped fhSetValueAsDate')
check(type(envReadWrite.fhSetValueAsInteger) == 'function', 'read-write build includes a wrapped fhSetValueAsInteger')
check(type(envReadWrite.fhSetValueAsLink) == 'function', 'read-write build includes a wrapped fhSetValueAsLink')
check(type(envReadWrite.fhSetValueAsRichText) == 'function', 'read-write build includes a wrapped fhSetValueAsRichText')
check(type(envReadWrite.fhSetValueAsText) == 'function', 'read-write build includes a wrapped fhSetValueAsText')
check(type(envReadWrite.fhDeleteItem) == 'function', 'read-write build includes a wrapped fhDeleteItem')
check(type(envReadWrite.fhMoveItemAfter) == 'function', 'read-write build includes a wrapped fhMoveItemAfter')
check(type(envReadWrite.fhMoveItemBefore) == 'function', 'read-write build includes a wrapped fhMoveItemBefore')
check(type(envReadWrite.fhSrcEnableAutoTitle) == 'function', 'read-write build includes a wrapped fhSrcEnableAutoTitle')
check(type(envReadWrite.fhGetFactTag) == 'function', 'read-write build includes a wrapped fhGetFactTag')
check(type(envReadWrite.fhGetFlagTag) == 'function', 'read-write build includes a wrapped fhGetFlagTag')

check(trackerReadWrite.wrote == false, 'read-write tracker starts false')
check(envReadWrite.fhCreateItem('INDI') == 'created:INDI', 'wrapped fhCreateItem still forwards its argument and return value through to the real function')
check(trackerReadWrite.wrote == true, 'calling a wrapped raw write primitive flips the tracker')

-- fhu's write methods, under read-write: present, wrapped, forward through to the real
-- fhu method (fakeFhu.createIndi records its call and returns an identifiable value).
local envReadWrite2, trackerReadWrite2 = sandbox.build("read-write")
check(type(envReadWrite2.fhu.createIndi) == 'function' and envReadWrite2.fhu.createIndi ~= fakeFhu.createIndi, 'read-write fhu.createIndi is wrapped, not the raw function')
check(envReadWrite2.fhu.createIndi('Jane /Doe/', 'Female') == 'indi:Jane /Doe/', 'wrapped fhu.createIndi forwards its arguments and return value through to the real fhu.createIndi')
check(#fhuCalls == 1 and fhuCalls[1][1] == 'createIndi' and fhuCalls[1][2] == 'Jane /Doe/' and fhuCalls[1][3] == 'Female', 'the real fhu.createIndi actually ran with the original arguments')
check(trackerReadWrite2.wrote == true, 'calling a wrapped fhu write method flips that build\'s own tracker')
check(envReadWrite2.fhu.records == fakeFhu.records, 'fhu.records (non-write) is still present by reference under read-write')

-- fhBridge (require('sourceHelper')), under read-write: present, wrapped, forwards through
-- and flips the same tracker as the raw primitives and fhu above.
local envReadWrite3, trackerReadWrite3 = sandbox.build("read-write")
check(type(envReadWrite3.fhBridge) == 'table', 'read-write build includes fhBridge (require("sourceHelper"))')
check(envReadWrite3.fhBridge.citeSource('ptr', 'my-source') == 'cited:my-source', 'wrapped fhBridge.citeSource forwards through to the real sourceHelper.citeSource')
check(trackerReadWrite3.wrote == true, 'calling a wrapped fhBridge method flips the tracker too')

-- validatedTrackedWrite/validatedTrackedLog: validate runs before mutate, and a
-- rejected validate call never reaches mutate and never flips the tracker -- the actual
-- regression this issue was about (a bad call to one of these three used to arm the tracker,
-- and so trigger ADR 0005's rollback/Session-death path, purely from being entered, even
-- though its own validation would have rejected it before any real write).
helperCallLog = {}
local envValidateCreate, trackerValidateCreate = sandbox.build("read-write")
envValidateCreate.fhBridge.createSourceFromTemplate('T1', {})
check(#helperCallLog == 2 and helperCallLog[1][1] == 'validateCreateSourceFromTemplate' and helperCallLog[2][1] == 'createSourceFromTemplate',
  'a valid createSourceFromTemplate call runs validate before mutate, in that order')
check(trackerValidateCreate.wrote == true, 'a valid createSourceFromTemplate call still flips tracker.wrote')

helperCallLog = {}
local envRejectCreate, trackerRejectCreate = sandbox.build("read-write")
local okRejectCreate = pcall(envRejectCreate.fhBridge.createSourceFromTemplate, 'BAD', {})
check(okRejectCreate == false, 'a createSourceFromTemplate call rejected by validation raises an error')
check(#helperCallLog == 1 and helperCallLog[1][1] == 'validateCreateSourceFromTemplate',
  'the rejected call never reached the real createSourceFromTemplate (mutate) at all')
check(trackerRejectCreate.wrote == false,
  'a createSourceFromTemplate call rejected by validation leaves tracker.wrote false -- nothing was written, so ADR 0005 rollback never arms')

helperCallLog = {}
local envRejectCite, trackerRejectCite = sandbox.build("read-write")
local okRejectCite = pcall(envRejectCite.fhBridge.citeSource, 'BAD', 'my-source')
check(okRejectCite == false, 'a citeSource call rejected by validation raises an error')
check(#helperCallLog == 1 and helperCallLog[1][1] == 'validateCiteSource',
  'the rejected citeSource call never reached the real citeSource (mutate) at all')
check(trackerRejectCite.wrote == false,
  'a citeSource call rejected by validation leaves tracker.wrote false')

helperCallLog = {}
local envRejectLog, trackerRejectLog = sandbox.build("read-write")
local okRejectLog = pcall(envRejectLog.fhBridge.logActivity, 'BAD', 'created')
check(okRejectLog == false, 'a logActivity call rejected by validation raises an error')
check(#helperCallLog == 1 and helperCallLog[1][1] == 'validateLogActivity',
  'the rejected logActivity call never reached the real logActivity (mutate) at all')
check(trackerRejectLog.wrote == false,
  'a logActivity call rejected by validation leaves tracker.wrote false')
check(trackerRejectLog.logged == false,
  'a logActivity call rejected by validation leaves tracker.logged false too')

helperCallLog = {}
local envRejectSetTftf, trackerRejectSetTftf = sandbox.build("read-write")
local okRejectSetTftf = pcall(envRejectSetTftf.fhBridge.setTftfText, 'BAD', 'some text')
check(okRejectSetTftf == false, 'a setTftfText call rejected by validation raises an error')
check(#helperCallLog == 1 and helperCallLog[1][1] == 'validateSetTftfText',
  'the rejected setTftfText call never reached the real setTftfText (mutate) at all')
check(trackerRejectSetTftf.wrote == false,
  'a setTftfText call rejected by validation leaves tracker.wrote false')

-- fhBridge.createFact (require('factHelper'), issue #113): same validatedTrackedWrite
-- shape as createSourceFromTemplate/citeSource/setTftfText above -- validate runs before
-- mutate, and a rejected validate call never reaches mutate or flips the tracker.
helperCallLog = {}
local envValidateCreateFact, trackerValidateCreateFact = sandbox.build("read-write")
envValidateCreateFact.fhBridge.createFact('I1', 'CENS', 'Someplace', 'Jan 1901')
check(#helperCallLog == 2 and helperCallLog[1][1] == 'validateCreateFact' and helperCallLog[2][1] == 'createFact',
  'a valid createFact call runs validate before mutate, in that order')
check(trackerValidateCreateFact.wrote == true, 'a valid createFact call still flips tracker.wrote')

helperCallLog = {}
local envRejectCreateFact, trackerRejectCreateFact = sandbox.build("read-write")
local okRejectCreateFact = pcall(envRejectCreateFact.fhBridge.createFact, 'BAD', 'CENS')
check(okRejectCreateFact == false, 'a createFact call rejected by validation raises an error')
check(#helperCallLog == 1 and helperCallLog[1][1] == 'validateCreateFact',
  'the rejected createFact call never reached the real createFact (mutate) at all')
check(trackerRejectCreateFact.wrote == false,
  'a createFact call rejected by validation leaves tracker.wrote false -- nothing was written, so ADR 0005 rollback never arms')

-- fhBridge.addWitnessChecked: validate runs untracked first; a duplicate (no-op) call never
-- arms the tracker, since nothing is written.
helperCallLog = {}
local envAddWitness, trackerAddWitness = sandbox.build("read-write")
check(envAddWitness.fhBridge.addWitnessChecked('F1', 'I2', 'Godparent') == 'witness:F1:Godparent',
  'wrapped fhBridge.addWitnessChecked forwards through to the real addWitnessChecked')
check(#helperCallLog == 2 and helperCallLog[1][1] == 'validateAddWitnessChecked' and helperCallLog[2][1] == 'addWitnessChecked',
  'a valid addWitnessChecked call runs validate before mutate, in that order')
check(trackerAddWitness.wrote == true, 'a valid addWitnessChecked call flips tracker.wrote')

helperCallLog = {}
local envAddWitnessDup, trackerAddWitnessDup = sandbox.build("read-write")
envAddWitnessDup.fhBridge.addWitnessChecked('DUPLICATE', 'I2', 'Godparent')
check(#helperCallLog == 2 and trackerAddWitnessDup.wrote == false,
  'an addWitnessChecked no-op (existing participation) still returns but leaves tracker.wrote false')

helperCallLog = {}
local envAddWitnessBad, trackerAddWitnessBad = sandbox.build("read-write")
local okAddWitnessBad = pcall(envAddWitnessBad.fhBridge.addWitnessChecked, 'BAD', 'I2', 'Godparent')
check(okAddWitnessBad == false and #helperCallLog == 1 and trackerAddWitnessBad.wrote == false,
  'a rejected addWitnessChecked call never reaches mutate and leaves tracker.wrote false')
check(forwards(envAddWitnessBad.fhBridge.getDefinedRoles, fakeWitnessRoleHelper, 'getDefinedRoles'),
  'fhBridge.getDefinedRoles is still present, forwarded, under read-write')

-- fhBridge's read-only members (familyHelper.lua) are still present under read-write too,
-- by reference (not tracked-write) — env.fhBridge gains members going into read-write, it
-- never gets rebuilt from scratch.
check(forwards(envReadWrite3.fhBridge.getFamilyGroup, fakeFamilyHelper, 'getFamilyGroup'), 'fhBridge.getFamilyGroup still present under read-write, forwarded')
check(forwards(envReadWrite3.fhBridge.getAllDetails, fakeFamilyHelper, 'getAllDetails'), 'fhBridge.getAllDetails still present under read-write, forwarded')
check(forwards(envReadWrite3.fhBridge.getAncestors, fakeFamilyHelper, 'getAncestors'), 'fhBridge.getAncestors still present under read-write, forwarded')
check(forwards(envReadWrite3.fhBridge.getDescendants, fakeFamilyHelper, 'getDescendants'), 'fhBridge.getDescendants still present under read-write, forwarded')
check(forwards(envReadWrite3.fhBridge.findByNames, fakeFamilyHelper, 'findByNames'), 'fhBridge.findByNames still present under read-write, forwarded')
check(forwards(envReadWrite3.fhBridge.getFactsByTag, fakeFamilyHelper, 'getFactsByTag'), 'fhBridge.getFactsByTag still present under read-write, forwarded')
check(forwards(envReadWrite3.fhBridge.getPersonEvents, fakePersonEventsHelper, 'getPersonEvents'), 'fhBridge.getPersonEvents still present under read-write, forwarded')
check(forwards(envReadWrite3.fhBridge.findFact, fakeFamilyHelper, 'findFact'), 'fhBridge.findFact still present under read-write, forwarded')
check(forwards(envReadWrite3.fhBridge.findSources, fakeSourceHelper, 'findSources'), 'fhBridge.findSources still present under read-write, forwarded (it never writes)')
check(forwards(envReadWrite3.fhBridge.getPopulatedTemplateFields, fakeSourceHelper, 'getPopulatedTemplateFields'), 'fhBridge.getPopulatedTemplateFields still present under read-write, forwarded (issue #73 -- it never writes)')
check(forwards(envReadWrite3.fhBridge.getTemplateFieldCensus, fakeSourceHelper, 'getTemplateFieldCensus'), 'fhBridge.getTemplateFieldCensus still present under read-write, forwarded (issue #74 -- it never writes)')
check(type(envReadWrite3.fhBridge.clock) == 'function', 'fhBridge.clock present under read-write too')
check(forwards(envReadWrite3.fhBridge.getTftfText, fakeRichTextHelper, 'getTftfText'), 'fhBridge.getTftfText still present under read-write, forwarded (issue #107 -- it never writes)')

-- fhBridge.logActivity (require('sessionLogHelper'), issue #36): present, wrapped, forwards
-- through and flips the tracker the same way createSourceFromTemplate/citeSource do above.
local envReadWrite6, trackerReadWrite6 = sandbox.build("read-write")
check(type(envReadWrite6.fhBridge.logActivity) == 'function' and envReadWrite6.fhBridge.logActivity ~= fakeSessionLogHelper.logActivity,
  'read-write fhBridge.logActivity is wrapped, not the raw function')
check(envReadWrite6.fhBridge.logActivity('ptr', 'created') == 'logged:created', 'wrapped fhBridge.logActivity forwards through to the real sessionLogHelper.logActivity')
check(trackerReadWrite6.wrote == true, 'calling a wrapped fhBridge.logActivity flips the tracker too')

-- tracker.logged (issue #43, docs/adr/0012): only fhBridge.logActivity flips it, not any
-- other write primitive -- proves logged and wrote are genuinely independent signals, not
-- the same flag under two names.
check(trackerReadWrite6.logged == true, 'calling fhBridge.logActivity flips tracker.logged')

-- fhBridge.setTftfText (require('richTextHelper'), issue #107, docs/adr/0025): present,
-- wrapped, forwards through and flips the tracker the same way createSourceFromTemplate/
-- citeSource/logActivity do above.
helperCallLog = {}
local envReadWriteSetTftf, trackerReadWriteSetTftf = sandbox.build("read-write")
check(type(envReadWriteSetTftf.fhBridge.setTftfText) == 'function' and envReadWriteSetTftf.fhBridge.setTftfText ~= fakeRichTextHelper.setTftfText,
  'read-write fhBridge.setTftfText is wrapped, not the raw function')
check(envReadWriteSetTftf.fhBridge.setTftfText('ptr', 'some text') == 'settftf:ptr', 'wrapped fhBridge.setTftfText forwards through to the real richTextHelper.setTftfText')
check(trackerReadWriteSetTftf.wrote == true, 'calling a wrapped fhBridge.setTftfText flips the tracker too')
check(trackerReadWriteSetTftf.logged == false, 'calling fhBridge.setTftfText (not logActivity) leaves tracker.logged false')


-- fhBridge.setNote (richTextHelper): wrapped like setTftfText, and a call its validation
-- rejects never arms the tracker.
helperCallLog = {}
local envReadWriteSetNote, trackerReadWriteSetNote = sandbox.build("read-write")
check(type(envReadWriteSetNote.fhBridge.setNote) == 'function' and envReadWriteSetNote.fhBridge.setNote ~= fakeRichTextHelper.setNote,
  'read-write fhBridge.setNote is wrapped, not the raw function')
local okRejectSetNote = pcall(envReadWriteSetNote.fhBridge.setNote, 'BAD', 'text')
check(okRejectSetNote == false and trackerReadWriteSetNote.wrote == false,
  'a setNote call rejected by validation raises and leaves tracker.wrote false')
check(envReadWriteSetNote.fhBridge.setNote('ptr', 'some text') == 'setnote:ptr' and trackerReadWriteSetNote.wrote == true,
  'a valid setNote call forwards through to richTextHelper.setNote and flips the tracker')

-- fhBridge.getNote/editNote (noteEditHelper): getNote still present and unwrapped
-- under read-write; editNote wrapped, and a call its validation rejects never arms the tracker.
helperCallLog = {}
local envReadWriteEditNote, trackerReadWriteEditNote = sandbox.build("read-write")
check(forwards(envReadWriteEditNote.fhBridge.getNote, fakeNoteEditHelper, 'getNote'), 'fhBridge.getNote still present under read-write, forwarded')
check(type(envReadWriteEditNote.fhBridge.editNote) == 'function' and envReadWriteEditNote.fhBridge.editNote ~= fakeNoteEditHelper.editNote,
  'read-write fhBridge.editNote is wrapped, not the raw function')
local okRejectEditNote = pcall(envReadWriteEditNote.fhBridge.editNote, 'BAD', {})
check(okRejectEditNote == false and trackerReadWriteEditNote.wrote == false and #helperCallLog == 1 and helperCallLog[1][1] == 'validateEditNote',
  'an editNote call rejected by validation raises, never reaches editNote, and leaves tracker.wrote false')
check(envReadWriteEditNote.fhBridge.editNote('ptr', {}) == 'editnote:ptr' and trackerReadWriteEditNote.wrote == true,
  'a valid editNote call forwards through to noteEditHelper.editNote and flips the tracker')

-- fhBridge.linkMedia (mediaHelper): wrapped, and a call its validation rejects never arms the tracker.
helperCallLog = {}
local envReadWriteLinkMedia, trackerReadWriteLinkMedia = sandbox.build("read-write")
check(forwards(envReadWriteLinkMedia.fhBridge.findMedia, fakeMediaHelper, 'findMedia'), 'read-only media readers are still present and forward under read-write')
check(type(envReadWriteLinkMedia.fhBridge.linkMedia) == 'function' and envReadWriteLinkMedia.fhBridge.linkMedia ~= fakeMediaHelper.linkMedia,
  'read-write fhBridge.linkMedia is wrapped, not the raw function')
check(pcall(envReadWriteLinkMedia.fhBridge.linkMedia, 'BAD', 'O1') == false and trackerReadWriteLinkMedia.wrote == false and #helperCallLog == 1,
  'a linkMedia call rejected by validation raises and leaves tracker.wrote false')
check(envReadWriteLinkMedia.fhBridge.linkMedia('ptr', 'O1') == 'linkmedia:ptr' and trackerReadWriteLinkMedia.wrote == true,
  'a valid linkMedia call forwards through and flips the tracker')

-- A raw fhSetValueAsText on a NOTE sub-item silently stores nothing (NOTE links a shared Note
-- record; an inline note is NOTE2): refused with a pointer to the right tag, before the
-- write tracker arms.
local realFhGetTag, realFhHasParentItem = fhGetTag, fhHasParentItem
fhGetTag = function(ptr) return ptr.tag end
fhHasParentItem = function(ptr) return ptr.sub end
local setTextCalls = {}
fhSetValueAsText = function(ptr, value) table.insert(setTextCalls, value); return true end
local envNoteGuard, trackerNoteGuard = sandbox.build("read-write")
local okNote, errNote = pcall(envNoteGuard.fhSetValueAsText, { tag = 'NOTE', sub = true }, 'inline text')
check(okNote == false and tostring(errNote):find('NOTE2', 1, true) ~= nil and tostring(errNote):find('setNote', 1, true) ~= nil,
  'fhSetValueAsText on a NOTE sub-item raises, naming NOTE2 and fhBridge.setNote')
check(trackerNoteGuard.wrote == false and #setTextCalls == 0,
  'a refused NOTE write never reaches the real write and leaves tracker.wrote false')
check(envNoteGuard.fhSetValueAsText({ tag = 'NOTE2', sub = true }, 'inline text') == true and #setTextCalls == 1 and trackerNoteGuard.wrote == true,
  'fhSetValueAsText on a NOTE2 sub-item still writes through the tracker')
check(envNoteGuard.fhSetValueAsText({ tag = 'NOTE', sub = false }, 'record text') == true and #setTextCalls == 2,
  'fhSetValueAsText on a top-level NOTE record is left alone')
check(envNoteGuard.fhSetValueAsText({ tag = 'OCCU', sub = true }, 'Farmer') == true and #setTextCalls == 3,
  'fhSetValueAsText on an ordinary field is left alone')
fhGetTag, fhHasParentItem = realFhGetTag, realFhHasParentItem
fhSetValueAsText = function() end

-- fhBridge.createFact (require('factHelper'), issue #113): present, wrapped, forwards
-- through and flips the tracker the same way createSourceFromTemplate/citeSource/
-- logActivity/setTftfText do above.
helperCallLog = {}
local envReadWriteCreateFact, trackerReadWriteCreateFact = sandbox.build("read-write")
check(type(envReadWriteCreateFact.fhBridge.createFact) == 'function' and envReadWriteCreateFact.fhBridge.createFact ~= fakeFactHelper.createFact,
  'read-write fhBridge.createFact is wrapped, not the raw function')
check(envReadWriteCreateFact.fhBridge.createFact('I1', 'CENS') == 'fact:I1:CENS', 'wrapped fhBridge.createFact forwards through to the real factHelper.createFact')
check(trackerReadWriteCreateFact.wrote == true, 'calling a wrapped fhBridge.createFact flips the tracker too')
check(trackerReadWriteCreateFact.logged == false, 'calling fhBridge.createFact (not logActivity) leaves tracker.logged false')

local envReadWrite7, trackerReadWrite7 = sandbox.build("read-write")
check(envReadWrite7.fhCreateItem('INDI') == 'created:INDI', 'wrapped fhCreateItem still forwards through')
check(trackerReadWrite7.wrote == true, 'calling a raw write primitive flips tracker.wrote')
check(trackerReadWrite7.logged == false, 'calling a raw write primitive that is not logActivity leaves tracker.logged false')

local envReadWrite8, trackerReadWrite8 = sandbox.build("read-write")
envReadWrite8.fhu.createIndi('Jane /Doe/', 'Female')
check(trackerReadWrite8.wrote == true, 'calling fhu.createIndi flips tracker.wrote')
check(trackerReadWrite8.logged == false, 'calling fhu.createIndi (not logActivity) leaves tracker.logged false')

-- fhGetFactTag/fhGetFlagTag under read-write: the FULL, unguarded function —
-- unlike the read-only guarded wrapper above, bCreateIfNone = true still forwards through
-- rather than erroring and flips the tracker; a plain lookup does not.
local envReadWrite9, trackerReadWrite9 = sandbox.build("read-write")
check(envReadWrite9.fhGetFactTag('Hobby', 'Attribute', 'INDI', true) == 'facttag:Hobby:Attribute:INDI:true',
  'read-write fhGetFactTag forwards through even with bCreateIfNone = true')
check(trackerReadWrite9.wrote == true, 'calling read-write fhGetFactTag with bCreateIfNone = true flips the tracker')

local envReadWrite10, trackerReadWrite10 = sandbox.build("read-write")
check(envReadWrite10.fhGetFlagTag('Living', false) == 'flagtag:Living:false:nil',
  'read-write fhGetFlagTag forwards through with bCreateIfNone = false too (not just true)')
check(trackerReadWrite10.wrote == false, 'a read-write fhGetFlagTag lookup (bCreateIfNone = false) does not flip the tracker')
check(envReadWrite10.fhGetFlagTag('Living') == 'flagtag:Living:nil:nil' and trackerReadWrite10.wrote == false,
  'a read-write fhGetFlagTag lookup with bCreateIfNone omitted does not flip the tracker')
check(envReadWrite10.fhGetFlagTag('Important', true) == 'flagtag:Important:true:nil' and trackerReadWrite10.wrote == true,
  'read-write fhGetFlagTag with bCreateIfNone = true flips the tracker')
local envReadWrite11, trackerReadWrite11 = sandbox.build("read-write")
envReadWrite11.fhGetFactTag('Birth', 'Event', 'INDI', false)
check(trackerReadWrite11.wrote == false, 'a read-write fhGetFactTag lookup does not flip the tracker')

-- Modal-dialog and filesystem-writing fhu methods: replaced with an
-- error-raising wrapper rather than being forwarded to the real function or left as a
-- silent nil -- present (and always erroring) in BOTH read-only and read-write, since the
-- hang/filesystem risk has nothing to do with access mode. The error names the method, so
-- Claude gets a self-correctable message instead of a generic "attempt to call a nil
-- value". fakeFhu's stubs above are recording functions, not no-ops, so "never forwarded"
-- below proves something real.
local function assertUnsupported(callFn, methodName)
  local ok, err = pcall(callFn)
  check(not ok, 'fhu.' .. methodName .. ' raises rather than succeeding')
  check(type(err) == 'string' and err:find(methodName, 1, true) ~= nil,
    'fhu.' .. methodName .. ' error message names the method')
end

local callsBeforeUnsupported = #fhuCalls
assertUnsupported(env.fhu.getParam, 'getParam')
assertUnsupported(env.fhu.pickIndividualPrompt, 'pickIndividualPrompt')
assertUnsupported(env.fhu.yes, 'yes')
assertUnsupported(env.fhu.saveOptions, 'saveOptions')
assertUnsupported(env.fhu.loadOptions, 'loadOptions')
assertUnsupported(env.fhu.resetOptions, 'resetOptions')
check(#fhuCalls == callsBeforeUnsupported, 'none of the unsupported fhu methods actually ran (read-only)')

-- Same methods, under read-write: still always error, never forwarded -- proves the
-- exclusion is unconditional, not folded into write-gating that only applies read-only.
local envReadWrite4 = sandbox.build("read-write")
local callsBeforeUnsupportedRW = #fhuCalls
assertUnsupported(envReadWrite4.fhu.getParam, 'getParam')
assertUnsupported(envReadWrite4.fhu.pickIndividualPrompt, 'pickIndividualPrompt')
assertUnsupported(envReadWrite4.fhu.yes, 'yes')
assertUnsupported(envReadWrite4.fhu.saveOptions, 'saveOptions')
assertUnsupported(envReadWrite4.fhu.loadOptions, 'loadOptions')
assertUnsupported(envReadWrite4.fhu.resetOptions, 'resetOptions')
check(#fhuCalls == callsBeforeUnsupportedRW, 'none of the unsupported fhu methods actually ran (read-write)')

-- createUpdateFact is both a write method (FHU_WRITE_METHOD_NAMES) and one of the
-- modal-dialog methods above -- it calls getParam internally before doing any write
--. The unsupported-wrapper takes priority over write-gating, so it never
-- forwards to the real (hang-prone) function in EITHER mode -- unlike the rest of
-- FHU_WRITE_METHOD_NAMES, it's not nil under read-only (see the type-check assertion
-- earlier in this file) -- and never flips the write tracker under read-write.
assertUnsupported(env.fhu.createUpdateFact, 'createUpdateFact')
local envReadWrite5, trackerReadWrite5 = sandbox.build("read-write")
assertUnsupported(envReadWrite5.fhu.createUpdateFact, 'createUpdateFact')
check(trackerReadWrite5.wrote == false, 'a blocked fhu.createUpdateFact call does not flip the write tracker')

-- stripCommas: safe with just the text argument (passes through to the real function,
-- since zero-arg stripCommas is pure string cleanup with no dialog risk); errors the same
-- way as the methods above the moment any of its optional sQuestion/sTitle/hParent UI
-- args is present, since those trigger the same iup.Popup call as getParam.
check(env.fhu.stripCommas('a,, b,') == 'stripped:a,, b,', 'fhu.stripCommas passes through when called with just the text argument')
check(#fhuCalls == callsBeforeUnsupportedRW + 1 and fhuCalls[#fhuCalls][1] == 'stripCommas',
  'the real fhu.stripCommas actually ran for the safe zero-UI-arg call')
local callsBeforeStripCommasUnsafe = #fhuCalls
assertUnsupported(function() env.fhu.stripCommas('a,b', 'Are you sure?') end, 'stripCommas')
assertUnsupported(function() env.fhu.stripCommas('a,b', nil, 'Title') end, 'stripCommas')
assertUnsupported(function() env.fhu.stripCommas('a,b', nil, nil, 'hParentValue') end, 'stripCommas')
check(#fhuCalls == callsBeforeStripCommasUnsafe, 'fhu.stripCommas did not forward through when called with any optional UI argument')

-- Two read-write build() calls must not share a tracker: a build with no write call at
-- all must stay false, proving trackerReadWrite/2/3 above went true from their own calls,
-- not a single table shared across every build().
local _, trackerReadWriteUntouched = sandbox.build("read-write")
check(trackerReadWriteUntouched.wrote == false, 'a read-write build with no write call keeps its own tracker false, proving trackers are not shared across build() calls')

local envExplicitReadOnly = sandbox.build("read-only")
check(envExplicitReadOnly.string == string, 'explicit "read-only" behaves the same as the no-argument default')

-- Whole-project helpers get an instruction limit each: calling several in one script does not
-- add their cost together (issue #186).
do
  local watchdog = require('watchdog')
  local savedLimit = watchdog.INSTRUCTION_LIMIT
  local originalFind, originalCensus = fakeTextSearchHelper.findText, fakeSourceDiscoveryHelper.findExistingSources
  local function burn() for _ = 1, 60000 do end return 'burned' end
  fakeTextSearchHelper.findText = burn
  fakeSourceDiscoveryHelper.findExistingSources = burn
  local burnEnv = sandbox.build()
  watchdog.INSTRUCTION_LIMIT = 100000
  watchdog.start()
  local okAll = pcall(function()
    for _ = 1, 3 do
      burnEnv.fhBridge.findText()
      burnEnv.fhBridge.findExistingSources()
    end
  end)
  watchdog.stop()
  watchdog.INSTRUCTION_LIMIT = savedLimit
  fakeTextSearchHelper.findText, fakeSourceDiscoveryHelper.findExistingSources = originalFind, originalCensus
  check(okAll, 'six helper calls that each use over half the limit all complete in one script')
end

-- Restricted Visibility (#147, ADR 0047): only pointers, FH definitions and fhBridge.* stay
-- usable; every raw read or write and all of fhu raise a Visibility error instead.
do
  local function blockedByVisibility(fn)
    if type(fn) ~= 'function' then return false end
    local ok, err = pcall(fn)
    return not ok and tostring(err):find('Privacy settings', 1, true) ~= nil
  end

  for _, mode in ipairs({ 'read-only', 'read-write' }) do
    for _, settings in ipairs({
      { privateVisibility = 'exclude', livingVisibility = 'all' },
      { privateVisibility = 'all', livingVisibility = 'nameOnly' },
    }) do
      local label = mode .. ', Private ' .. settings.privateVisibility .. ', Living ' .. settings.livingVisibility
      local env = sandbox.build(mode, settings)

      for _, name in ipairs({ 'fhGetItemText', 'fhGetValueAsText', 'fhGetDisplayText', 'fhIndGetName',
          'fhCallBuiltInFunction', 'fhGetNarrSentence', 'fhGetTag', 'fhGetRecordId', 'fhGetItemPtr',
          'fhGetLabelledText', 'fhGetRecordLinks', 'fhGetValueAsLink' }) do
        check(blockedByVisibility(env[name]), label .. ': raw read ' .. name .. ' raises a Visibility error')
      end
      for _, name in ipairs({ 'fhSetValueAsText', 'fhCreateItem', 'fhDeleteItem', 'fhMoveItemAfter' }) do
        check(blockedByVisibility(env[name]), label .. ': raw write ' .. name .. ' raises a Visibility error')
      end
      local okFhu, errFhu = pcall(function() return env.fhu.allItems end)
      check(not okFhu and tostring(errFhu):find('Privacy settings', 1, true) ~= nil,
        label .. ': any fhu member raises a Visibility error')

      for _, name in ipairs({ 'fhNewItemPtr', 'fhNewDate', 'fhNewRichText', 'fhGetContextInfo',
          'fhGetFactTypeInfo', 'fhGetNamedList', 'fhGetRecordTypeCount', 'fhIsValidDataRef' }) do
        check(env[name] == _G[name], label .. ': ' .. name .. ' still wired through by reference')
      end
      check(type(env.fhGetFlagTag) == 'function' and env.fhGetFlagTag ~= fhGetFlagTag,
        label .. ': fhGetFlagTag is the guarded read-only lookup, never the creating version')
      check(type(env.fhBridge.findByNames) == 'function' and type(env.fhBridge.getAllDetails) == 'function',
        label .. ': fhBridge read helpers stay available')
      if mode == 'read-write' then
        check(type(env.fhBridge.createFact) == 'function' and type(env.fhBridge.logActivity) == 'function',
          label .. ': fhBridge write helpers stay available')
      end
    end
  end

  local open = sandbox.build('read-write', { privateVisibility = 'all', livingVisibility = 'all' })
  check(open.fhGetItemText == fhGetItemText and type(open.fhu) == 'table' and getmetatable(open.fhu) == nil,
    'unrestricted (all/all): raw reads and fhu are wired through as before')
  check(sandbox.isRestricted({ privateVisibility = 'all', livingVisibility = 'nameOnly' })
    and not sandbox.isRestricted({ privateVisibility = 'all', livingVisibility = 'all' })
    and not sandbox.isRestricted(nil), 'isRestricted: true when either level is below all')
end

if failures > 0 then
  print(string.format('\n%d assertion(s) failed', failures))
  os.exit(1)
else
  print('\nAll assertions passed')
  os.exit(0)
end
