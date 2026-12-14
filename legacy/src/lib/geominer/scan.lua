-- geominer/scan.lua
-- Geolyzer scanning: splits a volume into boxes of at most 64 blocks, scans
-- each box several times, averages the readings and classifies every block
-- by its hardness and absolute Y layer.
--
-- About the geolyzer:
--   geolyzer.scan(x, z, y, w, d, h) returns the hardness of every block in a
--   box. x/z/y are offsets from the robot (world axes), w/d/h are the sizes
--   along x/z/y, and w*d*h <= 64. Air reads exactly 0. Every other block
--   gets random noise that grows with distance:
--       reading = hardness + u * distance * noise / 33,   u in [-1, 1)
--   In OpenComputers the result is laid out with x varying fastest, then z,
--   then y ("xzy"). `miner calibrate` checks the real order and noise.

local component = require("component")

local scan = {}

local cfg, state, log

scan.DEFAULT_ORDER = "xzy"
scan.ORDERS = { "xzy", "xyz", "zxy", "zyx", "yxz", "yzx" }
scan.BOX = 4 -- 4x4x4 = 64 blocks, the geolyzer limit

function scan.init(c, s, l)
  cfg, state, log = c, s, l
end

function scan.isCalibrated()
  return state.calibration ~= nil and state.calibration.order ~= nil
end

function scan.order()
  return (state.calibration and state.calibration.order) or scan.DEFAULT_ORDER
end

function scan.noise()
  return (state.calibration and state.calibration.noise) or cfg.scan.noise
end

--- Returns idx(rx, ry, rz) -> 1-based index into a geolyzer result for the
--- block at (rx, ry, rz) inside a box of size w (x), d (z), h (y), for the
--- given axis order (first letter = fastest varying axis).
function scan.indexer(order, w, d, h)
  local size = { x = w, y = h, z = d }
  local a1, a2, a3 = order:sub(1, 1), order:sub(2, 2), order:sub(3, 3)
  local n1, n2 = size[a1], size[a2]
  return function(rx, ry, rz)
    local c = { x = rx, y = ry, z = rz }
    return 1 + c[a1] + n1 * (c[a2] + n2 * c[a3])
  end
end

--- Reads a single block at offset (ox, oy, oz). Independent of axis order.
function scan.single(ox, oy, oz)
  local data, err = component.geolyzer.scan(ox, oz, oy, 1, 1, 1)
  if type(data) ~= "table" then return nil, err or "scan failed" end
  return data[1] or 0
end

--- Scans one box `passes` times and calls fn(ox, oy, oz, mean) per block.
function scan.box(x, y, z, w, d, h, passes, fn)
  local geo = component.geolyzer
  local n = w * d * h
  local sums = {}
  for i = 1, n do sums[i] = 0 end
  for _ = 1, passes do
    local data, err = geo.scan(x, z, y, w, d, h)
    if type(data) ~= "table" then return false, err or "scan failed" end
    for i = 1, n do sums[i] = sums[i] + (data[i] or 0) end
  end
  local idx = scan.indexer(scan.order(), w, d, h)
  for ry = 0, h - 1 do
    for rz = 0, d - 1 do
      for rx = 0, w - 1 do
        fn(x + rx, y + ry, z + rz, sums[idx(rx, ry, rz)] / passes)
      end
    end
  end
  return true
end

--- Scans the inclusive offset ranges [x1..x2] x [y1..y2] x [z1..z2] in
--- boxes of at most 4x4x4. Returns true, number of geolyzer calls.
function scan.volume(x1, x2, y1, y2, z1, z2, passes, fn)
  local calls = 0
  for y = y1, y2, scan.BOX do
    for z = z1, z2, scan.BOX do
      for x = x1, x2, scan.BOX do
        local w = math.min(scan.BOX, x2 - x + 1)
        local d = math.min(scan.BOX, z2 - z + 1)
        local h = math.min(scan.BOX, y2 - y + 1)
        local ok, err = scan.box(x, y, z, w, d, h, passes, fn)
        if not ok then return false, err end
        calls = calls + passes
      end
    end
  end
  return true, calls
end

-- Classification -----------------------------------------------------------

--- Hardness profile layer for an absolute Y, or nil.
function scan.layer(absY)
  local profile = cfg.scan.profiles[cfg.scan.dimension]
  if not profile then return nil end
  for _, layer in ipairs(profile) do
    if absY >= layer.minY and absY <= layer.maxY then return layer end
  end
  return nil
end

--- Distance from v to a band {min, max}: negative inside (minus the margin
--- to the nearest edge), positive outside.
local function bandDistance(v, band)
  if v < band[1] then return band[1] - v end
  if v > band[2] then return v - band[2] end
  return -math.min(v - band[1], band[2] - v)
end

--- How far an averaged reading may be from the true hardness.
function scan.errorBound(dist, passes)
  return scan.noise() * dist / 33 / math.sqrt(passes)
end

--- Classifies an averaged reading. Returns one of:
---   "air", "bedrock", "fluid", "ore", "maybe", "rock"
--- `err` is the error bound for this block (see scan.errorBound).
function scan.classify(mean, absY, err)
  if mean == 0 then return "air" end
  if mean < -0.5 then return "bedrock" end
  local fluid = cfg.scan.fluid
  if mean >= fluid[1] and mean <= fluid[2] then return "fluid" end
  local layer = scan.layer(absY)
  if not layer then return "rock" end
  for _, band in ipairs(layer.ore or {}) do
    local bd = bandDistance(mean, band)
    if bd <= -err then return "ore" end   -- inside, with a safe margin
    if bd < err then return "maybe" end   -- too close to an edge to tell
  end
  for _, band in ipairs(layer.maybe or {}) do
    if bandDistance(mean, band) < err then return "maybe" end
  end
  return "rock"
end

-- Station scan -------------------------------------------------------------

local LISTS = { ore = "ores", maybe = "maybe", fluid = "fluids", bedrock = "bedrock" }

--- Scans the configured box around the robot's current position.
--- Coordinates in the result are relative to the base.
--- Returns result or nil, error.
function scan.station(opts)
  opts = opts or {}
  local passes = tonumber(opts.passes) or cfg.scan.passes
  local r, up, down = cfg.scan.radius, cfg.scan.above, cfg.scan.below
  local maxRange = cfg.scan.maxRange
  if r > maxRange or up > maxRange or down > maxRange then
    return nil, string.format("scan box exceeds the geolyzer range (%d)", maxRange)
  end
  local baseY = state.base and state.base.baseY
  if not baseY then
    return nil, "baseY unknown: set baseY in /etc/geominer.cfg or run 'miner setup --basey=<Y>'"
  end
  if not cfg.scan.profiles[cfg.scan.dimension] then
    return nil, "no hardness profile for dimension '" .. tostring(cfg.scan.dimension) .. "'"
  end

  local px, py, pz = state.x, state.y, state.z
  local absY = baseY + py
  local result = {
    at = { px, py, pz }, absY = absY, passes = passes,
    order = scan.order(), noise = scan.noise(),
    ores = {}, maybe = {}, fluids = {}, bedrock = {},
    blocks = 0, calls = 0,
  }

  local ok, calls = scan.volume(-r, r, -down, up, -r, r, passes, function(ox, oy, oz, mean)
    if ox == 0 and oy == 0 and oz == 0 then return end -- the robot itself
    result.blocks = result.blocks + 1
    local dist = math.sqrt(ox * ox + oy * oy + oz * oz)
    local kind = scan.classify(mean, absY + oy, scan.errorBound(dist, passes))
    local list = LISTS[kind]
    if list then
      local t = result[list]
      t[#t + 1] = {
        x = px + ox, y = py + oy, z = pz + oz,
        absY = absY + oy, hardness = mean, dist = dist,
      }
    end
  end)
  if not ok then return nil, calls end
  result.calls = calls

  local function byDist(a, b) return a.dist < b.dist end
  table.sort(result.ores, byDist)
  table.sort(result.maybe, byDist)
  return result
end

--- Builds the text report of a station scan.
function scan.report(result, limit)
  limit = limit or 15
  local lines = {}
  local function add(fmt, ...) lines[#lines + 1] = string.format(fmt, ...) end
  add("Scan at (%d,%d,%d), absolute Y %d", result.at[1], result.at[2], result.at[3], result.absY)
  add("  %d blocks, %d geolyzer calls, %d passes, order %s, noise %.2f",
    result.blocks, result.calls, result.passes, result.order, result.noise)
  add("  ores: %d | maybe: %d | fluids: %d | bedrock: %d",
    #result.ores, #result.maybe, #result.fluids, #result.bedrock)
  local function list(title, entries)
    if #entries == 0 then return end
    add("%s (nearest first):", title)
    add("  %5s %5s %5s %5s %5s %8s", "dist", "x", "y", "z", "absY", "hardness")
    for i = 1, math.min(limit, #entries) do
      local e = entries[i]
      add("  %5.1f %5d %5d %5d %5d %8.2f", e.dist, e.x, e.y, e.z, e.absY, e.hardness)
    end
    if #entries > limit then add("  ... and %d more", #entries - limit) end
  end
  list("Ores", result.ores)
  list("Maybe (need confirmation)", result.maybe)
  return lines
end

function scan.saveReport(lines, path)
  local f = io.open(path, "w")
  if not f then return false end
  f:write(table.concat(lines, "\n"), "\n")
  f:close()
  return true
end

return scan
