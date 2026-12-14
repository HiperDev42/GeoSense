-- geominer/inv.lua
-- Inventory: free space and unloading into the chest.
-- (Trash disposal by name / by sample comes in phase 3.)

local robot = require("robot")

local inv = {}

local cfg, log
local kept = {}

function inv.init(c, l)
  cfg, log = c, l
  kept = {}
  for _, slot in ipairs(cfg.inventory.keepSlots or {}) do kept[slot] = true end
end

function inv.isKept(slot)
  return kept[slot] == true
end

--- Number of empty slots, not counting reserved ones.
function inv.freeSlots()
  local free = 0
  for slot = 1, robot.inventorySize() do
    if not kept[slot] and robot.count(slot) == 0 then free = free + 1 end
  end
  return free
end

function inv.isFull()
  return inv.freeSlots() < cfg.inventory.minFreeSlots
end

--- Total number of items outside the reserved slots.
function inv.itemCount()
  local n = 0
  for slot = 1, robot.inventorySize() do
    if not kept[slot] then n = n + robot.count(slot) end
  end
  return n
end

--- Unloads every slot (except reserved ones) with dropFn (robot.drop or
--- robot.dropUp). Returns true, or false if the chest is full.
function inv.unload(dropFn)
  local selected = robot.select()
  local total = 0
  local ok = true
  for slot = 1, robot.inventorySize() do
    local count = robot.count(slot)
    if not kept[slot] and count > 0 then
      robot.select(slot)
      dropFn()
      local left = robot.count(slot)
      total = total + (count - left)
      if left > 0 then
        ok = false
        break
      end
    end
  end
  robot.select(selected)
  if total > 0 then log.info("Unloaded %d items into the chest.", total) end
  if not ok then log.warn("The chest is full!") end
  return ok
end

return inv
