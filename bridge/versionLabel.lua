-- Formats the Bridge's own version and build date for the dialog's footer label -- pure
-- string handling, no FH/IUP dependency, so it is testable standalone.

local M = {}

local MONTHS = { "Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec" }

-- version: e.g. "2.5.0"; isoDate: "YYYY-MM-DD" (the build date the bundler injects).
-- Returns "Version 2.5.0, 10 Dec 2026". A missing or malformed date is left out
-- ("Version 2.5.0") rather than shown wrong; a missing version gives "Version unknown".
function M.format(version, isoDate)
  local text = "Version " .. ((type(version) == "string" and version ~= "") and version or "unknown")
  local y, m, d = tostring(isoDate or ""):match("^(%d%d%d%d)-(%d%d)-(%d%d)$")
  local month = m and MONTHS[tonumber(m)]
  if month then
    text = text .. ", " .. tonumber(d) .. " " .. month .. " " .. y
  end
  return text
end

return M
