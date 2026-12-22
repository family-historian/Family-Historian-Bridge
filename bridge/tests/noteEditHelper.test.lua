-- Standalone tests for noteEditHelper.lua. Run with: lua bridge/tests/noteEditHelper.test.lua
-- No FH/socket dependency. The fake below models just enough of FH for getNote/editNote:
-- nodes (records, fields, citation items) addressed through pointer objects, a RichText
-- whose GetText()/SetText() round-trip the 4-value shape (text, bRich, tblRecLinks,
-- tblCitations), and fhSetValueAsRichText storing that state back so a fresh read sees it.

package.path = package.path .. ';' .. arg[0]:match("(.*[/\\])") .. '../?.lua'
  .. ';' .. arg[0]:match("(.*[/\\])") .. '?.lua'

local t = require('testHelpers').new()
local check, contains = t.check, t.contains

------------------------------------------------------------------
-- Fake FH world
------------------------------------------------------------------

local Ptr = {}
Ptr.__index = Ptr

local function newPtr(ref) return setmetatable({ ref = ref }, Ptr) end

function Ptr:IsNull() return self.ref == nil end
function Ptr:IsNotNull() return self.ref ~= nil end
function Ptr:IsSame(other) return self.ref ~= nil and self.ref == other.ref end
function Ptr:Clone() return newPtr(self.ref) end
function Ptr:MoveToFirstChildItem(parent)
  self.sibs = parent.ref and parent.ref.kids or {}
  self.idx = 1
  self.ref = self.sibs[1]
end
function Ptr:MoveNext()
  self.idx = self.idx + 1
  self.ref = self.sibs[self.idx]
end
function Ptr:MoveToRecordItem(other) self.ref = other.ref and (other.ref.owner or other.ref) end
function Ptr:MoveTo(other, dataRef)
  if dataRef == '~>' then self.ref = other.ref and other.ref.target
  elseif dataRef == '~.TEXT' then
    self.ref = nil
    for _, kid in ipairs(other.ref and other.ref.kids or {}) do
      if kid.tag == 'TEXT' then self.ref = kid break end
    end
  else self.ref = nil end
end

local records
local function resetWorld()
  records = {}
end
local function addRecord(tag, id, extra)
  local node = { tag = tag, qid = (({ INDI = 'I', SOUR = 'S', FAM = 'F' })[tag]) .. id, kids = {} }
  for k, v in pairs(extra or {}) do node[k] = v end
  records[tag .. id] = node
  return newPtr(node)
end

fhNewItemPtr = function() return newPtr(nil) end
function Ptr:MoveToRecordById(tag, id) self.ref = records[tag .. id] end
fhGetTag = function(ptr) return ptr.ref and ptr.ref.tag end
-- Only nodes holding rich text (a store) report a value type; records and facts store none.
fhGetValueType = function(ptr) return (ptr.ref and ptr.ref.store) and 'richtext' or '' end
fhGetQualifiedRecordId = function(ptr) return ptr.ref.qid end

local fhSetValueAsRichTextFail = false
local dropCitationOnSave = false   -- simulates FH silently losing a citation on save
local dropLinkOnSave = false
fhGetValueAsRichText = function(ptr)
  local s = ptr.ref.store
  local rt = { state = { text = s.text, bRich = s.bRich, links = s.links, cits = s.cits } }
  return setmetatable(rt, { __index = {
    GetText = function(self)
      local copyL, copyC
      if self.state.links then copyL = {}; for i, p in pairs(self.state.links) do copyL[i] = p end end
      if self.state.cits then copyC = {}; for i, p in pairs(self.state.cits) do copyC[i] = p end end
      return self.state.text, self.state.bRich, copyL, copyC
    end,
    SetText = function(self, text, bRich, bTftf, links, cits)
      self.state = { text = text, bRich = bRich, links = links, cits = cits }
    end,
  } })
end
fhNewRichText = function()
  return fhGetValueAsRichText({ ref = { store = { text = '', bRich = true } } })
end
local writes = {}
fhSetValueAsRichText = function(ptr, rt)
  table.insert(writes, { ptr = ptr, state = rt.state })
  if fhSetValueAsRichTextFail then return false end
  local cits, links = rt.state.cits, rt.state.links
  if dropCitationOnSave and cits then cits = { table.unpack(cits, 1, #cits - 1) } end
  if dropLinkOnSave and links then links = { table.unpack(links, 1, #links - 1) } end
  -- FH deletes the SOUR child of a citation dropped from the table (live-verified).
  local previous = ptr.ref.store and ptr.ref.store.cits or {}
  for _, old in ipairs(previous) do
    local kept = false
    for _, new in ipairs(cits or {}) do if new == old then kept = true end end
    if not kept then
      for i, kid in ipairs(ptr.ref.kids) do
        if kid == old.ref then table.remove(ptr.ref.kids, i) break end
      end
    end
  end
  ptr.ref.store = { text = rt.state.text, bRich = rt.state.bRich, links = links, cits = cits }
  return true
end

local created = {}
fhCreateItem = function(tag, parent)
  local node = { tag = tag, kids = {}, owner = parent.ref.owner or parent.ref }
  table.insert(parent.ref.kids, node)
  table.insert(created, node)
  return newPtr(node)
end
fhSetValueAsLink = function(ptr, target) ptr.ref.target = target.ref; return true end
fhSetValueAsText = function(ptr, value) ptr.ref.value = value; return true end

local familyHelper = require('familyHelper')
local noteEditHelper = require('noteEditHelper')

-- A note field on a scratch person: kids are its SOUR citation items, store is its text.
local function newNote(store, citationNodes, owner)
  local person = { tag = 'INDI', qid = 'I100', kids = {} }
  local field = { tag = 'NOTE2', kids = citationNodes or {}, store = store, owner = owner or person }
  return newPtr(field)
end
local function citNode(sourcePtr)
  return { tag = 'SOUR', kids = {}, target = sourcePtr and sourcePtr.ref or nil }
end

resetWorld()
local i1 = addRecord('INDI', 1)
local i2 = addRecord('INDI', 2)
local s2 = addRecord('SOUR', 2)
local s7 = addRecord('SOUR', 7)

------------------------------------------------------------------
-- getNote: person links by qualified id, citations as existingCit with repeats numbered,
-- non-embedded citations reported separately.
------------------------------------------------------------------

local citA, citB, citC = citNode(s2), citNode(s2), citNode(s7)
local noteA = newNote({
  text = 'Born to <rec=1,"Anthony MUNRO",auto> and <rec=2,"Julia FISH",text>. Claim<cit=1>. Again<cit=2>. End.',
  bRich = true,
  links = { [1] = i1, [2] = i2 },
  cits = { [1] = newPtr(citA), [2] = newPtr(citB) },
}, { citA, citB, citC })

local got = noteEditHelper.getNote(noteA)
check(got.editable == true, 'a note with links and citations is editable')
check(got.text == 'Born to <rec=I1,"Anthony MUNRO",auto> and <rec=I2,"Julia FISH",text>. Claim<existingCit=S2>. Again<existingCit=S2#2>. End.',
  'links become <rec=QualifiedId,...> and citations <existingCit=Source>, repeats numbered in text order')
check(got.links == 2 and got.embeddedCitations == 2, 'counts of links and embedded citations are reported')
check(#got.nonEmbeddedCitations == 1 and got.nonEmbeddedCitations[1] == 'S7',
  'a citation attached to the note but not in its text is reported as non-embedded, not in the text')

------------------------------------------------------------------
-- getNote: plain text and errors
------------------------------------------------------------------

local plain = newNote({ text = 'Just words.', bRich = false })
local gotPlain = noteEditHelper.getNote(plain)
check(gotPlain.editable == true and gotPlain.text == 'Just words.' and gotPlain.links == 0 and gotPlain.embeddedCitations == 0,
  'plain text passes through with zero links and citations')

local okBad, errBad = pcall(noteEditHelper.getNote, newPtr(nil))
check(okBad == false and contains(errBad, 'getNote'), 'a Null pointer is rejected with an error naming getNote')

local citNoTarget = citNode(nil)
local noteNullCit = newNote({
  text = 'Claim<cit=1>.', bRich = true, links = nil, cits = { [1] = newPtr(citNoTarget) },
}, { citNoTarget })
local gotNull = noteEditHelper.getNote(noteNullCit)
check(gotNull.editable == false and contains(gotNull.reason, 'no resolvable source'),
  'a citation with no resolvable source makes the note not editable, with a reason')

------------------------------------------------------------------
-- editNote: text edits keep every link and citation; anchors must match exactly once.
------------------------------------------------------------------

local function stateOf(notePtr)
  local s = notePtr.ref.store
  return s.text, s.links, s.cits
end

local function freshNote()
  local cA, cB, cC = citNode(s2), citNode(s2), citNode(s7)
  local note = newNote({
    text = 'Born to <rec=1,"Anthony MUNRO",auto> and <rec=2,"Julia FISH",text>. Claim<cit=1>. Again<cit=2>. End.',
    bRich = true,
    links = { [1] = i1, [2] = i2 },
    cits = { [1] = newPtr(cA), [2] = newPtr(cB) },
  }, { cA, cB, cC })
  return note, cA, cB, cC
end

local note1, cit1 = freshNote()
local r1 = noteEditHelper.editNote(note1, {
  { op = 'replace', find = 'Born to', with = 'Born the child of' },
})
local text1, links1, cits1 = stateOf(note1)
check(text1 == 'Born the child of <rec=1,"Anthony MUNRO",auto> and <rec=2,"Julia FISH",text>. Claim<cit=1>. Again<cit=2>. End.',
  'replace changes only the matched wording; link and citation markers keep their indices')
check(links1[1] == i1 and links1[2] == i2 and cits1[1].ref == cit1 and #cits1 == 2,
  'the link and citation tables are passed back with the same entries')
check(r1.links.kept == 2 and #r1.citations.kept == 2 and #r1.citations.added == 0 and #r1.citations.removed == 0,
  'the report counts links and citations kept, none added or removed')
check(#r1.nonEmbeddedCitations == 1, 'the report lists the untouched non-embedded citation')

local note2 = freshNote()
noteEditHelper.editNote(note2, {
  { op = 'insertBefore', anchor = ' End.', text = ' Middle.' },
  { op = 'insertAfter', anchor = 'Claim<existingCit=S2>.', text = ' More.' },
  { op = 'append', text = ' Appended.' },
  { op = 'remove', find = ' Middle.' },
})
check((stateOf(note2)) == 'Born to <rec=1,"Anthony MUNRO",auto> and <rec=2,"Julia FISH",text>. Claim<cit=1>. More. Again<cit=2>. End. Appended.',
  'insertBefore, insertAfter, append and remove apply in order, markers untouched')

local note3 = freshNote()
local before3 = (stateOf(note3))
local okAnchor, errAnchor = pcall(noteEditHelper.editNote, note3, {
  { op = 'replace', find = 'Born to', with = 'X' },
  { op = 'replace', find = 'no such text', with = 'Y' },
})
check(okAnchor == false and contains(errAnchor, 'no such text') and contains(errAnchor, 'edit 2'),
  'an anchor that matches nothing is an error naming the edit and the anchor')
check((stateOf(note3)) == before3 and #writes == 2, 'a failed anchor writes nothing, not even the earlier edit')

local okTwice, errTwice = pcall(noteEditHelper.editNote, freshNote(), { { op = 'remove', find = 'Cit=S2' } })
check(okTwice == false and contains(errTwice, '2 times'), 'an anchor that matches more than once is refused, saying how many')

local okOp, errOp = pcall(noteEditHelper.editNote, freshNote(), { { op = 'frobnicate', find = 'End' } })
check(okOp == false and contains(errOp, 'frobnicate'), 'an unknown operation is refused')
local okEmpty = pcall(noteEditHelper.editNote, freshNote(), {})
check(okEmpty == false, 'an empty edit list is refused')

------------------------------------------------------------------
-- editNote: new person link and new citations are inserted mid-text; an unresolvable
-- record or source is refused before anything is written or created.
------------------------------------------------------------------

local i3 = addRecord('INDI', 3)
local s8 = addRecord('SOUR', 8)

local note4, _, _, cit4c = freshNote()
local r4 = noteEditHelper.editNote(note4, {
  { op = 'insertAfter', anchor = 'Claim<existingCit=S2>.', text = ' Lived with <rec=I3,"Susan",auto>.<addCit=S8>' },
})
local text4, links4, cits4 = stateOf(note4)
check(text4 == 'Born to <rec=1,"Anthony MUNRO",auto> and <rec=2,"Julia FISH",text>. Claim<cit=1>. Lived with <rec=3,"Susan",auto>.<cit=2> Again<cit=3>. End.',
  'a new person link and a new citation are spliced in mid-text and the markers renumbered in order of appearance')
check(links4[3] == i3 or (links4[3] and links4[3].ref == i3.ref), 'the new person is added to the link table')
check(#cits4 == 3 and cits4[2].ref.target == s8.ref, 'the new citation is a real SOUR item pointing at the source')
check(cits4[1].ref ~= cits4[2].ref and cits4[3].ref ~= cits4[2].ref, 'existing citations keep their own items')
check(#r4.links.added == 1 and r4.links.added[1] == 'I3', 'the report lists the added link')
check(#r4.citations.added == 1 and r4.citations.added[1] == 'S8', 'the report lists the added citation')
check(#note4.ref.kids == 4, 'exactly one SOUR child was created for the new citation')

local note5 = freshNote()
noteEditHelper.editNote(note5, { { op = 'append', text = ' Note<addCit=S7,"p. 12">' } })
local pageNode
for _, node in ipairs(note5.ref.kids) do
  if node.tag == 'SOUR' and node.target == s7.ref then
    for _, kid in ipairs(node.kids) do if kid.tag == 'PAGE' then pageNode = kid end end
  end
end
check(pageNode ~= nil and pageNode.value == 'p. 12', 'an optional quoted detail becomes the new citation\'s page')

local note6 = freshNote()
local createdBefore, writesBefore = #created, #writes
local okSrc, errSrc = pcall(noteEditHelper.editNote, note6, { { op = 'append', text = ' X<addCit=S99>' } })
check(okSrc == false and contains(errSrc, 'S99'), 'a citation to a source that does not exist is refused, naming it')
check(#created == createdBefore and #writes == writesBefore, 'a refused citation creates no item and writes nothing')

local okRec, errRec = pcall(noteEditHelper.editNote, freshNote(), { { op = 'append', text = ' <rec=I99,"Nobody",auto>' } })
check(okRec == false and contains(errRec, 'I99'), 'a link to a record that does not exist is refused, naming it')

------------------------------------------------------------------
-- editNote: loss of a link or embedded citation is refused and named; allowLoss names items
-- one at a time; an allowed citation removal deletes it (FH deletes the SOUR child with the table entry).
------------------------------------------------------------------

local note7 = freshNote()
local before7, writes7 = (stateOf(note7)), #writes
local okLoss, errLoss = pcall(noteEditHelper.editNote, note7, { { op = 'remove', find = ' Again<existingCit=S2#2>.' } })
check(okLoss == false and contains(errLoss, 'cit:S2#2'), 'removing text that carries a citation is refused, naming cit:S2#2')
check((stateOf(note7)) == before7 and #writes == writes7, 'a refused loss writes nothing')

local okLink, errLink = pcall(noteEditHelper.editNote, freshNote(), { { op = 'remove', find = ' and <rec=I2,"Julia FISH",text>' } })
check(okLink == false and contains(errLink, 'rec:I2'), 'removing a person link is refused, naming rec:I2')

local okBlanket, errBlanket = pcall(noteEditHelper.editNote, freshNote(),
  { { op = 'remove', find = ' Again<existingCit=S2#2>.' } }, { allowLoss = true })
check(okBlanket == false and contains(errBlanket, 'allowLoss'), 'a blanket allowLoss = true is not accepted')

local okTypo, errTypo = pcall(noteEditHelper.editNote, freshNote(),
  { { op = 'append', text = ' x' } }, { allowLoss = { 'cit:S9' } })
check(okTypo == false and contains(errTypo, 'cit:S9'), 'an allowLoss entry that names nothing in the note is refused as a likely typo')

local note8, _, cit8b = freshNote()
local r8 = noteEditHelper.editNote(note8, { { op = 'remove', find = ' Again<existingCit=S2#2>.' } },
  { allowLoss = { 'cit:S2#2' } })
local text8, _, cits8 = stateOf(note8)
check(text8 == 'Born to <rec=1,"Anthony MUNRO",auto> and <rec=2,"Julia FISH",text>. Claim<cit=1>. End.',
  'the allowed removal goes through')
check(#cits8 == 1, 'the removed citation is dropped from the table')
check(r8.citations.removed[1] == 'S2#2' and #r8.citations.kept == 1, 'the report lists the citation as removed')
check(#note8.ref.kids == 2, 'the removed citation\'s SOUR child is gone with it, leaving the other two children')

local note9 = freshNote()
local r9 = noteEditHelper.editNote(note9, { { op = 'remove', find = ' and <rec=I2,"Julia FISH",text>' } },
  { allowLoss = { 'rec:I2' } })
check(r9.links.removed[1] == 'I2' and r9.links.kept == 1, 'an allowed link removal is reported and the link table shrinks')

local note10 = freshNote()
local r10 = noteEditHelper.editNote(note10, {
  { op = 'remove', find = 'Claim<existingCit=S2>' },
  { op = 'append', text = ' Moved<existingCit=S2>' },
})
check(r10 ~= nil and #r10.citations.removed == 0, 'moving a citation marker elsewhere in the text is not a loss')

------------------------------------------------------------------
-- editNote: the write is verified by re-reading the field; a mismatch raises (a write-mode
-- run_lua call that raises is rolled back by the sandbox).
------------------------------------------------------------------

dropCitationOnSave = true
local okDrop, errDrop = pcall(noteEditHelper.editNote, freshNote(), { { op = 'append', text = ' more' } })
dropCitationOnSave = false
check(okDrop == false and contains(errDrop, 'verification') and contains(errDrop, 'citation'),
  'a citation FH silently dropped on save is caught by verification and raises')

dropLinkOnSave = true
local okDropLink, errDropLink = pcall(noteEditHelper.editNote, freshNote(), { { op = 'append', text = ' more' } })
dropLinkOnSave = false
check(okDropLink == false and contains(errDropLink, 'verification') and contains(errDropLink, 'link'),
  'a link FH silently dropped on save is caught by verification and raises')

fhSetValueAsRichTextFail = true
local okFail, errFail = pcall(noteEditHelper.editNote, freshNote(), { { op = 'append', text = ' more' } })
fhSetValueAsRichTextFail = false
check(okFail == false and contains(errFail, 'editNote'), 'a write FH declines raises')

------------------------------------------------------------------
-- Visibility: Excluded owner, links to hidden people, [[private]] text under restricted
-- Private visibility.
------------------------------------------------------------------

local function flagged(flag)
  return { tag = 'INDI', qid = 'I200', kids = { { tag = '_FLGS', kids = { { tag = flag, kids = {} } } } } }
end

familyHelper.setPrivacySettings({ privateVisibility = 'exclude', livingVisibility = 'all' })
local excludedNote = newNote({ text = 'Secret.', bRich = false }, nil, flagged('__PRIVATE'))
local okExR, errExR = pcall(noteEditHelper.getNote, excludedNote)
check(okExR == false and contains(errExR, 'hidden completely'), 'getNote refuses a note owned by an Excluded person')
local okExW, errExW = pcall(noteEditHelper.editNote, excludedNote, { { op = 'append', text = ' x' } })
check(okExW == false and contains(errExW, 'hidden completely'), 'editNote refuses a note owned by an Excluded person')
familyHelper.setPrivacySettings(nil)

-- Name Only shows a person's name, not their notes; editNote's find text could probe the
-- note's content, so it is refused too.
familyHelper.setPrivacySettings({ privateVisibility = 'all', livingVisibility = 'nameOnly' })
local nameOnlyNote = newNote({ text = 'Detail.', bRich = false }, nil, flagged('__LIVING'))
local okNoR, errNoR = pcall(noteEditHelper.getNote, nameOnlyNote)
check(okNoR == false and contains(errNoR, 'Privacy settings'), 'getNote refuses a note owned by a Name Only person')
local okNoW, errNoW = pcall(noteEditHelper.editNote, nameOnlyNote, { { op = 'append', text = ' x' } })
check(okNoW == false and contains(errNoW, 'Privacy settings'), 'editNote refuses a note owned by a Name Only person')
familyHelper.setPrivacySettings(nil)

local hidden = addRecord('INDI', 5, { kids = { { tag = '_FLGS', kids = { { tag = '__LIVING', kids = {} } } } } })
familyHelper.setPrivacySettings({ privateVisibility = 'all', livingVisibility = 'nameOnly' })
local writesVis = #writes
local okHid, errHid = pcall(noteEditHelper.editNote, freshNote(), { { op = 'append', text = ' <rec=I5,"Living Person",auto>' } })
check(okHid == false and contains(errHid, 'I5') and #writes == writesVis,
  'inserting a link to a person whose Visibility is below all is refused and writes nothing')
-- links already in the note are preserved untouched even when that person is now hidden
local noteWithHidden = newNote({ text = 'See <rec=1,"Living Person",auto>.', bRich = true, links = { [1] = hidden } })
local okKeep = pcall(noteEditHelper.editNote, noteWithHidden, { { op = 'append', text = ' Added.' } })
check(okKeep == true, 'an existing link to a hidden person is preserved when the edit does not touch it')
familyHelper.setPrivacySettings(nil)

familyHelper.setPrivacySettings({ privateVisibility = 'nameOnly', livingVisibility = 'all' })
local privateNote = newNote({ text = 'Public. [[Private rumour.]] More.', bRich = true })
local okPriv, errPriv = pcall(noteEditHelper.editNote, privateNote, { { op = 'append', text = ' x' } })
check(okPriv == false and contains(errPriv, 'Private section'), 'editing a note with a Private section while the Private level is restricted is refused')
local privRead = noteEditHelper.getNote(privateNote)
check(privRead.text == 'Public.  More.', 'getNote returns the note with its Private section removed')
check(privRead.privateTextRemoved == true, 'getNote flags that Private text was removed')
check(privRead.editable == false and contains(privRead.reason, 'Private section'), 'getNote marks the note not editable, saying why')
local unclosedRead = noteEditHelper.getNote(newNote({ text = 'Open [[never closed', bRich = false }))
check(unclosedRead.text == 'Open ' and unclosedRead.privateTextRemoved == true, 'an unclosed [[ in a plain note removes to the end')
local cleanRead = noteEditHelper.getNote(freshNote())
check(cleanRead.privateTextRemoved == nil, 'a note with no Private section carries no flag')
local cP1, cP2 = citNode(s2), citNode(s7)
local mixedRead = noteEditHelper.getNote(newNote({
  text = 'See <rec=1,"Anthony MUNRO",auto>. Claim<cit=1>. [[Also <rec=2,"Julia FISH",auto><cit=2>]]',
  bRich = true,
  links = { [1] = i1, [2] = i2 },
  cits = { [1] = newPtr(cP1), [2] = newPtr(cP2) },
}, { cP1, cP2 }))
check(not contains(mixedRead.text, 'Julia') and not contains(mixedRead.text, 'S7'), 'a link and citation inside a Private section are removed with it')
check(mixedRead.links == 1 and mixedRead.embeddedCitations == 1 and #mixedRead.nonEmbeddedCitations == 0,
  'link and citation counts leave out those inside a removed Private section')
familyHelper.setPrivacySettings(nil)
local fullRead = noteEditHelper.getNote(newNote({ text = 'Public. [[Private rumour.]] More.', bRich = true }))
check(fullRead.text == 'Public. [[Private rumour.]] More.' and fullRead.privateTextRemoved == nil and fullRead.editable == true,
  'under Full access getNote returns the Private section, unflagged and editable')
local okPrivAll = pcall(noteEditHelper.editNote, newNote({ text = 'Public. [[Private rumour.]] More.', bRich = true }), { { op = 'append', text = ' x' } })
check(okPrivAll == true, 'the same note is editable when Private visibility is unrestricted')

------------------------------------------------------------------
-- validateEditNote: the same refusals, with no write and no created item either way.
------------------------------------------------------------------

local createdV, writesV = #created, #writes
check(pcall(noteEditHelper.validateEditNote, freshNote(), { { op = 'append', text = ' ok<addCit=S8>' } }) == true,
  'validateEditNote accepts an edit editNote would accept')
check(pcall(noteEditHelper.validateEditNote, freshNote(), { { op = 'remove', find = ' Again<existingCit=S2#2>.' } }) == false,
  'validateEditNote refuses an edit that would lose a citation')
check(#created == createdV and #writes == writesV, 'validateEditNote never creates an item or writes')

-- Review fixes: hidden names are redacted on read; literal <cit=N> in plain text is just text;
-- non-table edits get a clear error.
familyHelper.setPrivacySettings({ privateVisibility = 'all', livingVisibility = 'nameOnly' })
local hiddenRead = noteEditHelper.getNote(newNote({ text = 'See <rec=1,"Living Person",auto>.', bRich = true, links = { [1] = hidden } }))
check(not contains(hiddenRead.text, 'Living Person') and contains(hiddenRead.text, '<rec=I5,'), 'getNote redacts the name of a hidden person but keeps the id')
familyHelper.setPrivacySettings(nil)
local plainCit = noteEditHelper.getNote(newNote({ text = 'literal <cit=3> text', bRich = false }))
check(plainCit.editable == true and plainCit.text == 'literal <cit=3> text', 'literal <cit=N> in a plain-text note does not make it uneditable')
local okNonTable, errNonTable = pcall(noteEditHelper.editNote, freshNote(), { 'append' })
check(okNonTable == false and contains(errNonTable, 'edit 1 must be an object'), 'a non-table edit gets a clear error')

-- A link to a hidden person reads back as "[hidden]" but an unrelated edit must keep its stored name.
familyHelper.setPrivacySettings({ privateVisibility = 'all', livingVisibility = 'nameOnly' })
local keepName = newNote({ text = 'See <rec=1,"Living Person",text> and more.', bRich = true, links = { [1] = hidden } })
check(contains(noteEditHelper.getNote(keepName).text, '"[hidden]"'), 'a hidden person shows as [hidden] on read')
noteEditHelper.editNote(keepName, { { op = 'append', text = ' Added.' } })
local keptText = stateOf(keepName)
check(contains(keptText, '"Living Person"') and not contains(keptText, '[hidden]'), 'an unrelated edit stores the hidden person\'s original name, not [hidden]')
familyHelper.setPrivacySettings(nil)

------------------------------------------------------------------
-- getNote on a record pointer reads that record's inline note (NOTE2), symmetric with
-- setNote; any other pointer that is not a rich-text field is an error, never "".
------------------------------------------------------------------

local function personWithNotes(qid, notes, extraKids)
  local person = { tag = 'INDI', qid = qid, kids = {} }
  for _, kid in ipairs(extraKids or {}) do table.insert(person.kids, kid) end
  for _, store in ipairs(notes) do
    table.insert(person.kids, { tag = 'NOTE2', kids = {}, store = store, owner = person })
  end
  return newPtr(person)
end

local recRead = noteEditHelper.getNote(personWithNotes('I300', { { text = 'hello', bRich = false } }))
check(recRead.text == 'hello' and recRead.editable == true, 'getNote on a record pointer returns its inline NOTE2 text')

local linkRead = noteEditHelper.getNote(personWithNotes('I301', { { text = 'Son of <rec=1,"Anthony MUNRO",auto>.', bRich = true, links = { [1] = i1 } } }))
check(linkRead.text == 'Son of <rec=I1,"Anthony MUNRO",auto>.' and linkRead.links == 1,
  'a record pointer reads the NOTE2 exactly as the NOTE2 pointer would, links included')

local noNote = noteEditHelper.getNote(personWithNotes('I302', {}, { { tag = 'NOTE', kids = {} } }))
check(noNote.text == '' and noNote.links == 0,
  'a record with no inline note (a shared NOTE link is not one) reads as empty text')
check(noNote.editable == false and contains(noNote.reason, 'setNote'),
  'that empty note is not editable, and the reason points to setNote')

local okTwoNotes, errTwoNotes = pcall(noteEditHelper.getNote, personWithNotes('I303', { { text = 'a', bRich = false }, { text = 'b', bRich = false } }))
check(okTwoNotes == false and contains(errTwoNotes, 'getNote') and contains(errTwoNotes, '2'),
  'a record with several inline notes is refused, naming the count')

local fact = { tag = 'BIRT', kids = {} }
local factOwner = { tag = 'INDI', qid = 'I304', kids = { fact } }
fact.owner = factOwner
local okFact, errFact = pcall(noteEditHelper.getNote, newPtr(fact))
check(okFact == false and contains(errFact, 'getNote: ptr must point to the rich-text field'),
  'a pointer that is neither a rich-text field nor a record is an error, not an empty note')

local sharedNote = { tag = 'NOTE', qid = 'N1', kids = {} }
table.insert(sharedNote.kids, { tag = 'TEXT', kids = {}, store = { text = 'Shared text', bRich = false }, owner = sharedNote })
check(noteEditHelper.getNote(newPtr(sharedNote)).text == 'Shared text',
  'a shared Note record pointer reads its TEXT, not an empty inline note')
local researchNote = { tag = '_RNOT', qid = 'R1', kids = {} }
table.insert(researchNote.kids, { tag = 'TEXT', kids = {}, store = { text = 'To do', bRich = false }, owner = researchNote })
check(noteEditHelper.getNote(newPtr(researchNote)).text == 'To do', 'a Research Note record pointer reads its TEXT')

-- editNote resolves a record pointer the same way getNote does, so it edits the text getNote
-- returned: the NOTE2 changes, and a new citation goes under the NOTE2, not the record.
local editPerson = personWithNotes('I306', { { text = 'Born here.', bRich = false } })
local editField = editPerson.ref.kids[1]
noteEditHelper.editNote(editPerson, { { op = 'append', text = ' Cited<addCit=S7>.' } })
check(contains(editField.store.text, 'Born here. Cited<cit='), 'editNote on a record pointer edits its inline note')
check(#editField.kids == 1 and editField.kids[1].tag == 'SOUR' and #editPerson.ref.kids == 1,
  'a citation added through a record pointer is created under the NOTE2, not under the record')

local writesNoNote, createdNoNote = #writes, #created
local okNoNote, errNoNote = pcall(noteEditHelper.editNote, personWithNotes('I307', {}), { { op = 'append', text = 'x' } })
check(okNoNote == false and contains(errNoNote, 'editNote') and contains(errNoNote, 'setNote'),
  'editNote on a record with no inline note refuses, pointing to setNote')
check(#writes == writesNoNote and #created == createdNoNote, 'that refusal writes and creates nothing')
local okEditFact, errEditFact = pcall(noteEditHelper.validateEditNote, newPtr(fact), { { op = 'append', text = 'x' } })
check(okEditFact == false and contains(errEditFact, 'editNote: ptr must point to the rich-text field'),
  'editNote refuses a pointer that is neither a rich-text field nor a record, naming editNote')

familyHelper.setPrivacySettings({ privateVisibility = 'nameOnly', livingVisibility = 'all' })
local recPriv = noteEditHelper.getNote(personWithNotes('I305', { { text = 'Public. [[Private rumour.]] More.', bRich = true } }))
check(recPriv.text == 'Public.  More.' and recPriv.privateTextRemoved == true and recPriv.editable == false,
  'via a record pointer, Private sections are removed and flagged just as for the field pointer')
familyHelper.setPrivacySettings(nil)

familyHelper.setPrivacySettings({ privateVisibility = 'exclude', livingVisibility = 'all' })
local hiddenPerson = flagged('__PRIVATE')
table.insert(hiddenPerson.kids, { tag = 'NOTE2', kids = {}, store = { text = 'Secret.', bRich = false }, owner = hiddenPerson })
local okHidRec, errHidRec = pcall(noteEditHelper.getNote, newPtr(hiddenPerson))
check(okHidRec == false and contains(errHidRec, 'hidden completely'), 'getNote refuses the record pointer of a hidden person')
familyHelper.setPrivacySettings(nil)

t.report()
