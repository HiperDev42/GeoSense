-- geominer/nav.lua
-- Safe movement with position tracking.
--
-- Frame: coordinates RELATIVE to the base, using WORLD axes
-- (x = east, z = south, y = up). The base is (0, 0, 0). Using world axes
-- (instead of robot axes) makes it easy to combine with geolyzer data,
-- which is also in world axes.

local component = require("component")
local robot = require("robot")

local util = require("geominer.util")
local profile = require("geominer.profile")

local nav = {}

local cfg, caps, state, store, log
local protected = {}
local movesSinceVerify = 0

-- Navigation Upgrade facing (OpenOS sides) -> world direction.
local NAV_FACING = { [2] = util.NORTH, [3] = util.SOUTH, [4] = util.WEST, [5] = util.EAST }

local MAX_ATTEMPTS = 24 -- attempts per step (falling sand/gravel, mobs...)

function nav.init(c, k, s, st, l)
  cfg, caps, state, store, log = c, k, s, st, l
  protected = {}
  movesSinceVerify = 0
  if state.base and state.base.protected then
    for _, pos in ipairs(state.base.protected) do
      protected[util.key(pos[1], pos[2], pos[3])] = true
    end
  end
end

function nav.pos()
  return state.x, state.y, state.z, state.facing
end

function nav.atBase()
  return state.x == 0 and state.y == 0 and state.z == 0
end

function nav.distanceHome()
  return math.abs(state.x) + math.abs(state.y) + math.abs(state.z)
end

--- Marks a block (relative coordinates) as untouchable: never broken.
function nav.protect(x, y, z)
  protected[util.key(x, y, z)] = true
end

function nav.isProtected(x, y, z)
  return protected[util.key(x, y, z)] == true
end

--- Absolute Y of a relative height (default: current), or nil if unknown.
function nav.absY(y)
  local baseY = state.base and state.base.baseY
  if not baseY then return nil end
  return baseY + (y or state.y)
end

--- May the robot stand at relative height y?
local function depthAllowed(y)
  local abs = nav.absY(y)
  if abs then
    return abs >= cfg.safety.minAbsY
  end
  return y >= -cfg.safety.maxDepth
end

-- Turning -----------------------------------------------------------------

local function turned(ok, delta)
  if ok then
    state.facing = (state.facing + delta) % 4
    store.save()
    return true
  end
  return false, "energy"
end

function nav.turnRight() return turned(robot.turnRight(), 1) end
function nav.turnLeft() return turned(robot.turnLeft(), 3) end

function nav.turnTo(dir)
  local diff = (dir - state.facing) % 4
  if diff == 1 then return nav.turnRight()
  elseif diff == 2 then
    local ok, why = nav.turnRight()
    if not ok then return ok, why end
    return nav.turnRight()
  elseif diff == 3 then return nav.turnLeft()
  end
  return true
end

-- Actions toward a world direction ----------------------------------------

local ACTIONS = {
  forward = { move = robot.forward, detect = robot.detect, swing = robot.swing },
  up = { move = robot.up, detect = robot.detectUp, swing = robot.swingUp },
  down = { move = robot.down, detect = robot.detectDown, swing = robot.swingDown },
}

--- Faces `dir` (if horizontal) and returns the matching action set.
function nav.face(dir)
  if dir == util.UP then return ACTIONS.up end
  if dir == util.DOWN then return ACTIONS.down end
  local ok, why = nav.turnTo(dir)
  if not ok then return nil, why end
  return ACTIONS.forward
end

-- Stepping -----------------------------------------------------------------

--- Takes one step toward world direction `dir` (0..5), digging if needed.
--- Returns true, or false + reason:
---   "energy", "tool", "protected", "unbreakable", "limit", "blocked",
---   "impossible".
function nav.move(dir, opts)
  opts = opts or {}
  local d = util.DIRS[dir]
  local tx, ty, tz = state.x + d.dx, state.y + d.dy, state.z + d.dz

  if not depthAllowed(ty) then return false, "limit" end
  if nav.isProtected(tx, ty, tz) then return false, "protected" end

  local act, why = nav.face(dir)
  if not act then return false, why end

  for _ = 1, MAX_ATTEMPTS do
    local ok, reason = act.move()
    if ok then
      state.x, state.y, state.z = tx, ty, tz
      store.save()
      movesSinceVerify = movesSinceVerify + 1
      if caps.navigation and movesSinceVerify >= cfg.navigation.verifyEvery then
        nav.verify()
      end
      return true
    end
    reason = tostring(reason or "")
    if reason:find("energy") then return false, "energy" end

    local blocked, desc = act.detect()
    if desc == "entity" then
      act.swing() -- hit the mob, or wait for the player to move away
      os.sleep(0.5)
    elseif blocked then
      if opts.dig == false then return false, "blocked" end
      local swung = act.swing()
      if not swung then
        if not profile.toolStatus() then return false, "tool" end
        return false, "unbreakable"
      end
    elseif reason:find("impossible") then
      return false, "impossible"
    else
      -- Fluid, "passable" block, etc.: wait a bit and retry.
      os.sleep(0.2)
    end
  end
  return false, "blocked"
end

-- Paths -------------------------------------------------------------------

--- Goes to (tx, ty, tz), relative to the base.
--- Order: if the target is LOWER, go down first; if it is HIGHER, move
--- horizontally first and go up last. This way trips use the shaft below
--- the base and never move horizontally next to it.
---
--- opts.guard: function called before every step; if it returns
---             false, reason, the trip stops and goTo returns
---             false, reason, "guard".
--- opts.dig:   false to never dig.
---
--- Returns true, or false, reason, source ("guard" or "move").
function nav.goTo(tx, ty, tz, opts)
  opts = opts or {}
  local detours = 0
  local maxDetours = opts.maxDetours or cfg.safety.maxDetours

  while state.x ~= tx or state.y ~= ty or state.z ~= tz do
    if opts.guard then
      local ok, why = opts.guard()
      if not ok then return false, why, "guard" end
    end

    local dx, dy, dz = tx - state.x, ty - state.y, tz - state.z
    local horiz = {}
    if dx ~= 0 then horiz[#horiz + 1] = dx > 0 and util.EAST or util.WEST end
    if dz ~= 0 then horiz[#horiz + 1] = dz > 0 and util.SOUTH or util.NORTH end
    -- Prefer the axis the robot already faces (saves turns).
    if #horiz == 2 and horiz[2] == state.facing then
      horiz[1], horiz[2] = horiz[2], horiz[1]
    end

    local candidates = {}
    if dy < 0 then candidates[#candidates + 1] = util.DOWN end
    for _, h in ipairs(horiz) do candidates[#candidates + 1] = h end
    if dy > 0 then candidates[#candidates + 1] = util.UP end

    local moved, lastWhy = false, nil
    for _, dir in ipairs(candidates) do
      local ok, why = nav.move(dir, opts)
      if ok then moved = true break end
      lastWhy = why
      if why == "energy" or why == "tool" then return false, why, "move" end
    end

    if not moved then
      -- Detour: try any direction that was not a candidate.
      detours = detours + 1
      if detours > maxDetours then return false, lastWhy or "blocked", "move" end
      local used = {}
      for _, dir in ipairs(candidates) do used[dir] = true end
      local order = { util.UP, util.EAST, util.SOUTH, util.WEST, util.NORTH, util.DOWN }
      local escaped = false
      for _, dir in ipairs(order) do
        if not used[dir] then
          local ok, why = nav.move(dir, opts)
          if ok then escaped = true break end
          if why == "energy" or why == "tool" then return false, why, "move" end
        end
      end
      if not escaped then return false, lastWhy or "blocked", "move" end
      log.warn("Path blocked (%s); taking a detour.", tostring(lastWhy))
    end
  end
  return true
end

-- Navigation Upgrade ------------------------------------------------------

--- Reads position/facing from the Navigation Upgrade.
--- Returns x, y, z, facing (in the upgrade's frame) or nil.
function nav.readNavigation()
  if not caps.navigation then return nil end
  local x, y, z = component.navigation.getPosition()
  if not x then return nil end
  local facing = NAV_FACING[component.navigation.getFacing()]
  return math.floor(x), math.floor(y), math.floor(z), facing
end

--- Compares the tracked position with the Navigation Upgrade and fixes it.
function nav.verify()
  movesSinceVerify = 0
  if not caps.navigation or not (state.base and state.base.navOrigin) then return true end
  local x, y, z, facing = nav.readNavigation()
  if not x then
    log.warn("Navigation is out of the map's range; using dead reckoning only.")
    return false
  end
  local o = state.base.navOrigin
  local rx, ry, rz = x - o[1], y - o[2], z - o[3]
  local fixed = false
  if rx ~= state.x or ry ~= state.y or rz ~= state.z then
    log.warn("Position corrected by Navigation: (%d,%d,%d) -> (%d,%d,%d)",
      state.x, state.y, state.z, rx, ry, rz)
    state.x, state.y, state.z = rx, ry, rz
    fixed = true
  end
  if facing and facing ~= state.facing then
    log.warn("Facing corrected by Navigation: %s -> %s",
      util.dirName(state.facing), util.dirName(facing))
    state.facing = facing
    fixed = true
  end
  if fixed then store.save() end
  return true
end

return nav
