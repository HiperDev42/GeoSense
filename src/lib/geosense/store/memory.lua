-- geosense/store/memory.lua
-- MemoryStore: sections only in RAM. With maxRegions/minFree it works as a
-- cache whose evicted regions are forgotten (robot); without limits it keeps
-- everything (tests). See base.lua for the interface.

local Store = require("geosense.store.base")

local MemoryStore = {}

--- opts: codec (required), maxRegions, minFree, freeMemory, log, onEvict
function MemoryStore.new(opts)
  local o = {}
  for k, v in pairs(opts or {}) do o[k] = v end
  o.backend = nil
  return Store.new(o)
end

return MemoryStore
