-- geominer/calibrate.lua
-- Measures how the geolyzer behaves in this game/mod version instead of
-- assuming it. Run from the base; the robot goes a few blocks down its shaft
-- and:
--
--   1. Facing: reads the 4 horizontal neighbours with single-block scans
--      (which do not depend on the result layout), digs the block in front
--      and sees which world offset turned into air. If the tracked facing
--      was wrong, it is corrected.
--   2. Axis order: digs neighbours until the air/solid pattern of the 6 faces
--      is asymmetric, then scans the 3x3x3 cube around the robot and finds
--      which index layout ("xzy", "zxy", ...) matches the single-block truth.
--   3. Noise: scans a 4x4x4 box several times and measures the spread of the
--      readings versus distance.

local component = require("component")
local robot = require("robot")

local util = require("geominer.util")
local scan = require("geominer.scan")

local calibrate = {}

local cfg, state, store, nav, log

local SOLID = 0.3     -- readings above this (in absolute value) are solid
local NOISE_PASSES = 8

function calibrate.init(c, s, st, n, l)
  cfg, state, store, nav, log = c, s, st, n, l
end

local function solid(v) return v ~= nil and math.abs(v) > SOLID end

--- Single-block reading of the 6 faces around the robot: faces[dir] = value.
local function readFaces()
  local faces = {}
  for dir = 0, 5 do
    local d = util.DIRS[dir]
    local v, err = scan.single(d.dx, d.dy, d.dz)
    if v == nil then return nil, err end
    faces[dir] = v
  end
  return faces
end

--- Breaks the block in world direction `dir` without moving.
local function dig(dir)
  local act = nav.face(dir)
  if act and act.detect() then act.swing() end
end

-- 1. Facing -----------------------------------------------------------------

--- Returns the real facing, or nil, reason.
function calibrate.findFacing()
  for _ = 1, 4 do
    if robot.detect() then
      local before, err = readFaces()
      if not before then return nil, err end
      robot.swing()
      local after = readFaces()
      local changed = {}
      for dir = 0, 5 do
        if solid(before[dir]) and not solid(after[dir]) then changed[#changed + 1] = dir end
      end
      if #changed == 1 and changed[1] <= 3 then return changed[1] end
      return nil, string.format("unexpected geolyzer result after digging (%d blocks changed)", #changed)
    end
    nav.turnRight() -- the front is already air: try the next side
  end
  return nil, "no solid block around the robot to dig"
end

--- Applies a facing correction to the whole state.
local function fixFacing(offset)
  if offset == 0 then return end
  state.facing = (state.facing + offset) % 4
  state.base.facing = (state.base.facing + offset) % 4
  if state.base.chestDir <= 3 then
    state.base.chestDir = (state.base.chestDir + offset) % 4
  end
  store.save()
end

-- 2. Axis order -------------------------------------------------------------

-- Pattern of an axis = air/solid of its + and - faces, e.g. "A-S".
local AXES = {
  x = { plus = util.EAST, minus = util.WEST },
  y = { plus = util.UP, minus = util.DOWN },
  z = { plus = util.SOUTH, minus = util.NORTH },
}

local function pattern(faces, axis)
  local a = AXES[axis]
  return (solid(faces[a.plus]) and "S" or "A") .. "-" .. (solid(faces[a.minus]) and "S" or "A")
end

--- Digs neighbours until the three axes have different patterns, so only
--- one axis order can explain the 3x3x3 scan.
local function makeAsymmetric()
  for _ = 1, 4 do
    local faces, err = readFaces()
    if not faces then return nil, err end
    local px, py, pz = pattern(faces, "x"), pattern(faces, "y"), pattern(faces, "z")
    if px ~= py and py ~= pz and px ~= pz then return faces end
    if px == py then dig(util.WEST)
    elseif pz == py then dig(util.NORTH)
    elseif solid(faces[util.NORTH]) then dig(util.NORTH)
    else dig(util.SOUTH) end
  end
  return nil, "could not build an asymmetric pattern (cave or fluid nearby?)"
end

--- Finds which index layouts match the truth. Returns a list of orders.
function calibrate.matchOrders(faces, data)
  local matches = {}
  for _, order in ipairs(scan.ORDERS) do
    local idx = scan.indexer(order, 3, 3, 3)
    local ok = true
    for dir = 0, 5 do
      local d = util.DIRS[dir]
      if solid(data[idx(d.dx + 1, d.dy + 1, d.dz + 1)]) ~= solid(faces[dir]) then
        ok = false
        break
      end
    end
    if ok then matches[#matches + 1] = order end
  end
  return matches
end

-- 3. Noise -----------------------------------------------------------------

--- Estimates the noise factor from repeated scans of a 4x4x4 box.
function calibrate.measureNoise()
  local geo = component.geolyzer
  local x, y, z = 2, -2, 2
  local mins, maxs = {}, {}
  for _ = 1, NOISE_PASSES do
    local data, err = geo.scan(x, z, y, 4, 4, 4)
    if type(data) ~= "table" then return nil, err end
    for i = 1, 64 do
      local v = data[i] or 0
      mins[i] = math.min(mins[i] or v, v)
      maxs[i] = math.max(maxs[i] or v, v)
    end
  end
  -- The distance of index i depends on the order; use the calibrated one.
  local idx = scan.indexer(scan.order(), 4, 4, 4)
  local best, samples = 0, 0
  for ry = 0, 3 do
    for rz = 0, 3 do
      for rx = 0, 3 do
        local i = idx(rx, ry, rz)
        if solid(mins[i]) then
          local ox, oy, oz = x + rx, y + ry, z + rz
          local dist = math.sqrt(ox * ox + oy * oy + oz * oz)
          local est = 33 * (maxs[i] - mins[i]) / (2 * dist)
          if est > best then best = est end
          samples = samples + 1
        end
      end
    end
  end
  if samples == 0 then return nil, "no solid blocks to measure noise" end
  return best, samples
end

-- Whole procedure -------------------------------------------------------------

--- Runs the calibration at the robot's current position (must be in a
--- shaft, below the surface). Returns calibration table or nil, reason.
function calibrate.run()
  -- 1. Facing
  local tracked = state.facing
  local real, err = calibrate.findFacing()
  if not real then return nil, "facing: " .. err end
  -- findFacing may have turned: compare against the facing tracked *now*.
  tracked = state.facing
  local offset = (real - tracked) % 4
  if offset ~= 0 then
    log.warn("The tracked facing was wrong (%s, really %s): corrected.",
      util.dirName(tracked), util.dirName(real))
    fixFacing(offset)
  else
    log.info("Facing confirmed: %s.", util.dirName(real))
  end

  -- 2. Axis order
  local faces, ferr = makeAsymmetric()
  if not faces then return nil, "axis order: " .. ferr end
  local data, serr = component.geolyzer.scan(-1, -1, -1, 3, 3, 3)
  if type(data) ~= "table" then return nil, "axis order: " .. tostring(serr) end
  local matches = calibrate.matchOrders(faces, data)
  if #matches ~= 1 then
    return nil, string.format("axis order: %d layouts match the scan (expected 1)", #matches)
  end
  local order = matches[1]
  if order ~= scan.DEFAULT_ORDER then
    log.warn("Geolyzer result layout is '%s' (OpenComputers default is '%s').", order, scan.DEFAULT_ORDER)
  else
    log.info("Geolyzer result layout: %s (default).", order)
  end
  state.calibration = state.calibration or {}
  state.calibration.order = order

  -- 3. Noise
  local noise, samples = calibrate.measureNoise()
  if noise then
    log.info("Geolyzer noise factor: %.2f (from %d blocks; config default %.2f).",
      noise, samples, cfg.scan.noise)
    state.calibration.noise = noise
  else
    log.warn("Noise not measured (%s); using the config value %.2f.", tostring(samples), cfg.scan.noise)
    state.calibration.noise = nil
  end

  state.calibration.facingOffset = offset
  state.calibration.absY = nav.absY()
  store.save()
  return state.calibration
end

return calibrate
