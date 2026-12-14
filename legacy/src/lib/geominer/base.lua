-- geominer/base.lua
-- Base setup (origin, facing, chest) and docking: unload, check the tool,
-- run plugin dock actions.

local component = require("component")
local robot = require("robot")
local sides = require("sides")

local util = require("geominer.util")
local profile = require("geominer.profile")
local plugins = require("geominer.plugins")
local scan = require("geominer.scan")

local base = {}

local cfg, caps, store, nav, inv, log, ctxFn

function base.init(c, k, st, n, i, l, getCtx)
  cfg, caps, store, nav, inv, log, ctxFn = c, k, st, n, i, l, getCtx
end

local function ask(question)
  io.write(question, " ")
  local answer = io.read()
  return answer and answer:gsub("^%s+", ""):gsub("%s+$", "") or ""
end

-- Facing --------------------------------------------------------------------

--- Detects the facing by comparing what the geolyzer sees (world axes) with
--- what robot.detect() sees while turning (robot axes). Only works if the
--- blocks around the base are not symmetric (e.g. a single chest, or chest
--- and charger side by side in an "L", but not facing each other).
function base.facingFromGeolyzer()
  -- Single-block scans: they do not depend on the layout of scan results.
  local function solid(v) return v ~= nil and math.abs(v) > 0.1 end
  local world = {}
  for dir = 0, 3 do
    local d = util.DIRS[dir]
    local v = scan.single(d.dx, 0, d.dz)
    if v == nil then return nil, "geolyzer scan failed" end
    world[dir] = solid(v)
  end
  local rel = {}
  for k = 0, 3 do
    rel[k] = robot.detect() and true or false
    robot.turnRight()
  end
  local matches = {}
  for f = 0, 3 do
    local ok = true
    for k = 0, 3 do
      if rel[k] ~= world[(f + k) % 4] then ok = false break end
    end
    if ok then matches[#matches + 1] = f end
  end
  if #matches == 1 then return matches[1] end
  return nil, #matches == 0 and "inconsistent" or "symmetric"
end

--- Finds the robot's facing. Order: command line option, Navigation
--- Upgrade, geolyzer, config, ask the user.
function base.detectFacing(opts)
  if opts.facing then
    local f = util.dirFromName(opts.facing)
    if not f or f > 3 then return nil, "invalid direction: " .. tostring(opts.facing) end
    return f, "command line"
  end
  if caps.navigation then
    local _, _, _, f = nav.readNavigation()
    if f then return f, "navigation" end
  end

  local f, why = base.facingFromGeolyzer()
  if f then
    if opts.yes then return f, "geolyzer" end
    local a = ask(string.format("I think I am facing %s. Correct? [Y/n or north/south/east/west]",
      util.dirName(f):upper()))
    local first = a:lower():sub(1, 1)
    if a == "" or first == "y" then return f, "geolyzer" end
    local manual = util.dirFromName(a)
    if manual and manual <= 3 then return manual, "user" end
    return nil, "invalid answer"
  end
  log.warn("Could not detect the facing with the geolyzer (%s).", tostring(why))

  if cfg.facing then
    local cf = util.dirFromName(cfg.facing)
    if cf and cf <= 3 then return cf, "config" end
  end
  if opts.yes then
    return nil, "ambiguous facing: use --facing=north|south|east|west or 'facing' in the config"
  end
  local a = ask("Which way is the robot facing? (north/south/east/west, see F3)")
  local manual = util.dirFromName(a)
  if manual and manual <= 3 then return manual, "user" end
  return nil, "invalid direction"
end

-- Chest ---------------------------------------------------------------------

function base.detectChest(facing, opts)
  local side = opts.chest or cfg.chestSide
  if side then
    local dir = util.relativeToWorld(side, facing)
    if not dir or dir == util.DOWN then
      return nil, "invalid chest side: " .. tostring(side) .. " (use front/back/left/right/up)"
    end
    return dir, "config"
  end

  if caps.inventoryController then
    local ic = component.inventory_controller
    local found = {}
    for k = 0, 3 do
      if ic.getInventorySize(sides.front) then found[#found + 1] = (facing + k) % 4 end
      robot.turnRight()
    end
    if ic.getInventorySize(sides.top) then found[#found + 1] = util.UP end
    if #found == 1 then return found[1], "inventory controller" end
    if #found > 1 then log.warn("Found %d inventories around the base.", #found) end
  end

  if opts.yes then
    return nil, "chest not found: use --chest=front|back|left|right|up"
  end
  local a = ask("Where is the chest? (front/back/left/right/up)")
  local dir = util.relativeToWorld(a, facing)
  if not dir or dir == util.DOWN then return nil, "invalid side" end
  return dir, "user"
end

-- Setup ---------------------------------------------------------------------

--- Makes the current position the base. opts: yes, facing, chest, baseY.
function base.setup(opts, oldState)
  local facing, fsrc = base.detectFacing(opts)
  if not facing then return false, fsrc end
  log.info("Facing: %s (%s)", util.dirName(facing), fsrc)

  local chestDir, csrc = base.detectChest(facing, opts)
  if not chestDir then return false, csrc end
  log.info("Chest: %s (%s)", util.dirName(chestDir), csrc)

  local baseY = tonumber(opts.baseY) or cfg.baseY
  if not baseY then
    log.warn("Absolute Y of the base is unknown: set baseY in the config or use --basey=<Y>.")
  end

  -- Blocks around the base that must never be broken (chest, charger...).
  -- The robot enters and leaves the base only through the block below it.
  local prot = {
    { 1, 0, 0 }, { -1, 0, 0 }, { 0, 0, 1 }, { 0, 0, -1 }, { 0, 1, 0 },
  }

  local navOrigin
  if caps.navigation then
    local x, y, z = nav.readNavigation()
    if x then navOrigin = { x, y, z } end
  end

  local state = {
    version = 2,
    x = 0, y = 0, z = 0,
    facing = facing,
    -- Calibration survives a new setup: it depends on the mod, not the base.
    calibration = oldState and oldState.calibration or nil,
    base = {
      facing = facing,
      chestDir = chestDir,
      baseY = baseY,
      protected = prot,
      navOrigin = navOrigin,
    },
  }
  store.set(state)
  return true, state
end

-- Docking -------------------------------------------------------------------

--- At the base: unload, check the tool, run plugin dock actions.
function base.dock()
  if not nav.atBase() then return false, "not at the base" end
  local state = store.data

  local dropFn
  if state.base.chestDir == util.UP then
    dropFn = robot.dropUp
  else
    local ok, why = nav.turnTo(state.base.chestDir)
    if not ok then return false, why end
    dropFn = robot.drop
  end
  if not inv.unload(dropFn) then
    log.send({ event = "chest_full" }, true)
    return false, "chest full"
  end

  local tok, _, why = profile.toolOk(cfg.tool.minDurability)
  if not tok then
    log.warn("Tool: %s. Please put a new pickaxe in the robot.", why)
    log.send({ event = "tool", reason = why }, true)
    local waited = 0
    while not profile.toolOk(cfg.tool.minDurability) do
      os.sleep(5)
      waited = waited + 5
      if waited >= cfg.tool.waitTimeout then return false, why end
    end
    log.info("Tool replaced.")
  end

  local pok, pwhy = plugins.dock(ctxFn())
  if not pok then return false, pwhy end

  nav.verify()
  nav.turnTo(state.base.facing)
  return true
end

return base
