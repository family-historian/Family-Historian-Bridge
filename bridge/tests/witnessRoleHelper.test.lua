-- Standalone tests for witnessRoleHelper.lua. Run with: lua bridge/tests/witnessRoleHelper.test.lua
-- No FH/socket dependency; fakes an in-memory item tree, record enumeration, fhGetFactTypeInfo and fhUtils.addWitness.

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

local QUALIFIED_ID_PREFIX = { INDI = "I", FAM = "F", SOUR = "S", OBJE = "O", NOTE = "N" }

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

function PtrMethods:MoveToRecordById(tag, id)
  for _, node in ipairs(recordsByTag[tag] or {}) do
    if node.id == id then self.node = node return end
  end
  self.node = nil
end

function PtrMethods:MoveTo(parentPtr, dataReference)
  local tag = dataReference:match("^~%.(.+)$")
  assert(tag, "fake MoveTo only supports '~.TAG' data references, got: " .. tostring(dataReference))
  self.node = nil
  self.list = (parentPtr.node and parentPtr.node.children) or {}
  for i, child in ipairs(self.list) do
    if child.tag == tag then self.index, self.node = i, child return end
  end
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

function PtrMethods:IsSame(other) return self.node ~= nil and self.node == other.node end

function PtrMethods:Clone()
  local copy = newPtr()
  copy.list, copy.index, copy.node = self.list, self.index, self.node
  return copy
end

fhNewItemPtr = newPtr
fhGetTag = function(ptr) return ptr.node and ptr.node.tag end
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
fhGetValueType = function(ptr) return (ptr.node and ptr.node.valueType) or "" end
fhGetDisplayText = function(ptr)
  local node = ptr.node
  if not node then return "" end
  if node.display then return node.display end
  return type(node.value) == "string" and node.value or ""
end
fhGetValueAsText = function(ptr)
  local node = ptr.node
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
fhGetValueAsRichText = function(ptr)
  return { GetPlainText = function() return (ptr.node and ptr.node.plainText) or "" end }
end


function PtrMethods:MoveToFirstRecord(tag)
  self.list = recordsByTag[tag] or {}
  self.index, self.node = 1, self.list[1]
end

local factTypeInfo = {}
fhGetFactTypeInfo = function(tag, kind, flags)
  local info = factTypeInfo[kind .. ":" .. tag]
  if not info then error("no such fact type " .. tag) end
  return info
end

local familyHelper = require('familyHelper')
familyHelper.setPrivacySettings({ privateVisibility = "all", livingVisibility = "all" })
local witnessRoleHelper = require('witnessRoleHelper')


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

local function addLink(parent, tag, target)
  return addChild(parent, tag, { valueType = "link", value = target })
end

local function newIndi(name)
  return newRecord("INDI", name)
end

local function newFamily(husb, wife, children, display)
  local fam = newRecord("FAM", display)
  if husb then addLink(fam, "HUSB", husb) addLink(husb, "FAMS", fam) end
  if wife then addLink(fam, "WIFE", wife) addLink(wife, "FAMS", fam) end
  for _, child in ipairs(children or {}) do
    addLink(fam, "CHIL", child) addLink(child, "FAMC", fam)
  end
  return fam
end

local function addFact(owner, tag, display, date, place)
  local fact = addChild(owner, tag, { display = display })
  if date then addText(fact, "DATE", date) end
  if place then addText(fact, "PLAC", place) end
  return fact
end

local function addWitness(fact, witness, role)
  local shar = addLink(fact, "_SHAR", witness)
  shar.display = "Witness: " .. witness.display
  if role then addText(shar, "ROLE", role) end
  return shar
end

local function addFlag(indi, flagTag)
  local flgs
  for _, child in ipairs(indi.children) do
    if child.tag == "_FLGS" then flgs = child end
  end
  if not flgs then flgs = addChild(indi, "_FLGS") end
  addChild(flgs, flagTag)
end

local function removeFlag(indi)
  for i, child in ipairs(indi.children) do
    if child.tag == "_FLGS" then table.remove(indi.children, i) return end
  end
end

------------------------------------------------------------------
-- getDefinedRoles
------------------------------------------------------------------

resetTree()
factTypeInfo = {
  ["INDI:BAPM"] = { roles = { { sName = "Godparent", sPastTense = "was godparent at" }, { sName = "Priest", sPastTense = "officiated at" } } },
  ["FAM:MARR"] = { roles = { { sName = "Best Man", sPastTense = "was best man at" } } },
  ["INDI:OCCU"] = {},
  ["INDI:EVEN"] = { roles = { { sName = "Guest" } } },
  ["FAM:EVEN"] = { roles = { { sName = "Host" } } },
}

do
  local roles = witnessRoleHelper.getDefinedRoles("BAPM")
  check(#roles == 2 and roles[1].name == "Godparent" and roles[1].pastTense == "was godparent at"
    and roles[2].name == "Priest", "getDefinedRoles returns name and pastTense, kind inferred as INDI")
  check(witnessRoleHelper.getDefinedRoles("MARR")[1].name == "Best Man", "getDefinedRoles infers FAM when only FAM has the tag")
  check(#witnessRoleHelper.getDefinedRoles("OCCU") == 0, "getDefinedRoles returns an empty list for a type with no roles")
  check(witnessRoleHelper.getDefinedRoles("EVEN", "FAM")[1].name == "Host", "explicit kind picks that kind")
  local ok, err = pcall(witnessRoleHelper.getDefinedRoles, "EVEN")
  check(not ok and contains(err, "both INDI and FAM"), "tag in both kinds without kind is an error")
  ok, err = pcall(witnessRoleHelper.getDefinedRoles, "ZZZZ")
  check(not ok and contains(err, "ZZZZ"), "unknown tag is an error naming the tag")
  ok, err = pcall(witnessRoleHelper.getDefinedRoles, "BAPM", "SOUR")
  check(not ok and contains(err, "INDI"), "invalid kind is an error")
  ok = pcall(witnessRoleHelper.getDefinedRoles, "")
  check(not ok, "empty tag is an error")
end

------------------------------------------------------------------
-- getUsedRoles
------------------------------------------------------------------

local function addSharan(fact, name, role)
  local shan = addText(fact, "_SHAN", name)
  if role ~= nil then addText(shan, "ROLE", role) end
  return shan
end

do
  resetTree()
  local anna, bob, cat = newIndi("Anna"), newIndi("Bob"), newIndi("Cat")
  local bapm1 = addFact(anna, "BAPM", "Baptism", "1900")
  addWitness(bapm1, bob, "Godparent")
  addWitness(bapm1, cat, "godparent")
  addSharan(bapm1, "Rev Smith", "Priest")
  local bapm2 = addFact(bob, "BAPM", "Baptism", "1901")
  addWitness(bapm2, anna, "Godparent")
  addWitness(bapm2, cat, "Sponsor")
  addWitness(bapm2, anna, nil)
  local occu = addFact(anna, "OCCU", "Occupation")
  addWitness(occu, bob, "Employer")
  local husb, wife = newIndi("Dan"), newIndi("Eve")
  local fam = newFamily(husb, wife, {}, "Dan + Eve")
  addWitness(addFact(fam, "MARR", "Marriage"), anna, "Best Man")

  local result = witnessRoleHelper.getUsedRoles("BAPM")
  local byRole = {}
  for _, row in ipairs(result.roles) do byRole[row.role] = row end
  check(result.roles[1].role == "Godparent" and result.roles[1].count == 2,
    "getUsedRoles sorts by count descending")
  check(byRole["Godparent"].defined == true and byRole["Godparent"].canonical == nil,
    "an exactly defined role is defined with no canonical")
  check(byRole["godparent"].defined == false and byRole["godparent"].canonical == "Godparent"
    and byRole["godparent"].count == 1, "a case variant is listed separately with its canonical spelling")
  check(byRole["Priest"].count == 1 and byRole["Priest"].defined == true, "name-only participants' roles are counted")
  check(byRole["Sponsor"].defined == false and byRole["Sponsor"].canonical == nil, "an undefined role has no canonical")
  check(byRole[""] and byRole[""].count == 1 and byRole[""].defined == false, "a participant with no ROLE counts under an empty role")
  check(byRole["Employer"] == nil and byRole["Best Man"] == nil, "other fact types are not counted")
  check(result.total == 5 and result.offset == 0 and result.hasMore == false, "result carries total, offset and hasMore")

  check(witnessRoleHelper.getUsedRoles("MARR").roles[1].role == "Best Man", "FAM facts are scanned when the tag is FAM")

  local page = witnessRoleHelper.getUsedRoles("BAPM", nil, { limit = 2 })
  check(#page.roles == 2 and page.hasMore == true and page.total == 5, "limit pages the rows and sets hasMore")
  local page2 = witnessRoleHelper.getUsedRoles("BAPM", nil, { limit = 2, offset = 4 })
  check(#page2.roles == 1 and page2.hasMore == false and page2.offset == 4, "offset continues past the first page")
  local ok = pcall(witnessRoleHelper.getUsedRoles, "BAPM", nil, { limit = 0 })
  check(not ok, "limit must be positive")

  addFlag(cat, "__PRIVATE")
  addFlag(anna, "__PRIVATE")
  familyHelper.setPrivacySettings({ privateVisibility = "exclude", livingVisibility = "all" })
  local hidden = witnessRoleHelper.getUsedRoles("BAPM")
  check(hidden.total == 3 and hidden.roles[1].count == 1, "facts of an Excluded owner are not counted (only Bob's baptism remains)")
  familyHelper.setPrivacySettings({ privateVisibility = "all", livingVisibility = "all" })
end

------------------------------------------------------------------
-- addWitnessChecked
------------------------------------------------------------------

local function ptrAt(parent, child)
  local ptr = newPtr()
  ptr.list = parent.children
  for i, c in ipairs(parent.children) do
    if c == child then ptr.index = i end
  end
  ptr.node = child
  return ptr
end

local addCalls, corruptRole
package.loaded['fhUtils'] = {
  addWitness = function(factPtr, witness, role)
    addCalls = addCalls + 1
    local fact = factPtr.node
    local stored = corruptRole or role
    local link
    if type(witness) == "string" then
      link = addText(fact, "_SHAN", witness)
      addText(link, "ROLE", stored)
    else
      link = addLink(fact, "_SHAR", witness.node)
      addText(link, "ROLE", stored)
    end
    return ptrAt(fact, link)
  end,
}

local function setup()
  resetTree()
  addCalls, corruptRole = 0, nil
  local s = {}
  s.anna, s.bob = newIndi("Anna"), newIndi("Bob")
  s.bapm = addFact(s.anna, "BAPM", "Baptism", "1900", "Leeds")
  s.occu = addFact(s.anna, "OCCU", "Occupation")
  s.bapmPtr, s.occuPtr = ptrAt(s.anna, s.bapm), ptrAt(s.anna, s.occu)
  s.bobPtr = ptrFor(s.bob)
  return s
end

local function roleOf(link)
  for _, c in ipairs(link.children) do if c.tag == "ROLE" then return c.value end end
end

-- 3a: role validation
do
  local s = setup()
  local result = witnessRoleHelper.addWitnessChecked(s.bapmPtr, s.bobPtr, "godparent")
  check(result.added == true and roleOf(s.bapm.children[#s.bapm.children]) == "Godparent",
    "a role matching a defined role case-insensitively is stored in its defined spelling")
  check(result.role == "Godparent", "the result reports the role stored")

  s = setup()
  local ok, err = pcall(witnessRoleHelper.addWitnessChecked, s.bapmPtr, s.bobPtr, "Sponsor")
  check(not ok and contains(err, "Godparent") and contains(err, "Priest") and contains(err, "allowUndefinedRole"),
    "an undefined role is refused, listing the defined roles and the override")
  check(addCalls == 0, "a refused role writes nothing")

  result = witnessRoleHelper.addWitnessChecked(s.bapmPtr, s.bobPtr, "Sponsor", { allowUndefinedRole = true })
  check(result.added and result.role == "Sponsor", "allowUndefinedRole stores the role as given")

  s = setup()
  result = witnessRoleHelper.addWitnessChecked(s.occuPtr, s.bobPtr, "Employer")
  check(result.added and result.role == "Employer", "a fact type with no defined roles accepts any role")

  ok = pcall(witnessRoleHelper.addWitnessChecked, s.occuPtr, s.bobPtr, "   ")
  check(not ok, "a blank role is refused")
  ok, err = pcall(witnessRoleHelper.addWitnessChecked, s.occuPtr, s.bobPtr, "Employer", { allowUndefined = true })
  check(not ok and contains(err, "allowUndefined"), "an unknown option is refused")
  ok, err = pcall(witnessRoleHelper.addWitnessChecked, s.occuPtr, "I999", "Employer")
  check(not ok and contains(err, "I999"), "an unresolvable qualified id is an error, not a name-only witness")
  ok = pcall(witnessRoleHelper.addWitnessChecked, ptrFor(s.anna), s.bobPtr, "Employer")
  check(not ok, "a record pointer is not a fact")

  addFlag(s.bob, "__PRIVATE")
  familyHelper.setPrivacySettings({ privateVisibility = "exclude", livingVisibility = "all" })
  ok, err = pcall(witnessRoleHelper.addWitnessChecked, s.occuPtr, s.bobPtr, "Employer")
  check(not ok and contains(err, "Privacy settings"), "an Excluded witness is refused")
  ok, err = pcall(witnessRoleHelper.addWitnessChecked, ptrAt(s.bob, addFact(s.bob, "OCCU", "Occupation")), ptrFor(s.anna), "Employer")
  check(not ok and contains(err, "Privacy settings"), "a fact of an Excluded owner is refused")
  familyHelper.setPrivacySettings({ privateVisibility = "all", livingVisibility = "all" })
end

-- 3b: existing participation
do
  local s = setup()
  local first = witnessRoleHelper.addWitnessChecked(s.bapmPtr, s.bobPtr, "Godparent")
  local before = #s.bapm.children
  local again = witnessRoleHelper.addWitnessChecked(s.bapmPtr, s.bobPtr, "godparent")
  check(again.added == false and again.existing == true and #s.bapm.children == before and addCalls == 1,
    "the same person with the same role is a no-op")
  local ok, err = pcall(witnessRoleHelper.addWitnessChecked, s.bapmPtr, s.bobPtr, "Priest")
  check(not ok and contains(err, "already") and contains(err, "Godparent"),
    "the same person with a different role is refused, naming the existing role")
  check(addCalls == 1, "a refused duplicate writes nothing")

  local other = witnessRoleHelper.addWitnessChecked(s.occuPtr, s.bobPtr, "Employer")
  check(other.added, "the same person on a different fact is a new participation")

  local named = witnessRoleHelper.addWitnessChecked(s.bapmPtr, "Rev Smith", "Priest")
  check(named.added and s.bapm.children[#s.bapm.children].tag == "_SHAN", "a name-only witness is added")
  local namedAgain = witnessRoleHelper.addWitnessChecked(s.bapmPtr, "rev  smith", "priest")
  check(namedAgain.added == false and namedAgain.existing == true, "a name-only duplicate (case/spacing) with the same role is a no-op")
  ok, err = pcall(witnessRoleHelper.addWitnessChecked, s.bapmPtr, "Rev Smith", "Godparent")
  check(not ok and contains(err, "already") and contains(err, "Priest"), "a name-only duplicate with another role is refused")
end

-- 3b: a person already on the fact twice
do
  local s = setup()
  addWitness(s.bapm, s.bob, "Godparent")
  addWitness(s.bapm, s.bob, "Priest")
  local r = witnessRoleHelper.addWitnessChecked(s.bapmPtr, s.bobPtr, "Priest")
  check(r.added == false and r.existing == true and r.locator.witness.index == 2 and r.verified == nil,
    "a repeat add matches whichever existing participation has the role, and claims no verification")
end

-- 3c: verification and locator
do
  local personEventsHelper = require('personEventsHelper')
  local s = setup()
  local result = witnessRoleHelper.addWitnessChecked(s.bapmPtr, s.bobPtr, "Godparent")
  check(result.added and result.verified == true, "a recorded witness is verified")
  local loc = result.locator
  check(loc.owner == "I1" and loc.tag == "BAPM" and loc.index == 1 and loc.match.date == "1900"
    and loc.match.place == "Leeds" and loc.witness.index == 1 and loc.witness.role == "Godparent",
    "the locator is the full getFactByLocator shape")
  local fact, link = personEventsHelper.getFactByLocator(loc)
  check(fact.node == s.bapm and link.node == s.bapm.children[#s.bapm.children],
    "getFactByLocator resolves the returned locator to the fact and the new link")
  check(result.link == nil, "the result holds no raw pointer, so run_lua can JSON-encode it")

  local named = witnessRoleHelper.addWitnessChecked(s.bapmPtr, "Rev Smith", "Priest")
  check(named.verified == true and named.locator.witness == nil and named.locator.tag == "BAPM",
    "a name-only witness has a fact locator with no witness part")

  s = setup()
  corruptRole = "Wrong"
  local bad = witnessRoleHelper.addWitnessChecked(s.occuPtr, s.bobPtr, "Employer")
  check(bad.added == true and bad.verified == false and bad.mismatch ~= nil,
    "a witness recorded with a different role reports verified=false and what differed, without rolling back")
  corruptRole = nil
  check(#s.occu.children == 1, "no rollback was attempted")
end

do
  local ok, err = pcall(witnessRoleHelper.getUsedRoles, "BAPM", "INDI", 10)
  check(ok == false and contains(err, "options must be a table"), "a non-table options raises a clear error, not an indexing error")
end

do
  local ok, err = pcall(witnessRoleHelper.getUsedRoles, "BAPM", "INDI", { limt = 3 })
  check(not ok and contains(tostring(err), "unknown option 'limt'") and contains(tostring(err), "limit, offset"),
    "getUsedRoles: an unknown option key errors, naming it and listing the valid ones")
end

t.report()
