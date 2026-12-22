-- Formats the Bridge's own version and build date for the dialog's footer label -- pure
-- string handling, no FH/IUP dependency, so it is testable standalone.

local M = {}

local MONTHS = { "Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec" }

-- isoDate: "YYYY-MM-DD", time: "HH:MM". Returns "10 Dec 2026 16:58" ("10 Dec 2026" without a
-- well-formed time), or nil for a missing or malformed date.
function M.dateTime(isoDate, time)
  local y, m, d = tostring(isoDate or ""):match("^(%d%d%d%d)-(%d%d)-(%d%d)$")
  local month = m and MONTHS[tonumber(m)]
  if not month then return nil end
  local text = tonumber(d) .. " " .. month .. " " .. y
  if tostring(time or ""):match("^%d%d:%d%d$") then text = text .. " " .. time end
  return text
end

-- version: e.g. "2.5.0"; isoDate and time: the build date and time the bundler injects.
-- Returns "Version 2.5.0, 10 Dec 2026 16:58". A missing or malformed date or time is left out
-- rather than shown wrong; a missing version gives "Version unknown".
function M.format(version, isoDate, time)
  local text = "Version " .. ((type(version) == "string" and version ~= "") and version or "unknown")
  local when = M.dateTime(isoDate, time)
  return when and (text .. ", " .. when) or text
end

return M
