-- Real-disk adapter for tests on Linux (same interface as geosense/store/fs.lua).
local fs = {}

function fs.exists(p)
  local f = io.open(p, "rb")
  if f then f:close(); return true end
  return os.rename(p, p) and true or false -- directories
end
function fs.mkdir(p) return os.execute("mkdir -p '" .. p .. "'") and true end
function fs.list(dir)
  local names = {}
  local h = io.popen("ls -1A '" .. dir .. "' 2>/dev/null")
  for line in h:lines() do names[#names + 1] = line end
  h:close()
  return names
end
function fs.remove(p) return os.remove(p) end
function fs.rename(a, b) return os.rename(a, b) end
local function read(p, n)
  local f = io.open(p, "rb")
  if not f then return nil end
  local d = f:read(n)
  f:close()
  return d or ""
end
function fs.readAll(p) return read(p, "a") end
function fs.readHead(p, n) return read(p, n) end
function fs.writeAll(p, data)
  local f, err = io.open(p, "wb")
  if not f then return nil, err end
  f:write(data)
  f:close()
  return true
end

return fs
