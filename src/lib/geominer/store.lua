-- geominer/store.lua
-- Persistent state (position, facing, base, calibration...). Saved to disk on
-- every move so the robot can continue after a reboot.

local serialization = require("serialization")
local filesystem = require("filesystem")

local store = {}

store.data = nil
store.path = nil

local function readFile(path)
  local f = io.open(path, "r")
  if not f then return nil end
  local s = f:read("*a")
  f:close()
  return s
end

--- Loads the state. Returns the table, or nil if missing or corrupted.
function store.load(path)
  store.path = path
  local src = readFile(path)
  if not src then
    -- The robot may have stopped between writing the .tmp and renaming it.
    src = readFile(path .. ".tmp")
  end
  if src then
    local ok, data = pcall(serialization.unserialize, src)
    if ok and type(data) == "table" then
      store.data = data
      return data
    end
  end
  store.data = nil
  return nil
end

--- Replaces the current state (used by setup).
function store.set(data)
  store.data = data
  return store.save()
end

--- Writes the state atomically (temporary file + rename).
function store.save()
  if not store.data or not store.path then return false end
  local dir = filesystem.path(store.path)
  if dir and dir ~= "" and not filesystem.exists(dir) then
    filesystem.makeDirectory(dir)
  end
  local tmp = store.path .. ".tmp"
  local f, err = io.open(tmp, "w")
  if not f then return false, err end
  f:write(serialization.serialize(store.data))
  f:close()
  if filesystem.exists(store.path) then
    filesystem.remove(store.path)
  end
  filesystem.rename(tmp, store.path)
  return true
end

function store.clear()
  store.data = nil
  if store.path then
    if filesystem.exists(store.path) then filesystem.remove(store.path) end
    if filesystem.exists(store.path .. ".tmp") then filesystem.remove(store.path .. ".tmp") end
  end
end

return store
