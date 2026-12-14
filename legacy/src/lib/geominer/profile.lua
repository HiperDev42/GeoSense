-- geominer/profile.lua
-- Finds out which upgrades the robot has and how it should behave.

local component = require("component")
local computer = require("computer")
local robot = require("robot")

local profile = {}

local function has(name)
  return component.isAvailable(name) and true or false
end

--- Reads the equipped tool. Returns:
---   present (bool), durability fraction (0..1, or nil if unbreakable), reason
function profile.toolStatus()
  local frac, reason = robot.durability()
  if frac then
    return true, frac
  end
  reason = tostring(reason or "")
  -- Tools without durability (e.g. from some mods) count as present.
  if reason:find("damage") or reason:find("cannot") then
    return true, nil, reason
  end
  return false, nil, reason
end

--- Is the tool usable? Returns ok, fraction, reason ("no tool" / "tool worn").
function profile.toolOk(minDurability)
  local present, frac = profile.toolStatus()
  if not present then return false, nil, "no tool" end
  if frac and frac < minDurability then return false, frac, "tool worn" end
  return true, frac
end

--- Builds the capability profile. Returns caps, errors, warnings.
function profile.detect(cfg)
  local caps = {}
  local errors, warnings = {}, {}

  caps.isRobot = has("robot")
  caps.geolyzer = has("geolyzer")
  caps.inventorySize = caps.isRobot and (robot.inventorySize() or 0) or 0
  caps.tool, caps.toolDurability = profile.toolStatus()

  caps.inventoryController = has("inventory_controller")
  caps.navigation = has("navigation")
  caps.chunkloader = has("chunkloader")
  caps.modem = has("modem")
  caps.tunnel = has("tunnel")
  caps.screen = has("gpu") and has("screen")

  caps.totalMemory = computer.totalMemory()

  -- Required ---------------------------------------------------------------
  if not caps.isRobot then
    errors[#errors + 1] = "This program must run inside a Robot."
  end
  if not caps.geolyzer then
    errors[#errors + 1] = "No geolyzer found: install a Geolyzer Upgrade."
  end
  if caps.isRobot and caps.inventorySize == 0 then
    errors[#errors + 1] = "No inventory: install at least one Inventory Upgrade."
  end
  if caps.isRobot and not caps.tool then
    errors[#errors + 1] = "No tool equipped: put a pickaxe in the tool slot."
  end

  -- Warnings ---------------------------------------------------------------
  if caps.isRobot and caps.inventorySize > 0 and caps.inventorySize < 16 then
    warnings[#warnings + 1] = string.format(
      "Small inventory (%d slots): the robot will return to base often.", caps.inventorySize)
  end
  if caps.totalMemory < 512 * 1024 then
    warnings[#warnings + 1] = "Low memory: at least 2x Tier 2 RAM (512 KB) is recommended."
  end
  if cfg and not cfg.baseY then
    warnings[#warnings + 1] = "baseY is not set in /etc/geominer.cfg (required for scanning)."
  end
  if not caps.chunkloader then
    warnings[#warnings + 1] = "No Chunkloader: keep a player near the mining area."
  end

  -- Operating modes derived from the upgrades ------------------------------
  caps.mode = {
    trash = caps.inventoryController and "by item name" or "by sample items",
    position = caps.navigation and "navigation + dead reckoning" or "dead reckoning",
    telemetry = (caps.tunnel and "linked card") or (caps.modem and "modem") or "none",
  }

  caps.ok = #errors == 0
  return caps, errors, warnings
end

--- Builds the report lines shown on screen.
function profile.report(caps, errors, warnings)
  local lines = {}
  local function add(s) lines[#lines + 1] = s end
  local function flag(v) return v and "[OK]" or "[--]" end

  add("=== geominer: robot profile ===")
  add("Required:")
  add(string.format("  %s Robot", flag(caps.isRobot)))
  add(string.format("  %s Geolyzer", flag(caps.geolyzer)))
  add(string.format("  %s Inventory (%d slots)", flag(caps.inventorySize > 0), caps.inventorySize))
  local toolTxt = caps.toolDurability and string.format("%d%%", math.floor(caps.toolDurability * 100))
    or (caps.tool and "unbreakable" or "missing")
  add(string.format("  %s Tool (%s)", flag(caps.tool), toolTxt))
  add("Optional:")
  add(string.format("  %s Inventory Controller", flag(caps.inventoryController)))
  add(string.format("  %s Navigation", flag(caps.navigation)))
  add(string.format("  %s Chunkloader", flag(caps.chunkloader)))
  add(string.format("  %s Modem / Linked Card", flag(caps.modem or caps.tunnel)))
  add(string.format("  %s Screen", flag(caps.screen)))
  add(string.format("Memory: %d KB", math.floor(caps.totalMemory / 1024)))
  add("Modes:")
  add("  trash disposal: " .. caps.mode.trash)
  add("  positioning:    " .. caps.mode.position)
  add("  telemetry:      " .. caps.mode.telemetry)
  for _, e in ipairs(errors or {}) do add("ERROR:   " .. e) end
  for _, w in ipairs(warnings or {}) do add("WARNING: " .. w) end
  return lines
end

return profile
