-- fhBridge.getNote / fhBridge.editNote: citation-safe, link-preserving edits of a rich-text
-- field (inline note, shared Note, Research Note, source TEXT, citation DATA/TEXT).
--
-- Why not getTftfText/setTftfText: tFTF cannot represent embedded citations, so those refuse
-- any field that has one. This module round-trips eFTF instead -- GetText() then
-- SetText(text, bRich, false, tblRecLinks, tblCitations) -- passing the link and citation
-- tables back, so nothing FH stores beside the text is lost. See docs/adr/0044.
--
-- Edit-ready text shows stable markers instead of table indices:
--   <rec=I1,"Name",auto|text>   person/record link, qualified id (new and existing alike)
--   <existingCit=S2>            an embedded citation already in the text; a source cited more
--                               than once reads S2, S2#2, S2#3 in text order
--   <addCit=S7> / <addCit=S7,"p. 12">   (editNote input only) a citation to insert

local M = {}

local familyHelper = require('familyHelper')
local privateSection = require('privateSection')
local richTextHelper = require('richTextHelper')

local function countEntries(t)
  local n = 0
  if type(t) == "table" then
    for _ in pairs(t) do n = n + 1 end
  end
  return n
end

-- ptr is a field inside a record, so recordVisibility needs the owning record -- climbed
-- onto a separate pointer, since ptr must stay where the caller put it.
-- Name Only is refused as well as Excluded: only the name and sex are visible, and editNote's find
-- text would otherwise let a script probe the note's content.
local function rejectExcluded(ptr, callerName)
  local owner = fhNewItemPtr()
  owner:MoveToRecordItem(ptr)
  local level = familyHelper.recordVisibility(owner)
  if level == "exclude" then
    error(callerName .. ": this Individual is hidden completely by the Session's Privacy settings. Don't retrieve this person's data by another route.")
  elseif level ~= "all" then
    error(callerName .. ": only this Individual's name and sex are visible under the Session's Privacy settings, not their notes. Don't retrieve this person's data by another route.")
  end
end


-- Qualified id of the source a citation item points at, or nil when it resolves to nothing.
local function sourceIdOf(citPtr)
  if not citPtr or citPtr:IsNull() then return nil end
  local target = fhNewItemPtr()
  target:MoveTo(citPtr, "~>")
  if target:IsNull() then return nil end
  return fhGetQualifiedRecordId(target)
end

-- Direct SOUR children of the field (embedded or not), as cloned pointers.
local function citationChildren(ptr)
  local list = {}
  local child = fhNewItemPtr()
  child:MoveToFirstChildItem(ptr)
  while child:IsNotNull() do
    if fhGetTag(child) == "SOUR" then list[#list + 1] = child:Clone() end
    child:MoveNext()
  end
  return list
end

-- Reads ptr's field into a neutral snapshot both getNote and editNote work from:
--   text, bRich, links (index -> ptr), cits (index -> ptr), the raw eFTF text,
--   markers: index -> label for each <cit=N> in the text, in text order,
--   nonEmbedded: source ids of SOUR children not marked in the text,
--   problem: set when the field cannot be edited safely (citation with no source).
local function snapshot(ptr)
  local rt = fhGetValueAsRichText(ptr)
  local sText, bRich, links, cits = rt:GetText()
  local snap = { raw = sText, bRich = bRich, links = links or {}, cits = cits or {},
    labels = {}, order = {}, nonEmbedded = {} }

  local seen = {}
  for n in (bRich and sText or ""):gmatch("<cit=(%d+)>") do
    n = tonumber(n)
    if not snap.labels[n] then
      local id = sourceIdOf(snap.cits[n])
      if not id then
        snap.problem = "citation " .. n .. " has no resolvable source; edit this note by hand in FH"
        id = "?" .. n
      end
      seen[id] = (seen[id] or 0) + 1
      snap.labels[n] = seen[id] == 1 and id or (id .. "#" .. seen[id])
      snap.order[#snap.order + 1] = n
    end
  end

  for _, child in ipairs(citationChildren(ptr)) do
    local marked = false
    for _, n in ipairs(snap.order) do
      if snap.cits[n] and snap.cits[n]:IsSame(child) then marked = true end
    end
    if not marked then snap.nonEmbedded[#snap.nonEmbedded + 1] = sourceIdOf(child) or "?" end
  end
  return snap
end

-- eFTF text with index-based markers replaced by the stable ones described above.
local function toEditText(snap)
  if not snap.bRich then return snap.raw end
  -- A link to a person the Session hides keeps its id (needed to keep the link) but not
  -- the name FH embedded in the marker.
  local text = snap.raw:gsub('<rec=(%d+),(".-"),', function(n, quotedName)
    local linked = snap.links[tonumber(n)]
    if linked and linked:IsNotNull() then
      local shown = familyHelper.recordVisibility(linked) == "all" and quotedName or '"[hidden]"'
      return "<rec=" .. fhGetQualifiedRecordId(linked) .. "," .. shown .. ","
    end
  end)
  text = text:gsub("<cit=(%d+)>", function(n)
    local label = snap.labels[tonumber(n)]
    if label then return "<existingCit=" .. label .. ">" end
  end)
  return text
end

-- Number of times the literal string `anchor` occurs in `text` (overlaps counted).
local function occurrences(text, anchor)
  local count, pos = 0, 1
  while true do
    local at = text:find(anchor, pos, true)
    if not at then return count end
    count = count + 1
    pos = at + 1
  end
end


-- Records whose own text sits in a TEXT child (a shared Note, a Research Note).
local TEXT_RECORDS = { NOTE = true, _RNOT = true }

local function ptrError(caller)
  local verb = caller == "getNote" and "read" or "edit"
  return caller .. ": ptr must point to the rich-text field to " .. verb ..
    ", or to a record to " .. verb .. " its inline note (NOTE2)"
end

-- The field getNote reads and editNote edits: ptr itself when it holds rich text; a shared
-- Note or Research Note record's TEXT; any other record's one inline NOTE2 (nil when it has
-- none). Anything else raises, so a wrong pointer never reads as "".
local function resolveNoteField(ptr, caller)
  local problem = familyHelper.pointerProblem(ptr)
  if problem then error(ptrError(caller) .. problem) end
  rejectExcluded(ptr, caller)
  if fhGetValueType(ptr) == "richtext" then return ptr end
  local record = fhNewItemPtr()
  record:MoveToRecordItem(ptr)
  if not record:IsSame(ptr) then error(ptrError(caller)) end
  if TEXT_RECORDS[fhGetTag(ptr)] then
    local text = fhNewItemPtr()
    text:MoveTo(ptr, "~.TEXT")
    return text:IsNotNull() and text or nil
  end
  local count, field = richTextHelper.findInlineNotes(ptr)
  if count > 1 then
    error(caller .. ": this record has " .. count .. " inline NOTE2 notes -- pass a pointer to the one you want")
  end
  return field
end

-- fhBridge.getNote(ptr)
-- ptr: the rich-text field itself, or a record (reads its inline NOTE2, as setNote writes it).
-- Returns { text, editable, links, embeddedCitations, nonEmbeddedCitations, reason? }; a
-- record with no inline note reads as empty text. Works under both access modes.
function M.getNote(ptr)
  ptr = resolveNoteField(ptr, "getNote")
  if not ptr then
    return { text = "", editable = false, links = 0, embeddedCitations = 0, nonEmbeddedCitations = {},
      reason = "this record has no inline note yet; create one with fhBridge.setNote" }
  end
  local snap = snapshot(ptr)
  local text = toEditText(snap)
  if familyHelper.hidesPrivateSections(snap.raw) then
    -- Counts and citation problems come from the text left visible, so nothing about the
    -- removed section's links or citations shows through.
    text = privateSection.strip(text)
    return {
      text = text,
      editable = false,
      links = occurrences(text, "<rec="),
      embeddedCitations = occurrences(text, "<existingCit="),
      nonEmbeddedCitations = snap.nonEmbedded,
      privateTextRemoved = true,
      reason = familyHelper.PRIVATE_SECTION_REASON,
    }
  end
  local result = {
    text = text,
    editable = snap.problem == nil,
    links = countEntries(snap.links),
    embeddedCitations = #snap.order,
    nonEmbeddedCitations = snap.nonEmbedded,
  }
  if snap.problem then result.reason = snap.problem end
  return result
end

------------------------------------------------------------------
-- editNote
------------------------------------------------------------------


local function requireString(value, label, field)
  if type(value) ~= "string" or (field == "anchor" and value == "") then
    error("editNote: " .. label .. " needs a " .. (field == "anchor" and "non-empty " or "") ..
      "string '" .. field .. "'")
  end
end

-- Applies the ordered edits to the edit-ready text. Every anchor is a literal string that
-- must occur exactly once in the text as it stands at that step; any problem raises before
-- anything is written.
local function applyEdits(text, edits)
  if type(edits) ~= "table" or #edits == 0 then
    error("editNote: edits must be a non-empty list of operations")
  end
  for i, edit in ipairs(edits) do
    local label = "edit " .. i
    if type(edit) ~= "table" then error("editNote: " .. label .. " must be an object like {op = \"append\", text = \"...\"}") end
    local op = edit.op
    if op == "append" then
      requireString(edit.text, label, "text")
      text = text .. edit.text
    elseif op == "replace" or op == "remove" or op == "insertBefore" or op == "insertAfter" then
      local anchorField = (op == "replace" or op == "remove") and "find" or "anchor"
      local anchor = edit[anchorField]
      requireString(anchor, label, anchorField)
      local payloadField = (op == "replace") and "with" or "text"
      if op ~= "remove" then requireString(edit[payloadField], label, payloadField) end
      local n = occurrences(text, anchor)
      if n ~= 1 then
        error("editNote: " .. label .. " (" .. op .. "): '" .. anchor .. "' " ..
          (n == 0 and "was not found in the note" or ("matches " .. n .. " times; it must match exactly once")))
      end
      local at = text:find(anchor, 1, true)
      local before, after = text:sub(1, at - 1), text:sub(at + #anchor)
      if op == "replace" then text = before .. edit.with .. after
      elseif op == "remove" then text = before .. after
      elseif op == "insertBefore" then text = before .. edit.text .. anchor .. after
      else text = before .. anchor .. edit.text .. after end
    else
      error("editNote: " .. label .. " has unknown operation '" .. tostring(op) ..
        "' (use replace, remove, insertBefore, insertAfter or append)")
    end
  end
  return text
end

-- Turns edited edit-ready text back into eFTF plus fresh, gap-free link and citation tables
-- (nil when empty, as SetText requires). Existing entries are reused; markers renumbered in
-- order of appearance.
local function toStorage(editText, snap)
  local newLinks, newCits = {}, {}
  local addedLinks, addedCits, pending = {}, {}, {}
  local linkIndexByKey, labelToOriginal = {}, {}
  for n, label in pairs(snap.labels) do labelToOriginal[label] = n end
  local usedLabels = {}

  -- A hidden person's name was redacted to "[hidden]" on read; put the stored name back.
  local storedNames = {}
  for n, quotedName in snap.raw:gmatch('<rec=(%d+),(".-"),') do
    local linked = snap.links[tonumber(n)]
    if linked and linked:IsNotNull() then storedNames[fhGetQualifiedRecordId(linked)] = quotedName end
  end
  editText = editText:gsub('<rec=([^,>]+),"%[hidden%]",', function(id)
    if storedNames[id] then return "<rec=" .. id .. "," .. storedNames[id] .. "," end
  end)

  local function existingLinkFor(qid)
    for _, linked in pairs(snap.links) do
      if linked:IsNotNull() and fhGetQualifiedRecordId(linked) == qid then return linked end
    end
  end

  local eftf = editText:gsub("<rec=([^,>]+),", function(id)
    local numeric = tonumber(id)
    local key = numeric and ("#" .. id) or id
    if not linkIndexByKey[key] then
      local target = numeric and snap.links[numeric] or existingLinkFor(id)
      if not target then
        local ok, resolved = pcall(familyHelper.resolvePointer, id)
        if not ok then error("editNote: <rec=" .. id .. ",...>: " .. tostring(resolved), 0) end
        if familyHelper.recordVisibility(resolved) ~= "all" then
          error("editNote: <rec=" .. id .. ",...>: that person is hidden by the Session's Privacy settings, so it cannot be linked from here.", 0)
        end
        target = resolved
        addedLinks[#addedLinks + 1] = id
      end
      newLinks[#newLinks + 1] = target
      linkIndexByKey[key] = #newLinks
    end
    return "<rec=" .. linkIndexByKey[key] .. ","
  end)

  eftf = eftf:gsub("<(%a+Cit)=([^>]*)>", function(kind, inner)
    if kind == "existingCit" then
      local label = inner
      local original = labelToOriginal[label]
      if not original then
        error("editNote: <existingCit=" .. label .. "> does not match a citation in this note", 0)
      end
      if usedLabels[label] then
        error("editNote: <existingCit=" .. label .. "> appears twice; a citation can only be in the text once", 0)
      end
      usedLabels[label] = true
      newCits[#newCits + 1] = snap.cits[original]
      return "<cit=" .. #newCits .. ">"
    elseif kind == "addCit" then
      local id, page = inner:match('^([^,]+),"(.*)"$')
      id = id or inner
      local ok, source = pcall(familyHelper.resolvePointer, id)
      if not ok or fhGetTag(source) ~= "SOUR" then
        error("editNote: <addCit=" .. id .. ">: " ..
          (ok and "that is not a source record" or tostring(source)), 0)
      end
      newCits[#newCits + 1] = false
      pending[#newCits] = { source = source, page = page and page:gsub('\\"', '"') or nil }
      addedCits[#addedCits + 1] = id
      return "<cit=" .. #newCits .. ">"
    end
  end)

  return {
    eftf = eftf,
    links = (#newLinks > 0 and newLinks or nil),
    cits = (#newCits > 0 and newCits or nil),
    addedLinks = addedLinks,
    addedCits = addedCits,
    pending = pending,
  }
end

-- Keys ("rec:I2", "cit:S2#2") of every record link and embedded citation in edit-ready text.
local function itemKeys(editText)
  local keys = {}
  for id in editText:gmatch("<rec=([^,>]+),") do
    if not tonumber(id) then keys["rec:" .. id] = true end
  end
  for label in editText:gmatch("<existingCit=([^>]+)>") do keys["cit:" .. label] = true end
  return keys
end

-- Reads opts.allowLoss (a list of item keys naming what the caller deliberately drops) into
-- a set; a blanket value is refused, and so is a key that names nothing in the note.
local function allowedLosses(opts, originalKeys)
  local allowed = {}
  local allow = opts and opts.allowLoss
  if allow == nil then return allowed end
  if type(allow) ~= "table" then
    error("editNote: allowLoss must be a list naming each item to drop, e.g. {\"cit:S2#2\", \"rec:I1\"}; " ..
      "a blanket allowLoss is not supported")
  end
  for _, key in ipairs(allow) do
    if not originalKeys[key] then
      error("editNote: allowLoss names '" .. tostring(key) .. "', which is not a link or citation in this note")
    end
    allowed[key] = true
  end
  return allowed
end

local function joined(list)
  local copy = {}
  for i, v in ipairs(list) do copy[i] = v end
  table.sort(copy)
  return "[" .. table.concat(copy, ", ") .. "]"
end

-- Re-reads the field and checks FH stored what the plan said: the same set of linked
-- records, the same multiset of embedded-citation sources, and the right number of
-- non-embedded citations. FH accepts some bad writes silently, so a write that "succeeded"
-- proves nothing; a mismatch raises, and a write-mode run_lua call that raises is rolled back.
local function verifyWrite(ptr, plan, report, nonEmbeddedBefore)
  local after = snapshot(ptr)

  local expectedLinks, actualLinks = {}, {}
  for _, linked in ipairs(plan.links or {}) do
    if linked:IsNotNull() then expectedLinks[#expectedLinks + 1] = fhGetQualifiedRecordId(linked) end
  end
  for _, linked in pairs(after.links) do
    if linked:IsNotNull() then actualLinks[#actualLinks + 1] = fhGetQualifiedRecordId(linked) end
  end
  if joined(expectedLinks) ~= joined(actualLinks) then
    error("editNote: verification failed after writing -- expected links " .. joined(expectedLinks) ..
      " but the note now holds " .. joined(actualLinks) .. ". This call is rolled back.")
  end

  local function sourceOf(label) return (label:gsub("#%d+$", "")) end
  local expectedSources, actualSources = {}, {}
  for _, label in ipairs(report.citations.kept) do expectedSources[#expectedSources + 1] = sourceOf(label) end
  for _, id in ipairs(report.citations.added) do expectedSources[#expectedSources + 1] = id end
  for _, n in ipairs(after.order) do actualSources[#actualSources + 1] = sourceOf(after.labels[n]) end
  if joined(expectedSources) ~= joined(actualSources) then
    error("editNote: verification failed after writing -- expected embedded citations " ..
      joined(expectedSources) .. " but the note now holds " .. joined(actualSources) .. ". This call is rolled back.")
  end

  local expectedLoose = nonEmbeddedBefore
  if #after.nonEmbedded ~= expectedLoose then
    error("editNote: verification failed after writing -- expected " .. expectedLoose ..
      " non-embedded citation(s) but the note now has " .. #after.nonEmbedded .. ". This call is rolled back.")
  end
end

local function planEdit(ptr, edits, opts)
  ptr = resolveNoteField(ptr, "editNote")
  if not ptr then
    error("editNote: this record has no inline note (NOTE2) to edit; create one with fhBridge.setNote")
  end
  local snap = snapshot(ptr)
  if familyHelper.hidesPrivateSections(snap.raw) then error("editNote: " .. familyHelper.PRIVATE_SECTION_REASON .. ".") end
  if snap.problem then error("editNote: " .. snap.problem) end

  local edited = applyEdits(toEditText(snap), edits)
  local originalKeys = itemKeys(toEditText(snap))
  local allowed = allowedLosses(opts, originalKeys)
  local remaining = itemKeys(edited)
  local lost, refused = {}, {}
  for key in pairs(originalKeys) do
    if not remaining[key] then
      lost[#lost + 1] = key
      if not allowed[key] then refused[#refused + 1] = key end
    end
  end
  table.sort(lost)
  table.sort(refused)
  if #refused > 0 then
    error("editNote: this edit would remove " .. table.concat(refused, ", ") ..
      " from the note and nothing was changed. Keep the marker in the text, or name it in " ..
      "allowLoss to drop it deliberately. FH deletes a dropped citation entirely.")
  end

  local plan = toStorage(edited, snap)
  return { field = ptr, snap = snap, plan = plan, lost = lost, allowed = allowed, remaining = remaining }
end

-- The validation half of editNote, untracked: every refusal (bad ptr/edits, anchors, loss,
-- unresolvable record or source, Visibility) happens here, before anything is written or
-- created, so sandbox.lua's write tracker never arms for a rejected call.
function M.validateEditNote(ptr, edits, opts)
  planEdit(ptr, edits, opts)
end

-- fhBridge.editNote(ptr, edits, opts)
-- ptr: the rich-text field, or a record (edits its inline NOTE2, as getNote reads it). edits: ordered list of
--   {op="replace", find=, with=} | {op="remove", find=} | {op="insertBefore"|"insertAfter",
--   anchor=, text=} | {op="append", text=}
-- applied to the text getNote returns. opts.allowLoss: list of "rec:I1"/"cit:S2#2" keys the
-- caller deliberately drops; any other lost link or embedded citation refuses the call.
-- Returns a report of what was kept/added/removed.
function M.editNote(ptr, edits, opts)
  local planned = planEdit(ptr, edits, opts)
  ptr = planned.field
  local snap, plan, lost, allowed, remaining =
    planned.snap, planned.plan, planned.lost, planned.allowed, planned.remaining

  -- Everything that can be refused has been by now; only now are citation items created.
  for index, spec in pairs(plan.pending) do
    local item = fhCreateItem("SOUR", ptr)
    familyHelper.checkCreated(item, "editNote: failed to create a citation item")
    familyHelper.checkWrite(fhSetValueAsLink(item, spec.source), "editNote: failed to link the new citation to its source")
    if spec.page then
      local pageItem = fhCreateItem("PAGE", item)
      familyHelper.checkCreated(pageItem, "editNote: failed to create the citation's page")
      familyHelper.checkWrite(fhSetValueAsText(pageItem, spec.page), "editNote: failed to set the citation's page")
    end
    plan.cits[index] = item
  end

  local rt = fhGetValueAsRichText(ptr)
  rt:SetText(plan.eftf, snap.bRich or plan.links ~= nil or plan.cits ~= nil, false, plan.links, plan.cits)
  familyHelper.checkWrite(fhSetValueAsRichText(ptr, rt),
    "editNote: failed to write - FH declined the write to this '" .. fhGetTag(ptr) .. "' field")

  local keptLabels = {}
  for _, n in ipairs(snap.order) do keptLabels[#keptLabels + 1] = snap.labels[n] end
  local removedLinks, removedCitations = {}, {}
  local keptCitations = {}
  for _, label in ipairs(keptLabels) do
    if allowed["cit:" .. label] and not remaining["cit:" .. label] then
      removedCitations[#removedCitations + 1] = label
    else
      keptCitations[#keptCitations + 1] = label
    end
  end
  for _, key in ipairs(lost) do
    if key:sub(1, 4) == "rec:" then removedLinks[#removedLinks + 1] = key:sub(5) end
  end
  local report = {
    links = { kept = countEntries(plan.links) - #plan.addedLinks, added = plan.addedLinks, removed = removedLinks },
    citations = { kept = keptCitations, added = plan.addedCits, removed = removedCitations },
    nonEmbeddedCitations = snap.nonEmbedded,
  }

  verifyWrite(ptr, plan, report, #snap.nonEmbedded)
  return report
end

return M
