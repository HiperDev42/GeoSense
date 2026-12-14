-- geosense/store/disk.lua
-- DiskStore: region files on disk with an LRU cache of regions in RAM
-- (server). put/remove only mark regions dirty; flush() writes them, and a
-- dirty region is written before it leaves RAM. See base.lua for the
-- interface and regionfile.lua for the file format.

local Store = require("geosense.store.base")
local RegionFile = require("geosense.store.regionfile")

local DiskStore = {}

DiskStore.DEFAULT_MAX_REGIONS = 64 -- ~20 KB each on disk, more in RAM

--- opts: dir (required), codec (required), fs (default: OpenOS adapter),
---       maxRegions, minFree, freeMemory, log, onEvict
function DiskStore.new(opts)
  assert(opts and opts.dir, "DiskStore needs a dir")
  local o = {}
  for k, v in pairs(opts) do o[k] = v end
  o.maxRegions = o.maxRegions or DiskStore.DEFAULT_MAX_REGIONS
  o.backend = RegionFile.new({
    fs = opts.fs or require("geosense.store.fs"),
    dir = opts.dir,
    log = opts.log,
  })
  return Store.new(o)
end

return DiskStore
