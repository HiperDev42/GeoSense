-- geosense/store/base.lua
-- Core of the world store: keeps sections, grouped in regions, in RAM with a
-- least-recently-used limit, and optionally backed by region files on disk.
-- MemoryStore (memory.lua) and DiskStore (disk.lua) are thin wrappers.
--
-- The store does not interpret sections. It needs a codec:
--
--   codec.encode(sec) -> string        codec.decode(string) -> sec
--   codec.contrib(sec) -> {field = integer, ...}   (optional)
--   codec.fields = { {"name", "sum" | "min" | "max"}, ... }   (optional)
--
-- `contrib` and `fields` describe the region summary: for each field, the
-- values of the region's sections are combined with sum, min or max. The
-- store always adds `sections` (how many sections the region has). The
-- summary of every known region stays in RAM, even when the region itself
-- is only on disk, so a scheduler can see where to look without loading it.
--
-- Rules for callers (the world):
--   * get returns THE section, not a copy. After changing it, call put.
--   * put always (re)inserts the object, so a section is never lost even if
--     its region was evicted between get and put.
--   * Never keep sections around: always ask the store again.
--   * Summaries returned by summary()/eachRegion() are read-only.
--
-- Without a backend (MemoryStore), an evicted region is forgotten.
-- With a backend (DiskStore), a dirty region is written before eviction, and
-- put/remove only mark regions dirty: flush() writes them.

local keys = require("geosense.store.keys")
local LRU = require("geosense.store.lru")

local Store = {}
Store.__index = Store

local AGG = {
  sum = function(a, b) return a + b end,
  min = math.min,
  max = math.max,
}

local function defaultFreeMemory()
  local ok, computer = pcall(require, "computer")
  if ok and type(computer) == "table" and computer.freeMemory then
    return computer.freeMemory
  end
  return nil
end

--- opts:
---   codec       (required) see above
---   backend     RegionFile-like object, or nil for memory only
---   maxRegions  regions kept in RAM (default: unlimited)
---   minFree     evict while free memory (bytes) is below this (optional)
---   freeMemory  function() -> bytes (default: computer.freeMemory)
---   log         function(level, fmt, ...) (optional)
---   onEvict     function(rkey, forgotten) called after a region leaves RAM
function Store.new(opts)
  assert(opts and opts.codec, "store needs a codec")
  local codec = opts.codec
  assert(type(codec.encode) == "function" and type(codec.decode) == "function",
    "codec needs encode and decode")
  for _, f in ipairs(codec.fields or {}) do
    assert(AGG[f[2]], "unknown aggregation '" .. tostring(f[2]) .. "' for field " .. tostring(f[1]))
    assert(f[1] ~= "sections", "'sections' is a reserved summary field")
  end

  local self = setmetatable({
    codec = codec,
    backend = opts.backend,
    maxRegions = opts.maxRegions or math.huge,
    minFree = opts.minFree,
    freeMemory = opts.freeMemory or defaultFreeMemory(),
    log = opts.log or function() end,
    onEvict = opts.onEvict,
    index = {},   -- rkey -> {present = int64, summary = table|nil, onDisk = bool}
    regions = {}, -- rkey -> {secs = {[j] = sec}, dirty = bool, sumDirty = bool}
    lru = LRU.new(),
    counters = { hits = 0, misses = 0, reads = 0, writes = 0, evictions = 0 },
  }, Store)
  assert(self.maxRegions >= 1, "maxRegions must be at least 1")

  if self.backend then
    for _, e in ipairs(self.backend:scan()) do
      self.index[e.rkey] = { present = e.present, summary = e.summary, onDisk = true }
    end
  end
  return self
end

-- Internals -----------------------------------------------------------------

local function summarize(self, r, present)
  local s = { sections = keys.popcount(present) }
  local fields, contrib = self.codec.fields, self.codec.contrib
  if not fields or not contrib then return s end
  for _, sec in pairs(r.secs) do
    local c = contrib(sec) or {}
    for _, f in ipairs(fields) do
      local name = f[1]
      local v = c[name]
      if v ~= nil then
        local iv = math.tointeger(v)
        if iv == nil then error("summary field '" .. name .. "' must be an integer, got " .. tostring(v)) end
        local cur = s[name]
        s[name] = (cur == nil) and iv or AGG[f[2]](cur, iv)
      end
    end
  end
  return s
end

--- Brings a region into RAM (loading it from disk if needed) and marks it
--- as the most recently used. Returns the region, or nil if it was on disk
--- but could not be read (it is then forgotten).
local function load(self, rkey)
  local r = self.regions[rkey]
  if r then
    self.counters.hits = self.counters.hits + 1
    self.lru:touch(rkey)
    return r
  end
  self.counters.misses = self.counters.misses + 1
  r = { secs = {}, dirty = false, sumDirty = false }
  local e = self.index[rkey]
  if e and e.onDisk and self.backend then
    local present, raw, summary = self.backend:read(rkey)
    if not present then
      self.log("warn", "region %d lost: %s", rkey, tostring(raw))
      self.index[rkey] = nil
      return nil
    end
    for j, bytes in pairs(raw) do r.secs[j] = self.codec.decode(bytes) end
    e.present, e.summary = present, summary
    self.counters.reads = self.counters.reads + 1
  end
  self.regions[rkey] = r
  self.lru:touch(rkey)
  return r
end

--- Writes a region (or deletes its file when it became empty).
--- Returns true on success.
local function writeRegion(self, rkey, r)
  local e = self.index[rkey]
  if not e or e.present == 0 then
    if e and e.onDisk then self.backend:delete(rkey) end
    self.index[rkey] = nil
    r.dirty = false
    return true
  end
  if r.sumDirty then
    e.summary = summarize(self, r, e.present)
    r.sumDirty = false
  end
  local raw = {}
  for j, sec in pairs(r.secs) do raw[j] = self.codec.encode(sec) end
  local ok, err = self.backend:write(rkey, e.present, raw, e.summary)
  if not ok then
    self.log("error", "cannot write region %d: %s", rkey, tostring(err))
    return false
  end
  e.onDisk = true
  r.dirty = false
  self.counters.writes = self.counters.writes + 1
  return true
end

--- Removes a region from RAM. Returns false if it had to stay (write failed).
local function evict(self, rkey)
  local r = self.regions[rkey]
  local forgotten = self.backend == nil
  if self.backend then
    if r.dirty and not writeRegion(self, rkey, r) then return false end
  else
    self.index[rkey] = nil
  end
  self.regions[rkey] = nil
  self.lru:remove(rkey)
  self.counters.evictions = self.counters.evictions + 1
  if self.onEvict then self.onEvict(rkey, forgotten) end
  return true
end

local function lowMemory(self)
  return self.minFree ~= nil and self.freeMemory ~= nil and self.freeMemory() < self.minFree
end

--- Evicts least recently used regions while over the limits. `keep` (the
--- region in use) is never evicted.
local function trim(self, keep)
  while self.lru:size() > 1 do
    local over = self.lru:size() > self.maxRegions
    local low = not over and lowMemory(self)
    if not over and not low then return end
    local old = self.lru:oldest()
    if old == keep or not evict(self, old) then return end
    if low and collectgarbage then pcall(collectgarbage) end
  end
end

local function bit(j) return 1 << j end

-- Public interface ------------------------------------------------------------

--- Section stored under skey, or nil if it was never stored.
function Store:get(skey)
  local rkey, j = keys.region(skey)
  local e = self.index[rkey]
  if not e or e.present & bit(j) == 0 then return nil end
  local r = load(self, rkey)
  if not r then return nil end
  trim(self, rkey)
  return r.secs[j]
end

--- Inserts or updates the section stored under skey.
function Store:put(skey, sec)
  assert(sec ~= nil, "put needs a section")
  local rkey, j = keys.region(skey)
  local e = self.index[rkey]
  local r
  if self.regions[rkey] or (e and e.present ~= 0) then
    r = load(self, rkey)
  end
  if not r then -- new region (or a lost one)
    r = { secs = {}, dirty = false, sumDirty = false }
    self.regions[rkey] = r
    self.lru:touch(rkey)
    self.counters.misses = self.counters.misses + 1
  end
  e = self.index[rkey]
  if not e then
    e = { present = 0, onDisk = false }
    self.index[rkey] = e
  end
  r.secs[j] = sec
  e.present = e.present | bit(j)
  r.dirty, r.sumDirty = true, true
  trim(self, rkey)
end

--- Is there a section under skey? Never loads anything.
function Store:has(skey)
  local rkey, j = keys.region(skey)
  local e = self.index[rkey]
  return e ~= nil and e.present & bit(j) ~= 0
end

--- Forgets the section under skey. Returns true if it existed.
function Store:remove(skey)
  local rkey, j = keys.region(skey)
  local e = self.index[rkey]
  if not e or e.present & bit(j) == 0 then return false end
  local r = load(self, rkey)
  if not r then return false end
  r.secs[j] = nil
  e.present = e.present & ~bit(j)
  r.dirty, r.sumDirty = true, true
  if e.present == 0 and not e.onDisk then
    self.index[rkey] = nil
    self.regions[rkey] = nil
    self.lru:remove(rkey)
  else
    trim(self, rkey)
  end
  return true
end

--- Calls fn(skey, sec) for every stored section that overlaps the block
--- area {x1, y1, z1, x2, y2, z2} (inclusive, any corner order).
function Store:each(area, fn)
  local x1, x2 = math.min(area[1], area[4]), math.max(area[1], area[4])
  local y1, y2 = math.min(area[2], area[5]), math.max(area[2], area[5])
  local z1, z2 = math.min(area[3], area[6]), math.max(area[3], area[6])
  local sx1, sy1, sz1 = x1 // 4, y1 // 4, z1 // 4
  local sx2, sy2, sz2 = x2 // 4, y2 // 4, z2 // 4
  for ry = sy1 // 4, sy2 // 4 do
    for rz = sz1 // 4, sz2 // 4 do
      for rx = sx1 // 4, sx2 // 4 do
        local rkey = keys.pack(rx, ry, rz)
        local e = self.index[rkey]
        local present = e and e.present or 0
        local r
        for j = 0, 63 do
          if present & bit(j) ~= 0 then
            local lx, ly, lz = keys.local3(j)
            local sx, sy, sz = rx * 4 + lx, ry * 4 + ly, rz * 4 + lz
            if sx >= sx1 and sx <= sx2 and sy >= sy1 and sy <= sy2 and sz >= sz1 and sz <= sz2 then
              r = r or load(self, rkey)
              if not r then break end
              local sec = r.secs[j]
              if sec ~= nil then fn(keys.pack(sx, sy, sz), sec) end
            end
          end
        end
        if r then trim(self, rkey) end
      end
    end
  end
end

--- Summary of a region (read-only), or nil if the region has no sections.
function Store:summary(rkey)
  local e = self.index[rkey]
  if not e or e.present == 0 then return nil end
  local r = self.regions[rkey]
  if r and r.sumDirty then
    e.summary = summarize(self, r, e.present)
    r.sumDirty = false
  end
  return e.summary
end

--- Calls fn(rkey, summary) for every known region (in RAM or on disk).
function Store:eachRegion(fn)
  local list = {}
  for rkey in pairs(self.index) do list[#list + 1] = rkey end
  for _, rkey in ipairs(list) do
    local s = self:summary(rkey)
    if s then fn(rkey, s) end
  end
end

--- Writes every dirty region. Returns how many were written or deleted.
function Store:flush()
  if not self.backend then return 0 end
  local n = 0
  for rkey, r in pairs(self.regions) do
    if r.dirty and writeRegion(self, rkey, r) then
      n = n + 1
      if not self.index[rkey] then -- became empty: file deleted
        self.regions[rkey] = nil
        self.lru:remove(rkey)
      end
    end
  end
  return n
end

--- Flushes and releases the RAM. The store must not be used afterwards.
function Store:close()
  local n = self:flush()
  self.regions, self.lru = {}, LRU.new()
  return n
end

function Store:stats()
  local known, sections = 0, 0
  for _, e in pairs(self.index) do
    known = known + 1
    sections = sections + keys.popcount(e.present)
  end
  local c = self.counters
  return {
    regions = self.lru:size(), known = known, sections = sections,
    hits = c.hits, misses = c.misses, reads = c.reads,
    writes = c.writes, evictions = c.evictions,
  }
end

return Store
