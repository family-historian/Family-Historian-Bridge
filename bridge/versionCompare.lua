-- Compares a Bridge version string against a server version string to decide how severe a
-- mismatch is. Pure string/number logic, no FH/socket/iup dependency, so (unlike
-- bridge.fh_lua's dialog/timer code) this is testable standalone.

local M = {}

-- Extracts the leading major and minor numbers from an "x.y.z" string, or nil if it doesn't
-- start with digits, a dot, digits and another dot (malformed/unparseable).
local function majorMinorOf(version)
  local major, minor = version:match("^(%d+)%.(%d+)%.")
  if not major then return nil end
  return tonumber(major), tonumber(minor)
end

-- Returns "match", "warn", or "block", comparing major.minor directionally (mirrors
-- server/src/versionCheck.ts's compareVersions):
--   match -- identical strings, or the versions differ only in the patch number.
--   block -- this Bridge is older than the server at major.minor: an old plugin can't be
--            trusted to enforce protections the server's tooling describes.
--   warn  -- the Bridge is newer than the server, or either version is unparseable.
-- The Bridge refuses LUA and UNDO requests on anything but a match (bridgeSession.lua).
function M.compare(bridgeVersion, serverVersion)
  if bridgeVersion == serverVersion then
    return "match"
  end

  local bridgeMajor, bridgeMinor = majorMinorOf(bridgeVersion)
  local serverMajor, serverMinor = majorMinorOf(serverVersion)
  if bridgeMajor == nil or serverMajor == nil then
    return "warn"
  end

  if bridgeMajor ~= serverMajor then
    return bridgeMajor < serverMajor and "block" or "warn"
  end
  if bridgeMinor ~= serverMinor then
    return bridgeMinor < serverMinor and "block" or "warn"
  end
  return "match"
end

return M
