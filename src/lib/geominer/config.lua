-- geominer/config.lua
-- Default values + loading of /etc/geominer.cfg (which only needs to contain
-- the values you want to change).

local util = require("geominer.util")

local config = {}

config.PATH = "/etc/geominer.cfg"

config.defaults = {
  -- ABSOLUTE Y of the robot while it sits at its base (press F3).
  -- Required for scanning: ore hardness depends on the layer.
  baseY = nil,

  -- Direction the robot faces at its base ("north", "east", "south",
  -- "west"). Only used when there is no Navigation Upgrade and automatic
  -- detection with the geolyzer is ambiguous.
  facing = nil,

  -- Side of the chest, relative to the robot during setup:
  -- "front", "back", "left", "right" or "up".
  -- nil = detect (needs an Inventory Controller) or ask.
  chestSide = nil,

  -- Extra modules loaded at startup (e.g. a future energy library).
  -- Each one may export init(ctx), check(ctx) and dock(ctx); see plugins.lua.
  plugins = {},

  safety = {
    -- Never go below this absolute Y (avoids bedrock). Requires baseY.
    minAbsY = -58,
    -- Maximum depth relative to the base (used when baseY is unknown).
    maxDepth = 120,
    -- How many detours to try when the path is blocked.
    maxDetours = 8,
  },

  tool = {
    -- Return to base when tool durability drops below this fraction.
    minDurability = 0.05,
    -- At the base, how long (s) to wait for someone to replace a worn tool.
    waitTimeout = 600,
  },

  inventory = {
    -- Return to base when fewer than this many slots are empty.
    minFreeSlots = 1,
    -- Slots that are never unloaded (e.g. trash samples, phase 3).
    keepSlots = {},
  },

  chunkloader = {
    enabled = true,
  },

  navigation = {
    -- Check the tracked position with the Navigation Upgrade every N moves.
    verifyEvery = 32,
  },

  scan = {
    -- Scanned box around the robot: x and z from -radius to +radius,
    -- y from -below to +above (offsets from the robot).
    radius = 8,
    above = 3,
    below = 4,
    -- Each block is scanned this many times and the readings are averaged.
    passes = 3,
    -- Geolyzer noise factor (OpenComputers default: 2). `miner calibrate`
    -- measures the real value and stores it in the state file.
    noise = 2,
    -- Maximum geolyzer range (OpenComputers default: 32).
    maxRange = 32,
    -- Hardness profile to use: a key of `profiles` below.
    dimension = "overworld",
    -- Averaged hardness -> category, per absolute-Y layer. Each band is
    -- { min, max }. Blocks in an `ore` band are ore candidates; blocks in a
    -- `maybe` band are uncertain and need confirmation up close.
    profiles = {
      overworld = {
        -- Stone layer: stone/granite/tuff 1.5, ores 3.0.
        { minY = 8, maxY = 400, ore = { { 2.4, 3.6 } } },
        -- Transition: deepslate (3.0) looks like a stone-layer ore (3.0).
        { minY = 1, maxY = 7, ore = { { 3.9, 5.1 } }, maybe = { { 2.4, 3.6 } } },
        -- Deepslate layer: deepslate 3.0, deepslate ores 4.5.
        { minY = -64, maxY = 0, ore = { { 3.9, 5.1 } } },
      },
      nether = {
        -- Netherrack 0.4, quartz/gold ore 3.0, ancient debris 30.
        { minY = -64, maxY = 400, ore = { { 2.4, 3.6 }, { 25, 35 } } },
      },
    },
    -- Bands that are never ores, whatever the layer.
    fluid = { 90, 110 },  -- water / lava (hardness 100)
  },

  telemetry = {
    enabled = true,
    port = 4200,
    -- Minimum interval (s) between status messages.
    interval = 10,
  },

  log = {
    file = "/home/geominer/log.txt",
    maxSize = 16384,
    echo = true,
  },

  statePath = "/home/geominer/state.dat",
  scanReportPath = "/home/geominer/scan.txt",
}

--- Loads the configuration. Returns cfg, or nil and an error message.
function config.load(path)
  path = path or config.PATH
  local cfg = util.deepcopy(config.defaults)
  local f = io.open(path, "r")
  if not f then
    return cfg
  end
  local src = f:read("*a")
  f:close()
  local chunk, err = load(src, "=" .. path, "t", {})
  if not chunk then
    return nil, "syntax error in " .. path .. ": " .. tostring(err)
  end
  local ok, user = pcall(chunk)
  if not ok then
    return nil, "error while running " .. path .. ": " .. tostring(user)
  end
  if type(user) ~= "table" then
    return nil, path .. " must end with 'return { ... }'"
  end
  util.merge(cfg, user)
  return cfg
end

return config
