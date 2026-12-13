-- Shared in-memory FH tree for standalone helper tests: records with tag/id/children/parent,
-- the item-pointer methods and the read-side fh* globals the discovery helpers use.
-- Call tree.install() once, tree.reset() before each scenario.

local M = {}

local recordsByTag, nextIds
local QUALIFIED_ID_PREFIX = { INDI = "I", FAM = "F", SOUR = "S", OBJE = "O", NOTE = "N", _RNOT = "E", REPO = "R", _PLAC = "P" }

local Ptr = {}
Ptr.__index = Ptr

local function newPtr() return setmetatable({}, Ptr) end
local function ptrFor(node) local p = newPtr() p.node = node return p end
M.ptrFor = ptrFor

function Ptr:IsNull() return self.node == nil end
function Ptr:IsNotNull() return self.node ~= nil end
function Ptr:IsSame(other) return self.node ~= nil and self.node == other.node end
function Ptr:Clone()
  local copy = newPtr()
  copy.list, copy.index, copy.node = self.list, self.index, self.node
  return copy
end
function Ptr:MoveToFirstRecord(tag)
  self.list = recordsByTag[tag] or {}
  self.index = 1
  self.node = self.list[1]
end
function Ptr:MoveToRecordById(tag, id)
  self.list, self.index, self.node = nil, nil, nil
  for index, record in ipairs(recordsByTag[tag] or {}) do
    if record.id == id then self.list, self.index, self.node = recordsByTag[tag], index, record end
  end
end
function Ptr:MoveTo(parentPtr, dataReference)
  local path = dataReference:match("^~%.(.+)$")
  assert(path, "fake MoveTo only supports '~.TAG' references, got: " .. tostring(dataReference))
  local node = parentPtr.node
  self.node, self.list, self.index = nil, nil, nil
  for part in path:gmatch("[^.]+") do
    local found
    for _, child in ipairs((node and node.children) or {}) do
      if child.tag == part then found = child break end
    end
    node = found
  end
  self.node = node
end
function Ptr:MoveToRecordItem(ref)
  local node = ref.node
  while node and node.parent do node = node.parent end
  self.node, self.list, self.index = node, nil, nil
end
function Ptr:MoveToParentItem(ref)
  self.node, self.list, self.index = ref.node and ref.node.parent, nil, nil
end
function Ptr:MoveToFirstChildItem(parentPtr)
  local children = (parentPtr.node and parentPtr.node.children) or {}
  self.list, self.index, self.node = children, 1, children[1]
end
function Ptr:MoveNext()
  if not self.list then self.node = nil return end
  self.index = self.index + 1
  self.node = self.list[self.index]
end

function M.reset()
  recordsByTag, nextIds = {}, {}
end

function M.newRecord(tag, display)
  nextIds[tag] = (nextIds[tag] or 0) + 1
  local node = { tag = tag, id = nextIds[tag], children = {}, display = display }
  recordsByTag[tag] = recordsByTag[tag] or {}
  table.insert(recordsByTag[tag], node)
  return node
end

-- Removes the record of tag with this id, as if deleted in FH between two calls.
function M.deleteRecord(tag, id)
  for index, record in ipairs(recordsByTag[tag] or {}) do
    if record.id == id then table.remove(recordsByTag[tag], index) return end
  end
end

function M.addChild(parent, tag, fields)
  local child = { tag = tag, children = {}, parent = parent }
  for k, v in pairs(fields or {}) do child[k] = v end
  table.insert(parent.children, child)
  return child
end

function M.addText(parent, tag, value)
  return M.addChild(parent, tag, { valueType = "text", value = value })
end

function M.addLink(parent, tag, target)
  return M.addChild(parent, tag, { valueType = "link", value = target })
end

function M.install()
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
end

return M
