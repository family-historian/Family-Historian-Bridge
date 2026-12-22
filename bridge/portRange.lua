-- The AI Connector's listening port: the first free one of ten, so each running Family
-- Historian instance can have its own. The Family Historian Bridge finds them all by sending
-- VERSION to every port in the range (server/src/bridgeDiscovery.ts); keep the two in step.

local M = {}

M.FIRST_PORT = 8734
M.COUNT = 10
M.LAST_PORT = M.FIRST_PORT + M.COUNT - 1

-- Binds a listening socket on `host` at the first port in the range that will take one.
-- socketLib: LuaSocket (or a fake with its tcp() shape).
-- Returns server, port on success; nil, nil, lastBindError when every port is taken.
--
-- Not socket.bind: it sets reuseaddr, and on Windows a socket with reuseaddr may bind a port
-- another socket already listens on, so a second instance would share 8734 with the first
-- instead of moving on.
function M.bindFirstFree(socketLib, host)
  local lastErr
  for port = M.FIRST_PORT, M.LAST_PORT do
    local sock, err = socketLib.tcp()
    if not sock then return nil, nil, err end
    local ok, bindErr = sock:bind(host, port)
    if ok then
      ok, bindErr = sock:listen(32)
      if ok then return sock, port end
    end
    sock:close()
    lastErr = bindErr
  end
  return nil, nil, lastErr
end

-- "8734-8743", for status text.
function M.describe()
  return M.FIRST_PORT .. "-" .. M.LAST_PORT
end

return M
