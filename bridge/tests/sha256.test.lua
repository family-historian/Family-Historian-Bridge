-- Standalone tests for sha256.lua. Run with: lua bridge/tests/sha256.test.lua

package.path = package.path .. ';' .. arg[0]:match("(.*[/\\])") .. '../?.lua;' .. arg[0]:match("(.*[/\\])") .. '?.lua'
local sha256 = require('sha256')
local t = require('testHelpers').new()

t.check(sha256.hex("") == "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855", 'empty string')
t.check(sha256.hex("abc") == "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad", '"abc"')
t.check(sha256.hex("abcdbcdecdefdefgefghfghighijhijkijkljklmklmnlmnomnopnopq")
  == "248d6a61d20638b8e5c026930c3e6039a33ce45964ff2167f6ecedd419db06c1", 'two-block NIST vector (56 bytes)')
t.check(sha256.hex(string.rep("a", 1000000))
  == "cdc76e5c9914fb9281a1c7e284d73e67f1809a48a497200e046d39ccc7112cd0", 'one million "a"')

-- Feeding in uneven chunks must match hashing in one go.
local data = string.rep("The quick brown fox jumps over the lazy dog. ", 300)
local h = sha256.new()
local pos = 1
for _, n in ipairs({ 1, 63, 64, 65, 7, 1000, 129 }) do
  h:update(data:sub(pos, pos + n - 1)); pos = pos + n
end
h:update(data:sub(pos))
t.check(h:hexdigest() == sha256.hex(data), 'chunked updates match a single update')

local path = os.tmpname()
local f = assert(io.open(path, "wb")); f:write(data); f:close()
t.check(sha256.file(path) == sha256.hex(data), 'file() hashes the file bytes')
os.remove(path)
local missing, reason = sha256.file(path)
t.check(missing == nil and type(reason) == "string", 'file() returns nil and a reason for a missing file')

t.report()
