-- SHA-256 in pure Lua 5.3 (FH ships no hashing library beyond md5). Used to verify the
-- AI Connector's own downloads against the sha256 the site's version check publishes.

local M = {}

local K = {
  0x428a2f98, 0x71374491, 0xb5c0fbcf, 0xe9b5dba5, 0x3956c25b, 0x59f111f1, 0x923f82a4, 0xab1c5ed5,
  0xd807aa98, 0x12835b01, 0x243185be, 0x550c7dc3, 0x72be5d74, 0x80deb1fe, 0x9bdc06a7, 0xc19bf174,
  0xe49b69c1, 0xefbe4786, 0x0fc19dc6, 0x240ca1cc, 0x2de92c6f, 0x4a7484aa, 0x5cb0a9dc, 0x76f988da,
  0x983e5152, 0xa831c66d, 0xb00327c8, 0xbf597fc7, 0xc6e00bf3, 0xd5a79147, 0x06ca6351, 0x14292967,
  0x27b70a85, 0x2e1b2138, 0x4d2c6dfc, 0x53380d13, 0x650a7354, 0x766a0abb, 0x81c2c92e, 0x92722c85,
  0xa2bfe8a1, 0xa81a664b, 0xc24b8b70, 0xc76c51a3, 0xd192e819, 0xd6990624, 0xf40e3585, 0x106aa070,
  0x19a4c116, 0x1e376c08, 0x2748774c, 0x34b0bcb5, 0x391c0cb3, 0x4ed8aa4a, 0x5b9cca4f, 0x682e6ff3,
  0x748f82ee, 0x78a5636f, 0x84c87814, 0x8cc70208, 0x90befffa, 0xa4506ceb, 0xbef9a3f7, 0xc67178f2,
}

local MASK = 0xffffffff
local BLOCK_FORMAT = ">" .. string.rep("I4", 16)

-- Processes the 64-byte block of s starting at offset into state H (8 words, updated in place).
local function compress(H, s, offset)
  local w = { string.unpack(BLOCK_FORMAT, s, offset) }
  for j = 17, 64 do
    local a, b = w[j - 15], w[j - 2]
    local s0 = ((a >> 7) | (a << 25)) ~ ((a >> 18) | (a << 14)) ~ (a >> 3)
    local s1 = ((b >> 17) | (b << 15)) ~ ((b >> 19) | (b << 13)) ~ (b >> 10)
    w[j] = (w[j - 16] + (s0 & MASK) + w[j - 7] + (s1 & MASK)) & MASK
  end

  local a, b, c, d, e, f, g, h = H[1], H[2], H[3], H[4], H[5], H[6], H[7], H[8]
  for j = 1, 64 do
    local S1 = (((e >> 6) | (e << 26)) ~ ((e >> 11) | (e << 21)) ~ ((e >> 25) | (e << 7))) & MASK
    local ch = (e & f) ~ (~e & g)
    local t1 = (h + S1 + (ch & MASK) + K[j] + w[j]) & MASK
    local S0 = (((a >> 2) | (a << 30)) ~ ((a >> 13) | (a << 19)) ~ ((a >> 22) | (a << 10))) & MASK
    local maj = (a & b) ~ (a & c) ~ (b & c)
    local t2 = (S0 + maj) & MASK
    h, g, f, e, d, c, b, a = g, f, e, (d + t1) & MASK, c, b, a, (t1 + t2) & MASK
  end

  H[1] = (H[1] + a) & MASK; H[2] = (H[2] + b) & MASK
  H[3] = (H[3] + c) & MASK; H[4] = (H[4] + d) & MASK
  H[5] = (H[5] + e) & MASK; H[6] = (H[6] + f) & MASK
  H[7] = (H[7] + g) & MASK; H[8] = (H[8] + h) & MASK
end

-- A streaming hasher: h:update(bytes) any number of times, then h:hexdigest() once.
function M.new()
  local H = {
    0x6a09e667, 0xbb67ae85, 0x3c6ef372, 0xa54ff53a, 0x510e527f, 0x9b05688c, 0x1f83d9ab, 0x5be0cd19,
  }
  local pending, total = "", 0
  local hasher = {}

  function hasher:update(data)
    total = total + #data
    local s = pending .. data
    local full = #s - #s % 64
    for offset = 1, full, 64 do compress(H, s, offset) end
    pending = s:sub(full + 1)
    return self
  end

  function hasher:hexdigest()
    local tail = pending .. "\128" .. string.rep("\0", (55 - #pending) % 64) .. string.pack(">I8", total * 8)
    for offset = 1, #tail, 64 do compress(H, tail, offset) end
    return string.format(string.rep("%08x", 8), H[1], H[2], H[3], H[4], H[5], H[6], H[7], H[8])
  end

  return hasher
end

-- Lowercase hex SHA-256 of a string.
function M.hex(data)
  return M.new():update(data):hexdigest()
end

-- Lowercase hex SHA-256 of a file's bytes, or nil and a reason when it can't be read.
function M.file(path)
  local handle, err = io.open(path, "rb")
  if not handle then return nil, tostring(err) end
  local hasher = M.new()
  while true do
    local chunk = handle:read(256 * 1024)
    if not chunk then break end
    hasher:update(chunk)
  end
  handle:close()
  return hasher:hexdigest()
end

return M
