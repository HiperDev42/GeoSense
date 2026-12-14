local T = require("t")
local World = require("geosense.world")
local Palette = require("geosense.palette")
local section = require("geosense.section")
local keys = require("geosense.store.keys")
local MemoryStore = require("geosense.store.memory")
local DiskStore = require("geosense.store.disk")
local FakeFS = require("fakefs")
local Sim = require("sim")

--- World with a memory store and a clock the test controls (w.t).
local function newWorld(opts)
  opts = opts or {}
  local clock = { t = opts.t or 100 }
  local o = { store = opts.store or MemoryStore.new({ codec = section.codec() }), clock = function() return clock.t end }
  for k, v in pairs(opts) do if k ~= "t" then o[k] = v end end
  local w = World.new(o)
  w.time = clock
  return w
end

local function newLog()
  local lines = {}
  return function(level, fmt, ...) lines[#lines + 1] = level .. ": " .. string.format(fmt, ...) end, lines
end

local ORE = World.hardness({ yes = { 3.0 }, no = { 1.5 } })

-- Observations ------------------------------------------------------------------

T.test("world: caixa que cruza seções, com coordenadas negativas", function()
  local w = newWorld()
  local sim = Sim.new({ noise = 0 })
  sim:set(-1, -5, 1, 3.0)
  sim:set(0, -3, 0, 0)
  -- x -2..1, y -6..-3, z -1..2: 2 x 2 x 2 sections
  local r = sim:observe(w, 0, 5, 0, -2, -6, -1, 4, 4, 4)
  T.eq(r.sections, 8)
  T.eq(r.new, 64)
  T.eq(r.skipped, 0, "blocos fora da caixa não contam como pulados")
  local b = w:get(-1, -5, 1)
  T.eq(b.state, "solid")
  T.ok(b.lo <= 3.0 and b.hi >= 3.0, b.lo .. "-" .. b.hi)
  T.eq((w:query(-1, -5, 1, ORE)), "yes")
  T.eq(w:get(0, -3, 0).state, "air")
  local s = w:get(-2, -6, 2)
  T.ok(s.lo <= 1.5 and s.hi >= 1.5, "pedra no canto")
  T.eq(w:get(2, -4, 0).state, "unknown", "fora da caixa")
  T.eq(w:get(-1, -7, 1).state, "unknown", "fora da caixa, mesma coluna")
end)

T.test("world: ordem dos dados é a do geolyzer (x, depois z, depois y)", function()
  local w = newWorld()
  local sim = Sim.new({ noise = 0 })
  sim:set(2, -3, 1, 50) -- one obsidian
  sim:observe(w, 0, 0, 0, 0, -4, 0, 4, 4, 4)
  for y = -4, -1 do
    for z = 0, 3 do
      for x = 0, 3 do
        local b = w:get(x, y, z)
        local want = (x == 2 and y == -3 and z == 1) and 50 or 1.5
        T.ok(b.lo <= want and b.hi >= want, string.format("(%d,%d,%d) %s-%s", x, y, z, b.lo, b.hi))
      end
    end
  end
end)

T.test("world: o bloco do próprio geolyzer é pulado", function()
  local w = newWorld()
  local sim = Sim.new({ noise = 0 })
  local r = sim:observe(w, 1, -2, 1, 0, -4, 0, 4, 4, 4)
  T.eq(r.skipped, 1)
  T.eq(r.new, 63)
  T.eq(w:get(1, -2, 1).state, "unknown")
end)

T.test("world: watched/seen só mudam quando a seção inteira foi vista", function()
  local w = newWorld()
  local sim = Sim.new({ noise = 0 })
  sim:observe(w, 0, 5, 0, 0, -4, 0, 2, 2, 2, { precise = true })
  local b = w:get(0, -4, 0)
  T.eq(b.state, "solid")
  T.eq(b.watched, 0); T.eq(b.seen, 0)
  w.time.t = 150
  sim:observe(w, 0, 5, 0, 0, -4, 0, 4, 4, 4)
  b = w:get(0, -4, 0)
  T.eq(b.watched, 150); T.eq(b.seen, 0, "scan comum não é de precisão")
  w.time.t = 160
  sim:observe(w, 0, 5, 0, 0, -4, 0, 4, 4, 4, { precise = true })
  b = w:get(3, -1, 3)
  T.eq(b.watched, 160); T.eq(b.seen, 160)
end)

T.test("world: evento change ao quebrar e ao colocar blocos", function()
  local log, lines = newLog()
  local w = newWorld({ log = log })
  local sim = Sim.new({ noise = 2, seed = 7 })
  sim:set(1, -2, 1, 3.0)
  local got = {}
  local h = w:on("change", function(x, y, z, old, new)
    got[#got + 1] = string.format("%d,%d,%d %s->%s", x, y, z, old, new)
  end)
  w:on("change", function() error("handler com defeito") end)
  local observed = 0
  w:on("observe", function(skey, res) observed = observed + 1; T.ok(res.new >= 0) end)

  sim:observe(w, 0, 0, 0, 0, -4, 0, 4, 4, 4)
  T.eq(#got, 0, "primeira leitura é 'new', não mudança")
  sim:set(1, -2, 1, 0) -- mined
  sim:observe(w, 0, 0, 0, 0, -4, 0, 4, 4, 4)
  T.eq(#got, 1); T.eq(got[1], "1,-2,1 solid->air")
  T.eq(observed, 2)
  T.ok(#lines == 1 and lines[1]:find("handler com defeito", 1, true), "erro do handler vai para o log")

  T.eq(w:observeExact(1, -2, 1, "solid", { hardness = 1.5 }), "changed") -- placed back
  T.eq(got[2], "1,-2,1 air->solid")
  w:off("change", h)
  T.eq(w:observeExact(1, -2, 1, "air"), "changed")
  T.eq(#got, 2, "off remove o handler")
  T.eq(w:stats().changes, 3)
  T.raises(function() w:on("mudou", print) end, "unknown event")
end)

T.test("world: mundo parado nunca gera mudança (ruído 2, de longe)", function()
  local w = newWorld()
  local sim = Sim.new({ noise = 2, seed = 3, base = function(x, y, z)
    if y >= 0 then return 0 end
    if (x * 7 + y * 13 + z * 5) % 11 == 0 then return 3.0 end
    if (x + z) % 9 == 0 then return 100 end
    return 1.5
  end })
  local changes = 0
  w:on("change", function() changes = changes + 1 end)
  for pass = 1, 6 do
    for _, g in ipairs({ { 30, 0, 0 }, { 0, 0, 30 }, { -20, -8, -20 }, { 4, 4, 4 } }) do
      for sx = 0, 1 do
        for sz = 0, 1 do
          sim:observe(w, g[1], g[2], g[3], sx * 4, -8, sz * 4, 4, 4, 4)
        end
      end
    end
    w.time.t = w.time.t + pass
  end
  T.eq(changes, 0)
  for y = -8, -5 do
    for z = 0, 7 do
      for x = 0, 7 do
        local b, h = w:get(x, y, z), sim:hardness(x, y, z)
        if h == 100 then T.eq(b.state, "fluid", "líquido") else
          T.ok(b.lo <= h + 1e-9 and b.hi >= h - 1e-9, string.format("(%d,%d,%d) %.1f fora de %s-%s", x, y, z, h, b.lo, b.hi))
        end
      end
    end
  end
end)

-- Names ---------------------------------------------------------------------------

T.test("world: nomes do analyze passam pela paleta", function()
  local w = newWorld()
  T.eq(w:observeExact(5, -10, 5, "solid", { hardness = 3.0, name = "minecraft:iron_ore" }), "new")
  w:observeExact(6, -10, 5, "solid", { hardness = 3.0, name = "minecraft:deepslate" })
  w:observeExact(7, -10, 5, "solid", { hardness = 3.0, name = "minecraft:iron_ore" })
  local b = w:get(5, -10, 5)
  T.eq(b.name, "minecraft:iron_ore"); T.eq(b.exact, true); T.eq(b.lo, 3.0); T.eq(b.hi, 3.0)
  T.eq(w:get(6, -10, 5).name, "minecraft:deepslate")
  T.eq(w.palette:size(), 2, "um id por nome")
  T.eq(w:get(8, -10, 5).name, nil)
end)

T.test("paleta: persiste, recupera gravação interrompida e recusa arquivo estranho", function()
  local fs = FakeFS.new()
  local p = Palette.new({ file = "/w/palette.txt", fs = fs })
  T.eq(p:id("a:b"), 1); T.eq(p:id("c:d"), 2); T.eq(p:id("a:b"), 1)
  T.eq(fs.files["/w/palette.txt"], "GSP1\na:b\nc:d\n", "salva na hora")
  local q = Palette.new({ file = "/w/palette.txt", fs = fs })
  T.eq(q:name(2), "c:d"); T.eq(q:find("a:b"), 1); T.eq(q:find("x:y"), nil)

  fs:failNext("rename", "crash") -- crash between remove and rename
  T.raises(function() q:id("e:f") end, "CRASH")
  T.eq(fs.files["/w/palette.txt"], nil)
  local r = Palette.new({ file = "/w/palette.txt", fs = fs })
  T.eq(r:name(3), "e:f", "o .tmp sozinho estava completo")

  fs:failNext("writeAll", "fail")
  local log, lines = newLog()
  r.log = log
  T.eq(r:id("g:h"), 4, "o nome continua valendo em memória")
  T.eq(#lines, 1)
  T.eq(r.dirty, true)
  T.ok(r:flush()); T.eq(r.dirty, false)
  T.eq(Palette.new({ file = "/w/palette.txt", fs = fs }):name(4), "g:h")

  fs.files["/w/palette.txt"] = "lixo"
  T.raises(function() Palette.new({ file = "/w/palette.txt", fs = fs }) end, "unreadable")
  T.raises(function() r:id("com\nquebra") end, "newlines")
end)

T.test("world: conhecimento e nomes sobrevivem a reiniciar (DiskStore)", function()
  local fs = FakeFS.new()
  local function open()
    return newWorld({
      store = DiskStore.new({ dir = "/w", codec = section.codec(), fs = fs }),
      palette = Palette.new({ file = "/w/palette.txt", fs = fs }),
    })
  end
  local w = open()
  local sim = Sim.new({ noise = 0 })
  sim:observe(w, 0, 0, 0, 0, -4, 0, 4, 4, 4)
  w:observeExact(1, -1, 1, "solid", { hardness = 1.5, name = "minecraft:stone" })
  T.ok(w:flush() >= 1)
  local w2 = open()
  T.eq(w2:get(1, -1, 1).name, "minecraft:stone")
  T.eq(w2:get(3, -4, 3).state, "solid")
  T.eq(w2:stats().names, 1)
end)

-- Questions ---------------------------------------------------------------------

local function solid(lo, hi, name) return { state = "solid", lo = lo, hi = hi, name = name } end

T.test("perguntas: World.hardness", function()
  T.eq(ORE(solid(2.8, 3.2)), "yes")
  T.eq(ORE(solid(1.4, 1.6)), "no")
  T.eq(ORE(solid(1.2, 3.4)), "maybe")
  T.eq(ORE(solid(2.0, 2.5)), "no", "nenhum valor conhecido: não é o que se quer")
  T.eq(ORE({ state = "air", lo = 0, hi = 0 }), "no")
  T.eq(ORE({ state = "fluid", lo = 100, hi = 100 }), "no")
  T.eq(ORE({ state = "bedrock", lo = -1, hi = -1 }), "no")

  local deep = World.hardness({ yes = { 3.0, 4.5 }, no = { 1.5, 3.0 } })
  T.eq(deep(solid(2.8, 3.2)), "never", "minério 3,0 e deepslate 3,0")
  T.eq(deep(solid(4.3, 4.7)), "yes")
  T.eq(deep(solid(2.9, 4.6)), "maybe", "mais leituras separam 3,0 de 4,5")
  T.eq(deep(solid(1.3, 1.7)), "no")

  local named = World.hardness({ yes = { 3.0 }, no = { 3.0 }, names = { ["minecraft:iron_ore"] = true } })
  T.eq(named(solid(3.0, 3.0, "minecraft:iron_ore")), "yes")
  T.eq(named(solid(3.0, 3.0, "minecraft:deepslate")), "no")
  T.eq(named(solid(3.0, 3.0)), "never")

  local wet = World.hardness({ yes = { 3.0 }, fluid = "yes" })
  T.eq(wet({ state = "fluid" }), "yes")
  T.eq(World.solid({ state = "bedrock" }), "yes"); T.eq(World.solid({ state = "fluid" }), "no")
  T.raises(function() World.hardness({ no = { 1 } }) end, "at least one")
  T.raises(function() World.hardness({ yes = { 1 }, air = "talvez" }) end, "bad answer")
end)

T.test("world: query (desconhecido, decidido, velho demais)", function()
  local w = newWorld()
  local sim = Sim.new({ noise = 0 })
  sim:set(1, -2, 1, 3.0)
  T.eq((w:query(1, -2, 1, ORE)), "maybe", "nunca visto")
  sim:observe(w, 0, 0, 0, 0, -4, 0, 4, 4, 4)
  local a, b = w:query(1, -2, 1, ORE)
  T.eq(a, "yes"); T.eq(b.state, "solid")
  T.eq((w:query(2, -2, 1, ORE)), "no")
  w.time.t = 1000
  T.eq((w:query(1, -2, 1, ORE, { maxAge = 600 })), "maybe", "velho demais")
  T.eq((w:query(1, -2, 1, ORE, { maxAge = 900 })), "yes")
  T.raises(function() w:query(1, -2, 1, function() return "talvez" end) end, "must answer")
end)

T.test("world: find só devolve blocos da área", function()
  local w = newWorld()
  local sim = Sim.new({ noise = 0 })
  local ores = { { 1, -2, 1 }, { 5, -3, 2 }, { -3, -1, -4 }, { 6, -2, 6 } }
  for _, o in ipairs(ores) do sim:set(o[1], o[2], o[3], 3.0) end
  for sx = -1, 1 do
    for sz = -1, 1 do sim:observe(w, 0, 0, 0, sx * 4, -4, sz * 4, 4, 4, 4) end
  end
  local found = {}
  w:find({ 5, -1, 5, -3, -4, -4 }, ORE, function(b, a)
    T.eq(a, "yes")
    found[#found + 1] = b.x .. "," .. b.y .. "," .. b.z
  end)
  table.sort(found)
  T.eq(table.concat(found, " "), "-3,-1,-4 1,-2,1 5,-3,2", "o (6,-2,6) fica fora da área")

  local n = 0
  w:find({ 0, -4, 0, 3, -1, 3 }, ORE, function() n = n + 1 end, { answers = { no = true } })
  T.eq(n, 63)
  n = 0
  w:find({ 0, -8, 0, 3, -5, 3 }, ORE, function() n = n + 1 end, { answers = { maybe = true } })
  T.eq(n, 0, "seção nunca vista não é visitada")
end)

-- Requests ------------------------------------------------------------------------

T.test("world: pedido fica aberto até as leituras decidirem a área", function()
  local w = newWorld()
  local sim = Sim.new({ noise = 2, seed = 11 })
  local truth = { { 1, -6, 2 }, { 6, -5, 1 }, { 3, -7, 6 } }
  for _, o in ipairs(truth) do sim:set(o[1], o[2], o[3], 3.0) end

  local calls = {}
  local req = w:request({ 0, -8, 0, 7, -5, 7 }, ORE, { priority = 2 }, function(r, status)
    calls[#calls + 1] = status
  end)
  T.eq(req.status, "open")
  T.eq(req.npending, 4); T.eq(req.maybe, 256)
  T.eq(#calls, 0)
  T.eq(w:requests()[1], req)

  -- the "scheduler": scan the pending sections from 24 blocks away
  local rounds = 0
  while req.status == "open" do
    rounds = rounds + 1
    assert(rounds <= 30, "não convergiu")
    for skey in pairs(req.pending) do
      local x, y, z = keys.sectionOrigin(skey)
      sim:observeSection(w, 24, -6, 3, x, y, z)
    end
  end
  T.eq(req.status, "done")
  T.eq(#calls, 1); T.eq(calls[1], "done")
  T.eq(req.maybe, 0); T.eq(req.never, 0)
  T.eq(next(w.reqBySec), nil, "índice limpo")
  T.eq(#w:requests(), 0)
  T.ok(rounds >= 2, "de longe precisa de mais de uma leitura")

  local found = {}
  w:find(req.area, ORE, function(b) found[#found + 1] = b.x .. "," .. b.y .. "," .. b.z end)
  table.sort(found)
  T.eq(table.concat(found, " "), "1,-6,2 3,-7,6 6,-5,1")
end)

T.test("world: pedido já resolvido chama o callback na hora", function()
  local w = newWorld()
  local sim = Sim.new({ noise = 0 })
  sim:observe(w, 0, 0, 0, 0, -4, 0, 4, 4, 4)
  local status
  local req = w:request({ 0, -4, 0, 3, -1, 3 }, ORE, nil, function(_, s) status = s end)
  T.eq(status, "done"); T.eq(req.status, "done")
  T.eq(next(w.reqBySec), nil)
end)

T.test("world: pedido com 'never' termina e conta os blocos indecidíveis", function()
  local w = newWorld()
  local sim = Sim.new({ noise = 0, base = function(_, y) return y < 0 and 3.0 or 0 end })
  sim:set(1, -2, 1, 4.5)
  local deep = World.hardness({ yes = { 3.0, 4.5 }, no = { 3.0 } })
  local req = w:request({ 0, -4, 0, 3, -1, 3 }, deep)
  sim:observe(w, 0, 0, 0, 0, -4, 0, 4, 4, 4)
  T.eq(req.status, "done")
  T.eq(req.never, 63)
  T.eq((w:query(1, -2, 1, deep)), "yes")
end)

T.test("world: pedido com maxAge espera uma leitura nova", function()
  local w = newWorld()
  local sim = Sim.new({ noise = 0 })
  sim:observe(w, 0, 0, 0, 0, -4, 0, 4, 4, 4)
  w.time.t = 1000
  local req = w:request({ 0, -4, 0, 3, -1, 3 }, ORE, { maxAge = 300 })
  T.eq(req.status, "open"); T.eq(req.maybe, 64)
  sim:observe(w, 0, 0, 0, 0, -4, 0, 2, 4, 4)
  T.eq(req.status, "open", "uma olhada parcial não renova a seção")
  sim:observe(w, 0, 0, 0, 0, -4, 0, 4, 4, 4)
  T.eq(req.status, "done")
end)

T.test("world: observeExact também resolve pedidos", function()
  local w = newWorld()
  local req = w:request({ 2, -3, 2, 2, -3, 2 }, ORE)
  T.eq(req.maybe, 1)
  w:observeExact(2, -3, 2, "air")
  T.eq(req.status, "done")
end)

T.test("world: prazo, cancelamento e prioridade", function()
  local w = newWorld()
  local got = {}
  local a = w:request({ 0, -4, 0, 3, -1, 3 }, ORE, { timeout = 60 }, function(r, s) got[#got + 1] = r.id .. s end)
  local b = w:request({ 8, -4, 0, 11, -1, 3 }, ORE, { priority = 5 }, function(r, s) got[#got + 1] = r.id .. s end)
  local c = w:request({ 16, -4, 0, 19, -1, 3 }, ORE)
  local list = w:requests()
  T.eq(list[1], b); T.eq(list[2], a); T.eq(list[3], c)
  w.time.t = w.time.t + 59
  T.eq(w:tick(), 0)
  w.time.t = w.time.t + 1
  T.eq(w:tick(), 1)
  T.eq(a.status, "timeout"); T.eq(got[1], a.id .. "timeout")
  w:cancel(b.id)
  T.eq(b.status, "cancelled"); T.eq(#got, 1, "cancelar não chama o callback")
  w:cancel(c)
  T.eq(next(w.reqBySec), nil)
  T.eq(w:stats().requests, 0)
  T.raises(function() w:request({ 0, 0, 0, 1000, 100, 1000 }, ORE) end, "too large")
  T.raises(function() w:request({ 0, 0, 0, 1, 1 }, ORE) end, "6 integers")
end)

T.test("world: callback com defeito não derruba o world", function()
  local log, lines = newLog()
  local w = newWorld({ log = log })
  w:request({ 0, 0, 0, 0, 0, 0 }, ORE, nil, function() error("ops") end)
  w:observeExact(0, 0, 0, "air")
  T.eq(#lines, 1); T.ok(lines[1]:find("ops", 1, true))
end)
