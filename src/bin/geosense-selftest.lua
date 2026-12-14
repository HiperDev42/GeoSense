-- geosense-selftest: checks that GeoSense works on this computer (Lua
-- version, modules, and the store and world writing real files on this
-- disk).
--
-- Usage: geosense-selftest [work dir]      (default /tmp/geosense-selftest)
--
-- This file must stay valid Lua 5.2: it checks the version before loading
-- the modules, which use Lua 5.3 operators.

if _VERSION ~= "Lua 5.3" and _VERSION ~= "Lua 5.4" then
  io.stderr:write("GeoSense needs the Lua 5.3 architecture; this computer runs " .. _VERSION .. ".\n"
    .. "Switch the CPU: hold it in your hand and shift + right click.\n")
  return 1
end

local args = { ... }
local dir = args[1] or "/tmp/geosense-selftest"

local filesystem = require("filesystem")

local passed, failed = 0, 0

local function check(name, fn)
  local ok, err = pcall(fn)
  if ok then
    passed = passed + 1
    print("ok    " .. name)
  else
    failed = failed + 1
    print("FAIL  " .. name .. ": " .. tostring(err))
  end
end

local function expect(got, want, what)
  if got ~= want then
    error(string.format("%s: expected %s, got %s", what, tostring(want), tostring(got)), 2)
  end
end

--- Removes the work dir (files first: removal of a non-empty dir may fail).
local function clean()
  if not filesystem.exists(dir) then return end
  local it = filesystem.list(dir)
  if it then
    for name in it do filesystem.remove(dir .. "/" .. name) end
  end
  filesystem.remove(dir)
end

local keys, section, interval, DiskStore, World, Palette

check("modules load", function()
  keys = require("geosense.store.keys")
  section = require("geosense.section")
  interval = require("geosense.interval")
  DiskStore = require("geosense.store.disk")
  World = require("geosense.world")
  Palette = require("geosense.palette")
end)

if failed > 0 then
  print("\nGeoSense is not installed correctly (try: oppm update geosense).")
  return 1
end

check("64-bit integers", function()
  expect(math.maxinteger, 9223372036854775807, "math.maxinteger")
  expect(keys.popcount(-1), 64, "popcount(-1)")
end)

check("keys: block (13, -42, 7) is index 45", function()
  local _, i = keys.fromBlock(13, -42, 7)
  expect(i, 45, "index")
end)

check("section: encode and decode", function()
  local s = section.new()
  section.setState(s, 45, "solid", 2.87, 3.12, true)
  section.setName(s, 45, 3)
  section.setState(s, 63, "air", nil, nil, true)
  local d = section.decode(section.encode(s))
  local lo, hi = section.interval(d, 45)
  expect(lo, 2.8, "lo"); expect(hi, 3.2, "hi")
  expect(section.name(d, 45), 3, "name")
  expect(section.state(d, 63), "air", "state")
end)

check("interval: readings narrow the hardness", function()
  local m = interval.model()
  local s = section.new()
  local data = {}
  data[1] = 3.9
  m:observeSection(s, data, -20, 0, 0, 1)
  data[1] = 2.1
  m:observeSection(s, data, -20, 0, 0, 2)
  data[1] = 2.95
  m:observeSection(s, data, -3, 0, 0, 3)
  local lo, hi = section.interval(s, 0)
  expect(lo, 2.7, "lo"); expect(hi, 3.2, "hi")
end)

check("store: writes, reopens and deletes files in " .. dir, function()
  clean()
  local codec = section.codec()
  local store = DiskStore.new({ dir = dir, codec = codec })
  local places = { { 0, 0, 0 }, { -1, -20, 7 }, { 40, 3, -9 } }
  for n, p in ipairs(places) do
    local s = section.new()
    section.setState(s, n, "solid", n, n + 0.5)
    s.seen = n
    store:put(keys.pack(p[1], p[2], p[3]), s)
  end
  expect(store:close(), 3, "regions written")

  local files = 0
  for name in filesystem.list(dir) do
    if name:match("%.dat$") then files = files + 1 end
  end
  expect(files, 3, "region files")

  local again = DiskStore.new({ dir = dir, codec = codec })
  for n, p in ipairs(places) do
    local s = again:get(keys.pack(p[1], p[2], p[3]))
    if not s then error("section " .. n .. " was not read back") end
    local lo = section.interval(s, n)
    expect(lo, n, "lo of section " .. n)
  end
  expect(again:summary(keys.region(keys.pack(0, 0, 0))).oldestSeen, 1, "summary")

  again:remove(keys.pack(0, 0, 0))
  again:flush()
  expect(filesystem.exists(dir .. "/r.0.0.0.dat"), false, "empty region file deleted")
  clean()
end)

check("world: readings, questions and names in " .. dir, function()
  clean()
  local function open()
    return World.new({
      store = DiskStore.new({ dir = dir, codec = section.codec() }),
      palette = Palette.new({ file = dir .. "/palette.txt" }),
      clock = function() return 1 end,
    })
  end
  local w = open()
  -- a 4x4x4 box below a geolyzer at (0, 0, 0): stone, one ore at (1, -2, 1)
  local data = {}
  for n = 1, 64 do data[n] = 1.5 end
  data[1 + 1 + 4 * 1 + 16 * 2] = 3.0
  w:observe({ x = 0, y = -4, z = 0, sx = 4, sy = 4, sz = 4 }, data, 0, 0, 0)
  local ore = World.hardness({ yes = { 3.0 }, no = { 1.5 } })
  expect((w:query(1, -2, 1, ore)), "yes", "ore")
  expect((w:query(2, -2, 1, ore)), "no", "stone")
  expect((w:query(9, -2, 1, ore)), "maybe", "never seen")
  w:observeExact(0, -1, 0, "solid", { hardness = 1.5, name = "minecraft:stone" })
  w:close()
  expect(open():get(0, -1, 0).name, "minecraft:stone", "name after reopening")
  clean()
end)

check("memory", function()
  local ok, computer = pcall(require, "computer")
  if ok and computer.freeMemory then
    print(string.format("      free %d KB of %d KB", math.floor(computer.freeMemory() / 1024), math.floor(computer.totalMemory() / 1024)))
  end
end)

print(string.format("\n%d ok, %d failed", passed, failed))
return failed == 0 and 0 or 1
