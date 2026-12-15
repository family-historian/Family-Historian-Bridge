-- Minimal JSON decoder (FH's Lua ships none; jsonEncode.lua is the other direction).
-- decode(text) returns the value, or nil and a reason. JSON null decodes to nil, so a null
-- object member is simply absent.

local M = {}

local escapes = { ['"'] = '"', ['\\'] = '\\', ['/'] = '/', b = '\b', f = '\f', n = '\n', r = '\r', t = '\t' }

local parseValue

local function skip(text, pos)
  return text:match("^[ \t\r\n]*()", pos)
end

local function parseString(text, pos)
  local parts = {}
  local i = pos + 1
  while true do
    local c = text:sub(i, i)
    if c == "" then error("unterminated string") end
    if c == '"' then return table.concat(parts), i + 1 end
    if c == "\\" then
      local e = text:sub(i + 1, i + 1)
      if escapes[e] then
        parts[#parts + 1] = escapes[e]; i = i + 2
      elseif e == "u" then
        local hex = text:match("^%x%x%x%x", i + 2)
        if not hex then error("bad \\u escape") end
        local code = tonumber(hex, 16); i = i + 6
        if code >= 0xD800 and code <= 0xDBFF then
          local low = text:match("^\\u(%x%x%x%x)", i)
          if not low then error("unpaired surrogate") end
          code = 0x10000 + ((code - 0xD800) << 10) + (tonumber(low, 16) - 0xDC00); i = i + 6
        end
        parts[#parts + 1] = utf8.char(code)
      else
        error("bad escape")
      end
    else
      local run = text:match('^[^"\\]+', i)
      parts[#parts + 1] = run; i = i + #run
    end
  end
end

local function parseNumber(text, pos)
  local num = text:match("^-?%d+%.?%d*[eE]?[-+]?%d*", pos)
  local value = num and tonumber(num)
  if not value then error("bad number") end
  return value, pos + #num
end

local function parseArray(text, pos)
  local result, n = {}, 0
  pos = skip(text, pos + 1)
  if text:sub(pos, pos) == "]" then return result, pos + 1 end
  while true do
    local value
    value, pos = parseValue(text, pos)
    n = n + 1; result[n] = value
    pos = skip(text, pos)
    local c = text:sub(pos, pos)
    if c == "]" then return result, pos + 1 end
    if c ~= "," then error("expected , or ]") end
    pos = skip(text, pos + 1)
  end
end

local function parseObject(text, pos)
  local result = {}
  pos = skip(text, pos + 1)
  if text:sub(pos, pos) == "}" then return result, pos + 1 end
  while true do
    if text:sub(pos, pos) ~= '"' then error("expected a member name") end
    local key
    key, pos = parseString(text, pos)
    pos = skip(text, pos)
    if text:sub(pos, pos) ~= ":" then error("expected :") end
    local value
    value, pos = parseValue(text, skip(text, pos + 1))
    result[key] = value
    pos = skip(text, pos)
    local c = text:sub(pos, pos)
    if c == "}" then return result, pos + 1 end
    if c ~= "," then error("expected , or }") end
    pos = skip(text, pos + 1)
  end
end

local literals = { ["true"] = true, ["false"] = false }

parseValue = function(text, pos)
  pos = skip(text, pos)
  local c = text:sub(pos, pos)
  if c == "{" then return parseObject(text, pos) end
  if c == "[" then return parseArray(text, pos) end
  if c == '"' then return parseString(text, pos) end
  if c == "-" or c:match("%d") then return parseNumber(text, pos) end
  for word, value in pairs(literals) do
    if text:sub(pos, pos + #word - 1) == word then return value, pos + #word end
  end
  if text:sub(pos, pos + 3) == "null" then return nil, pos + 4 end
  error("unexpected character at " .. pos)
end

function M.decode(text)
  if type(text) ~= "string" then return nil, "not a string" end
  local ok, value, pos = pcall(parseValue, text, 1)
  if not ok then return nil, (tostring(value):gsub("^.-:%d+: ", "")) end
  if skip(text, pos) <= #text then return nil, "trailing characters" end
  return value
end

return M
