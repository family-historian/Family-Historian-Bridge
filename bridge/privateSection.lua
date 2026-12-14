-- Private sections: text in a rich-text field enclosed in [[ ]], which FH treats as private.
-- Pure string functions, no FH dependency. Works on raw FTF or plain text alike.

local M = {}

-- True when text holds a Private section (any "[[", closed or not).
function M.contains(text)
  return type(text) == "string" and text:find("[[", 1, true) ~= nil
end

-- text with every Private section removed, brackets and any markup inside included, replaced
-- with nothing; an unclosed "[[" removes everything to the end (fail closed). Returns the
-- stripped text and whether anything was removed.
function M.strip(text)
  if not M.contains(text) then return text, false end
  local parts, pos = {}, 1
  while true do
    local open = text:find("[[", pos, true)
    if not open then
      parts[#parts + 1] = text:sub(pos)
      break
    end
    parts[#parts + 1] = text:sub(pos, open - 1)
    local close = text:find("]]", open + 2, true)
    if not close then break end
    pos = close + 2
  end
  return table.concat(parts), true
end

return M
