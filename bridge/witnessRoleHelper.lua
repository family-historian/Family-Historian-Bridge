-- Witness roles: the roles defined for a fact type, the roles actually used on existing
-- facts, and a checked add of a witness. Calls the real fh* globals directly (not
-- sandboxed); sandbox.lua wires the reads in always and the add in read-write only.

local M = {}

local familyHelper = require('familyHelper')

local KINDS = { INDI = true, FAM = true }

-- Roles defined for tag on kind ("INDI"/"FAM"), as { { name, pastTense } }; nil when FH
-- has no such fact type.
local function definedRolesFor(tag, kind)
  local ok, info = pcall(fhGetFactTypeInfo, tag, kind, "roles")
  if not ok or type(info) ~= "table" then
    return nil
  end
  local roles = {}
  for _, role in ipairs(info.roles or {}) do
    table.insert(roles, { name = role.sName, pastTense = role.sPastTense })
  end
  return roles
end

-- fhBridge.getDefinedRoles(tag, kind)
-- tag: fact tag ("BAPM"). kind: "INDI" or "FAM"; optional when only one kind has the tag.
-- Returns { { name, pastTense } } -- the roles configured for that fact type in FH, which
-- are the ones to use when adding a witness. Empty when the type defines none. Raises on an
-- unknown tag, or a tag present as both kinds with no kind given.
function M.getDefinedRoles(tag, kind)
  if type(tag) ~= "string" or tag == "" then
    error("getDefinedRoles: tag must be a non-empty fact tag string (e.g. 'BAPM')")
  end
  if kind ~= nil and not KINDS[kind] then
    error("getDefinedRoles: kind must be 'INDI' or 'FAM', got " .. tostring(kind))
  end
  if kind then
    local roles = definedRolesFor(tag, kind)
    if not roles then
      error("getDefinedRoles: no " .. kind .. " fact type with tag '" .. tag .. "'")
    end
    return roles
  end
  local indi, fam = definedRolesFor(tag, "INDI"), definedRolesFor(tag, "FAM")
  if indi and fam then
    error("getDefinedRoles: tag '" .. tag .. "' exists as both INDI and FAM fact types -- pass kind")
  end
  local roles = indi or fam
  if not roles then
    error("getDefinedRoles: no fact type with tag '" .. tag .. "'")
  end
  return roles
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

-- Case- and whitespace-insensitive form used to match a role to a defined role.
local function roleKey(role)
  return (role:gsub("%s+", " "):gsub("^ ", ""):gsub(" $", ""):lower())
end

-- false when the fact's owner (or, for a Family, either spouse) is hidden by the
-- Session's Visibility settings.
local function principalsVisible(owner)
  if fhGetTag(owner) == "INDI" then
    return familyHelper.recordVisibility(owner) == "all"
  end
  for _, tag in ipairs({ "HUSB", "WIFE" }) do
    for _, link in ipairs(childrenWithTag(owner, tag)) do
      local spouse = fhGetValueAsLink(link)
      if spouse and spouse:IsNotNull() and familyHelper.recordVisibility(spouse) ~= "all" then
        return false
      end
    end
  end
  return true
end

local PARTICIPANT_TAGS = { "_SHAR", "_SHAN" }

local DEFAULT_LIMIT = 50

-- fhBridge.getUsedRoles(tag, kind, options)
-- Project-wide tally of the ROLE text on existing participants (linked and name-only) of
-- facts with tag -- for data cleanup; use getDefinedRoles to choose a role to add. tag and
-- kind as getDefinedRoles. options { limit (default 50), offset (default 0) }.
-- Returns { roles = { { role, count, defined, canonical } }, total, offset, hasMore },
-- sorted by count descending then role. defined is true when role equals a defined role
-- exactly; canonical is the defined spelling when it differs only by case/spacing. A
-- participant with no ROLE counts under role "". Facts of owners hidden by Visibility
-- settings are not counted. Scans every record of that kind.
function M.getUsedRoles(tag, kind, options)
  if options ~= nil and type(options) ~= "table" then
    error("getUsedRoles: options must be a table like {limit = 50, offset = 0}")
  end
  options = options or {}
  for key in pairs(options) do
    if key ~= "limit" and key ~= "offset" then
      error("getUsedRoles: unknown option '" .. tostring(key) .. "' -- valid options are limit, offset")
    end
  end
  local limit = options.limit == nil and DEFAULT_LIMIT or options.limit
  local offset = options.offset or 0
  if math.type(limit) ~= "integer" or limit < 1 then
    error("getUsedRoles: options.limit must be a positive integer")
  end
  if math.type(offset) ~= "integer" or offset < 0 then
    error("getUsedRoles: options.offset must be a non-negative integer")
  end
  local defined = M.getDefinedRoles(tag, kind)
  if not kind then
    kind = definedRolesFor(tag, "INDI") and "INDI" or "FAM"
  end

  local counts = {}
  local record = fhNewItemPtr()
  record:MoveToFirstRecord(kind)
  while record:IsNotNull() do
    if principalsVisible(record) then
      for _, fact in ipairs(childrenWithTag(record, tag)) do
        for _, participantTag in ipairs(PARTICIPANT_TAGS) do
          for _, link in ipairs(childrenWithTag(fact, participantTag)) do
            local role = fhGetItemText(link, "~.ROLE")
            counts[role] = (counts[role] or 0) + 1
          end
        end
      end
    end
    record:MoveNext()
  end

  local definedByKey, definedExact = {}, {}
  for _, entry in ipairs(defined) do
    definedExact[entry.name] = true
    definedByKey[roleKey(entry.name)] = entry.name
  end
  local rows = {}
  for role, count in pairs(counts) do
    local row = { role = role, count = count, defined = definedExact[role] == true }
    if not row.defined then
      row.canonical = definedByKey[roleKey(role)]
    end
    table.insert(rows, row)
  end
  table.sort(rows, function(a, b)
    if a.count ~= b.count then return a.count > b.count end
    return a.role < b.role
  end)

  local page = {}
  for i = offset + 1, math.min(offset + limit, #rows) do
    table.insert(page, rows[i])
  end
  return { roles = page, total = #rows, offset = offset, hasMore = offset + limit < #rows }
end

-- The fact's existing participant link for the same person (_SHAR) or the same name text
-- (_SHAN) -- the one with role if the witness is on the fact more than once -- or nil.
local function existingParticipation(plan)
  local found
  local function hasRole(link)
    return roleKey(fhGetItemText(link, "~.ROLE")) == roleKey(plan.role)
  end
  local function consider(link)
    if not found or (hasRole(link) and not hasRole(found)) then
      found = link
    end
  end
  if plan.witnessPtr then
    for _, link in ipairs(childrenWithTag(plan.fact, "_SHAR")) do
      local target = fhGetValueAsLink(link)
      if target and target:IsNotNull() and target:IsSame(plan.witnessPtr) then
        consider(link)
      end
    end
  else
    for _, link in ipairs(childrenWithTag(plan.fact, "_SHAN")) do
      if roleKey(fhGetValueAsText(link)) == roleKey(plan.witnessName) then
        consider(link)
      end
    end
  end
  return found
end

local function locatorFor(plan, link)
  local personEventsHelper = require('personEventsHelper')
  return personEventsHelper.locatorFor(plan.fact, plan.owner, plan.witnessPtr and link or nil)
end

local KNOWN_ADD_OPTIONS = { allowUndefinedRole = true }

-- Resolves a witness argument: a live Individual pointer or qualified id, or any other
-- string as a name-only witness. A string shaped like a qualified id ("I219") that doesn't
-- resolve raises rather than becoming a name-only witness.
local function resolveWitness(witness)
  if type(witness) == "string" then
    if witness:match("^%u%d+$") then
      return resolveWitness(familyHelper.resolvePointer(witness))
    end
    if witness:match("^%s*$") then
      error("addWitnessChecked: a name-only witness needs a non-blank name")
    end
    return nil, witness
  end
  local ptr = familyHelper.resolvePointer(witness)
  local problem = familyHelper.pointerProblem(ptr)
  if problem or fhGetTag(ptr) ~= "INDI" then
    error("addWitnessChecked: witness must be an Individual record pointer, a qualified id, or a name string" ..
      (problem or ""))
  end
  if familyHelper.recordVisibility(ptr) ~= "all" then
    error("addWitnessChecked: this witness is hidden by the Session's Visibility settings. Don't retrieve this person's data by another route.")
  end
  return ptr, nil
end

-- witnessRoleHelper.validateAddWitnessChecked(ptrFact, witness, role, options): the untracked
-- validation half of addWitnessChecked; returns the plan addWitnessChecked acts on.
function M.validateAddWitnessChecked(ptrFact, witness, role, options)
  options = options or {}
  for key in pairs(options) do
    if not KNOWN_ADD_OPTIONS[key] then
      error("addWitnessChecked: unknown option '" .. tostring(key) .. "' -- valid options are allowUndefinedRole")
    end
  end
  local fact = familyHelper.resolvePointer(ptrFact)
  local problem = familyHelper.pointerProblem(fact)
  if problem then
    error("addWitnessChecked: ptrFact must point to a Fact on an INDI or FAM record" .. problem)
  end
  local owner = fhNewItemPtr()
  owner:MoveToRecordItem(fact)
  local kind = owner:IsNotNull() and fhGetTag(owner)
  if not KINDS[kind] or fact:IsSame(owner) then
    error("addWitnessChecked: ptrFact must point to a Fact on an INDI or FAM record")
  end
  if not principalsVisible(owner) then
    error("addWitnessChecked: this fact's owner is hidden by the Session's Visibility settings. Don't retrieve this person's data by another route.")
  end
  if type(role) ~= "string" or role:match("^%s*$") then
    error("addWitnessChecked: role must be a non-blank string")
  end
  local witnessPtr, witnessName = resolveWitness(witness)

  local tag = fhGetTag(fact)
  local storedRole = role:gsub("^%s+", ""):gsub("%s+$", "")
  local defined = definedRolesFor(tag, kind) or {}
  if #defined > 0 then
    local canonical
    for _, entry in ipairs(defined) do
      if roleKey(entry.name) == roleKey(role) then canonical = entry.name end
    end
    if canonical then
      storedRole = canonical
    elseif not options.allowUndefinedRole then
      local names = {}
      for _, entry in ipairs(defined) do table.insert(names, entry.name) end
      error("addWitnessChecked: '" .. storedRole .. "' is not a defined role for " .. tag ..
        " facts. Defined roles: " .. table.concat(names, ", ") ..
        ". Pass { allowUndefinedRole = true } to use it anyway.")
    end
  end
  local plan = { fact = fact, owner = owner, witnessPtr = witnessPtr, witnessName = witnessName, role = storedRole }
  plan.existing = existingParticipation(plan)
  if plan.existing then
    local existingRole = fhGetItemText(plan.existing, "~.ROLE")
    if roleKey(existingRole) ~= roleKey(storedRole) then
      error("addWitnessChecked: this witness is already on the fact with role '" .. existingRole ..
        "', not '" .. storedRole .. "'. Changing a role is not done by addWitnessChecked.")
    end
  end
  return plan
end

-- Re-reads link and sets result.verified (and result.mismatch, a description of what
-- differs, when false) and result.locator.
local function verifyAdded(plan, link, result)
  local problem
  local expectedTag = plan.witnessPtr and "_SHAR" or "_SHAN"
  local parent = fhNewItemPtr()
  parent:MoveToParentItem(link)
  if fhGetTag(link) ~= expectedTag or parent:IsNull() or not parent:IsSame(plan.fact) then
    problem = "the new link is not a " .. expectedTag .. " item on the fact"
  elseif plan.witnessPtr then
    local target = fhGetValueAsLink(link)
    if not (target and target:IsNotNull() and target:IsSame(plan.witnessPtr)) then
      problem = "the new link does not point at the requested person"
    end
  elseif fhGetValueAsText(link) ~= plan.witnessName then
    problem = "the recorded name is '" .. fhGetValueAsText(link) .. "'"
  end
  local recordedRole = fhGetItemText(link, "~.ROLE")
  if not problem and recordedRole ~= plan.role then
    problem = "the recorded role is '" .. recordedRole .. "', not '" .. plan.role .. "'"
  end
  result.verified = problem == nil
  result.mismatch = problem
  result.locator = locatorFor(plan, link)
end

-- fhBridge.addWitnessChecked(ptrFact, witness, role, options)
-- Adds witness to the fact at ptrFact with role, via fhu.addWitness. witness: an Individual
-- pointer or qualified id, or a name string for a name-only witness. role: must match a
-- defined role for the fact type case-insensitively (stored in the defined spelling), unless
-- the type defines none or options.allowUndefinedRole is true.
-- Returns { added, existing, verified, role, locator, mismatch }:
--   added: false (with existing = true) when this witness is already on the fact with the
--     same role -- nothing is written, verified is not set, and locator is the existing
--     participation's.
--   verified: the new link was re-read and points at the witness with the role; false
--     (with mismatch describing why) is reported, never rolled back.
--   locator: as getPersonEvents entries carry, so getFactByLocator(locator) returns the
--     fact and the new link; a name-only witness has no witness part (not locatable).
-- Raises when the role isn't allowed, or the witness is already on the fact with another
-- role (changing a role isn't this function's job).
function M.addWitnessChecked(ptrFact, witness, role, options)
  local plan = M.validateAddWitnessChecked(ptrFact, witness, role, options)
  if plan.existing then
    return { added = false, existing = true, role = plan.role, locator = locatorFor(plan, plan.existing) }
  end
  local fhu = require('fhUtils')
  local link = fhu.addWitness(plan.fact, plan.witnessPtr or plan.witnessName, plan.role)
  familyHelper.checkCreated(link, "addWitnessChecked: fhu.addWitness failed to add the witness")
  local result = { added = true, role = plan.role }
  verifyAdded(plan, link, result)
  return result
end

return M
