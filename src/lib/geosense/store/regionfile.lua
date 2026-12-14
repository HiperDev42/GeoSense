-- geosense/store/regionfile.lua
-- Reads and writes region files. A region (4x4x4 sections = 16^3 blocks) is
-- always read and written whole: OpenComputers only opens files for reading,
-- writing (truncate) or appending, never read+write, so a piece in the middle
-- of a file cannot be changed.
--
-- File <dir>/r.<rx>.<ry>.<rz>.dat:
--
--   "GSR1"        magic + format version
--   i8  present   bit j = section j of the region is stored
--   u1  nFields   summary fields, then per field:  s1 name, i8 value
--   per bit set in `present`, in ascending order:  s2 section bytes
--   u4  checksum  Adler-32 of everything before it
--
-- Sections are opaque bytes here: the codec of the store encodes them.
--
-- Writes are atomic: write <name>.tmp, remove <name>.dat, rename .tmp -> .dat.
-- On startup (scan): a .tmp next to a .dat is an interrupted write and is
-- removed; a .tmp alone was complete (the crash happened after step 1) and
-- is renamed. A file that fails the checksum is renamed to .bad and its
-- region is treated as unknown (it will be scanned again).

local keys = require("geosense.store.keys")

local RegionFile = {}
RegionFile.__index = RegionFile

local MAGIC = "GSR1"
local HEAD_READ = 1024 -- bytes read at startup to get the header

-- Format ------------------------------------------------------------------

--- Adler-32 of the first n bytes of s.
local function adler32(s, n)
  local a, b = 1, 0
  for i = 1, n, 4096 do
    local bytes = { s:byte(i, math.min(i + 4095, n)) }
    for k = 1, #bytes do
      a = (a + bytes[k]) % 65521
      b = (b + a) % 65521
    end
  end
  return (b << 16) | a
end
RegionFile.adler32 = adler32

--- Encodes a region. raw[j] = section bytes for every bit j of present.
function RegionFile.encode(present, raw, summary)
  local parts = { MAGIC, string.pack("<i8", present) }
  local names = {}
  for name in pairs(summary or {}) do names[#names + 1] = name end
  table.sort(names)
  if #names > 255 then error("too many summary fields", 2) end
  parts[#parts + 1] = string.pack("<B", #names)
  for _, name in ipairs(names) do
    local v = math.tointeger(summary[name])
    if v == nil then error("summary field '" .. name .. "' is not an integer", 2) end
    parts[#parts + 1] = string.pack("<s1i8", name, v)
  end
  for j = 0, 63 do
    if present & (1 << j) ~= 0 then
      local bytes = raw[j]
      if type(bytes) ~= "string" then error("section " .. j .. " is in present but has no bytes", 2) end
      if #bytes > 65535 then error("section " .. j .. " is too big (" .. #bytes .. " bytes)", 2) end
      parts[#parts + 1] = string.pack("<s2", bytes)
    end
  end
  local body = table.concat(parts)
  return body .. string.pack("<I4", adler32(body, #body))
end

--- Parses magic, present and summary. Returns present, summary, next
--- position; or nil, error. Works on a prefix of the file.
local function parseHeader(data)
  if data:sub(1, 4) ~= MAGIC then return nil, "bad magic" end
  local ok, present, summary, pos = pcall(function()
    local present, pos = string.unpack("<i8", data, 5)
    local n
    n, pos = string.unpack("<B", data, pos)
    local summary = {}
    for _ = 1, n do
      local name, v
      name, v, pos = string.unpack("<s1i8", data, pos)
      summary[name] = v
    end
    return present, summary, pos
  end)
  if not ok then return nil, "truncated header" end
  return present, summary, pos
end

--- Decodes a whole region file. Returns present, raw, summary; or nil, error.
function RegionFile.decode(data)
  if #data < 4 + 8 + 1 + 4 then return nil, "file too short" end
  local bodyLen = #data - 4
  local stored = string.unpack("<I4", data, bodyLen + 1)
  if stored ~= adler32(data, bodyLen) then return nil, "checksum mismatch" end
  local present, summary, pos = parseHeader(data)
  if not present then return nil, summary end
  local raw = {}
  local ok, err = pcall(function()
    for j = 0, 63 do
      if present & (1 << j) ~= 0 then
        raw[j], pos = string.unpack("<s2", data, pos)
      end
    end
  end)
  if not ok or pos ~= bodyLen + 1 then
    return nil, "malformed sections" .. (ok and "" or (": " .. tostring(err)))
  end
  return present, raw, summary
end

-- Files ------------------------------------------------------------------

--- opts: fs (adapter, see fs.lua), dir, log (function(level, fmt, ...))
function RegionFile.new(opts)
  assert(opts and opts.fs and opts.dir, "RegionFile.new needs fs and dir")
  local self = setmetatable({
    fs = opts.fs,
    dir = opts.dir:gsub("/+$", ""),
    log = opts.log or function() end,
  }, RegionFile)
  if not self.fs.exists(self.dir) then self.fs.mkdir(self.dir) end
  return self
end

function RegionFile:path(rkey, ext)
  local rx, ry, rz = keys.unpack(rkey)
  return string.format("%s/r.%d.%d.%d.%s", self.dir, rx, ry, rz, ext)
end

local function parseName(name)
  local x, y, z, ext = name:match("^r%.(%-?%d+)%.(%-?%d+)%.(%-?%d+)%.(%a+)$")
  if not x then return nil end
  return keys.pack(tonumber(x), tonumber(y), tonumber(z)), ext
end

--- Moves a bad file out of the way so it is not read again.
function RegionFile:quarantine(rkey, why)
  local dat, bad = self:path(rkey, "dat"), self:path(rkey, "bad")
  self.log("warn", "region file %s is unreadable (%s): renamed to .bad, the region will be scanned again", dat, why)
  if self.fs.exists(bad) then self.fs.remove(bad) end
  self.fs.rename(dat, bad)
end

--- Recovers interrupted writes and lists the regions on disk.
--- Returns a list of { rkey = ..., present = ..., summary = ... }.
function RegionFile:scan()
  local fs = self.fs
  local dats, tmps = {}, {}
  for _, name in ipairs(fs.list(self.dir)) do
    local rkey, ext = parseName(name)
    if rkey and ext == "dat" then dats[rkey] = true
    elseif rkey and ext == "tmp" then tmps[rkey] = true end
  end
  for rkey in pairs(tmps) do
    if dats[rkey] then
      fs.remove(self:path(rkey, "tmp"))
      self.log("warn", "removed an interrupted write: %s", self:path(rkey, "tmp"))
    else
      fs.rename(self:path(rkey, "tmp"), self:path(rkey, "dat"))
      dats[rkey] = true
      self.log("warn", "recovered a write interrupted before the rename: %s", self:path(rkey, "dat"))
    end
  end
  local list = {}
  for rkey in pairs(dats) do
    local path = self:path(rkey, "dat")
    local head = fs.readHead(path, HEAD_READ)
    local present, summary = nil, "unreadable"
    if head then present, summary = parseHeader(head) end
    if not present and head and #head >= HEAD_READ then
      -- header longer than the prefix: read the whole file
      local data = fs.readAll(path)
      if data then present, summary = parseHeader(data) end
    end
    if present then
      list[#list + 1] = { rkey = rkey, present = present, summary = summary }
    else
      self:quarantine(rkey, summary)
    end
  end
  return list
end

--- Reads a region. Returns present, raw, summary; or nil, error (a corrupt
--- file is quarantined).
function RegionFile:read(rkey)
  local data = self.fs.readAll(self:path(rkey, "dat"))
  if not data then return nil, "missing" end
  local present, raw, summary = RegionFile.decode(data)
  if not present then
    self:quarantine(rkey, raw)
    return nil, raw
  end
  return present, raw, summary
end

--- Writes a region atomically. Returns true or nil, error.
function RegionFile:write(rkey, present, raw, summary)
  local fs = self.fs
  local data = RegionFile.encode(present, raw, summary)
  local tmp, dat = self:path(rkey, "tmp"), self:path(rkey, "dat")
  local ok, err = fs.writeAll(tmp, data)
  if not ok then
    if fs.exists(tmp) then fs.remove(tmp) end
    return nil, err or "write failed"
  end
  if fs.exists(dat) then fs.remove(dat) end
  ok, err = fs.rename(tmp, dat)
  if not ok then return nil, err or "rename failed" end
  return true
end

--- Deletes a region file (the region became empty).
function RegionFile:delete(rkey)
  for _, ext in ipairs({ "dat", "tmp" }) do
    local p = self:path(rkey, ext)
    if self.fs.exists(p) then self.fs.remove(p) end
  end
  return true
end

return RegionFile
