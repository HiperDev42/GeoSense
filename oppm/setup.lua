-- GeoSense: adds the package definition to /etc/oppm.cfg, so that
-- "oppm install geosense" and "oppm update geosense" work. (OPPM only looks
-- for programs.cfg of the central OpenPrograms list on the "master" branch;
-- packages defined in /etc/oppm.cfg work with any branch.)
--
-- In OpenOS, with an Internet Card:
--   wget -f https://raw.githubusercontent.com/HiperDev42/GeoSense/main/oppm/setup.lua /tmp/geosense-setup.lua
--   /tmp/geosense-setup.lua
--
-- Optional arguments: setup.lua [oppm.cfg path] [programs.cfg path or URL]
-- Running it again refreshes the definition. The previous config is saved
-- as <oppm.cfg>.bak.

-- Exact case matters: OPPM matches GitHub download URLs against this name.
local REPO = "HiperDev42/GeoSense"
local URL = "https://raw.githubusercontent.com/" .. REPO .. "/main/programs.cfg"

local args = { ... }
local cfgPath = args[1] or "/etc/oppm.cfg"
local source = args[2] or URL

local function readFile(path)
  local f = io.open(path, "rb")
  if not f then return nil end
  local data = f:read("*a")
  f:close()
  return data
end

local function writeFile(path, data)
  local f, err = io.open(path, "wb")
  if not f then return nil, err end
  f:write(data)
  f:close()
  return true
end

local function parse(text, what)
  local fn, err = load("return " .. text, "=" .. what, "t", { math = { huge = math.huge } })
  if not fn then return nil, err end
  local ok, value = pcall(fn)
  if not ok or type(value) ~= "table" then return nil, what .. " is not a table" end
  return value
end

local KEYWORDS = {}
for w in ([[and break do else elseif end false for function goto if in local nil not
  or repeat return then true until while]]):gmatch("%a+") do KEYWORDS[w] = true end

--- Readable serializer with sorted keys (OpenOS's pretty mode truncates).
local function serialize(v, indent)
  indent = indent or ""
  local t = type(v)
  if t == "string" then return string.format("%q", v) end
  if t == "boolean" then return tostring(v) end
  if t == "number" then
    if v == math.huge then return "math.huge" end
    if v == -math.huge then return "-math.huge" end
    return string.format(math.type and math.type(v) == "integer" and "%d" or "%.17g", v)
  end
  if t ~= "table" then error("cannot write a " .. t .. " to the config") end
  local keys = {}
  for k in pairs(v) do keys[#keys + 1] = k end
  if #keys == 0 then return "{}" end
  table.sort(keys, function(a, b)
    if type(a) == type(b) and (type(a) == "number" or type(a) == "string") then return a < b end
    return type(a) < type(b)
  end)
  local inner = indent .. "  "
  local parts = {}
  for _, k in ipairs(keys) do
    local ks
    if type(k) == "string" and k:match("^[%a_][%w_]*$") and not KEYWORDS[k] then
      ks = k
    else
      ks = "[" .. serialize(k) .. "]"
    end
    parts[#parts + 1] = inner .. ks .. " = " .. serialize(v[k], inner)
  end
  return "{\n" .. table.concat(parts, ",\n") .. ",\n" .. indent .. "}"
end

local function fail(msg)
  io.stderr:write("geosense setup: " .. msg .. "\n")
  return 1
end

-- 1. Package definition
local text
if source:match("^https?://") then
  local tmp = "/tmp/geosense-programs.cfg"
  os.remove(tmp)
  require("shell").execute("wget -fq " .. source .. " " .. tmp)
  text = readFile(tmp)
  os.remove(tmp)
  if not text then return fail("could not download " .. source .. " (Internet Card?)") end
else
  text = readFile(source)
  if not text then return fail("cannot read " .. source) end
end
local packages, perr = parse(text, "programs.cfg")
if not packages then return fail("invalid programs.cfg: " .. tostring(perr)) end

-- 2. Current config (never overwrite one we cannot read)
local cfg
local old = readFile(cfgPath)
if old then
  local err
  cfg, err = parse(old, "oppm.cfg")
  if not cfg then
    return fail(cfgPath .. " exists but cannot be read (" .. tostring(err) .. "); fix it or remove it and run again")
  end
  local ok, werr = writeFile(cfgPath .. ".bak", old)
  if not ok then return fail("cannot write the backup: " .. tostring(werr)) end
else
  cfg = { path = "/usr" }
end

-- 3. Merge: replace our entry, drop entries that differ only in case
cfg.repos = type(cfg.repos) == "table" and cfg.repos or {}
for name in pairs(cfg.repos) do
  if name ~= REPO and type(name) == "string" and name:lower() == REPO:lower() then
    cfg.repos[name] = nil
  end
end
cfg.repos[REPO] = packages

local out = "-- OPPM configuration (written by GeoSense oppm/setup.lua; previous version in "
  .. cfgPath .. ".bak)\n" .. serialize(cfg) .. "\n"
local ok, werr = writeFile(cfgPath, out)
if not ok then return fail("cannot write " .. cfgPath .. ": " .. tostring(werr)) end

local names = {}
for name in pairs(packages) do names[#names + 1] = name end
table.sort(names)
print("GeoSense: package(s) " .. table.concat(names, ", ") .. " added to " .. cfgPath .. ".")
print("Install:  oppm install " .. names[1])
print("Update:   oppm update " .. names[1])
return 0
