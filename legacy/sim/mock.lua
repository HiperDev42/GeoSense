-- sim/mock.lua
-- Simulador mínimo do OpenComputers (robot, component, computer, geolyzer,
-- navigation, generator, ...) para testar a lógica do geominer fora do jogo.
-- NÃO roda no Minecraft: é só para desenvolvimento.

local M = {}

-- Guardados antes de qualquer substituição, para os testes não se empilharem.
local RAW_OPEN, RAW_PRINT, RAW_WRITE, RAW_READ = io.open, print, io.write, io.read
local counter = 0

local DIRS = {
  [0] = { 0, 0, -1 }, [1] = { 1, 0, 0 }, [2] = { 0, 0, 1 }, [3] = { -1, 0, 0 },
  [4] = { 0, 1, 0 }, [5] = { 0, -1, 0 },
}

M.BLOCKS = {
  stone = { name = "minecraft:stone", hardness = 1.5, drop = "minecraft:cobblestone" },
  deepslate = { name = "minecraft:deepslate", hardness = 3.0, drop = "minecraft:cobbled_deepslate" },
  bedrock = { name = "minecraft:bedrock", hardness = -1, unbreakable = true },
  gravel = { name = "minecraft:gravel", hardness = 0.6, drop = "minecraft:gravel", falls = true },
  dirt = { name = "minecraft:dirt", hardness = 0.5, drop = "minecraft:dirt" },
  coal_ore = { name = "minecraft:coal_ore", hardness = 3.0, drop = "minecraft:coal" },
  chest = { name = "minecraft:chest", hardness = 2.5, drop = "minecraft:chest", inventory = 27 },
  charger = { name = "opencomputers:charger", hardness = 2.0, drop = "opencomputers:charger", charger = true },
  water = { name = "minecraft:water", hardness = 100, liquid = true },
}

local FUELS = { ["minecraft:coal"] = 80, ["minecraft:charcoal"] = 80 }

local OC_MODULES = { "component", "computer", "robot", "sides", "serialization", "filesystem", "shell" }

-- Serialização (compatível o bastante com a do OpenOS) ----------------------

local function serialize(v)
  local t = type(v)
  if t == "number" then
    if v ~= v then return "0/0" end
    if math.type and math.type(v) == "integer" then return tostring(v) end
    return string.format("%.17g", v)
  elseif t == "string" then return string.format("%q", v)
  elseif t == "boolean" or t == "nil" then return tostring(v)
  elseif t == "table" then
    local parts = {}
    for k, val in pairs(v) do
      local ks
      if type(k) == "string" and k:match("^[%a_][%w_]*$") then ks = k
      else ks = "[" .. serialize(k) .. "]" end
      parts[#parts + 1] = ks .. "=" .. serialize(val)
    end
    return "{" .. table.concat(parts, ",") .. "}"
  end
  error("não serializável: " .. t)
end

local function unserialize(s)
  local f, err = load("return " .. s, "=data", "t", {})
  if not f then return nil, err end
  local ok, v = pcall(f)
  if not ok then return nil, v end
  return v
end

-- Mundo ----------------------------------------------------------------------

function M.new(o)
  o = o or {}
  local sim = {
    time = 0,
    root = o.root or nil,
    blocks = {},
    entities = {},
    worldDrops = 0,
    messages = {},
    output = {},
    inputs = o.inputs or {},
    verbose = o.verbose or os.getenv("SIM_VERBOSE") ~= nil,
    surfaceY = o.surfaceY or 63,
    noise = o.noise or 2,
    seed = o.seed or 42,
    onSleep = nil,
    dead = false,
  }
  if not sim.root then
    counter = counter + 1
    sim.root = (os.getenv("SIM_ROOT") or "sim/.tmp") .. "/root" .. counter
  end
  os.execute("rm -rf '" .. sim.root .. "' && mkdir -p '" .. sim.root .. "'")
  math.randomseed(sim.seed)

  local r = {
    x = o.x or 100, y = o.y or 64, z = o.z or 200,
    facing = o.facing or 0,
    energy = o.energy or o.maxEnergy or 20000,
    maxEnergy = o.maxEnergy or 20000,
    slots = {},
    invSize = o.inventorySize == nil and 16 or o.inventorySize,
    selected = 1,
    tool = o.tool == nil and { dur = 1500, max = 1500 } or o.tool,
    components = {},
    genItem = nil, genCount = 0, genBurn = 0,
    chunkActive = false,
    costs = { move = 15, turn = 2.5, swing = 5, scan = 10 },
  }
  sim.robot = r
  for slot = 1, r.invSize do r.slots[slot] = nil end
  local comps = o.components or { "robot", "geolyzer" }
  for _, c in ipairs(comps) do r.components[c] = true end
  sim.chargeRate = o.chargeRate or 2000      -- energia/s no Charger
  sim.chargerPowered = o.chargerPowered ~= false
  sim.mapCenter = o.mapCenter or { 64, 192 }

  local function key(x, y, z) return x .. "," .. y .. "," .. z end

  function sim.defaultBlock(x, y, z)
    if y <= -64 then return M.BLOCKS.bedrock end
    if y <= 0 then return M.BLOCKS.deepslate end
    if y <= sim.surfaceY then return M.BLOCKS.stone end
    return nil
  end

  function sim.get(x, y, z)
    local b = sim.blocks[key(x, y, z)]
    if b == false then return nil end
    if b ~= nil then return b end
    return sim.defaultBlock(x, y, z)
  end

  function sim.set(x, y, z, def)
    if def == nil then sim.blocks[key(x, y, z)] = false return end
    local b = {}
    for k, v in pairs(def) do b[k] = v end
    if b.inventory then b.items = {} end
    sim.blocks[key(x, y, z)] = b
    return b
  end

  function sim.entityAt(x, y, z) return sim.entities[key(x, y, z)] end
  function sim.addEntity(x, y, z, hits) sim.entities[key(x, y, z)] = { hits = hits or 1 } end

  -- Relógio e energia ------------------------------------------------------
  local function nearCharger()
    for d = 0, 5 do
      local v = DIRS[d]
      local b = sim.get(r.x + v[1], r.y + v[2], r.z + v[3])
      if b and b.charger then return true end
    end
    return false
  end

  function sim.tick(dt)
    sim.time = sim.time + dt
    if sim.chargerPowered and nearCharger() then
      r.energy = math.min(r.maxEnergy, r.energy + sim.chargeRate * dt)
    end
    local remaining = dt
    while remaining > 0 and (r.genBurn > 0 or r.genCount > 0) do
      if r.genBurn <= 0 then
        r.genCount = r.genCount - 1
        r.genBurn = FUELS[r.genItem] or 0
        if r.genCount == 0 then r.genItem = r.genItem end
      end
      local step = math.min(remaining, r.genBurn)
      r.energy = math.min(r.maxEnergy, r.energy + 50 * step)
      r.genBurn = r.genBurn - step
      remaining = remaining - step
    end
    if r.genCount == 0 and r.genBurn <= 0 then r.genItem = nil end
  end

  local function spend(cost, dt)
    if r.energy < cost then return false end
    r.energy = r.energy - cost
    sim.tick(dt)
    if r.energy < 1 then
      sim.dead = true
      error("SIM: o robô ficou sem energia e desligou", 0)
    end
    return true
  end

  -- Inventário -------------------------------------------------------------
  local function addItem(name, count)
    count = count or 1
    local order = {}
    for i = r.selected, r.invSize do order[#order + 1] = i end
    for i = 1, r.selected - 1 do order[#order + 1] = i end
    for _, i in ipairs(order) do
      local s = r.slots[i]
      if s and s.name == name and s.count < 64 then
        local add = math.min(64 - s.count, count)
        s.count = s.count + add
        count = count - add
        if count == 0 then return end
      end
    end
    for _, i in ipairs(order) do
      if not r.slots[i] then
        r.slots[i] = { name = name, count = count }
        return
      end
    end
    sim.worldDrops = sim.worldDrops + count
  end
  sim.addItem = addItem

  -- Movimento --------------------------------------------------------------
  local function target(dir)
    local v = DIRS[dir]
    return r.x + v[1], r.y + v[2], r.z + v[3]
  end

  local function detect(dir)
    local x, y, z = target(dir)
    if sim.entityAt(x, y, z) then return true, "entity" end
    local b = sim.get(x, y, z)
    if not b then return false, "air" end
    if b.liquid then return false, "liquid" end
    return true, "solid"
  end

  local function move(dir)
    local x, y, z = target(dir)
    if y < -64 or y > 319 then return nil, "impossible move" end
    if r.energy < r.costs.move then return nil, "not enough energy" end
    local blocked, what = detect(dir)
    if blocked then return nil, what end
    spend(r.costs.move, 0.4)
    r.x, r.y, r.z = x, y, z
    return true
  end

  local function applyGravity(x, y, z)
    local above = sim.get(x, y + 1, z)
    while above and above.falls do
      sim.set(x, y, z, above)
      sim.set(x, y + 1, z, nil)
      y = y + 1
      above = sim.get(x, y + 1, z)
    end
  end

  local function swing(dir)
    local x, y, z = target(dir)
    if sim.entityAt(x, y, z) then
      sim.entities[key(x, y, z)] = nil
      return true, "entity"
    end
    local b = sim.get(x, y, z)
    if not b or b.liquid then return false, "air" end
    if b.unbreakable or not r.tool then return false, "block" end
    if not spend(r.costs.swing, 0.3) then return false, "not enough energy" end
    if r.tool.max then
      r.tool.dur = r.tool.dur - 1
      if r.tool.dur <= 0 then r.tool = nil end
    end
    sim.set(x, y, z, nil)
    if b.drop then addItem(b.drop, 1) end
    if b.inventory then sim.destroyedInventories = (sim.destroyedInventories or 0) + 1 end
    if b.charger then sim.destroyedChargers = (sim.destroyedChargers or 0) + 1 end
    applyGravity(x, y, z)
    return true, "block"
  end

  local function drop(dir, count)
    local s = r.slots[r.selected]
    if not s then return false end
    count = math.min(count or 64, s.count)
    local x, y, z = target(dir)
    local b = sim.get(x, y, z)
    if b and b.inventory then
      local used = 0
      for _ in pairs(b.items) do used = used + 1 end
      b.items[#b.items + 1] = { name = s.name, count = count }
      if sim.chestCapacity and #b.items > sim.chestCapacity then
        table.remove(b.items)
        return false
      end
    else
      sim.worldDrops = sim.worldDrops + count
    end
    s.count = s.count - count
    if s.count == 0 then r.slots[r.selected] = nil end
    return true
  end

  local function turn(delta)
    if not spend(r.costs.turn, 0.2) then return nil, "not enough energy" end
    r.facing = (r.facing + delta) % 4
    return true
  end

  -- Lados relativos do OpenOS -> direção do mundo.
  local function relSide(side)
    if side == 0 then return 5 end
    if side == 1 then return 4 end
    if side == 3 then return r.facing end
    if side == 2 then return (r.facing + 2) % 4 end
    if side == 4 then return (r.facing + 1) % 4 end
    if side == 5 then return (r.facing + 3) % 4 end
  end

  -- APIs do OpenOS ----------------------------------------------------------
  local robotLib = {
    forward = function() return move(r.facing) end,
    back = function() return move((r.facing + 2) % 4) end,
    up = function() return move(4) end,
    down = function() return move(5) end,
    turnLeft = function() return turn(3) end,
    turnRight = function() return turn(1) end,
    turnAround = function() local ok = turn(1) if ok then return turn(1) end return ok end,
    detect = function() return detect(r.facing) end,
    detectUp = function() return detect(4) end,
    detectDown = function() return detect(5) end,
    swing = function() return swing(r.facing) end,
    swingUp = function() return swing(4) end,
    swingDown = function() return swing(5) end,
    inventorySize = function() return r.invSize end,
    select = function(slot)
      if slot then
        assert(slot >= 1 and slot <= r.invSize, "slot inválido")
        r.selected = slot
      end
      return r.selected
    end,
    count = function(slot)
      local s = r.slots[slot or r.selected]
      return s and s.count or 0
    end,
    space = function(slot)
      local s = r.slots[slot or r.selected]
      return s and (64 - s.count) or 64
    end,
    durability = function()
      if not r.tool then return nil, "no tool equipped" end
      if not r.tool.max then return nil, "tool cannot be damaged" end
      return r.tool.dur / r.tool.max, r.tool.dur, r.tool.max
    end,
    drop = function(n) return drop(r.facing, n) end,
    dropUp = function(n) return drop(4, n) end,
    dropDown = function(n) return drop(5, n) end,
  }

  local proxies = {}

  proxies.robot = { inventorySize = robotLib.inventorySize }

  proxies.geolyzer = {
    scan = function(x, z, y, w, d, h)
      y, w, d, h = y or -32, w or 1, d or 1, h or 64
      assert(w * d * h <= 64, "volume too large (maximum is 64)")
      spend(r.costs.scan, 0.05)
      local data = { n = w * d * h }
      for ry = 0, h - 1 do
        for rz = 0, d - 1 do
          for rx = 0, w - 1 do
            local ox, oy, oz = x + rx, y + ry, z + rz
            local idx = 1 + rx + (rz + ry * d) * w
            local b = sim.get(r.x + ox, r.y + oy, r.z + oz)
            if b then
              local dist = math.sqrt(ox * ox + oy * oy + oz * oz)
              local nz = (math.random() * 2 - 1) / 33 * dist * sim.noise
              data[idx] = b.hardness + nz
            else
              data[idx] = 0
            end
          end
        end
      end
      return data
    end,
    analyze = function(side)
      local x, y, z = target(relSide(side))
      local b = sim.get(x, y, z)
      if not b then return { name = "minecraft:air", hardness = 0 } end
      return { name = b.name, hardness = b.hardness }
    end,
    detect = function(side) return detect(relSide(side)) end,
  }

  local NAV_SIDES = { [0] = 2, [1] = 5, [2] = 3, [3] = 4 }
  proxies.navigation = {
    getPosition = function()
      return r.x + 0.5 - sim.mapCenter[1], r.y + 0.5, r.z + 0.5 - sim.mapCenter[2]
    end,
    getFacing = function() return NAV_SIDES[r.facing] end,
  }

  proxies.inventory_controller = {
    getInventorySize = function(side)
      local x, y, z = target(relSide(side))
      local b = sim.get(x, y, z)
      if b and b.inventory then return b.inventory end
      return nil, "no inventory"
    end,
    getStackInInternalSlot = function(slot)
      local s = r.slots[slot or r.selected]
      if not s then return nil end
      return { name = s.name, size = s.count }
    end,
  }

  proxies.generator = {
    count = function() return r.genCount end,
    insert = function(n)
      local s = r.slots[r.selected]
      if not s or not FUELS[s.name] then return false, "selected slot does not contain fuel" end
      if r.genItem and r.genItem ~= s.name then return false, "different fuel already in generator" end
      n = math.min(n or 64, s.count, 64 - r.genCount)
      r.genItem = s.name
      r.genCount = r.genCount + n
      s.count = s.count - n
      if s.count == 0 then r.slots[r.selected] = nil end
      return true
    end,
  }

  proxies.chunkloader = {
    setActive = function(v) r.chunkActive = v and true or false return r.chunkActive end,
    isActive = function() return r.chunkActive end,
  }

  proxies.modem = {
    broadcast = function(port, ...) sim.messages[#sim.messages + 1] = { via = "modem", port = port, ... } return true end,
  }
  proxies.tunnel = {
    send = function(...) sim.messages[#sim.messages + 1] = { via = "tunnel", ... } return true end,
  }
  proxies.gpu, proxies.screen = {}, {}

  local component = {}
  function component.isAvailable(name) return r.components[name] == true end
  function component.list(filter)
    local list = {}
    for name in pairs(r.components) do
      if not filter or name:find(filter, 1, true) then list[name .. "-addr"] = name end
    end
    return pairs(list)
  end
  function component.proxy(addr) return proxies[addr:gsub("%-addr$", "")] end
  setmetatable(component, {
    __index = function(_, name)
      if r.components[name] then return proxies[name] end
      error("no primary '" .. tostring(name) .. "' available", 2)
    end,
  })

  local computer = {
    energy = function() return r.energy end,
    maxEnergy = function() return r.maxEnergy end,
    uptime = function() return sim.time end,
    totalMemory = function() return o.memory or 1024 * 1024 end,
    freeMemory = function() return (o.memory or 1024 * 1024) / 2 end,
    beep = function() end,
  }

  local sides = {
    [0] = "bottom", "top", "back", "front", "right", "left",
    bottom = 0, top = 1, back = 2, front = 3, right = 4, left = 5,
    down = 0, up = 1, north = 2, south = 3, west = 4, east = 5,
  }

  local function real(path) return sim.root .. path end
  local filesystem = {
    path = function(p) return p:match("^(.*/)[^/]*$") or "" end,
    exists = function(p)
      local f = io.open(real(p), "r")
      if f then f:close() return true end
      return os.execute("test -d '" .. real(p) .. "'") == true
    end,
    makeDirectory = function(p) return os.execute("mkdir -p '" .. real(p) .. "'") end,
    remove = function(p) return os.remove(real(p)) end,
    rename = function(a, b) return os.rename(real(a), real(b)) end,
    size = function(p)
      local f = io.open(real(p), "r")
      if not f then return 0 end
      local n = f:seek("end")
      f:close()
      return n
    end,
  }

  local shell = {
    parse = function(...)
      local args, opts = {}, {}
      for _, a in ipairs({ ... }) do
        local k, v = a:match("^%-%-([^=]+)=(.*)$")
        if k then opts[k] = v
        elseif a:match("^%-%-") then opts[a:sub(3)] = true
        elseif a:match("^%-") then for c in a:sub(2):gmatch(".") do opts[c] = true end
        else args[#args + 1] = a end
      end
      return args, opts
    end,
  }

  sim.libs = {
    component = component, computer = computer, robot = robotLib, sides = sides,
    serialization = { serialize = serialize, unserialize = unserialize },
    filesystem = filesystem, shell = shell,
  }

  -- Instala os mocks e redireciona io/print/os.sleep -----------------------
  function sim.install()
    for name in pairs(package.loaded) do
      if name:match("^geominer") then package.loaded[name] = nil end
    end
    for _, name in ipairs(OC_MODULES) do
      package.loaded[name] = nil
      package.preload[name] = function() return sim.libs[name] end
    end
    local rawOpen = RAW_OPEN
    io.open = function(p, mode)
      if type(p) == "string" and p:sub(1, 1) == "/" then p = real(p) end
      return rawOpen(p, mode)
    end
    print = function(...)
      local parts = {}
      for i = 1, select("#", ...) do parts[#parts + 1] = tostring(select(i, ...)) end
      local line = table.concat(parts, "\t")
      sim.output[#sim.output + 1] = line
      if sim.verbose then RAW_PRINT("    | " .. line) end
    end
    io.write = function(...) print(...) end
    io.read = function()
      local a = table.remove(sim.inputs, 1)
      if a == nil then error("SIM: prompt inesperado (sem resposta programada)", 0) end
      return a
    end
    os.sleep = function(dt)
      sim.tick(dt or 0)
      if sim.onSleep then sim.onSleep(sim) end
    end
  end

  function sim.uninstall()
    io.open, print, io.write, io.read = RAW_OPEN, RAW_PRINT, RAW_WRITE, RAW_READ
    os.execute("rm -rf '" .. sim.root .. "'")
  end

  function sim.writeFile(path, content)
    os.execute("mkdir -p '" .. real(path):match("^(.*)/") .. "'")
    local f = assert(RAW_OPEN(real(path), "w"))
    f:write(content)
    f:close()
  end

  function sim.outputText() return table.concat(sim.output, "\n") end

  return sim
end

return M
