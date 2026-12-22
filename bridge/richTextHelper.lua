-- fhBridge.getTftfText / fhBridge.setTftfText: a safe way to edit IN THE MIDDLE of an
-- existing large RichText field (Notes, Source TEXT, citation DATA/TEXT), not just append
-- to the end of it.
--
-- The problem: RichText:SetText(sText, bRich, false, tblRecLinks, tblCitations) -- the
-- eFTF path -- only works as an exact, unmodified passthrough of a field's own last
-- GetText() result; any hand-extension of tblRecLinks returns false silently.
-- AddText/AddRecordLink only append to the end of a field's current content. Neither
-- approach can splice new content into the middle of an existing field.
--
-- The fix: tFTF's <rec=QualifiedId,...> syntax embeds the record's own qualified id
-- directly in the text, with no side table at all -- RichText:SetText(text, true, true)
-- ignores tblRecLinks entirely. getTftfText converts a field's GetText()-returned eFTF
-- text (index-based <rec=N,...> + tblRecLinks) into a self-contained tFTF string; a caller
-- can splice/insert/reorder that plain string with ordinary Lua string operations and
-- commit it in one setTftfText call.
--
-- What this does NOT solve: tFTF cannot represent source citations at all (FH's own
-- documented limit). Worse, SetText(text, true, true) does not error on a <cit=N> marker
-- -- it silently accepts it, the marker becomes dead literal text, and the citation is
-- gone with no warning. Both functions below refuse outright whenever the target field's
-- own GetText() reports any embedded citations. Use eFTF/AddCitation directly for citation
-- work, or ask the user to edit that field by hand in FH.

local M = {}

-- Reused for the shared pcall-guarded pointer check (familyHelper.pointerProblem) that
-- getTftfText/validateSetTftfText's own ptr checks below use instead of their own copy of
-- the "not ptr or ptr:IsNull()" idiom.
local familyHelper = require('familyHelper')
local privateSection = require('privateSection')

local function countTableEntries(t)
  if not t then
    return 0
  end
  local count = 0
  for _ in pairs(t) do
    count = count + 1
  end
  return count
end

-- Rebuilds sText (eFTF, as returned by RichText:GetText()) into a self-contained tFTF
-- string: every <rec=N,...> index reference becomes <rec=QualifiedId,...>, resolved via
-- fhGetQualifiedRecordId against tblRecLinks[N]. A Null linked pointer (the target record
-- was since deleted -- GetText()'s own documented possibility) is left as its original
-- numeric index rather than guessed at; tFTF gracefully falls back to display text for an
-- unresolvable qualified id, the same degradation FH's own docs describe for an invalid one.
local function toSelfContainedTftf(sText, tblRecLinks)
  if not tblRecLinks then
    return sText
  end
  local converted = sText
  for index, linkedPtr in pairs(tblRecLinks) do
    if linkedPtr and linkedPtr:IsNotNull() then
      local qualifiedId = fhGetQualifiedRecordId(linkedPtr)
      converted = converted:gsub("<rec=" .. index .. ",", "<rec=" .. qualifiedId .. ",")
    end
  end
  return converted
end

-- Reads need the owner fully visible: a Name Only person shows only their name and sex.
local function rejectHiddenRead(ptr, callerName)
  local owner = fhNewItemPtr()
  owner:MoveToRecordItem(ptr)
  if familyHelper.recordVisibility(owner) ~= "all" then
    error(callerName .. ": this Individual is hidden by the Session's Privacy settings (only their name is shown, if anything). Don't retrieve this person's data by another route.")
  end
end


-- Pure read: fetches ptr's current rich-text content as a self-contained tFTF string,
-- ready to splice/edit with plain Lua string operations and hand to setTftfText. Works
-- under both access modes -- fhGetValueAsRichText and fhGetQualifiedRecordId are both
-- already unrestricted reads (see sandbox.lua).
function M.getTftfText(ptr)
  local problem = familyHelper.pointerProblem(ptr)
  if problem then
    error("getTftfText: ptr must point to the rich-text field to read" .. problem)
  end

  local rt = fhGetValueAsRichText(ptr)
  local sText, bRich, tblRecLinks, tblCitations = rt:GetText()
  rejectHiddenRead(ptr, "getTftfText")
  if familyHelper.hidesPrivateSections(sText) then
    local text = bRich and toSelfContainedTftf(sText, tblRecLinks) or sText
    return { text = (privateSection.strip(text)), editable = false, privateTextRemoved = true,
      reason = familyHelper.PRIVATE_SECTION_REASON }
  end

  local citationCount = countTableEntries(tblCitations)
  if citationCount > 0 then
    return {
      text = sText,
      editable = false,
      reason = "this field has " .. citationCount .. " embedded source citation(s); " ..
        "tFTF syntax cannot represent citations, and rewriting this field's text via " ..
        "SetText(text, true, true) silently discards them with no error -- edit via " ..
        "eFTF/AddCitation instead, or ask the user to edit this field by hand in FH",
    }
  end

  if not bRich then
    -- Plain text: already a valid (degenerate) tFTF string, nothing to convert.
    return { text = sText, editable = true }
  end

  return { text = toSelfContainedTftf(sText, tblRecLinks), editable = true }
end


-- The validation half of setTftfText, checked up front, untracked, so sandbox.lua's write
-- tracker never arms for a call rejected here. Re-checks for citations at write time (not
-- just whatever getTftfText saw earlier) in case the field gained one by hand in FH's own
-- UI between calls. caller names the public function in error messages, since setNote
-- delegates here.
local function validateTftfWrite(ptr, text, caller)
  local problem = familyHelper.pointerProblem(ptr)
  if problem then
    error(caller .. ": ptr must point to the rich-text field to write" .. problem)
  end
  familyHelper.rejectHiddenOwner(ptr, caller)
  if type(text) ~= "string" then
    error(caller .. ": text must be a string in tFTF syntax")
  end

  local existing = fhGetValueAsRichText(ptr)
  local existingText, _, _, tblCitations = existing:GetText()
  if familyHelper.hidesPrivateSections(existingText) then
    error(caller .. ": " .. familyHelper.PRIVATE_SECTION_REASON .. ".")
  end
  local citationCount = countTableEntries(tblCitations)
  if citationCount > 0 then
    error(caller .. ": this field already has " .. citationCount .. " embedded source " ..
      "citation(s); rewriting it via tFTF would silently discard them -- refusing. Edit " ..
      "via eFTF/AddCitation instead, or ask the user to edit this field by hand in FH")
  end
end

function M.validateSetTftfText(ptr, text)
  validateTftfWrite(ptr, text, "setTftfText")
end

local function writeTftf(ptr, text, caller)
  validateTftfWrite(ptr, text, caller)
  local rt = fhNewRichText()
  rt:SetText(text, true, true)
  familyHelper.checkWrite(fhSetValueAsRichText(ptr, rt), caller .. ": failed to write - FH declined the write to this '" .. fhGetTag(ptr) .. "' field")
end

-- Commits text (self-contained tFTF, as returned by getTftfText and then edited) as ptr's
-- new rich-text value in one full-document rewrite. Read-write only -- calls the real
-- fhSetValueAsRichText write primitive (see sandbox.lua's validatedTrackedWrite wiring).
function M.setTftfText(ptr, text)
  writeTftf(ptr, text, "setTftfText")
end

-- How many inline NOTE2 notes ptr has as direct children, and a pointer to the first. A NOTE
-- child is a link to a shared Note record, not an inline note, and is not counted.
function M.findInlineNotes(ptr)
  local child = fhNewItemPtr()
  child:MoveToFirstChildItem(ptr)
  local count, first = 0, nil
  while child:IsNotNull() do
    if fhGetTag(child) == "NOTE2" then
      count = count + 1
      first = first or child:Clone()
    end
    child:MoveNext()
  end
  return count, first
end

-- The validation half of setNote, untracked: a call rejected here never writes or creates
-- anything. ptr is the record, fact or citation the note belongs to.
function M.validateSetNote(ptr, text)
  local problem = familyHelper.pointerProblem(ptr)
  if problem then
    error("setNote: ptr must point to the record, fact or citation to set the note on" .. problem)
  end
  familyHelper.rejectHiddenOwner(ptr, "setNote")
  if type(text) ~= "string" then
    error("setNote: text must be a string in tFTF syntax")
  end
  local count, existing = M.findInlineNotes(ptr)
  if count > 1 then
    error("setNote: this item has " .. count .. " inline NOTE2 notes -- refusing to guess which to replace; " ..
      "edit one through its own pointer with fhBridge.setTftfText")
  end
  if existing then
    validateTftfWrite(existing, text, "setNote")
  end
end

-- Sets ptr's inline note (NOTE2) to text, tFTF syntax as for setTftfText: creates the NOTE2
-- when there is none, replaces its text when there is exactly one. Read-write only.
function M.setNote(ptr, text)
  M.validateSetNote(ptr, text)
  local _, field = M.findInlineNotes(ptr)
  if not field then
    field = fhCreateItem("NOTE2", ptr)
    familyHelper.checkCreated(field, "setNote: failed to create the NOTE2 note")
  end
  writeTftf(field, text, "setNote")
end

return M
