-- geosense/store/keys.lua
-- Coordinates and keys of the world store. Pure functions, no state.
--
--   block   (x, y, z)                                 absolute world coordinates
--   section (sx, sy, sz) = (x//4, y//4, z//4)         4x4x4 blocks  = 64 blocks
--   region  (rx, ry, rz) = (sx//4, sy//4, sz//4)      4x4x4 sections = 16^3 blocks
--
-- Inside a section, block i = lx + 4*lz + 16*ly (0..63), with lx = x % 4 etc.
-- Inside a region, section j uses the same formula on section coordinates.
-- This is the "xzy" order in which geolyzer.scan returns a 4x4x4 box, so
-- scan result data[i + 1] is block i of the section.
--
-- Lua's // and % round towards minus infinity, so negative coordinates need
-- no special case: block -1 is in section -1, at local position 3.
--
-- A key packs three coordinates into one integer:
--   bits 40..63  x + 2^23   (24 bits: -8388608 .. 8388607)
--   bits 16..39  z + 2^23   (24 bits)
--   bits  0..15  y + 2^15   (16 bits: -32768 .. 32767)
-- Section and region keys use the same packing on their own coordinates.
-- Keys of the top half of the x range are negative integers; that is fine,
-- they are only used as table keys and unpacked with logical shifts.

local keys = {}

local OFF_XZ = 1 << 23
local OFF_Y = 1 << 15
local MASK_XZ = (1 << 24) - 1
local MASK_Y = (1 << 16) - 1

local function int(v, name)
  local i = math.tointeger(v)
  if i == nil then
    error(string.format("%s must be an integer, got %s", name, tostring(v)), 3)
  end
  return i
end

--- Packs (x, y, z) into one integer key.
function keys.pack(x, y, z)
  x, y, z = int(x, "x"), int(y, "y"), int(z, "z")
  if x < -OFF_XZ or x >= OFF_XZ or z < -OFF_XZ or z >= OFF_XZ or y < -OFF_Y or y >= OFF_Y then
    error(string.format("coordinates out of range: %d, %d, %d", x, y, z), 2)
  end
  return ((x + OFF_XZ) << 40) | ((z + OFF_XZ) << 16) | (y + OFF_Y)
end

--- Unpacks a key into (x, y, z).
function keys.unpack(k)
  return ((k >> 40) & MASK_XZ) - OFF_XZ,
         (k & MASK_Y) - OFF_Y,
         ((k >> 16) & MASK_XZ) - OFF_XZ
end

--- Index 0..63 of the cell (a, b, c) inside its 4x4x4 group.
function keys.index(a, b, c)
  return (a % 4) + 4 * (c % 4) + 16 * (b % 4)
end

--- Local (la, lb, lc) of index i (inverse of keys.index).
function keys.local3(i)
  return i % 4, (i // 16) % 4, (i // 4) % 4
end

--- Block -> section key and block index (0..63) inside the section.
function keys.fromBlock(x, y, z)
  x, y, z = int(x, "x"), int(y, "y"), int(z, "z")
  return keys.pack(x // 4, y // 4, z // 4), keys.index(x, y, z)
end

--- Section key -> region key and section index (0..63) inside the region.
function keys.region(skey)
  local sx, sy, sz = keys.unpack(skey)
  return keys.pack(sx // 4, sy // 4, sz // 4), keys.index(sx, sy, sz)
end

--- Region key + section index -> section key (inverse of keys.region).
function keys.section(rkey, j)
  local rx, ry, rz = keys.unpack(rkey)
  local lx, ly, lz = keys.local3(j)
  return keys.pack(rx * 4 + lx, ry * 4 + ly, rz * 4 + lz)
end

--- Section key -> absolute coordinates of its lowest corner block.
function keys.sectionOrigin(skey)
  local sx, sy, sz = keys.unpack(skey)
  return sx * 4, sy * 4, sz * 4
end

--- Number of bits set in a 64-bit mask.
function keys.popcount(m)
  local n = 0
  while m ~= 0 do
    m = m & (m - 1)
    n = n + 1
  end
  return n
end

return keys
