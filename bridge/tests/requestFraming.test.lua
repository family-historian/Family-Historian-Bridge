-- Standalone tests for requestFraming.lua. Run with: lua bridge/tests/requestFraming.test.lua
-- Pure string parsing — no FH/socket/iup dependency.

package.path = package.path .. ';' .. arg[0]:match("(.*[/\\])") .. '../?.lua'
local requestFraming = require('requestFraming')

local failures = 0

local function check(condition, label)
  if condition then
    print(string.format('PASS %s', label))
  else
    failures = failures + 1
    print(string.format('FAIL %s', label))
  end
end

check(requestFraming.parse("STOP").kind == "stop", 'STOP parses as a stop request')
check(requestFraming.parse("stop").kind == "stop", 'STOP is matched case-insensitively, same as bridge.fh_lua\'s prior inline check')

local lua = requestFraming.parse("LUA 42")
check(lua ~= nil, 'LUA <n> parses')
check(lua.kind == "lua", 'LUA <n> has kind "lua"')
check(lua.byteCount == 42, 'LUA <n> carries the byte count as a number')
check(lua.forceReadOnly == false, 'LUA <n> does not force read-only — uses the Session\'s own Access mode')

check(lua.assistant == nil, 'LUA <n> without an assistant suffix carries no assistant')

local luaA = requestFraming.parse("LUA 42 assistant=Codex")
check(luaA ~= nil and luaA.byteCount == 42 and luaA.assistant == "Codex", 'LUA <n> assistant=<name> carries the assistant name')
check(requestFraming.parse("LUA 5 assistant=Claude%20Code").assistant == "Claude Code", 'assistant name is percent-decoded')
check(requestFraming.parse("LUA 5 assistant=a%0Ab%09%20c").assistant == "a b c", 'control characters and runs of whitespace collapse to one space')
check(requestFraming.parse("LUA 5 assistant=").assistant == nil, 'empty assistant value is treated as absent')
check(#requestFraming.parse("LUA 5 assistant=" .. string.rep("x", 100)).assistant == 40, 'assistant name is capped at 40 chars')
check(requestFraming.parse("LUA_RO 7").assistant == nil, 'LUA_RO never carries an assistant')

local luaRo = requestFraming.parse("LUA_RO 7")
check(luaRo ~= nil, 'LUA_RO <n> parses')
check(luaRo.kind == "lua", 'LUA_RO <n> has kind "lua"')
check(luaRo.byteCount == 7, 'LUA_RO <n> carries the byte count as a number')
check(luaRo.forceReadOnly == true, 'LUA_RO <n> forces read-only regardless of the Session\'s Access mode (issue #16)')

check(requestFraming.resolveAccessMode({ forceReadOnly = true }, "read-write") == "read-only",
  'resolveAccessMode forces read-only even when the Session\'s own Access mode is read-write (issue #16)')
check(requestFraming.resolveAccessMode({ forceReadOnly = true }, "read-only") == "read-only",
  'resolveAccessMode is a no-op when the Session is already read-only')
check(requestFraming.resolveAccessMode({ forceReadOnly = false }, "read-write") == "read-write",
  'resolveAccessMode uses the Session\'s own Access mode when not forced (plain LUA <n>, e.g. run_lua)')
check(requestFraming.resolveAccessMode({ forceReadOnly = false }, "read-only") == "read-only",
  'resolveAccessMode uses the Session\'s own Access mode when not forced (read-only Session)')

local version = requestFraming.parse("VERSION 0.4.0")
check(version ~= nil, 'VERSION <server-version> parses (issue #45)')
check(version.kind == "version", 'VERSION <server-version> has kind "version"')
check(version.serverVersion == "0.4.0", 'VERSION <server-version> carries the server version string')

check(requestFraming.parse("") == nil, 'empty header is malformed')
check(requestFraming.parse("LUA") == nil, 'LUA with no byte count is malformed')
check(requestFraming.parse("LUA -1") == nil, 'LUA with a negative byte count is malformed')
check(requestFraming.parse("LUA_RO") == nil, 'LUA_RO with no byte count is malformed')
check(requestFraming.parse("VERSION") == nil, 'VERSION with no version string is malformed')
check(requestFraming.parse("PEER") ~= nil and requestFraming.parse("PEER").kind == "peer", 'PEER parses, kind "peer"')
check(requestFraming.parse("PEER 1") == nil, 'PEER takes no argument')
check(requestFraming.parse("GARBAGE 1") == nil, 'an unrecognized verb is malformed')

local undo = requestFraming.parse("UNDO 3")
check(undo ~= nil and undo.kind == "undo" and undo.count == 3, 'UNDO <n> parses with its count')
check(requestFraming.parse("UNDO 0") == nil, 'UNDO 0 is malformed')
check(requestFraming.parse("UNDO") == nil, 'UNDO without a count is malformed')
check(requestFraming.parse("UNDO -1") == nil, 'a negative UNDO count is malformed')
check(requestFraming.parse("UNDO 1 2") == nil, 'UNDO with trailing junk is malformed')

-- READY handshake token
check(requestFraming.parse("LUA 5").handshake == false, 'LUA without ready=1 is not a handshake request')
local hs = requestFraming.parse("LUA 5 ready=1")
check(hs ~= nil and hs.byteCount == 5 and hs.handshake == true and hs.assistant == nil, 'LUA <n> ready=1 is a handshake request')
local hsA = requestFraming.parse("LUA 5 ready=1 assistant=Claude%20Code")
check(hsA ~= nil and hsA.handshake == true and hsA.assistant == "Claude Code", 'ready=1 parses together with assistant=')
local hsB = requestFraming.parse("LUA 5 assistant=Codex ready=1")
check(hsB ~= nil and hsB.handshake == true and hsB.assistant == "Codex", 'the token order does not matter')
local hsRo = requestFraming.parse("LUA_RO 7 ready=1")
check(hsRo ~= nil and hsRo.forceReadOnly == true and hsRo.handshake == true, 'LUA_RO <n> ready=1 is a handshake request')
local hsUndo = requestFraming.parse("UNDO 2 ready=1")
check(hsUndo ~= nil and hsUndo.kind == "undo" and hsUndo.count == 2 and hsUndo.handshake == true, 'UNDO <n> ready=1 is a handshake request')
check(requestFraming.parse("UNDO 2").handshake == false, 'UNDO without ready=1 is not a handshake request')
check(requestFraming.parse("LUA 5 ready=2") == nil, 'an unknown ready value is malformed')
check(requestFraming.parse("LUA 5 bogus=1") == nil, 'an unknown token is malformed')

-- client identity (write reservations): every AI request may say which client sent it
local withClient = requestFraming.parse("LUA_RO 7 client=3f9a-b2 assistant=Codex")
check(withClient.client == "3f9a-b2" and withClient.assistant == "Codex", 'LUA_RO carries the client id and its name')
check(requestFraming.parse("LUA 5 ready=1 client=abc").client == "abc", 'LUA carries the client id')
local undoWithClient = requestFraming.parse("UNDO 2 client=abc assistant=Claude")
check(undoWithClient.client == "abc" and undoWithClient.assistant == "Claude", 'UNDO carries the client id and its name')
check(requestFraming.parse("LUA 5").client == nil, 'a request without a client id has none')
check(requestFraming.parse("LUA 5 client=a%20b") == nil, 'a client id is letters, digits and hyphens only')

local reserve = requestFraming.parse("RESERVE ready=1 client=abc assistant=Claude job=Merge%20the%20Smiths")
check(reserve and reserve.kind == "reserve" and reserve.client == "abc" and reserve.job == "Merge the Smiths"
  and reserve.handshake == true, 'RESERVE parses with its client, job and handshake')
local release = requestFraming.parse("RELEASE client=abc")
check(release and release.kind == "release" and release.client == "abc", 'RELEASE parses with its client')
check(requestFraming.parse("RESERVE job=x") == nil, 'RESERVE without a client id is malformed')
check(requestFraming.parse("RESERVE client=abc") == nil, 'RESERVE without a job is malformed')
check(requestFraming.parse("RELEASE client=abc job=x") == nil, 'RELEASE takes no job')
check(#requestFraming.parse("RESERVE client=abc job=" .. string.rep("x", 200)).job == 100, 'a job description is capped')
check(requestFraming.parse("LUA 5ready=1") == nil, 'a token must be separated by a space')

local tokenId = "3f2a9c1e-0b7d-4e5f-9a8b-1c2d3e4f5a6b"
check(requestFraming.parse("LUA 5 client=abc reservation=" .. tokenId).reservation == tokenId,
  'LUA carries the reservation token')
check(requestFraming.parse("UNDO 1 client=abc reservation=tok").reservation == "tok", 'UNDO carries it')
check(requestFraming.parse("RESERVE client=abc job=x reservation=tok").reservation == "tok", 'RESERVE carries it')
check(requestFraming.parse("RELEASE client=abc reservation=tok").reservation == "tok", 'RELEASE carries it')
check(requestFraming.parse("LUA 5 reservation=tok") == nil, 'a reservation token needs a client id')
check(requestFraming.parse("LUA 5 client=a reservation=a%20b") == nil, 'a reservation token is letters, digits and hyphens only')
check(requestFraming.parse("LUA 5 client=a reservation=" .. string.rep("x", 41)) == nil, 'a reservation token is at most 40 characters')
check(requestFraming.parse("LUA 5 client=a reservation=a reservation=b") == nil, 'a reservation token appears at most once')

if failures > 0 then
  print(string.format('\n%d assertion(s) failed', failures))
  os.exit(1)
else
  print('\nAll assertions passed')
  os.exit(0)
end
