-- Standalone tests for sessionSettings.lua. Run with: lua bridge/tests/sessionSettings.test.lua
-- fhUtils ships with FH and isn't resolvable via package.path in this plain-lua test
-- process; stub it via package.loaded the same way runScript.test.lua/sandbox.test.lua do,
-- so require('fhUtils') inside sessionSettings.load()/save() resolves to the stub instead.

package.path = package.path .. ';' .. arg[0]:match("(.*[/\\])") .. '../?.lua'

local failures = 0

local function check(condition, label)
  if condition then
    print(string.format('PASS %s', label))
  else
    failures = failures + 1
    print(string.format('FAIL %s', label))
  end
end

-- Fresh fake fhUtils + a fresh require of sessionSettings for each scenario below, since
-- sessionSettings.lua doesn't cache its own require('fhUtils') result -- each call to
-- load()/save() re-resolves package.loaded.fhUtils, so swapping the stub between checks is
-- enough; no need to package.loaded[...] = nil the module under test itself.
local function withFakeFhu(fakeFhu, fn)
  package.loaded.fhUtils = fakeFhu
  package.loaded.sessionSettings = nil
  local sessionSettings = require('sessionSettings')
  fn(sessionSettings)
  package.loaded.fhUtils = nil
  package.loaded.sessionSettings = nil
end

-- 1. Normal load: fhu.loadOptions returns a well-formed table, both fields pass through
-- (in-range timeout, valid accessMode).
withFakeFhu({
  loadOptions = function() return { accessMode = 'read-write', idleTimeoutMinutes = 45, debugLogging = true } end,
}, function(sessionSettings)
  local settings = sessionSettings.load()
  check(settings.accessMode == 'read-write', 'a valid stored accessMode passes through unchanged')
  check(settings.idleTimeoutMinutes == 45, 'an in-range stored idleTimeoutMinutes passes through unchanged')
  check(settings.debugLogging == true, 'a stored debugLogging of true passes through unchanged')
end)

-- 2. First run / missing file: fhu.loadOptions itself returns the defaults table it was
-- given (its own documented behaviour when there's nothing stored yet).
withFakeFhu({
  loadOptions = function(defaults, scope) return defaults end,
}, function(sessionSettings)
  local settings = sessionSettings.load()
  check(settings.accessMode == 'read-only', 'first run defaults to read-only, matching today\'s hardcoded default')
  check(settings.idleTimeoutMinutes == 15, 'first run defaults to 15 minutes, matching today\'s hardcoded default')
  check(settings.debugLogging == false, 'first run defaults to debug logging off, matching today\'s hardcoded default')
end)

-- 2b. Stored debugLogging isn't a real boolean (pre-#122 settings file missing the field
-- entirely, or hand-edited junk) -- falls back to off.
withFakeFhu({
  loadOptions = function() return { accessMode = 'read-only', idleTimeoutMinutes = 15 } end,
}, function(sessionSettings)
  local settings = sessionSettings.load()
  check(settings.debugLogging == false, 'a missing debugLogging field falls back to off')
end)
withFakeFhu({
  loadOptions = function() return { accessMode = 'read-only', idleTimeoutMinutes = 15, debugLogging = 'yes' } end,
}, function(sessionSettings)
  local settings = sessionSettings.load()
  check(settings.debugLogging == false, 'a non-boolean debugLogging value falls back to off')
end)

-- 3. fhu.loadOptions raises (corrupt file, read error) -- falls back to defaults silently,
-- no error propagates out of load().
withFakeFhu({
  loadOptions = function() error('simulated disk read failure') end,
}, function(sessionSettings)
  local ok, settings = pcall(sessionSettings.load)
  check(ok, 'load() does not propagate a fhu.loadOptions error')
  check(ok and settings.accessMode == 'read-only' and settings.idleTimeoutMinutes == 15,
    'a fhu.loadOptions error falls back to defaults (read-only, 15)')
end)

-- 4. fhu.loadOptions returns something malformed (not a table) -- falls back to defaults.
withFakeFhu({
  loadOptions = function() return 'not a table' end,
}, function(sessionSettings)
  local settings = sessionSettings.load()
  check(settings.accessMode == 'read-only' and settings.idleTimeoutMinutes == 15,
    'a non-table return from fhu.loadOptions falls back to defaults')
end)

-- 5. Stored timeout out of range -- clamped via timeoutDisplay.clampMinutes, same as a
-- live spin-box edit.
withFakeFhu({
  loadOptions = function() return { accessMode = 'read-only', idleTimeoutMinutes = 9999 } end,
}, function(sessionSettings)
  local settings = sessionSettings.load()
  check(settings.idleTimeoutMinutes == 120, 'a stored timeout above the range clamps down to 120')
end)
withFakeFhu({
  loadOptions = function() return { accessMode = 'read-only', idleTimeoutMinutes = 0 } end,
}, function(sessionSettings)
  local settings = sessionSettings.load()
  check(settings.idleTimeoutMinutes == 5, 'a stored timeout below the range clamps up to 5')
end)

-- 6. Stored accessMode is neither valid value (hand-edited file) -- falls back to
-- read-only rather than passing through a value the dialog doesn't understand.
withFakeFhu({
  loadOptions = function() return { accessMode = 'sudo', idleTimeoutMinutes = 20 } end,
}, function(sessionSettings)
  local settings = sessionSettings.load()
  check(settings.accessMode == 'read-only', 'an invalid stored accessMode falls back to read-only')
  check(settings.idleTimeoutMinutes == 20, 'a valid stored idleTimeoutMinutes alongside an invalid accessMode still passes through')
end)

-- 6b. Privacy levels: valid stored values pass through, a missing field (never set) is
-- Full access, an unrecognised value counts as Hidden completely.
withFakeFhu({
  loadOptions = function()
    return { accessMode = 'read-only', idleTimeoutMinutes = 15, privateVisibility = 'exclude', livingVisibility = 'nameOnly' }
  end,
}, function(sessionSettings)
  local settings = sessionSettings.load()
  check(settings.privateVisibility == 'exclude', 'a valid stored privateVisibility passes through unchanged')
  check(settings.livingVisibility == 'nameOnly', 'a valid stored livingVisibility passes through unchanged')
end)
withFakeFhu({
  loadOptions = function() return { accessMode = 'read-only', idleTimeoutMinutes = 15 } end,
}, function(sessionSettings)
  local settings = sessionSettings.load()
  check(settings.privateVisibility == 'all', 'a missing privateVisibility field falls back to all')
  check(settings.livingVisibility == 'all', 'a missing livingVisibility field falls back to all')
end)
withFakeFhu({
  loadOptions = function() return { accessMode = 'read-only', idleTimeoutMinutes = 15, privateVisibility = 'sudo', livingVisibility = 42 } end,
}, function(sessionSettings)
  local settings = sessionSettings.load()
  check(settings.privateVisibility == 'exclude', 'an invalid stored privateVisibility counts as Hidden completely')
  check(settings.livingVisibility == 'exclude', 'a non-string stored livingVisibility counts as Hidden completely')
  check(settings.unreadable == true, 'an invalid stored level is reported as unreadable')
end)

-- 8. save() swallows a fhu.saveOptions error rather than propagating it (e.g. a
-- permissions failure writing to the LOCAL_MACHINE plugin-data path).
withFakeFhu({
  saveOptions = function() error('simulated disk write failure') end,
}, function(sessionSettings)
  local ok = pcall(sessionSettings.save, { accessMode = 'read-only', idleTimeoutMinutes = 15 })
  check(ok, 'save() does not propagate a fhu.saveOptions error')
end)

-- 9. aiClient: defaults to claude, keeps "other", rejects anything else.
withFakeFhu({ loadOptions = function(defaults) return defaults end }, function(sessionSettings)
  check(sessionSettings.load().aiClient == 'claude', 'aiClient defaults to claude')
end)
withFakeFhu({ loadOptions = function() return { aiClient = 'other' } end }, function(sessionSettings)
  check(sessionSettings.load().aiClient == 'other', 'a stored aiClient of other passes through')
end)
withFakeFhu({ loadOptions = function() return { aiClient = 'chatgpt' } end }, function(sessionSettings)
  check(sessionSettings.load().aiClient == 'claude', 'an unknown aiClient falls back to claude')
end)

-- Per-scope fake: stores[scope] is the saved record (nil = no file), or the string
-- 'raise' to simulate an unreadable file. saves[scope] captures what save() wrote.
local function scopedFhu(stores, saves)
  return {
    loadOptions = function(defaults, scope)
      local stored = stores[scope]
      if stored == 'raise' then error('simulated unreadable settings file') end
      if stored == nil then return defaults end
      local copy = {}
      for k, v in pairs(stored) do copy[k] = v end
      return copy
    end,
    saveOptions = function(settings, scope)
      if saves then
        if saves.fail and saves.fail[scope] then error('simulated write failure') end
        saves[scope] = settings
      end
    end,
  }
end

-- 11. Privacy levels come from the project's own record, not the machine-wide one.
withFakeFhu(scopedFhu({
  CURRENT_PROJECT = { privateVisibility = 'exclude', livingVisibility = 'nameOnly' },
  LOCAL_MACHINE = { privateVisibility = 'all', livingVisibility = 'all' },
}), function(sessionSettings)
  local settings = sessionSettings.load()
  check(settings.privateVisibility == 'exclude' and settings.livingVisibility == 'nameOnly',
    'Privacy levels are read from the project record, ignoring the machine-wide one')
end)

-- 12. A project with no record of its own falls back to the machine-wide record (#223
-- migration), for Privacy levels, Access mode and Debug logging.
withFakeFhu(scopedFhu({
  LOCAL_MACHINE = { accessMode = 'read-write', debugLogging = true, privateVisibility = 'exclude', livingVisibility = 'nameOnly' },
}), function(sessionSettings)
  local settings = sessionSettings.load()
  check(settings.privateVisibility == 'exclude' and settings.livingVisibility == 'nameOnly'
    and settings.accessMode == 'read-write' and settings.debugLogging == true,
    'a project with no record uses the machine-wide record\'s values')
  check(settings.unreadable == false, 'a readable fallback is not reported as unreadable')
end)

-- 13. A project record wins for Access mode and Debug logging too.
withFakeFhu(scopedFhu({
  CURRENT_PROJECT = { accessMode = 'read-only', debugLogging = false, privateVisibility = 'all', livingVisibility = 'all' },
  LOCAL_MACHINE = { accessMode = 'read-write', debugLogging = true },
}), function(sessionSettings)
  local settings = sessionSettings.load()
  check(settings.accessMode == 'read-only' and settings.debugLogging == false,
    'Access mode and Debug logging are read from the project record')
end)

-- 14. Idle timeout and AI client always come from the machine record.
withFakeFhu(scopedFhu({
  CURRENT_PROJECT = { idleTimeoutMinutes = 90, aiClient = 'claude', privateVisibility = 'all' },
  LOCAL_MACHINE = { idleTimeoutMinutes = 30, aiClient = 'other' },
}), function(sessionSettings)
  local settings = sessionSettings.load()
  check(settings.idleTimeoutMinutes == 30 and settings.aiClient == 'other',
    'idle timeout and AI client are read from the machine record')
end)

-- 15. No records anywhere: first run, Full access.
withFakeFhu(scopedFhu({}), function(sessionSettings)
  local settings = sessionSettings.load()
  check(settings.privateVisibility == 'all' and settings.livingVisibility == 'all' and settings.unreadable == false,
    'with no records at all, both levels are Full access')
end)

-- 16. An unreadable project record: both levels Hidden completely, reported.
withFakeFhu(scopedFhu({
  CURRENT_PROJECT = 'raise',
  LOCAL_MACHINE = { privateVisibility = 'all', livingVisibility = 'all' },
}), function(sessionSettings)
  local settings = sessionSettings.load()
  check(settings.privateVisibility == 'exclude' and settings.livingVisibility == 'exclude' and settings.unreadable == true,
    'an unreadable project record makes both levels Hidden completely')
end)

-- 17. No project record and an unreadable machine record: Hidden completely too.
withFakeFhu(scopedFhu({ LOCAL_MACHINE = 'raise' }), function(sessionSettings)
  local settings = sessionSettings.load()
  check(settings.privateVisibility == 'exclude' and settings.livingVisibility == 'exclude' and settings.unreadable == true,
    'an unreadable fallback record makes both levels Hidden completely')
end)

-- 18. save() splits the settings: per-project fields to the project record, idle timeout
-- and AI client to the machine record. Returns true when the project record was written.
local current = { accessMode = 'read-write', idleTimeoutMinutes = 60, debugLogging = true,
  privateVisibility = 'exclude', livingVisibility = 'nameOnly', aiClient = 'other' }
local saves = {}
withFakeFhu(scopedFhu({}, saves), function(sessionSettings)
  check(sessionSettings.save(current) == true, 'save() returns true when the project record is written')
end)
local p, m = saves.CURRENT_PROJECT or {}, saves.LOCAL_MACHINE or {}
check(p.accessMode == 'read-write' and p.debugLogging == true and p.privateVisibility == 'exclude'
  and p.livingVisibility == 'nameOnly', 'save() writes Privacy levels, Access mode and Debug logging to the project record')
check(p.idleTimeoutMinutes == nil and p.aiClient == nil, 'save() keeps idle timeout and AI client out of the project record')
check(m.idleTimeoutMinutes == 60 and m.aiClient == 'other', 'save() writes idle timeout and AI client to the machine record')
check(m.privateVisibility == nil and m.livingVisibility == nil and m.accessMode == nil and m.debugLogging == nil,
  'save() never writes this project\'s Privacy levels to the machine record')

-- 19. The machine record's pre-#223 fields stay frozen, so other projects' fallback holds.
saves = {}
withFakeFhu(scopedFhu({ LOCAL_MACHINE = { privateVisibility = 'exclude', livingVisibility = 'exclude',
  accessMode = 'read-only', debugLogging = false, idleTimeoutMinutes = 15 } }, saves), function(sessionSettings)
  sessionSettings.save(current)
end)
m = saves.LOCAL_MACHINE or {}
check(m.privateVisibility == 'exclude' and m.livingVisibility == 'exclude' and m.accessMode == 'read-only'
  and m.debugLogging == false and m.idleTimeoutMinutes == 60,
  'save() keeps the machine record\'s old per-project fields unchanged')

-- 20. Machine record unreadable at save time: a project with no record of its own that later
-- falls back to the rewritten record still gets Hidden completely, and is told why.
saves = {}
withFakeFhu(scopedFhu({ LOCAL_MACHINE = 'raise' }, saves), function(sessionSettings)
  sessionSettings.save(current)
end)
check(saves.LOCAL_MACHINE and saves.LOCAL_MACHINE.aiClient == 'other', 'an unreadable machine record is rewritten with the machine fields')
withFakeFhu(scopedFhu({ LOCAL_MACHINE = saves.LOCAL_MACHINE or {} }), function(sessionSettings)
  local settings = sessionSettings.load()
  check(settings.privateVisibility == 'exclude' and settings.livingVisibility == 'exclude' and settings.unreadable == true,
    'a fallback rewritten from an unreadable record still loads as Hidden completely, reported as unreadable')
end)

-- 21. Project write fails: save() returns false; the machine record is still written.
saves = { fail = { CURRENT_PROJECT = true } }
withFakeFhu(scopedFhu({}, saves), function(sessionSettings)
  check(sessionSettings.save(current) == false, 'save() returns false when the project record can\'t be written')
end)
check(saves.LOCAL_MACHINE and saves.LOCAL_MACHINE.aiClient == 'other', 'a failed project write still saves the machine record')

-- 22. Machine write fails: swallowed; save() still reports the project write.
saves = { fail = { LOCAL_MACHINE = true } }
withFakeFhu(scopedFhu({}, saves), function(sessionSettings)
  check(sessionSettings.save(current) == true, 'a failed machine write is swallowed')
end)

-- 23. GEDCOM mode (no project): the project record is never read; the machine record's
-- fallback copies are used.
withFakeFhu(scopedFhu({
  CURRENT_PROJECT = 'raise',
  LOCAL_MACHINE = { privateVisibility = 'nameOnly', livingVisibility = 'exclude', accessMode = 'read-write' },
}), function(sessionSettings)
  local settings = sessionSettings.load(true)
  check(settings.privateVisibility == 'nameOnly' and settings.livingVisibility == 'exclude'
    and settings.accessMode == 'read-write' and settings.unreadable == false,
    'in GEDCOM mode, load() uses the machine record\'s copies and never reads a project record')
end)

-- 24. GEDCOM mode: save() writes no project record and leaves the machine copies alone.
saves = {}
withFakeFhu(scopedFhu({ LOCAL_MACHINE = { privateVisibility = 'all', livingVisibility = 'all' } }, saves), function(sessionSettings)
  check(sessionSettings.save(current, true) == true, 'in GEDCOM mode, save() reports success')
end)
m = saves.LOCAL_MACHINE or {}
check(saves.CURRENT_PROJECT == nil, 'in GEDCOM mode, save() writes no project record')
check(m.privateVisibility == 'all' and m.livingVisibility == 'all' and m.aiClient == 'other' and m.idleTimeoutMinutes == 60,
  'in GEDCOM mode, save() writes only idle timeout and AI client to the machine record')

if failures > 0 then
  print(string.format('\n%d assertion(s) failed', failures))
  os.exit(1)
else
  print('\nAll assertions passed')
  os.exit(0)
end
