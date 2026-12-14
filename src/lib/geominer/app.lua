-- geominer/app.lua
-- Comandos do programa `miner`. Mantido separado de /usr/bin/miner.lua para
-- poder ser testado no simulador.

local component = require("component")
local computer = require("computer")

local util = require("geominer.util")
local config = require("geominer.config")
local profile = require("geominer.profile")
local store = require("geominer.store")
local log = require("geominer.log")
local power = require("geominer.power")
local inv = require("geominer.inv")
local nav = require("geominer.nav")
local base = require("geominer.base")

local app = {}

local cfg, caps

-- Motivos de parada que significam "volte, resolva na base e continue".
local RETURN_REASONS = {
  ["energia baixa"] = true,
  ["inventário cheio"] = true,
  ["ferramenta gasta"] = true,
  ["sem ferramenta"] = true,
  ["energia"] = true,
  ["ferramenta"] = true,
}

local MAX_RETURNS_WITHOUT_PROGRESS = 3

local function initModules(state)
  power.init(cfg, caps, state, log)
  inv.init(cfg, log)
  nav.init(cfg, caps, state, store, power, log)
  base.init(cfg, caps, store, nav, power, inv, log)
end

local function status(event)
  local x, y, z, f = nav.pos()
  return {
    event = event or "status",
    x = x, y = y, z = z, facing = f,
    absY = nav.absY(),
    energy = util.round(power.fraction(), 3),
    items = inv.itemCount(),
    moveCost = util.round(power.moveCost(), 1),
  }
end

--- Função chamada antes de cada passo de uma viagem.
local function makeGuard()
  return function()
    power.refuel()
    if power.mustReturn(nav.distanceHome() + 1) then return false, "energia baixa" end
    local tok, _, why = power.toolOk()
    if not tok then return false, why end
    if inv.isFull() then return false, "inventário cheio" end
    log.send(status())
    return true
  end
end

local function setChunkloader(active)
  if caps.chunkloader and cfg.chunkloader.enabled then
    pcall(component.chunkloader.setActive, active)
  end
end

--- Volta para a base e faz a doca.
function app.goHome()
  if not nav.atBase() then
    log.info("Voltando para a base (distância %d).", nav.distanceHome())
    -- A base só tem entrada por baixo (baú/Charger/teto são protegidos):
    -- passa primeiro pelo bloco logo abaixo dela.
    local ok, why = nav.goTo(0, -1, 0)
    if ok then ok, why = nav.goTo(0, 0, 0) end
    if not ok then
      log.error("Não consegui voltar para a base: %s (posição %d,%d,%d)", why, nav.pos())
      computer.beep(400, 1)
      return false, why
    end
  end
  log.send(status("docked"), true)
  return base.dock()
end

--- Percorre uma lista de pontos {x, y, z}. Se precisar (energia, inventário,
--- ferramenta), volta para a base, resolve e retoma de onde parou.
function app.runTrip(waypoints)
  -- Recusa pontos que nem com a bateria cheia dá para ir e voltar.
  for _, w in ipairs(waypoints) do
    local d = math.abs(w[1]) + math.abs(w[2]) + math.abs(w[3])
    local need = 2 * d * power.moveCost() + power.reserve()
    if need > computer.maxEnergy() * cfg.energy.rechargeTarget then
      return false, string.format("ponto (%d,%d,%d) fora do alcance da bateria (alcance aprox. %d blocos)",
        w[1], w[2], w[3], power.estimatedRange())
    end
  end
  local guard = makeGuard()
  local i = 1
  local returnsWithoutProgress = 0
  while i <= #waypoints do
    local w = waypoints[i]
    local ok, why = nav.goTo(w[1], w[2], w[3], { guard = guard })
    if ok then
      i = i + 1
      returnsWithoutProgress = 0
    elseif RETURN_REASONS[why] then
      -- Inventário cheio prova que houve trabalho; só energia/ferramenta
      -- repetidas sem chegar a um ponto novo indicam um problema.
      if why ~= "inventário cheio" then
        returnsWithoutProgress = returnsWithoutProgress + 1
      end
      if returnsWithoutProgress > MAX_RETURNS_WITHOUT_PROGRESS then
        log.error("Voltei %d vezes sem progresso (%s). Parando.", returnsWithoutProgress - 1, why)
        app.goHome()
        return false, why
      end
      log.warn("Voltando para a base: %s.", why)
      local hok, hwhy = app.goHome()
      if not hok then return false, hwhy end
      log.info("Retomando a viagem.")
    else
      log.error("Não consegui chegar em (%d,%d,%d): %s", w[1], w[2], w[3], why)
      app.goHome()
      return false, why
    end
  end
  return app.goHome()
end

-- Comandos -----------------------------------------------------------------

local commands = {}

function commands.info()
  local caps2, errors, warnings = profile.detect(cfg)
  for _, line in ipairs(profile.report(caps2, errors, warnings)) do print(line) end
  local state = store.data
  if state then
    initModules(state)
    print(string.format("Posição: (%d, %d, %d) virado para %s%s",
      state.x, state.y, state.z, util.dirName(state.facing),
      nav.absY() and string.format("  |  Y absoluto %d", nav.absY()) or ""))
    print(string.format("Energia: %s  |  custo/bloco: %.1f  |  alcance aprox.: %d blocos",
      util.percent(power.fraction()), power.moveCost(), power.estimatedRange()))
  else
    print("Base ainda não configurada: rode 'miner setup' com o robô na base.")
  end
  return true
end

function commands.setup(args, opts)
  local old = store.data
  -- Estado provisório só para os módulos poderem ser usados durante o setup.
  initModules({ x = 0, y = 0, z = 0, facing = 0 })
  local ok, result = base.setup({
    yes = opts.y or opts.yes,
    facing = opts.facing,
    chest = opts.chest,
    baseY = opts.basey,
  }, old)
  if not ok then return false, result end
  initModules(result)
  log.info("Base configurada aqui. Use 'miner test' para uma viagem de teste.")
  return true
end

function commands.home()
  return app.goHome()
end

commands["goto"] = function(args)
  local x, y, z = tonumber(args[2]), tonumber(args[3]), tonumber(args[4])
  if not (x and y and z) then return false, "uso: miner goto <x> <y> <z>  (relativo à base)" end
  local guard = makeGuard()
  local ok, why = nav.goTo(x, y, z, { guard = guard })
  if not ok then
    local px, py, pz = nav.pos()
    log.warn("Parei em (%d,%d,%d): %s", px, py, pz, why)
    if RETURN_REASONS[why] then return app.goHome() end
    return false, why
  end
  log.info("Cheguei em (%d,%d,%d).", x, y, z)
  return true
end

--- Pontos de uma viagem de teste: desce n blocos e percorre uma área
--- n x n em zigue-zague (linhas a cada 2 blocos), como fará na mineração.
function app.testWaypoints(n)
  local pts = { { 0, -n, 0 } }
  local forward = true
  for x = 0, n, 2 do
    if forward then
      pts[#pts + 1] = { x, -n, 0 }
      pts[#pts + 1] = { x, -n, n }
    else
      pts[#pts + 1] = { x, -n, n }
      pts[#pts + 1] = { x, -n, 0 }
    end
    forward = not forward
  end
  return pts
end

function commands.test(args)
  local n = tonumber(args[2]) or 4
  if n < 1 then return false, "o tamanho do teste deve ser >= 1" end
  log.info("Viagem de teste: descer %d e percorrer %dx%d em zigue-zague.", n, n, n)
  return app.runTrip(app.testWaypoints(n))
end

function commands.reset()
  store.clear()
  print("Estado apagado. Rode 'miner setup' na base.")
  return true
end

function commands.help()
  print([[
Uso: miner <comando> [opções]
  info                 mostra upgrades, modos, posição e energia
  setup [opções]       define a posição atual como base
      -y               não perguntar nada (usa o que detectar)
      --facing=<dir>   norte|sul|leste|oeste
      --chest=<lado>   frente|tras|esquerda|direita|cima
      --basey=<Y>      Y absoluto da base (F3)
  home                 volta para a base, descarrega e recarrega
  goto <x> <y> <z>     vai até uma posição relativa à base
  test [n]             viagem de teste (desce n, zigue-zague n x n, volta)
  reset                apaga o estado salvo]])
  return true
end

local NEEDS_STATE = { home = true, ["goto"] = true, test = true }
local NEEDS_ROBOT = { setup = true, home = true, ["goto"] = true, test = true }

--- Lê os argumentos da linha de comando. Diferente do shell.parse do
--- OpenOS, números negativos ("-5") contam como argumentos, não opções.
---   "--chave=valor" -> opts.chave = "valor";  "--flag" -> opts.flag = true
---   "-abc"          -> opts.a = opts.b = opts.c = true
function app.parse(...)
  local args, opts = {}, {}
  for _, a in ipairs({ ... }) do
    a = tostring(a)
    local k, v = a:match("^%-%-([^=]+)=(.*)$")
    if k then
      opts[k] = v
    elseif a:match("^%-%-.") then
      opts[a:sub(3)] = true
    elseif a:match("^%-%a") then
      for c in a:sub(2):gmatch(".") do opts[c] = true end
    else
      args[#args + 1] = a
    end
  end
  return args, opts
end

--- Ponto de entrada. Retorna true ou false, mensagem.
function app.run(args, opts)
  local cmd = args[1] or "help"
  local handler = commands[cmd]
  if not handler then return false, "comando desconhecido: " .. cmd .. " (veja 'miner help')" end

  local err
  cfg, err = config.load()
  if not cfg then return false, err end
  local errors, warnings
  caps, errors, warnings = profile.detect(cfg)
  log.init(cfg, caps)
  store.load(cfg.statePath)

  if NEEDS_ROBOT[cmd] and not caps.ok then
    for _, line in ipairs(profile.report(caps, errors, warnings)) do print(line) end
    return false, "faltam upgrades obrigatórios"
  end
  if NEEDS_STATE[cmd] then
    if not store.data then return false, "base não configurada: rode 'miner setup' com o robô na base" end
    initModules(store.data)
    if caps.navigation then nav.verify() end
  end
  for _, w in ipairs(warnings) do
    if cmd ~= "info" and cmd ~= "help" then log.warn(w) end
  end

  if NEEDS_STATE[cmd] then setChunkloader(true) end
  local ok, res, msg = xpcall(handler, debug.traceback, args, opts)
  if NEEDS_STATE[cmd] then setChunkloader(false) end
  if not ok then
    log.error("Erro: %s", tostring(res))
    return false, tostring(res)
  end
  return res, msg
end

return app
