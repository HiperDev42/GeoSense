local T = require("t")
local interval = require("geosense.interval")
local section = require("geosense.section")
local keys = require("geosense.store.keys")

local function near(got, want, eps, msg)
  if math.abs(got - want) > (eps or 1e-9) then
    error(string.format("%s: esperado %.6f, veio %.6f", msg or "near", want, got), 2)
  end
end

local function valid(sec)
  local ok, err = section.validate(sec)
  T.ok(ok, err)
end

--- Readings for one block only (the others nil). Observer at (ox, oy, oz).
local function one(i, r)
  local data = {}
  data[i + 1] = r
  return data
end

--- Observer far away along x so that block i is at distance ~d.
--- Returns ox, oy, oz relative to the section corner.
local function at(i, d)
  local lx, ly, lz = keys.local3(i)
  return lx - d, ly, lz
end

local m = interval.model()

-- Pure functions ------------------------------------------------------------------

T.test("interval: meia-largura e leitura", function()
  near(m:halfWidth(0), 0.05)
  near(m:halfWidth(33), 1.05 * 2 + 0.05)
  T.eq(m:fromReading(0, 10), "air")
  local lo, hi = m:fromReading(3, 33)
  near(lo, 3 - 2.15); near(hi, 3 + 2.15)
  T.raises(function() interval.model({ ruido = 1 }) end, "unknown model option")
  T.raises(function() interval.model({ safety = 0.5 }) end, "safety")
end)

T.test("interval: classificação", function()
  T.eq(m:classify(95, 105), "fluid")
  T.eq(m:classify(89, 105), "solid", "faixa larga demais ainda não é líquido")
  T.eq(m:classify(-3, -0.2), "bedrock")
  T.eq(m:classify(-3, 0.5), "solid")
  T.eq(m:classify(2.8, 3.2), "solid")
end)

T.test("interval: interseção, disjunção e tolerância", function()
  local lo, hi = interval.intersect(1, 3, 2, 5, 0.1)
  T.eq(lo, 2); T.eq(hi, 3)
  T.eq(interval.intersect(1, 2, 2.5, 3, 0.1), nil)
  lo, hi = interval.intersect(1, 2, 2.05, 3, 0.1)
  T.eq(lo, 1); T.eq(hi, 2, "encostando: mantém o guardado, nunca alarga")
end)

-- Noisy readings -----------------------------------------------------------------

T.test("interval: exemplo do plano (diamante 3,0)", function()
  local sec = section.new()
  local i = 21
  local ox, oy, oz = at(i, 20)
  T.eq(m:observeSection(sec, one(i, 3.90), ox, oy, oz, 1).new, 1)
  local lo, hi = section.interval(sec, i)
  near(lo, 2.5); near(hi, 5.3)
  T.eq(m:observeSection(sec, one(i, 2.10), ox, oy, oz, 2).refined, 1)
  lo, hi = section.interval(sec, i)
  near(lo, 2.5); near(hi, 3.5)
  ox, oy, oz = at(i, 3)
  T.eq(m:observeSection(sec, one(i, 2.95), ox, oy, oz, 3).refined, 1)
  lo, hi = section.interval(sec, i)
  near(lo, 2.7); near(hi, 3.2)
  T.eq(section.state(sec, i), "solid")
  T.eq(m:observeSection(sec, one(i, 2.95), ox, oy, oz, 4).same, 1, "mesma leitura de novo: nada novo")
  T.eq(m:observeSection(sec, one(i, 3.05), ox, oy, oz, 5).refined, 1, "3,05 prova que é >= 2,8")
  lo, hi = section.interval(sec, i)
  near(lo, 2.8); near(hi, 3.2)
end)

T.test("interval: troca detectada (minério vira pedra) apaga nome e exato", function()
  local sec = section.new()
  local i = 7
  section.setState(sec, i, "solid", 2.7, 3.2, true)
  section.setName(sec, i, 5)
  local ox, oy, oz = at(i, 3)
  local res = m:observeSection(sec, one(i, 1.4), ox, oy, oz, 50)
  T.eq(res.changed, 1); T.eq(res.changedMask, 1 << i)
  local lo, hi = section.interval(sec, i)
  T.ok(lo <= 1.4 and hi >= 1.4 and hi < 2)
  T.eq(section.name(sec, i), nil); T.eq(section.isExact(sec, i), false)
  T.eq(sec.changedAt, 50)
  valid(sec)
end)

T.test("interval: ar <-> sólido detectado com 1 leitura, mesmo de longe", function()
  local sec = section.new()
  local i = 0
  local ox, oy, oz = at(i, 30)
  section.setState(sec, i, "solid", 1.4, 1.6)
  local res = m:observeSection(sec, one(i, 0), ox, oy, oz, 1)
  T.eq(res.changed, 1); T.eq(section.state(sec, i), "air"); T.eq(section.isExact(sec, i), true)
  res = m:observeSection(sec, one(i, 0), ox, oy, oz, 2)
  T.eq(res.same, 1)
  res = m:observeSection(sec, one(i, 2.3), ox, oy, oz, 3) -- alguém colocou um bloco
  T.eq(res.changed, 1); T.eq(section.state(sec, i), "solid"); T.eq(section.isExact(sec, i), false)
  valid(sec)
end)

T.test("interval: líquido, bedrock e sólido largo que vira líquido", function()
  local sec = section.new()
  local ox, oy, oz = at(1, 10)
  m:observeSection(sec, one(1, 100.4), ox, oy, oz, 1)
  T.eq(section.state(sec, 1), "fluid")
  T.eq(m:observeSection(sec, one(1, 99.7), ox, oy, oz, 2).same, 1)
  T.eq(sec.iv, nil, "líquido não grava intervalo")

  ox, oy, oz = at(2, 2)
  m:observeSection(sec, one(2, -1.1), ox, oy, oz, 3)
  T.eq(section.state(sec, 2), "bedrock")
  T.eq(m:observeSection(sec, one(2, -0.95), ox, oy, oz, 4).same, 1)

  -- de muito longe a lava ainda é "sólido" largo; de perto vira líquido
  ox, oy, oz = at(3, 300)
  m:observeSection(sec, one(3, 100), ox, oy, oz, 5)
  T.eq(section.state(sec, 3), "solid")
  ox, oy, oz = at(3, 5)
  T.eq(m:observeSection(sec, one(3, 100.2), ox, oy, oz, 6).refined, 1)
  T.eq(section.state(sec, 3), "fluid")
  valid(sec)
end)

T.test("interval: arredondamento não gera mudança falsa nem alarga", function()
  local sec = section.new()
  local i = 9
  section.setState(sec, i, "solid", 2.7, 3.2)
  -- leitura cujo intervalo termina 0,05 abaixo do guardado
  local ox, oy, oz = at(i, 1)
  local a = m:halfWidth(1)
  local res = m:observeSection(sec, one(i, 2.65 - a), ox, oy, oz, 1)
  T.eq(res.same, 1)
  local lo, hi = section.interval(sec, i)
  near(lo, 2.7); near(hi, 3.2)
end)

T.test("interval: pula o bloco do observador e leituras inválidas", function()
  local sec = section.new()
  local data = {}
  for i = 1, 64 do data[i] = 1.5 end
  data[1] = 0 / 0 -- NaN
  data[2] = nil
  local res = m:observeSection(sec, data, 1, 1, 1, 7) -- observador dentro da seção
  T.eq(res.skipped, 3)
  T.eq(res.new, 61)
  T.eq(section.state(sec, keys.index(1, 1, 1)), "unknown")
  T.eq(section.state(sec, 0), "unknown")
end)

T.test("interval: tempos de vigia, precisão e mudança", function()
  local sec = section.new()
  local data = {}
  for i = 1, 64 do data[i] = 1.5 end
  m:observeSection(sec, data, -5, 0, 0, 10)
  T.eq(sec.watched, 10); T.eq(sec.seen, 0); T.eq(sec.changedAt, 0)
  m:observeSection(sec, data, -5, 0, 0, 20, { precise = true })
  T.eq(sec.watched, 20); T.eq(sec.seen, 20); T.eq(sec.changedAt, 0)
  data[5] = 0
  local res = m:observeSection(sec, data, -5, 0, 0, 30)
  T.eq(res.changed, 1); T.eq(sec.changedAt, 30); T.eq(sec.seen, 20)
end)

-- Exact observations ------------------------------------------------------------

T.test("interval: analyze dá dureza exata e nome; leituras depois confirmam", function()
  local sec = section.new()
  local i = 30
  local ox, oy, oz = at(i, 15)
  m:observeSection(sec, one(i, 3.4), ox, oy, oz, 1)
  T.eq(m:observeExact(sec, i, "solid", { hardness = 3.0, name = 12 }, 2), "refined")
  local lo, hi = section.interval(sec, i)
  near(lo, 3.0); near(hi, 3.0)
  T.eq(section.isExact(sec, i), true); T.eq(section.name(sec, i), 12)
  T.eq(m:observeExact(sec, i, "solid", { hardness = 3.0 }, 3), "same")
  T.eq(m:observeSection(sec, one(i, 2.2), ox, oy, oz, 4).same, 1, "leitura com ruído que contém 3,0")
  T.eq(section.name(sec, i), 12, "nome preservado")
  local cx, cy, cz = at(i, 3)
  T.eq(m:observeSection(sec, one(i, 0.9), cx, cy, cz, 5).changed, 1, "leitura incompatível = trocado")
  T.eq(section.name(sec, i), nil)
  valid(sec)
end)

T.test("interval: analyze incompatível com o intervalo é mudança", function()
  local sec = section.new()
  section.setState(sec, 4, "solid", 1.4, 1.6)
  T.eq(m:observeExact(sec, 4, "solid", { hardness = 4.5 }, 9), "changed")
  T.eq(sec.changedAt, 9)
  T.eq(m:observeExact(sec, 5, "solid", { hardness = -1 }, 9), "new")
  T.eq(section.state(sec, 5), "bedrock")
end)

T.test("interval: detect sem dureza", function()
  local sec = section.new()
  T.eq(m:observeExact(sec, 0, "solid", nil, 1), "new")
  T.eq(section.state(sec, 0), "solid"); T.eq(section.isExact(sec, 0), true)
  T.eq(section.countWide(sec, 0.5), 1, "dureza desconhecida é incerta")
  section.setState(sec, 1, "solid", 2.9, 3.1)
  T.eq(m:observeExact(sec, 1, "solid", nil, 2), "refined")
  local lo, hi = section.interval(sec, 1)
  near(lo, 2.9); near(hi, 3.1, 1e-9, "detect não apaga o intervalo")
  T.eq(m:observeExact(sec, 1, "solid", nil, 3), "same")
  T.eq(m:observeExact(sec, 1, "air", nil, 4), "changed", "o robô quebrou")
  T.eq(section.state(sec, 1), "air")
  T.eq(m:observeExact(sec, 1, "fluid", { name = 3 }, 5), "changed", "água entrou")
  T.eq(section.name(sec, 1), 3)
  T.eq(m:observeExact(sec, 2, "air", { name = 9 }, 6), "new")
  T.eq(section.name(sec, 2), nil, "ar não tem nome")
  valid(sec)
end)

T.test("interval: exato que vira outra classe pelas leituras é mudança", function()
  local sec = section.new()
  m:observeExact(sec, 0, "solid", nil, 1) -- detect: sólido
  local ax, ay, az = at(0, 2)
  local res = m:observeSection(sec, one(0, 100.1), ax, ay, az, 2)
  T.eq(res.changed, 1)
  T.eq(section.state(sec, 0), "fluid"); T.eq(section.isExact(sec, 0), false)
end)

-- The guarantee -------------------------------------------------------------------

--- OpenComputers-like reading: hardness + u * noise * d / 33, u in [-1, 1).
local function ocReading(h, d, noise)
  if h == 0 then return 0 end
  return h + (math.random() * 2 - 1) * noise * d / 33
end

local VANILLA = { 0.5, 0.6, 1.5, 3.0, 4.5, 30, 50, 100, -1, 0.4, 1.25, 3.5 }

T.test("interval: garantia — bloco que não muda nunca sai do intervalo nem 'muda'", function()
  math.randomseed(11)
  for _, noise in ipairs({ 2, 0.5, 4 }) do
    local model = interval.model({ noise = noise })
    for _ = 1, 40 do
      local sec = section.new()
      local truth = {}
      for i = 0, 63 do truth[i] = (math.random() < 0.15) and 0 or VANILLA[math.random(#VANILLA)] end
      for _ = 1, 60 do
        local ox, oy, oz = math.random(-28, 31), math.random(-28, 31), math.random(-28, 31)
        local data = {}
        for i = 0, 63 do
          local lx, ly, lz = keys.local3(i)
          local d = math.sqrt((lx - ox) ^ 2 + (ly - oy) ^ 2 + (lz - oz) ^ 2)
          data[i + 1] = ocReading(truth[i], d, noise)
        end
        local res = model:observeSection(sec, data, ox, oy, oz, 1)
        T.eq(res.changed, 0, "mudança falsa (ruído " .. noise .. ")")
        for i = 0, 63 do
          local st = section.state(sec, i)
          if truth[i] == 0 then
            T.ok(st == "air" or st == "unknown", "ar virou " .. st)
          elseif st == "solid" then
            local lo, hi = section.interval(sec, i)
            T.ok(lo <= truth[i] and truth[i] <= hi,
              string.format("%.2f fora de [%.1f, %.1f]", truth[i], lo, hi))
          elseif st == "fluid" then T.eq(truth[i], 100)
          elseif st == "bedrock" then T.eq(truth[i], -1) end
        end
      end
      valid(sec)
    end
  end
end)

T.test("interval: convergência — separa pedra de minério com poucas leituras", function()
  math.randomseed(5)
  -- quantas leituras a distância d até o intervalo de 3,0 não cruzar 1,5 nem 4,5
  local function readingsNeeded(d)
    local sec = section.new()
    local ox, oy, oz = at(0, d)
    for n = 1, 500 do
      m:observeSection(sec, one(0, ocReading(3.0, d, 2)), ox, oy, oz, n)
      local lo, hi = section.interval(sec, 0)
      if lo > 1.5 and hi < 4.5 then return n end
    end
    return math.huge
  end
  local function median(d)
    local v = {}
    for k = 1, 31 do v[k] = readingsNeeded(d) end
    table.sort(v)
    return v[16]
  end
  local m8, m16, m32 = median(8), median(16), median(32)
  T.ok(m8 <= 2, "8 blocos: " .. m8)
  T.ok(m16 <= 4, "16 blocos: " .. m16)
  T.ok(m32 <= 8, "32 blocos: " .. m32)
end)

T.test("interval: troca entre durezas próximas de longe é detectada depois", function()
  math.randomseed(3)
  local sec = section.new()
  local ox, oy, oz = at(0, 25)
  for n = 1, 30 do m:observeSection(sec, one(0, ocReading(3.0, 25, 2)), ox, oy, oz, n) end
  -- o minério vira pedra (1,5)
  local detectedAt
  for n = 1, 200 do
    local res = m:observeSection(sec, one(0, ocReading(1.5, 25, 2)), ox, oy, oz, 100 + n)
    if res.changed == 1 then detectedAt = n; break end
  end
  T.ok(detectedAt ~= nil, "nunca detectou")
  -- depois de detectada, o conhecimento volta a conter a verdade
  for n = 1, 30 do m:observeSection(sec, one(0, ocReading(1.5, 25, 2)), ox, oy, oz, 400 + n) end
  local lo, hi = section.interval(sec, 0)
  T.ok(lo <= 1.5 and 1.5 <= hi, string.format("[%.1f, %.1f]", lo, hi))
end)
