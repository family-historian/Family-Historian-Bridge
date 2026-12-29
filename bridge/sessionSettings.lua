-- Remembers the AI Connector's Session settings across plugin reloads, via fhUtils'
-- loadOptions/saveOptions, in two records (ADR 0056): Privacy levels, Access mode and Debug
-- logging per project (CURRENT_PROJECT), idle timeout and AI client per machine
-- (LOCAL_MACHINE). Per-project, so one project's levels can never reload into another's.
--
-- Distinct from bridge/sandbox.lua's block on fhu.saveOptions/loadOptions/resetOptions:
-- that block only applies to the sandboxed proxy handed to run_lua-submitted scripts, to
-- keep filesystem access out of Claude-authored scripts. This module calls the
-- real fhUtils directly, the same way sourceHelper.lua/familyHelper.lua call real fh*
-- globals, and is only ever invoked from bridgeSession.lua's own dialog code -- never
-- reachable from a run_lua script.
--
-- Pure enough to test standalone: fhUtils is FH-shipped, not bundled here, so tests stub
-- it via package.loaded.fhUtils before requiring this module (same pattern as
-- runScript.test.lua/sandbox.test.lua). require('fhUtils') is called lazily, inside
-- load()/save() rather than at module top-level, so a test process that never calls them
-- doesn't need the stub at all.

local timeoutDisplay = require('timeoutDisplay')

local M = {}

M.PROJECT_SCOPE = 'CURRENT_PROJECT'
M.MACHINE_SCOPE = 'LOCAL_MACHINE'

-- First-run values, used when nothing is stored. Full access ("all") for both Privacy
-- levels: filtering starts only once the user picks a level in Settings.
local function defaults()
  return { accessMode = "read-only", idleTimeoutMinutes = 15, debugLogging = false,
    privateVisibility = "all", livingVisibility = "all" }
end

-- "exclude"/"nameOnly"/"all" are the only levels the dialog offers.
local function validVisibility(value)
  return value == "exclude" or value == "nameOnly" or value == "all"
end

-- Returns the stored record for scope: a table ({} when there's no file yet), or nil when
-- the file exists but can't be read. Empty defaults are what make "no file" detectable.
local function readRecord(fhu, scope)
  local ok, loaded = pcall(fhu.loadOptions, {}, scope)
  if not ok or type(loaded) ~= "table" then return nil end
  return loaded
end

-- A level that was never stored (a file predating Privacy settings) is Full access; one that
-- is stored but unrecognised counts as Hidden completely. Second return: it was unreadable.
local function privacyLevel(value)
  if value == nil then return "all", false end
  if validVisibility(value) then return value, false end
  return "exclude", true
end

-- Loads the remembered settings: Privacy levels, Access mode and Debug logging from the
-- project's record, idle timeout and AI client from the machine's. A project with no record
-- yet falls back to the machine record's copies of those fields (written before #223).
-- gedcomMode: FH has a GEDCOM file open rather than a project, so there is no project record
-- and the machine record's copies are used. Never raises. Returns the settings table;
-- `unreadable` is true when a stored Privacy level couldn't be read and was set to Hidden
-- completely, so the dialog can say so.
function M.load(gedcomMode)
  local fhu = require("fhUtils")
  local machine = readRecord(fhu, M.MACHINE_SCOPE)
  local project = {}
  if not gedcomMode then project = readRecord(fhu, M.PROJECT_SCOPE) end

  local source = project
  if project ~= nil and next(project) == nil then source = machine end

  local d = defaults()
  local privateVisibility, livingVisibility, unreadable
  if source == nil then
    privateVisibility, livingVisibility, unreadable = "exclude", "exclude", true
    source = {}
  else
    local privateBad, livingBad
    privateVisibility, privateBad = privacyLevel(source.privateVisibility)
    livingVisibility, livingBad = privacyLevel(source.livingVisibility)
    unreadable = privateBad or livingBad
  end
  machine = machine or {}

  local accessMode = source.accessMode
  if accessMode ~= "read-only" and accessMode ~= "read-write" then
    accessMode = d.accessMode
  end

  return {
    accessMode = accessMode,
    idleTimeoutMinutes = timeoutDisplay.clampMinutes(machine.idleTimeoutMinutes or d.idleTimeoutMinutes),
    -- Anything other than a real boolean falls back to off.
    debugLogging = source.debugLogging == true,
    privateVisibility = privateVisibility,
    livingVisibility = livingVisibility,
    aiClient = machine.aiClient == "other" and "other" or "claude",
    unreadable = unreadable,
  }
end

-- Not a level the dialog offers: marks a fallback copy that couldn't be read.
local UNREADABLE_LEVEL = "unreadable"

local PROJECT_FIELDS = { "accessMode", "debugLogging", "privateVisibility", "livingVisibility" }

-- Saves the dialog's current settings, each field to its own record (see load()). In
-- gedcomMode the per-project fields aren't saved anywhere. Never raises. Returns false when
-- the project record couldn't be written, so the dialog can warn; a machine-record write
-- failure is swallowed (worst case: idle timeout/AI client not remembered).
function M.save(settings, gedcomMode)
  local fhu = require("fhUtils")
  local projectOk = true
  if not gedcomMode then
    local project = {}
    for _, key in ipairs(PROJECT_FIELDS) do project[key] = settings[key] end
    projectOk = pcall(fhu.saveOptions, project, M.PROJECT_SCOPE)
  end

  -- The machine record keeps its pre-#223 copies of the per-project fields as found: other
  -- projects with no record yet fall back to them. If it can't be read, those copies are
  -- written as an unrecognised level, so load() still reports them as unreadable (Hidden).
  local machine = readRecord(fhu, M.MACHINE_SCOPE)
    or { privateVisibility = UNREADABLE_LEVEL, livingVisibility = UNREADABLE_LEVEL }
  machine.idleTimeoutMinutes = settings.idleTimeoutMinutes
  machine.aiClient = settings.aiClient == "other" and "other" or "claude"
  pcall(fhu.saveOptions, machine, M.MACHINE_SCOPE)
  return projectOk
end

return M
