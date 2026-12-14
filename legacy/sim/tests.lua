-- sim/tests.lua — testes da fase 1 no simulador.
-- Rode a partir da raiz do projeto:   lua5.3 sim/tests.lua
-- Para ver a saída do robô:           SIM_VERBOSE=1 lua5.3 sim/tests.lua [filtro]

package.path = "./src/lib/?.lua;./sim/?.lua;" .. package.path
local mock = require("mock")

local BX, BY, BZ = 100, 64, 200
local N, E, S, W = 0, 1, 2, 3
local OFF = { [N] = { 0, -1 }, [E] = { 1, 0 }, [S] = { 0, 1 }, [W] = { -1, 0 } }

local ALL = { "robot", "geolyzer", "inventory_controller", "navigation", "generator",
  "chunkloader", "modem", "gpu", "screen" }
local BASIC = { "robot", "geolyzer" }

--- Cria um mundo com a base: robô em (BX,BY,BZ), baú e Charger em volta.
local function world(o)
  o = o or {}
  o.x, o.y, o.z = BX, BY, BZ
  -- Padrão: virado para LESTE com o baú a OESTE (= "tras").
  o.facing = o.facing or E
  local sim = mock.new(o)
  local function place(dir, def)
    local d = OFF[dir]
    if dir == "up" then sim.set(BX, BY + 1, BZ, def)
    else sim.set(BX + d[1], BY, BZ + d[2], def) end
  end
  place(o.chestDir or W, mock.BLOCKS.chest)
  place(o.chargerDir or N, mock.BLOCKS.charger)
  sim.install()
  sim.writeFile("/etc/geominer.cfg", o.cfg or "return { baseY = 64 }")
  return sim
end

local function run(sim, cmdline)
  local words = {}
  for w in cmdline:gmatch("%S+") do words[#words + 1] = w end
  local app = require("geominer.app")
  local args, opts = app.parse(table.unpack(words))
  return app.run(args, opts)
end

local function reboot()
  for name in pairs(package.loaded) do
    if name:match("^geominer") then package.loaded[name] = nil end
  end
end

local function chest(sim, dir)
  local d = OFF[dir]
  return sim.get(BX + d[1], BY, BZ + d[2])
end

local function chestItems(sim, dir)
  local b = chest(sim, dir or W)
  local n = 0
  for _, it in ipairs(b and b.items or {}) do n = n + it.count end
  return n
end

local function state()
  return require("geominer.store").data
end

local function assertAtBase(sim)
  local r = sim.robot
  assert(r.x == BX and r.y == BY and r.z == BZ,
    string.format("robô fora da base: (%d,%d,%d)", r.x, r.y, r.z))
  local st = state()
  assert(st.x == 0 and st.y == 0 and st.z == 0, "estado diz que não está na base")
  assert(st.facing == r.facing, "direção rastreada difere da real")
end

local function assertBaseIntact(sim)
  assert(not sim.destroyedInventories, "o robô quebrou o baú!")
  assert(not sim.destroyedChargers, "o robô quebrou o Charger!")
end

local function has(text, pattern)
  return text:find(pattern, 1, true) ~= nil
end

-- Testes ----------------------------------------------------------------------

local tests = {}
local function test(name, fn) tests[#tests + 1] = { name = name, fn = fn } end

test("perfil: sem geolyzer recusa rodar", function()
  local sim = world({ components = { "robot" } })
  local ok, err = run(sim, "test")
  assert(not ok and has(err, "obrigatórios"), tostring(err))
  assert(has(sim.outputText(), "Geolyzer não encontrado"))
  return sim
end)

test("perfil: sem inventário recusa rodar", function()
  local sim = world({ inventorySize = 0 })
  local ok, err = run(sim, "setup -y")
  assert(not ok and has(err, "obrigatórios"), tostring(err))
  assert(has(sim.outputText(), "Inventory Upgrade"))
  return sim
end)

test("perfil: sem ferramenta recusa rodar", function()
  local sim = world({ tool = false })
  sim.robot.tool = nil
  local ok = run(sim, "setup -y")
  assert(not ok)
  assert(has(sim.outputText(), "Nenhuma ferramenta"))
  return sim
end)

test("perfil: ferramenta indestrutível é aceita", function()
  local sim = world({ tool = { dur = 1 } }) -- sem max = indestrutível
  local ok, err = run(sim, "setup -y --chest=tras")
  assert(ok, err)
  return sim
end)

test("perfil: modos mudam conforme os upgrades", function()
  local sim = world({ components = ALL })
  local profile = require("geominer.profile")
  local caps = profile.detect({ baseY = 64 })
  assert(caps.ok)
  assert(caps.mode.trash == "nomes")
  assert(caps.mode.position == "navigation+odometria")
  assert(caps.mode.energy == "generator+charger")
  assert(caps.mode.telemetry == "modem")
  reboot()
  local sim2 = world({ components = BASIC })
  caps = require("geominer.profile").detect({ baseY = 64 })
  assert(caps.mode.trash == "amostras" and caps.mode.position == "odometria")
  assert(caps.mode.energy == "charger" and caps.mode.telemetry == "nenhuma")
  sim.uninstall()
  return sim2
end)

test("info funciona mesmo sem setup e sem upgrades", function()
  local sim = world({ components = { "robot" } })
  local ok = run(sim, "info")
  assert(ok)
  assert(has(sim.outputText(), "rode 'miner setup'"))
  return sim
end)

test("setup: detecta direção pelo geolyzer (baú e charger em L)", function()
  -- robô virado para LESTE; baú a oeste (atrás), charger ao norte (esquerda)
  local sim = world({ facing = E, chestDir = W, chargerDir = N })
  local ok, err = run(sim, "setup -y --chest=tras")
  assert(ok, err)
  assert(state().facing == E, "direção detectada: " .. tostring(state().facing))
  assert(state().base.chestDir == W)
  assert(sim.robot.facing == E, "o robô não voltou à direção original")
  return sim
end)

test("setup: detecta direção em todas as 4 orientações", function()
  local last
  for f = 0, 3 do
    if last then last.uninstall() end
    reboot()
    last = world({ facing = f, chestDir = S, chargerDir = E, components = { "robot", "geolyzer", "inventory_controller" } })
    local ok, err = run(last, "setup -y")
    assert(ok, err)
    assert(state().facing == f, ("esperado %d, detectado %d"):format(f, state().facing))
    assert(state().base.chestDir == S, "baú detectado em " .. tostring(state().base.chestDir))
  end
  return last
end)

test("setup: pergunta ao usuário para confirmar a direção", function()
  local sim = world({ facing = S, chestDir = W, chargerDir = N, inputs = { "", "tras" } })
  local ok, err = run(sim, "setup")
  assert(ok, err)
  assert(state().facing == S)
  -- atrás de quem olha para o sul fica o norte
  assert(state().base.chestDir == N)
  return sim
end)

test("setup: base simétrica sem navigation exige --facing", function()
  local sim = world({ facing = N, chestDir = E, chargerDir = W })
  local ok, err = run(sim, "setup -y --chest=direita")
  assert(not ok and has(err, "ambígua"), tostring(err))
  ok, err = run(sim, "setup -y --chest=direita --facing=norte")
  assert(ok, err)
  assert(state().facing == N and state().base.chestDir == E)
  return sim
end)

test("setup: Navigation Upgrade resolve base simétrica", function()
  -- baú a leste e charger a oeste: simétrico, o geolyzer sozinho não resolve
  local sim = world({ facing = W, chestDir = E, chargerDir = W,
    components = { "robot", "geolyzer", "navigation", "inventory_controller" } })
  local ok, err = run(sim, "setup -y")
  assert(ok, err)
  assert(state().facing == W)
  assert(state().base.navOrigin, "origem do navigation não registrada")
  return sim
end)

test("viagem de teste: volta exatamente para a base e descarrega", function()
  local sim = world({ facing = E, chestDir = W, chargerDir = N })
  assert(run(sim, "setup -y --chest=tras"))
  local ok, err = run(sim, "test 6")
  assert(ok, err)
  assertAtBase(sim)
  assertBaseIntact(sim)
  assert(sim.robot.facing == E, "não voltou para a direção da base")
  assert(chestItems(sim) > 0, "nada foi descarregado no baú")
  assert(sim.worldDrops == 0, "itens caíram no chão: " .. sim.worldDrops)
  assert(sim.robot.energy > sim.robot.maxEnergy * 0.9, "não recarregou")
  local mc = state().moveCost
  assert(mc ~= 30, "custo por bloco não foi medido")
  return sim
end)

test("energia baixa: volta, recarrega e retoma sem nunca apagar", function()
  local sim = world({ maxEnergy = 3500, cfg = "return { baseY = 64, energy = { reserveMin = 200 } }" })
  assert(run(sim, "setup -y --chest=tras"))
  local ok, err = run(sim, "test 16")
  assert(ok, err)
  assert(not sim.dead)
  assertAtBase(sim)
  local out = sim.outputText()
  assert(has(out, "Voltando para a base: energia baixa"), "não voltou por energia")
  assert(has(out, "Retomando a viagem"), "não retomou")
  return sim
end)

test("inventário cheio: volta, descarrega e retoma", function()
  local sim = world({ inventorySize = 1, cfg = "return { baseY = 64 }" })
  -- blocos diferentes no caminho para encher o inventário
  for i = 1, 12 do sim.set(BX, BY - i, BZ, i % 2 == 0 and mock.BLOCKS.dirt or mock.BLOCKS.stone) end
  assert(run(sim, "setup -y --chest=tras"))
  local ok, err = run(sim, "test 10")
  assert(ok, err)
  assertAtBase(sim)
  assert(has(sim.outputText(), "inventário cheio"))
  assert(sim.worldDrops == 0, "itens perdidos: " .. sim.worldDrops)
  return sim
end)

test("destino fora do alcance é recusado antes de sair", function()
  local sim = world({ maxEnergy = 1500 })
  assert(run(sim, "setup -y --chest=tras"))
  local ok, err = run(sim, "test 20")
  assert(not ok and has(err, "fora do alcance"), tostring(err))
  assertAtBase(sim)
  return sim
end)

test("cascalho caindo não trava o robô", function()
  local sim = world({})
  for i = 1, 6 do sim.set(BX + 1, BY - 3 + i, BZ, mock.BLOCKS.gravel) end
  -- garante que a coluna de cascalho fique no caminho do teste (x+1 em y-3)
  assert(run(sim, "setup -y --chest=tras"))
  local ok, err = run(sim, "goto 3 -3 0")
  assert(ok, err)
  ok, err = run(sim, "home")
  assert(ok, err)
  assertAtBase(sim)
  return sim
end)

test("limite de profundidade (bedrock) é respeitado", function()
  local sim = world({})
  assert(run(sim, "setup -y --chest=tras"))
  local ok, err = run(sim, "goto 0 -200 0")
  assert(not ok and has(err, "limite"), tostring(err))
  -- -58 absoluto = 64 + y  ->  y mínimo = -122
  assert(sim.robot.y >= -58, "desceu demais: " .. sim.robot.y)
  run(sim, "home")
  assertAtBase(sim)
  return sim
end)

test("blocos da base (baú/charger) nunca são quebrados", function()
  local sim = world({ chestDir = W, chargerDir = N })
  assert(run(sim, "setup -y --chest=tras"))
  local ok = run(sim, "goto -2 0 0") -- o baú está no caminho
  assertBaseIntact(sim)
  run(sim, "home")
  assertAtBase(sim)
  assertBaseIntact(sim)
  return sim
end)

test("reboot no meio do caminho: retoma pela posição salva", function()
  local sim = world({})
  assert(run(sim, "setup -y --chest=tras"))
  assert(run(sim, "goto 4 -5 -3"))
  reboot()
  local ok, err = run(sim, "home")
  assert(ok, err)
  assertAtBase(sim)
  return sim
end)

test("navigation corrige posição errada", function()
  local sim = world({ components = { "robot", "geolyzer", "navigation" } })
  assert(run(sim, "setup -y --chest=tras"))
  assert(run(sim, "goto 3 -4 2"))
  -- estraga o estado salvo (como se tivesse perdido passos)
  local st = state()
  st.x, st.z = st.x + 2, st.z - 1
  require("geominer.store").save()
  reboot()
  local ok, err = run(sim, "home")
  assert(ok, err)
  assertAtBase(sim)
  assert(has(sim.outputText(), "corrigida pelo Navigation"))
  return sim
end)

test("generator: queima carvão quando a energia cai", function()
  local sim = world({ components = { "robot", "geolyzer", "generator" }, maxEnergy = 20000 })
  assert(run(sim, "setup -y --chest=tras"))
  sim.robot.energy = 9000
  sim.addItem("minecraft:cobblestone", 10)
  sim.addItem("minecraft:coal", 5)
  local power = require("geominer.power")
  assert(power.refuel(), "não abasteceu")
  assert(sim.robot.genCount > 0)
  assert(sim.robot.slots[1].name == "minecraft:cobblestone", "mexeu no slot errado")
  return sim
end)

test("ferramenta gasta: volta e espera a troca", function()
  local sim = world({ tool = { dur = 40, max = 1500 }, cfg = "return { baseY = 64, tool = { minDurability = 0.02 } }" })
  assert(run(sim, "setup -y --chest=tras"))
  local replaced = false
  sim.onSleep = function(s)
    if not replaced and s.robot.tool and s.robot.tool.dur / s.robot.tool.max < 0.02 then
      replaced = true
      s.robot.tool = { dur = 1500, max = 1500 }
    end
  end
  local ok, err = run(sim, "test 6")
  assert(ok, err)
  assert(replaced, "a ferramenta não chegou a gastar")
  assert(has(sim.outputText(), "ferramenta gasta"))
  assertAtBase(sim)
  return sim
end)

test("charger sem energia: avisa e para em vez de entrar em loop", function()
  local sim = world({ chargerPowered = false, maxEnergy = 3500,
    cfg = "return { baseY = 64, energy = { reserveMin = 200, rechargeTimeout = 30 } }" })
  assert(run(sim, "setup -y --chest=tras"))
  local ok, err = run(sim, "test 16")
  assert(not ok, "deveria ter parado")
  assert(not sim.dead, "o robô apagou")
  assert(has(sim.outputText(), "Charger está ligado"), "não avisou do charger")
  return sim
end)

test("telemetria é enviada pelo modem", function()
  local sim = world({ components = { "robot", "geolyzer", "modem" } })
  assert(run(sim, "setup -y --chest=tras"))
  assert(run(sim, "test 3"))
  assert(#sim.messages > 0, "nenhuma mensagem enviada")
  assert(sim.messages[1].port == 4200 and sim.messages[1][1] == "geominer")
  return sim
end)

test("chunkloader liga durante a viagem e desliga no fim", function()
  local sim = world({ components = { "robot", "geolyzer", "chunkloader" } })
  assert(run(sim, "setup -y --chest=tras"))
  local seenActive = false
  sim.onSleep = function(s) if s.robot.chunkActive then seenActive = true end end
  sim.robot.energy = 10000
  assert(run(sim, "test 3"))
  assert(seenActive, "chunkloader não foi ligado")
  assert(not sim.robot.chunkActive, "chunkloader ficou ligado")
  return sim
end)

-- Execução --------------------------------------------------------------------

local filter = arg[1]
local passed, failed = 0, 0
local realPrint = print
for _, t in ipairs(tests) do
  if not filter or t.name:find(filter, 1, true) then
    reboot()
    local okRun, res = xpcall(t.fn, debug.traceback)
    print = realPrint
    if okRun then
      passed = passed + 1
      realPrint("PASS  " .. t.name)
      if type(res) == "table" and res.uninstall then res.uninstall() end
    else
      failed = failed + 1
      realPrint("FAIL  " .. t.name .. "\n      " .. tostring(res):gsub("\n", "\n      "))
    end
  end
end
realPrint(string.format("\n%d passaram, %d falharam", passed, failed))
os.exit(failed == 0 and 0 or 1)
