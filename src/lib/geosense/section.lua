-- geosense/section.lua
-- A section: what is known about 64 blocks (a 4x4x4 cube). It is only a
-- record: the rules that decide what to store (intervals, change detection)
-- live in interval.lua / world.lua. See docs/PLANO.md, section 5.4.
--
-- Block i (0..63) of the section: i = lx + 4*lz + 16*ly (see store/keys.lua),
-- the same order in which geolyzer.scan returns a 4x4x4 box.
--
--   known, air, fluid, bedrock, exact : 64-bit masks, bit i = block i
--   iv        : hardness interval [lo, hi] of every block, quantized in
--               tenths (i2 each, so 4 bytes per block, 256 bytes); nil when
--               all zero (sections of only air/fluid/unknown save the space)
--   names     : nil or {[i] = id} — block names from geolyzer.analyze, as ids
--               of the world palette
--   seen, watched, changedAt : u32 times of the geoserver clock (0 = never)
--
-- Invariants (checked by section.validate):
--   air, fluid and bedrock are disjoint and inside known; exact is inside
--   known; names only on known blocks that are not air.
--
-- Quantization is conservative: lo is rounded down and hi up, so storing an
-- interval never makes it narrower than the readings prove.

local keys = require("geosense.store.keys")

local section = {}

section.Q = 10                 -- tenths of hardness
section.QMIN = -32768          -- i2 range
section.QMAX = 32767
section.VERSION = 1

local EPS = 1e-6
local IV_FMT = "<" .. string.rep("i2", 128)
local IV_ZERO = string.rep("\0", 256)
local FLAG_IV = 0x10

local STATES = { unknown = true, air = true, fluid = true, bedrock = true, solid = true }

-- Quantization ------------------------------------------------------------

local function clamp(q)
  if q < section.QMIN then return section.QMIN end
  if q > section.QMAX then return section.QMAX end
  return q
end

--- Hardness -> quantized lower bound (rounded down).
function section.qlo(h)
  return clamp(math.floor(h * section.Q + EPS))
end

--- Hardness -> quantized upper bound (rounded up).
function section.qhi(h)
  return clamp(math.ceil(h * section.Q - EPS))
end

--- Quantized value -> hardness.
function section.dq(q)
  return q / section.Q
end

-- Construction and access ---------------------------------------------------

function section.new()
  return {
    known = 0, air = 0, fluid = 0, bedrock = 0, exact = 0,
    iv = nil, names = nil,
    seen = 0, watched = 0, changedAt = 0,
  }
end

--- State of block i: "unknown", "air", "fluid", "bedrock" or "solid".
function section.state(sec, i)
  local b = 1 << i
  if sec.known & b == 0 then return "unknown" end
  if sec.air & b ~= 0 then return "air" end
  if sec.fluid & b ~= 0 then return "fluid" end
  if sec.bedrock & b ~= 0 then return "bedrock" end
  return "solid"
end

function section.isExact(sec, i)
  return sec.exact & (1 << i) ~= 0
end

--- All 128 quantized bounds as an array t[2i+1] = lo, t[2i+2] = hi.
--- Use with ivPack to update many blocks with one repack (one scan).
function section.ivUnpack(sec)
  local t = { string.unpack(IV_FMT, sec.iv or IV_ZERO) }
  t[129] = nil -- string.unpack also returns the next position
  return t
end

--- Stores the 128 quantized bounds (see ivUnpack).
function section.ivPack(sec, t)
  local s = string.pack(IV_FMT, table.unpack(t, 1, 128))
  sec.iv = (s ~= IV_ZERO) and s or nil
end

--- Hardness interval of block i: lo, hi (in hardness units).
function section.interval(sec, i)
  if not sec.iv then return 0.0, 0.0 end
  local lo, hi = string.unpack("<i2i2", sec.iv, 4 * i + 1)
  return section.dq(lo), section.dq(hi)
end

local function setQ(sec, i, qlo, qhi)
  local iv = sec.iv
  if not iv then
    if qlo == 0 and qhi == 0 then return end
    iv = IV_ZERO
  end
  local s = iv:sub(1, 4 * i) .. string.pack("<i2i2", qlo, qhi) .. iv:sub(4 * i + 5)
  sec.iv = (s ~= IV_ZERO) and s or nil
end

--- Sets the state of block i. For "solid", lo and hi (hardness) are
--- required. `exact` sets or clears the exact bit. Changing the state
--- removes the block's name (it described another block); so does "air".
function section.setState(sec, i, state, lo, hi, exact)
  assert(STATES[state], "unknown state: " .. tostring(state))
  assert(i >= 0 and i <= 63, "block index out of range")
  local b = 1 << i
  local old = section.state(sec, i)
  sec.air = sec.air & ~b
  sec.fluid = sec.fluid & ~b
  sec.bedrock = sec.bedrock & ~b
  if state == "unknown" then
    sec.known = sec.known & ~b
    sec.exact = sec.exact & ~b
  else
    sec.known = sec.known | b
    if state == "air" then sec.air = sec.air | b
    elseif state == "fluid" then sec.fluid = sec.fluid | b
    elseif state == "bedrock" then sec.bedrock = sec.bedrock | b end
    if exact then sec.exact = sec.exact | b else sec.exact = sec.exact & ~b end
  end
  if state == "solid" then
    assert(lo and hi and lo <= hi, "a solid block needs lo <= hi")
    setQ(sec, i, section.qlo(lo), section.qhi(hi))
  else
    setQ(sec, i, 0, 0)
  end
  if state ~= old or state == "air" or state == "unknown" then
    section.setName(sec, i, nil)
  end
end

--- Name id of block i (world palette), or nil.
function section.name(sec, i)
  return sec.names and sec.names[i]
end

--- Sets (id) or removes (nil) the name id of block i.
function section.setName(sec, i, id)
  if id == nil then
    if sec.names then
      sec.names[i] = nil
      if next(sec.names) == nil then sec.names = nil end
    end
    return
  end
  assert(math.tointeger(id) and id >= 1 and id <= 65535, "name id must be 1..65535")
  sec.names = sec.names or {}
  sec.names[i] = id
end

--- Checks the invariants. Returns true or false, reason.
function section.validate(sec)
  local k = sec.known
  if sec.air & sec.fluid ~= 0 or sec.air & sec.bedrock ~= 0 or sec.fluid & sec.bedrock ~= 0 then
    return false, "air, fluid and bedrock overlap"
  end
  if (sec.air | sec.fluid | sec.bedrock | sec.exact) & ~k ~= 0 then
    return false, "a mask has blocks that are not known"
  end
  for i in pairs(sec.names or {}) do
    local b = 1 << i
    if k & b == 0 or sec.air & b ~= 0 then
      return false, "block " .. i .. " has a name but is unknown or air"
    end
  end
  if sec.iv and #sec.iv ~= 256 then return false, "iv must have 256 bytes" end
  return true
end

-- Codec ----------------------------------------------------------------------
--
--   u1  version (low 4 bits) + flags (0x10 = iv present)
--   i8  known, air, fluid, bedrock, exact
--   u4  seen, watched, changedAt
--   256 bytes iv                      (only with flag 0x10)
--   u1  n, then n x (u1 block, u2 id)  names, ascending block order

local function u32(v, name)
  local i = math.tointeger(v)
  if i == nil or i < 0 or i > 0xFFFFFFFF then
    error(name .. " must be an integer in 0..2^32-1, got " .. tostring(v), 3)
  end
  return i
end

function section.encode(sec)
  local flags = section.VERSION | (sec.iv and FLAG_IV or 0)
  local parts = {
    string.pack("<Bi8i8i8i8i8I4I4I4", flags,
      sec.known, sec.air, sec.fluid, sec.bedrock, sec.exact,
      u32(sec.seen, "seen"), u32(sec.watched, "watched"), u32(sec.changedAt, "changedAt")),
  }
  if sec.iv then parts[#parts + 1] = sec.iv end
  local idx = {}
  for i in pairs(sec.names or {}) do idx[#idx + 1] = i end
  table.sort(idx)
  parts[#parts + 1] = string.pack("<B", #idx)
  for _, i in ipairs(idx) do parts[#parts + 1] = string.pack("<BI2", i, sec.names[i]) end
  return table.concat(parts)
end

function section.decode(s)
  local flags, known, air, fluid, bedrock, exact, seen, watched, changedAt, pos =
    string.unpack("<Bi8i8i8i8i8I4I4I4", s)
  if flags & 0x0F ~= section.VERSION then
    error("unsupported section version " .. (flags & 0x0F))
  end
  local sec = {
    known = known, air = air, fluid = fluid, bedrock = bedrock, exact = exact,
    iv = nil, names = nil,
    seen = seen, watched = watched, changedAt = changedAt,
  }
  if flags & FLAG_IV ~= 0 then
    sec.iv = s:sub(pos, pos + 255)
    if #sec.iv ~= 256 then error("section truncated") end
    pos = pos + 256
  end
  local n
  n, pos = string.unpack("<B", s, pos)
  for _ = 1, n do
    local i, id
    i, id, pos = string.unpack("<BI2", s, pos)
    sec.names = sec.names or {}
    sec.names[i] = id
  end
  if pos ~= #s + 1 then error("trailing bytes in section") end
  return sec
end

-- Summary ----------------------------------------------------------------------

--- Number of known solid blocks whose interval is wider than `wide`
--- (hardness units).
function section.countWide(sec, wide)
  local solid = sec.known & ~(sec.air | sec.fluid | sec.bedrock)
  if solid == 0 then return 0 end
  local t = section.ivUnpack(sec)
  local limit = wide * section.Q
  local n = 0
  for i = 0, 63 do
    if solid & (1 << i) ~= 0 and t[2 * i + 2] - t[2 * i + 1] > limit + EPS then
      n = n + 1
    end
  end
  return n
end

--- Codec for the store (see store/base.lua). opts.wide: an interval wider
--- than this (hardness units, default 0.5) counts as uncertain.
---
--- Region summary fields:
---   known          (sum) observed blocks
---   wide           (sum) solid blocks still uncertain
---   oldestSeen     (min) oldest precise scan (0 = some section never)
---   oldestWatched  (min) oldest air/solid check
---   lastChange     (max) most recent change
function section.codec(opts)
  local wide = (opts and opts.wide) or 0.5
  return {
    encode = section.encode,
    decode = section.decode,
    contrib = function(sec)
      return {
        known = keys.popcount(sec.known),
        wide = section.countWide(sec, wide),
        oldestSeen = sec.seen,
        oldestWatched = sec.watched,
        lastChange = sec.changedAt,
      }
    end,
    fields = {
      { "known", "sum" }, { "wide", "sum" },
      { "oldestSeen", "min" }, { "oldestWatched", "min" }, { "lastChange", "max" },
    },
  }
end

return section
