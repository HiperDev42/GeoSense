local T = require("t")
local section = require("geosense.section")
local keys = require("geosense.store.keys")
local DiskStore = require("geosense.store.disk")
local FakeFS = require("fakefs")

local function valid(sec)
  local ok, err = section.validate(sec)
  T.ok(ok, err)
end

local function same(a, b)
  for _, f in ipairs({ "known", "air", "fluid", "bedrock", "exact", "iv", "seen", "watched", "changedAt" }) do
    T.eq(a[f], b[f], f)
  end
  for i = 0, 63 do T.eq(section.name(a, i), section.name(b, i), "nome " .. i) end
end

T.test("seção: nova é vazia, pequena e válida", function()
  local s = section.new()
  valid(s)
  for i = 0, 63 do T.eq(section.state(s, i), "unknown") end
  local bytes = section.encode(s)
  T.eq(#bytes, 1 + 5 * 8 + 3 * 4 + 1, "sem intervalos: 54 bytes")
  same(section.decode(bytes), s)
end)

T.test("seção: estados e máscaras (exemplo do plano: camada de cima toda ar)", function()
  local s = section.new()
  for i = 48, 63 do section.setState(s, i, "air", nil, nil, true) end
  T.eq(s.air, 0xFFFF000000000000)
  T.eq(s.known, 0xFFFF000000000000)
  T.eq(s.exact, 0xFFFF000000000000)
  section.setState(s, 0, "solid", 2.87, 3.12)
  section.setState(s, 1, "fluid")
  section.setState(s, 2, "bedrock")
  T.eq(section.state(s, 0), "solid"); T.eq(section.state(s, 1), "fluid")
  T.eq(section.state(s, 2), "bedrock"); T.eq(section.state(s, 48), "air")
  T.eq(section.state(s, 3), "unknown")
  valid(s)
  -- trocar de estado limpa as outras máscaras
  section.setState(s, 48, "solid", 1.5, 1.5)
  T.eq(s.air & (1 << 48), 0); T.eq(section.isExact(s, 48), false)
  section.setState(s, 1, "unknown")
  T.eq(s.known & 2, 0); T.eq(s.fluid, 0)
  valid(s)
end)

T.test("seção: arredondamento conservador dos intervalos", function()
  local s = section.new()
  section.setState(s, 5, "solid", 2.87, 3.12)
  local lo, hi = section.interval(s, 5)
  T.eq(lo, 2.8); T.eq(hi, 3.2)
  -- valores exatos não alargam por erro de ponto flutuante
  for _, h in ipairs({ 3.0, 1.5, 0.6, 0.4, 50, 4.5 }) do
    section.setState(s, 6, "solid", h, h)
    lo, hi = section.interval(s, 6)
    T.eq(lo, h, "lo " .. h); T.eq(hi, h, "hi " .. h)
  end
  -- resultado de conta com erro de ponto flutuante (0.1 + 0.2 = 0.30000000000000004)
  section.setState(s, 6, "solid", 0.1 + 0.2, 0.1 + 0.2)
  lo, hi = section.interval(s, 6)
  T.eq(lo, 0.3); T.eq(hi, 0.3)
  -- negativos e valores fora da faixa (alargados, nunca estreitados)
  section.setState(s, 7, "solid", -1.04, -0.96)
  lo, hi = section.interval(s, 7)
  T.eq(lo, -1.1); T.eq(hi, -0.9)
  section.setState(s, 8, "solid", -99999, 99999)
  lo, hi = section.interval(s, 8)
  T.eq(lo, -3276.8); T.eq(hi, 3276.7)
end)

T.test("seção: intervalo zerado não ocupa espaço", function()
  local s = section.new()
  section.setState(s, 10, "solid", 1.5, 3.0)
  T.eq(#s.iv, 256)
  section.setState(s, 10, "air")
  T.eq(s.iv, nil, "voltou a ser tudo zero")
  section.setState(s, 11, "solid", 0, 0) -- sólido de dureza 0 (ex.: tocha)
  T.eq(s.iv, nil)
  T.eq(section.state(s, 11), "solid")
end)

T.test("seção: ivUnpack/ivPack atualizam vários blocos de uma vez", function()
  local s = section.new()
  local t = section.ivUnpack(s)
  T.eq(#t, 128)
  for i = 0, 63 do t[2 * i + 1], t[2 * i + 2] = i, i + 5 end
  section.ivPack(s, t)
  for i = 0, 63 do
    local lo, hi = section.interval(s, i)
    T.eq(lo, i / 10); T.eq(hi, (i + 5) / 10)
  end
  local t2 = section.ivUnpack(s)
  for k = 1, 128 do T.eq(t2[k], t[k]) end
  for k = 1, 128 do t[k] = 0 end
  section.ivPack(s, t)
  T.eq(s.iv, nil)
end)

T.test("seção: nomes, e mudança de estado apaga o nome", function()
  local s = section.new()
  section.setState(s, 45, "solid", 3, 3, true)
  section.setName(s, 45, 3)
  T.eq(section.name(s, 45), 3)
  section.setState(s, 45, "solid", 2.9, 3.1) -- refinamento: continua sólido
  T.eq(section.name(s, 45), 3)
  section.setState(s, 45, "air", nil, nil, true) -- foi minerado
  T.eq(section.name(s, 45), nil)
  T.eq(s.names, nil)
  section.setState(s, 9, "fluid", nil, nil, true)
  section.setName(s, 9, 7) -- minecraft:lava
  valid(s)
  T.raises(function() section.setName(s, 9, 0) end, "1..65535")
  s.names[20] = 1 -- bloco desconhecido com nome: inválido
  T.eq((section.validate(s)), false)
end)

T.test("seção: validate detecta máscaras inconsistentes", function()
  local s = section.new()
  s.air = 1
  T.eq((section.validate(s)), false, "ar fora de known")
  s.known, s.fluid = 1, 1
  T.eq((section.validate(s)), false, "ar e líquido juntos")
end)

T.test("seção: encode/decode ida e volta em seções aleatórias", function()
  math.randomseed(7)
  local states = { "unknown", "air", "fluid", "bedrock", "solid" }
  local maxLen = 0
  for _ = 1, 300 do
    local s = section.new()
    for i = 0, 63 do
      local st = states[math.random(#states)]
      local lo = math.random(-20, 1000) / 10
      section.setState(s, i, st, lo, lo + math.random(0, 40) / 10, math.random() < 0.3)
      if st == "solid" and math.random() < 0.2 then section.setName(s, i, math.random(1, 65535)) end
    end
    s.seen, s.watched, s.changedAt = math.random(0, 0xFFFFFFFF), math.random(0, 1000), 0
    valid(s)
    local bytes = section.encode(s)
    maxLen = math.max(maxLen, #bytes)
    same(section.decode(bytes), s)
  end
  T.ok(maxLen <= 1 + 40 + 12 + 256 + 1 + 3 * 64, "tamanho máximo")
end)

T.test("seção: decode recusa versão desconhecida e lixo", function()
  local bytes = section.encode(section.new())
  T.raises(function() section.decode("\2" .. bytes:sub(2)) end, "unsupported section version")
  T.raises(function() section.decode(bytes .. "x") end, "trailing bytes")
  T.raises(function() section.decode(bytes:sub(1, 10)) end, "")
end)

T.test("seção: tempos precisam ser inteiros de 32 bits", function()
  local s = section.new()
  s.seen = 1.5
  T.raises(function() section.encode(s) end, "seen must be an integer")
  s.seen = -1
  T.raises(function() section.encode(s) end, "seen must be an integer")
end)

T.test("seção: contagem de blocos incertos (wide)", function()
  local s = section.new()
  section.setState(s, 0, "solid", 1.0, 3.0)  -- largo
  section.setState(s, 1, "solid", 2.8, 3.3)  -- 0,5: no limite, não conta
  section.setState(s, 2, "solid", 2.8, 3.4)  -- 0,6: conta
  section.setState(s, 3, "fluid")
  section.setState(s, 4, "air")
  T.eq(section.countWide(s, 0.5), 2)
  T.eq(section.countWide(s, 0.1), 3)
  -- só blocos sólidos contam, mesmo que um líquido tenha intervalo gravado
  local t = section.ivUnpack(s)
  t[2 * 3 + 1], t[2 * 3 + 2] = 0, 50
  section.ivPack(s, t)
  T.eq(section.countWide(s, 0.5), 2)
end)

T.test("seção: codec no DiskStore com resumo por região", function()
  local fs = FakeFS.new()
  local codec = section.codec({ wide = 0.5 })
  local store = DiskStore.new({ dir = "/r", codec = codec, fs = fs })
  local a = section.new()
  section.setState(a, 0, "solid", 1.0, 3.0)
  section.setState(a, 1, "air")
  a.seen, a.watched, a.changedAt = 100, 50, 7
  local b = section.new()
  section.setState(b, 5, "solid", 3.0, 3.0, true)
  section.setName(b, 5, 12)
  b.seen, b.watched, b.changedAt = 30, 60, 90
  store:put(keys.pack(0, 0, 0), a)
  store:put(keys.pack(1, 0, 0), b)
  store:close()

  local s2 = DiskStore.new({ dir = "/r", codec = codec, fs = fs })
  local sum = s2:summary(keys.region(keys.pack(0, 0, 0)))
  T.eq(sum.sections, 2); T.eq(sum.known, 3); T.eq(sum.wide, 1)
  T.eq(sum.oldestSeen, 30); T.eq(sum.oldestWatched, 50); T.eq(sum.lastChange, 90)
  T.eq(s2:stats().reads, 0, "resumo sem carregar a região")
  same(s2:get(keys.pack(1, 0, 0)), b)
  same(s2:get(keys.pack(0, 0, 0)), a)
end)

T.test("seção: região cheia de seções sólidas cabe em ~20 KB", function()
  local fs = FakeFS.new()
  local store = DiskStore.new({ dir = "/r", codec = section.codec(), fs = fs })
  for j = 0, 63 do
    local s = section.new()
    for i = 0, 63 do section.setState(s, i, "solid", 1.4, 3.1) end
    s.seen, s.watched, s.changedAt = 1, 2, 3
    store:put(keys.section(keys.pack(0, 0, 0), j), s)
  end
  store:flush()
  local size = #fs.files["/r/r.0.0.0.dat"]
  T.ok(size <= 21 * 1024, "região com " .. size .. " bytes")
end)
