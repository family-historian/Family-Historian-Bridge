-- Standalone tests for jsonDecode.lua. Run with: lua bridge/tests/jsonDecode.test.lua

package.path = package.path .. ';' .. arg[0]:match("(.*[/\\])") .. '../?.lua;' .. arg[0]:match("(.*[/\\])") .. '?.lua'
local json = require('jsonDecode')
local t = require('testHelpers').new()

local v = json.decode([[ {"version": "2.4.0", "n": -1.5e2, "ok": true, "no": false, "gone": null,
  "list": [1, "two", [], {}], "downloads": {"mcpb": {"url": "https://x/y?z=1", "sha256": "ab"}}} ]])
t.check(type(v) == "table", 'decodes an object')
t.check(v.version == "2.4.0", 'string member')
t.check(v.n == -150, 'number with exponent')
t.check(v.ok == true and v.no == false, 'booleans')
t.check(v.gone == nil, 'null member is absent')
t.check(#v.list == 4 and v.list[2] == "two" and type(v.list[3]) == "table", 'array')
t.check(v.downloads.mcpb.url == "https://x/y?z=1", 'nested object')

t.check(json.decode([["a\"b\\c\/d\né😀"]]) == 'a"b\\c/d\n\195\169\240\159\152\128', 'escapes, \\u and surrogate pairs')

for _, bad in ipairs({ "", "{", '{"a" 1}', "[1,]", '"open', "nul", "{} x", "<html>" }) do
  local value, reason = json.decode(bad)
  t.check(value == nil and type(reason) == "string", 'rejects ' .. bad)
end
t.check(select(2, json.decode(nil)) == "not a string", 'rejects a non-string')

t.report()
