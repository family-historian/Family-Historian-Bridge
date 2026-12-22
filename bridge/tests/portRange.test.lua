-- Standalone tests for portRange.lua. Run with: lua bridge/tests/portRange.test.lua
-- A fake socket library stands in for LuaSocket: no real ports are bound.

package.path = package.path .. ';' .. arg[0]:match("(.*[/\\])") .. '?.lua;' .. arg[0]:match("(.*[/\\])") .. '../?.lua'
local portRange = require('portRange')
local t = require('testHelpers').new()
local check = t.check

-- taken: set of ports already held. Records every option set and every bind attempted.
local function fakeSocketLib(taken)
  local lib = { optionsSet = {}, attempts = {}, closed = 0 }
  function lib.tcp()
    local sock = {}
    function sock:setoption(name, value) lib.optionsSet[#lib.optionsSet + 1] = name; return 1 end
    function sock:bind(host, port)
      lib.attempts[#lib.attempts + 1] = port
      if taken[port] then return nil, 'address already in use' end
      self.port = port
      return 1
    end
    function sock:listen() return 1 end
    function sock:close() lib.closed = lib.closed + 1 end
    return sock
  end
  return lib
end

do
  local lib = fakeSocketLib({})
  local server, port = portRange.bindFirstFree(lib, '127.0.0.1')
  check(server ~= nil and port == 8734, 'binds 8734 when it is free')
  check(#lib.optionsSet == 0, 'never sets reuseaddr, which on Windows would share a port another instance holds')
end

do
  local lib = fakeSocketLib({ [8734] = true, [8735] = true })
  local server, port = portRange.bindFirstFree(lib, '127.0.0.1')
  check(server ~= nil and port == 8736, 'moves on to the first free port when earlier ones are taken')
  check(server.port == 8736, 'the returned socket is the one bound to that port')
  check(lib.closed == 2, 'closes each socket that failed to bind')
end

do
  local taken = {}
  for p = 8734, 8743 do taken[p] = true end
  local lib = fakeSocketLib(taken)
  local server, port, err = portRange.bindFirstFree(lib, '127.0.0.1')
  check(server == nil and port == nil, 'fails when all ten ports are taken')
  check(err == 'address already in use', 'reports the last bind error')
  check(#lib.attempts == 10 and lib.attempts[10] == 8743, 'tries exactly 8734 to 8743')
  check(portRange.describe() == '8734-8743', 'describes the range for the status line')
end

t.report()
