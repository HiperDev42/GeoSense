local T = require("t")
local keys = require("geosense.store.keys")
local MemoryStore = require("geosense.store.memory")
local DiskStore = require("geosense.store.disk")
local FakeFS = require("fakefs")

-- Test codec: a section is {v = integer, t = integer}.
local codec = {
  encode = function(s) return string.pack("<i8i8", s.v, s.t) end,
  decode = function(b) local v, t = string.unpack("<i8i8", b); return { v = v, t = t } end,
  contrib = function(s) return { total = s.v, oldest = s.t, newest = s.t } end,
  fields = { { "total", "sum" }, { "oldest", "min" }, { "newest", "max" } },
}

local function sec(v, t) return { v = v, t = t or 0 } end
local function sk(sx, sy, sz) return keys.pack(sx, sy, sz) end

local function newLog()
  local lines = {}
  local function log(level, fmt, ...)
    lines[#lines + 1] = level .. ": " .. string.format(fmt, ...)
  end
  return log, lines
end

local function disk(fs, opts)
  local o = { dir = "/r", codec = codec, fs = fs }
  for k, v in pairs(opts or {}) do o[k] = v end
  return DiskStore.new(o)
end

-- MemoryStore ------------------------------------------------------------------

T.test("store memória: put/get/has/remove", function()
  local s = MemoryStore.new({ codec = codec })
  local k = sk(1, -2, 3)
  T.eq(s:get(k), nil); T.eq(s:has(k), false)
  local a = sec(5)
  s:put(k, a)
  T.eq(s:get(k), a, "devolve o mesmo objeto, não uma cópia")
  T.eq(s:has(k), true)
  T.eq(s:remove(k), true)
  T.eq(s:remove(k), false)
  T.eq(s:get(k), nil)
  T.eq(s:stats().known, 0, "região vazia some")
end)

T.test("store memória: com limite, região descartada é esquecida", function()
  local evicted = {}
  local s = MemoryStore.new({ codec = codec, maxRegions = 2,
    onEvict = function(rk, forgotten) evicted[#evicted + 1] = { rk, forgotten } end })
  for i = 0, 3 do s:put(sk(i * 4, 0, 0), sec(i)) end -- 4 regiões diferentes
  T.eq(s:stats().regions, 2)
  T.eq(s:get(sk(0, 0, 0)), nil, "a mais antiga foi esquecida")
  T.eq(s:get(sk(12, 0, 0)).v, 3)
  T.eq(#evicted, 2); T.eq(evicted[1][2], true)
end)

T.test("store: resumo com sections, soma, mínimo e máximo", function()
  local s = MemoryStore.new({ codec = codec })
  s:put(sk(0, 0, 0), sec(2, 50))
  s:put(sk(1, 0, 0), sec(3, 10))
  s:put(sk(0, 3, 3), sec(-1, 99))
  local rk = keys.region(sk(0, 0, 0))
  local sum = s:summary(rk)
  T.eq(sum.sections, 3); T.eq(sum.total, 4); T.eq(sum.oldest, 10); T.eq(sum.newest, 99)
  -- alterar a seção que tinha o mínimo recalcula o mínimo
  local a = s:get(sk(1, 0, 0)); a.t = 70; s:put(sk(1, 0, 0), a)
  T.eq(s:summary(rk).oldest, 50)
  s:remove(sk(0, 3, 3))
  sum = s:summary(rk)
  T.eq(sum.sections, 2); T.eq(sum.newest, 70)
  T.eq(s:summary(keys.region(sk(100, 0, 0))), nil)
end)

T.test("store: each percorre a área atravessando regiões negativas", function()
  local s = MemoryStore.new({ codec = codec })
  for sx = -6, 5 do for sz = -6, 5 do s:put(sk(sx, -1, sz), sec(sx * 100 + sz)) end end
  local got = {}
  -- blocos -9..6 em x e z -> seções -3..1; y -4..-1 -> seção -1
  s:each({ 6, -1, 6, -9, -4, -9 }, function(k, v)
    local sx, sy, sz = keys.unpack(k)
    T.eq(v.v, sx * 100 + sz)
    T.eq(sy, -1)
    got[#got + 1] = k
  end)
  T.eq(#got, 5 * 5)
end)

T.test("store: codec com resumo não inteiro dá erro claro", function()
  local bad = { encode = codec.encode, decode = codec.decode,
    contrib = function() return { total = 0.5 } end, fields = { { "total", "sum" } } }
  local s = MemoryStore.new({ codec = bad })
  s:put(sk(0, 0, 0), sec(1))
  T.raises(function() s:summary(keys.region(sk(0, 0, 0))) end, "must be an integer")
  T.raises(function() MemoryStore.new({ codec = { encode = codec.encode, decode = codec.decode,
    fields = { { "x", "avg" } } } }) end, "unknown aggregation")
end)

-- DiskStore --------------------------------------------------------------------

T.test("store disco: gravação adiada, flush e reabertura", function()
  local fs = FakeFS.new()
  local s = disk(fs)
  s:put(sk(0, 0, 0), sec(1, 5))
  s:put(sk(-1, -20, 7), sec(2, 6))
  T.eq(next(fs.files), nil, "put não toca no disco")
  T.eq(s:flush(), 2)
  T.eq(s:flush(), 0, "nada sujo")
  local s2 = disk(fs)
  T.eq(s2:get(sk(0, 0, 0)).v, 1)
  T.eq(s2:get(sk(-1, -20, 7)).t, 6)
  T.eq(s2:get(sk(9, 9, 9)), nil)
end)

T.test("store disco: has, resumo e seção ausente não leem arquivo", function()
  local fs = FakeFS.new()
  local s = disk(fs)
  s:put(sk(0, 0, 0), sec(7, 3)); s:close()
  local s2 = disk(fs)
  T.eq(s2:has(sk(0, 0, 0)), true)
  T.eq(s2:get(sk(1, 0, 0)), nil, "mesma região, seção ausente")
  local sum = s2:summary(keys.region(sk(0, 0, 0)))
  T.eq(sum.total, 7); T.eq(sum.sections, 1)
  T.eq(s2:stats().reads, 0)
  s2:get(sk(0, 0, 0))
  T.eq(s2:stats().reads, 1)
end)

T.test("store disco: descarte grava região suja e get recarrega", function()
  local fs = FakeFS.new()
  local s = disk(fs, { maxRegions = 2 })
  for i = 0, 4 do s:put(sk(i * 4, 0, 0), sec(i)) end
  local st = s:stats()
  T.eq(st.regions, 2); T.eq(st.evictions, 3); T.eq(st.writes, 3)
  T.eq(s:get(sk(0, 0, 0)).v, 0, "recarregada do disco")
  T.eq(s:stats().reads, 1)
end)

T.test("store disco: put depois de descarte entre get e put não perde nada", function()
  local fs = FakeFS.new()
  local s = disk(fs, { maxRegions = 1 })
  s:put(sk(0, 0, 0), sec(1)); s:put(sk(1, 0, 0), sec(2)) -- mesma região
  local a = s:get(sk(0, 0, 0))
  s:get(sk(40, 0, 0)) -- outra região: nada é carregado (ausente)
  s:put(sk(40, 0, 0), sec(9)) -- agora sim: a região de 'a' é descartada
  a.v = 100
  s:put(sk(0, 0, 0), a)
  T.eq(s:get(sk(0, 0, 0)).v, 100)
  T.eq(s:get(sk(1, 0, 0)).v, 2, "a vizinha voltou do disco")
  T.eq(s:get(sk(40, 0, 0)).v, 9)
end)

T.test("store disco: região esvaziada tem o arquivo apagado no flush", function()
  local fs = FakeFS.new()
  local s = disk(fs)
  s:put(sk(0, 0, 0), sec(1)); s:flush()
  T.ok(fs.files["/r/r.0.0.0.dat"])
  s:remove(sk(0, 0, 0))
  T.ok(fs.files["/r/r.0.0.0.dat"], "só some no flush")
  s:flush()
  T.eq(fs.files["/r/r.0.0.0.dat"], nil)
  T.eq(s:stats().known, 0)
  T.eq(disk(fs):stats().known, 0)
end)

T.test("store disco: limite pela memória livre real", function()
  local fs = FakeFS.new()
  local free = 10000
  local s = disk(fs, { maxRegions = 100, minFree = 5000, freeMemory = function() return free end })
  for i = 0, 3 do s:put(sk(i * 4, 0, 0), sec(i)) end
  T.eq(s:stats().regions, 4)
  free = 1000 -- memória acabando: descarta até sobrar só a região em uso
  s:put(sk(16, 0, 0), sec(4))
  T.eq(s:stats().regions, 1)
  for i = 0, 4 do T.eq(s:get(sk(i * 4, 0, 0)).v, i) end
end)

T.test("store disco: queda durante a gravação do .tmp mantém a versão antiga", function()
  local fs = FakeFS.new()
  local s = disk(fs)
  s:put(sk(0, 0, 0), sec(1)); s:flush()
  s:put(sk(0, 0, 0), sec(2))
  fs:failNext("writeAll", "partial")
  T.raises(function() s:flush() end, "CRASH")
  local log, lines = newLog()
  local s2 = disk(fs, { log = log })
  T.eq(s2:get(sk(0, 0, 0)).v, 1)
  T.eq(fs.files["/r/r.0.0.0.tmp"], nil, ".tmp incompleto apagado")
  T.ok(lines[1] and lines[1]:find("interrupted write", 1, true), "avisa no log")
end)

T.test("store disco: queda entre apagar o .dat e renomear recupera a versão nova", function()
  local fs = FakeFS.new()
  local s = disk(fs)
  s:put(sk(0, 0, 0), sec(1)); s:flush()
  s:put(sk(0, 0, 0), sec(2))
  fs:failNext("rename", "crash")
  T.raises(function() s:flush() end, "CRASH")
  T.eq(fs.files["/r/r.0.0.0.dat"], nil)
  local s2 = disk(fs)
  T.eq(s2:get(sk(0, 0, 0)).v, 2)
end)

T.test("store disco: região nova com .tmp incompleto vai para .bad", function()
  local fs = FakeFS.new()
  local s = disk(fs)
  s:put(sk(0, 0, 0), sec(1))
  fs:failNext("writeAll", "partial")
  T.raises(function() s:flush() end, "CRASH")
  local log, lines = newLog()
  local s2 = disk(fs, { log = log })
  T.eq(s2:get(sk(0, 0, 0)), nil, "conhecimento perdido, sem travar")
  T.ok(fs.files["/r/r.0.0.0.bad"], "arquivo guardado para inspeção")
  T.ok(#lines >= 1)
end)

T.test("store disco: arquivo corrompido é isolado e a região esquecida", function()
  local fs = FakeFS.new()
  local s = disk(fs)
  s:put(sk(0, 0, 0), sec(1)); s:put(sk(5, 0, 0), sec(2)); s:close()
  local d = fs.files["/r/r.0.0.0.dat"]
  fs.files["/r/r.0.0.0.dat"] = d:sub(1, -6) .. "X" .. d:sub(-4) -- muda um byte das seções
  local log, lines = newLog()
  local s2 = disk(fs, { log = log })
  T.eq(s2:has(sk(0, 0, 0)), true, "o cabeçalho ainda parece bom")
  T.eq(s2:get(sk(0, 0, 0)), nil, "a leitura completa detecta")
  T.eq(s2:has(sk(0, 0, 0)), false)
  T.ok(fs.files["/r/r.0.0.0.bad"])
  T.eq(s2:get(sk(5, 0, 0)).v, 2, "outra região intacta")
  T.ok(#lines >= 1)
end)

T.test("store disco: disco cheio no descarte mantém a região em RAM", function()
  local fs = FakeFS.new()
  local log, lines = newLog()
  local s = disk(fs, { maxRegions = 1, log = log })
  s:put(sk(0, 0, 0), sec(1))
  fs:failNext("writeAll", "fail")
  s:put(sk(4, 0, 0), sec(2)) -- tentaria descartar a primeira
  T.eq(s:stats().regions, 2, "passou do limite, mas nada se perdeu")
  T.ok(lines[1] and lines[1]:find("cannot write", 1, true))
  T.eq(s:flush(), 2)
  local s2 = disk(fs)
  T.eq(s2:get(sk(0, 0, 0)).v, 1); T.eq(s2:get(sk(4, 0, 0)).v, 2)
end)

T.test("store disco: disco real (arquivos de verdade)", function()
  local posix = require("posixfs")
  local dir = "./tests/.tmp/regions"
  os.execute("rm -rf ./tests/.tmp")
  local s = DiskStore.new({ dir = dir, codec = codec, fs = posix, maxRegions = 2 })
  for i = -3, 3 do s:put(sk(i * 4, i, -i * 4), sec(i, i * 1000)) end
  s:close()
  local s2 = DiskStore.new({ dir = dir, codec = codec, fs = posix })
  for i = -3, 3 do T.eq(s2:get(sk(i * 4, i, -i * 4)).t, i * 1000) end
  T.eq(s2:stats().known, 7)
  os.execute("rm -rf ./tests/.tmp")
end)

-- Randomized comparison against a plain table ----------------------------------

local function modelTest(name, makeStore, reopen, seed, steps)
  T.test(name, function()
    math.randomseed(seed)
    local fs = FakeFS.new()
    local s = makeStore(fs)
    local model = {} -- skey -> v
    local function rk() return sk(math.random(-9, 8), math.random(-5, 4), math.random(-9, 8)) end
    for step = 1, steps do
      local op = math.random(100)
      local k = rk()
      local where = " (passo " .. step .. ")"
      if op <= 40 then
        local v = math.random(-1000, 1000)
        s:put(k, sec(v, step)); model[k] = v
      elseif op <= 60 then
        local got = s:get(k)
        T.eq(got and got.v, model[k], "get" .. where)
      elseif op <= 70 then
        local got = s:get(k)
        if got then got.v = got.v + 1; s:put(k, got); model[k] = model[k] + 1 end
      elseif op <= 80 then
        T.eq(s:remove(k), model[k] ~= nil, "remove" .. where); model[k] = nil
      elseif op <= 88 then
        T.eq(s:has(k), model[k] ~= nil, "has" .. where)
      elseif op <= 92 then
        local n = 0
        s:each({ -12, -8, -12, 12, 8, 12 }, function(key, v)
          T.eq(v.v, model[key], "each" .. where); n = n + 1
        end)
        local m = 0
        for key in pairs(model) do
          local x, y, z = keys.unpack(key)
          if x >= -3 and x <= 3 and y >= -2 and y <= 2 and z >= -3 and z <= 3 then m = m + 1 end
        end
        T.eq(n, m, "each conta" .. where)
      elseif op <= 96 then
        s:flush()
      elseif reopen then
        s:close(); s = makeStore(fs)
      end
    end
    -- conferência final completa, inclusive resumo por região
    local count, perRegion = 0, {}
    for k, v in pairs(model) do
      count = count + 1
      T.eq(s:get(k).v, v, "final")
      local r = keys.region(k)
      perRegion[r] = (perRegion[r] or 0) + v
    end
    T.eq(s:stats().sections, count, "nº de seções")
    for r, total in pairs(perRegion) do T.eq(s:summary(r).total, total, "resumo") end
  end)
end

modelTest("store memória: comparação aleatória com tabela simples",
  function() return MemoryStore.new({ codec = codec }) end, false, 1, 4000)

modelTest("store disco: comparação aleatória com descarte e reaberturas",
  function(fs) return disk(fs, { maxRegions = 3 }) end, true, 2, 4000)

modelTest("store disco: comparação aleatória com cache de 1 região",
  function(fs) return disk(fs, { maxRegions = 1 }) end, true, 3, 3000)
