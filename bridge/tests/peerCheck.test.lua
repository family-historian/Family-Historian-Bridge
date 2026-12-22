-- Standalone tests for peerCheck.lua. Run with: lua bridge/tests/peerCheck.test.lua
-- A fake socket library stands in for LuaSocket: no real connections are made.

package.path = package.path .. ';' .. arg[0]:match("(.*[/\\])") .. '?.lua;' .. arg[0]:match("(.*[/\\])") .. '../?.lua'
local peerCheck = require('peerCheck')
local jsonDecode = require('jsonDecode')
local t = require('testHelpers').new()
local check = t.check

-- peers: port -> reply line (string), or "silent" (accepts, never answers).
-- Ports not listed refuse (or never finish connecting).
local function fakeSocketLib(peers)
  local lib = { sent = {} }
  function lib.tcp()
    local sock = {}
    function sock:settimeout() end
    function sock:connect(_, port)
      if peers[port] == nil then return nil, 'connection refused' end
      self.port = port
      return 1
    end
    function sock:send(data) lib.sent[self.port] = data; return #data end
    function sock:receive()
      local reply = peers[self.port]
      if reply == 'silent' then return nil, 'timeout' end
      return reply
    end
    function sock:close() end
    return sock
  end
  return lib
end

local OWN = 'C:\\Users\\jane\\Documents\\Family Historian Projects\\Smith\\Smith.ged'
local ports = { 8734, 8735, 8736 }

local function peerReply(file, mode)
  return '{"gedcomFile":"' .. file:gsub('\\', '\\\\') .. '","accessMode":"' .. (mode or 'read-write') .. '"}'
end

do
  local lib = fakeSocketLib({})
  check(peerCheck.findClash(lib, jsonDecode.decode, OWN, ports) == nil, 'no other AI Connector: no clash')
end

do
  local lib = fakeSocketLib({ [8735] = peerReply('C:\\Users\\jane\\Documents\\Family Historian Projects\\Jones\\Jones.ged') })
  check(peerCheck.findClash(lib, jsonDecode.decode, OWN, ports) == nil, 'another project open: no clash')
  check(lib.sent[8735] == 'PEER\n', 'asks each AI Connector with PEER')
end

do
  local lib = fakeSocketLib({ [8736] = peerReply(OWN:upper():gsub('\\', '/')) })
  local clash = peerCheck.findClash(lib, jsonDecode.decode, OWN, ports)
  check(clash and clash.port == 8736 and clash.reason == 'same-file', 'same file, differently spelt: clash on its port')
  check(t.contains(peerCheck.message(clash), 'port 8736') and t.contains(peerCheck.message(clash), 'Read-only') and t.contains(peerCheck.message(clash), 'editing this file too'),
    'message names the port and says read-only')
end

do
  local lib = fakeSocketLib({ [8735] = peerReply(OWN, 'read-only') })
  check(peerCheck.findClash(lib, jsonDecode.decode, OWN, ports) == nil,
    'the same file open read-only elsewhere is no clash: that copy cannot edit')
end

do
  local lib = fakeSocketLib({ [8734] = 'silent' })
  local clash = peerCheck.findClash(lib, jsonDecode.decode, OWN, ports)
  check(clash and clash.port == 8734 and clash.reason == 'no-answer', 'an AI Connector that does not answer is treated as a possible clash')
end

do
  local lib = fakeSocketLib({ [8734] = '{"error":"expected STOP or LUA <n>"}', [8735] = 'HTTP/1.1 400' })
  check(peerCheck.findClash(lib, jsonDecode.decode, OWN, ports) == nil,
    'an older AI Connector or another program on a port is not a clash')
end

do
  local lib = fakeSocketLib({ [8734] = peerReply('') })
  check(peerCheck.findClash(lib, jsonDecode.decode, '', ports) == nil, 'an unsaved file (no path) never clashes')
end

t.report()
