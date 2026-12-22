-- Formats the Bridge's own version and build date for the dialog's footer label -- pure
-- string handling, no FH/IUP dependency, so it is testable standalone.

local M = {}

local MONTHS = { "Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec" }

-- version: e.g. "2.5.0"; isoDate: "YYYY-MM-DD" and time: "HH:MM" (the build date and time the
-- bundler injects). Returns "Version 2.5.0, 10 Dec 2026 16:58". A missing or malformed date or
-- time is left out rather than shown wrong; a missing version gives "Version unknown".
function M.format(version, isoDate, time)
  local text = "Version " .. ((type(version) == "string" and version ~= "") and version or "unknown")
  local y, m, d = tostring(isoDate or ""):match("^(%d%d%d%d)-(%d%d)-(%d%d)$")
  local month = m and MONTHS[tonumber(m)]
  if month then
    text = text .. ", " .. tonumber(d) .. " " .. month .. " " .. y
    if tostring(time or ""):match("^%d%d:%d%d$") then text = text .. " " .. time end
  end
  return text
end

return M
