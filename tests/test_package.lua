-- Distribution through OPPM: programs.cfg, oppm/setup.lua and the in-game
-- selftest (run here with stand-ins for the OpenOS "filesystem" and
-- "computer" libraries).
local T = require("t")

local TMP = "./tests/.tmp/package"

local function sh(cmd) return os.execute(cmd) end
local function readFile(p)
  local f = io.open(p, "rb"); if not f then return nil end
  local d = f:read("a"); f:close(); return d
end
local function writeFile(p, d)
  local f = assert(io.open(p, "wb")); f:write(d); f:close()
end
local function isDir(p) return os.execute("test -d '" .. p .. "'") == true end
local function isFile(p) return os.execute("test -f '" .. p .. "'") == true end
local function parse(text)
  return assert(load("return " .. text, "=cfg", "t", { math = { huge = math.huge } }))()
end

-- programs.cfg ---------------------------------------------------------------------

T.test("pacote: programs.cfg é válido e aponta para arquivos que existem", function()
  local packages = parse(assert(readFile("programs.cfg"), "programs.cfg missing"))
  local pkg = packages.geosense
  T.ok(pkg and pkg.files, "package geosense with files")
  for src, dest in pairs(pkg.files) do
    T.ok(dest:sub(1, 1) == "/", "destino deve começar com /: " .. dest)
    local folder = src:sub(1, 1) == ":"
    local path = folder and src:sub(2) or src
    T.eq(path:match("^([^/]+)/"), "main", "branch de " .. src)
    local local_ = path:gsub("^[^/]+/", "")
    if folder then T.ok(isDir(local_), "pasta não existe: " .. local_)
    else T.ok(isFile(local_), "arquivo não existe: " .. local_) end
  end
end)

T.test("pacote: OPPM só desce 1 nível de subpasta em src/lib/geosense", function()
  local h = io.popen("find src/lib/geosense -mindepth 2 -type d")
  local deep = h:read("a"); h:close()
  T.eq(deep, "", "subpastas profundas demais (o OPPM não instalaria)")
end)

-- oppm/setup.lua -------------------------------------------------------------------

local function runSetup(cfgPath)
  local chunk = assert(loadfile("oppm/setup.lua"))
  local savedPrint = print
  print = function() end
  local ok, code = pcall(chunk, cfgPath, "programs.cfg")
  print = savedPrint
  assert(ok, code)
  return code
end

T.test("setup: cria o oppm.cfg quando não existe", function()
  sh("rm -rf " .. TMP .. " && mkdir -p " .. TMP)
  local cfgPath = TMP .. "/oppm.cfg"
  T.eq(runSetup(cfgPath), 0)
  local cfg = parse(readFile(cfgPath))
  T.eq(cfg.path, "/usr")
  local want = parse(readFile("programs.cfg"))
  local got = cfg.repos["HiperDev42/GeoSense"]
  T.eq(got.geosense.name, want.geosense.name)
  T.eq(got.geosense.files[":main/src/lib/geosense"], "/lib/geosense")
  T.eq(readFile(cfgPath .. ".bak"), nil, "nada para guardar")
end)

T.test("setup: preserva o resto do oppm.cfg, faz backup e é idempotente", function()
  sh("rm -rf " .. TMP .. " && mkdir -p " .. TMP)
  local cfgPath = TMP .. "/oppm.cfg"
  local original = [[
-- my config
{
  path="/home",
  repos={
    ["Someone/Other"] = { ["thing"] = { files = { ["master/a.lua"] = "/bin" } } },
    ["hiperdev42/geosense"] = { ["old"] = { files = {} } },
  }
}]]
  writeFile(cfgPath, original)
  T.eq(runSetup(cfgPath), 0)
  T.eq(readFile(cfgPath .. ".bak"), original, "backup do original")
  local cfg = parse(readFile(cfgPath))
  T.eq(cfg.path, "/home")
  T.eq(cfg.repos["Someone/Other"].thing.files["master/a.lua"], "/bin")
  T.eq(cfg.repos["hiperdev42/geosense"], nil, "entrada com outra caixa removida")
  T.ok(cfg.repos["HiperDev42/GeoSense"].geosense)
  local first = readFile(cfgPath)
  T.eq(runSetup(cfgPath), 0)
  T.eq(readFile(cfgPath), first, "rodar de novo não muda nada")
end)

T.test("setup: não estraga um oppm.cfg que não consegue ler", function()
  sh("rm -rf " .. TMP .. " && mkdir -p " .. TMP)
  local cfgPath = TMP .. "/oppm.cfg"
  writeFile(cfgPath, "{ path = ")
  local olderr = io.stderr
  io.stderr = { write = function() end } -- silence the expected message
  local code = runSetup(cfgPath)
  io.stderr = olderr
  T.eq(code, 1)
  T.eq(readFile(cfgPath), "{ path = ", "arquivo intacto")
end)

-- selftest (with OpenOS stand-ins) ---------------------------------------------------

--- Minimal stand-in for OpenOS's "filesystem" library, on the real disk.
local function openosFilesystem()
  local fs = {}
  function fs.exists(p) return isFile(p) or isDir(p) end
  function fs.isDirectory(p) return isDir(p) end
  function fs.makeDirectory(p) return os.execute("mkdir -p '" .. p .. "'") == true end
  function fs.list(p)
    if not isDir(p) then return nil, "no such directory" end
    local names = {}
    local h = io.popen("ls -1A '" .. p .. "'")
    for name in h:lines() do
      names[#names + 1] = isDir(p .. "/" .. name) and (name .. "/") or name
    end
    h:close()
    local i = 0
    return function() i = i + 1; return names[i] end
  end
  function fs.remove(p) return os.remove(p) end
  function fs.rename(a, b)
    if fs.exists(b) then return nil, "file exists" end -- like OpenComputers
    return os.rename(a, b)
  end
  return fs
end

T.test("selftest: passa com o sistema de arquivos no estilo do OpenOS", function()
  local savedFs, savedComputer = package.loaded.filesystem, package.loaded.computer
  local savedStoreFs = package.loaded["geosense.store.fs"]
  package.loaded.filesystem = openosFilesystem()
  package.loaded.computer = { freeMemory = function() return 300 * 1024 end, totalMemory = function() return 512 * 1024 end }
  package.loaded["geosense.store.fs"] = nil -- load the real OpenOS adapter on top of the stand-in
  local out = {}
  local savedPrint = print
  print = function(...) out[#out + 1] = table.concat({ ... }, "\t") end
  local ok, code = pcall(assert(loadfile("src/bin/geosense-selftest.lua")), TMP .. "/selftest")
  print = savedPrint
  package.loaded.filesystem, package.loaded.computer = savedFs, savedComputer
  package.loaded["geosense.store.fs"] = savedStoreFs
  T.ok(ok, tostring(code))
  T.eq(code, 0, table.concat(out, "\n"))
  T.ok(out[#out]:find("0 failed", 1, true), out[#out])
  T.eq(isDir(TMP .. "/selftest"), false, "limpou a pasta de trabalho")
end)

T.test("selftest: o arquivo é válido em Lua 5.2 (para avisar sobre a CPU)", function()
  if os.execute("command -v luac5.2 >/dev/null") ~= true then
    print("      (luac5.2 não instalado: verificação pulada)")
    return
  end
  T.eq(os.execute("luac5.2 -p src/bin/geosense-selftest.lua"), true)
end)
