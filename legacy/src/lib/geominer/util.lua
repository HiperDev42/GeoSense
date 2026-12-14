-- geominer/util.lua
-- Small helpers shared by all modules.

local util = {}

-- Directions in WORLD axes (Minecraft axes):
--   x grows to the east, z grows to the south, y grows up.
-- 0..3 = horizontal (clockwise), 4 = up, 5 = down.
util.NORTH, util.EAST, util.SOUTH, util.WEST = 0, 1, 2, 3
util.UP, util.DOWN = 4, 5

util.DIRS = {
  [0] = { name = "north", dx = 0,  dy = 0,  dz = -1 },
  [1] = { name = "east",  dx = 1,  dy = 0,  dz = 0 },
  [2] = { name = "south", dx = 0,  dy = 0,  dz = 1 },
  [3] = { name = "west",  dx = -1, dy = 0,  dz = 0 },
  [4] = { name = "up",    dx = 0,  dy = 1,  dz = 0 },
  [5] = { name = "down",  dx = 0,  dy = -1, dz = 0 },
}

local DIR_ALIASES = {
  north = 0, n = 0,
  east = 1, e = 1,
  south = 2, s = 2,
  west = 3, w = 3,
  up = 4,
  down = 5,
}

--- Converts a name ("north", "e", ...) to a world direction (0..5).
function util.dirFromName(name)
  if type(name) ~= "string" then return nil end
  return DIR_ALIASES[name:lower()]
end

function util.dirName(dir)
  local d = util.DIRS[dir]
  return d and d.name or "?"
end

--- Returns the direction (0..5) of a unit offset, or nil.
function util.dirFromOffset(dx, dy, dz)
  for dir = 0, 5 do
    local d = util.DIRS[dir]
    if d.dx == dx and d.dy == dy and d.dz == dz then return dir end
  end
  return nil
end

-- Robot-relative sides -> number of right turns from the front.
local RELATIVE = { front = 0, right = 1, back = 2, left = 3 }

--- Converts a robot-relative side ("front", "left", "up", ...) to a world
--- direction, given where the robot is facing.
function util.relativeToWorld(side, facing)
  if type(side) ~= "string" then return nil end
  side = side:lower()
  if side == "up" or side == "top" then return util.UP end
  if side == "down" or side == "bottom" then return util.DOWN end
  local turns = RELATIVE[side]
  if turns == nil then return nil end
  return (facing + turns) % 4
end

function util.key(x, y, z)
  return x .. "," .. y .. "," .. z
end

function util.manhattan(x1, y1, z1, x2, y2, z2)
  return math.abs(x1 - x2) + math.abs(y1 - y2) + math.abs(z1 - z2)
end

function util.deepcopy(v)
  if type(v) ~= "table" then return v end
  local out = {}
  for k, val in pairs(v) do out[k] = util.deepcopy(val) end
  return out
end

--- Merges `src` into `dst` recursively. Nested maps are merged; lists and
--- plain values are replaced.
function util.merge(dst, src)
  for k, v in pairs(src) do
    if type(v) == "table" and type(dst[k]) == "table" and #v == 0 and next(v) ~= nil then
      util.merge(dst[k], v)
    else
      dst[k] = util.deepcopy(v)
    end
  end
  return dst
end

function util.round(n, decimals)
  local m = 10 ^ (decimals or 0)
  return math.floor(n * m + 0.5) / m
end

function util.percent(frac)
  return string.format("%d%%", math.floor(frac * 100 + 0.5))
end

return util
