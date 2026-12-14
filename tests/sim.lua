-- Simulated world and geolyzer for tests.
--
--   local sim = Sim.new({ seed = 1, noise = 2, base = function(x, y, z) return h end })
--   sim:set(x, y, z, h)              place a block (0 = air, 100 = fluid)
--   sim:scan(gx, gy, gz, x, z, y, w, d, h)   like geolyzer.scan, from a
--                                    geolyzer at (gx, gy, gz); relative box
--   sim:observe(world, gx, gy, gz, x, y, z, sx, sy, sz, opts)
--                                    scans an absolute box and feeds world
--
-- Readings follow the OpenComputers model: air reads exactly 0, anything
-- else reads hardness + u * noise * d / 33 with u uniform in [-1, 1).
-- The random generator is local and seeded, so tests are repeatable.

local Sim = {}
Sim.__index = Sim

function Sim.new(opts)
  opts = opts or {}
  return setmetatable({
    noise = opts.noise or 2,
    base = opts.base or function(_, y) return y < 0 and 1.5 or 0 end,
    blocks = {},
    state = (opts.seed or 1) * 2654435761 + 1,
    scans = 0,
  }, Sim)
end

local function key(x, y, z) return x .. "," .. y .. "," .. z end

function Sim:set(x, y, z, h) self.blocks[key(x, y, z)] = h end

function Sim:hardness(x, y, z)
  local h = self.blocks[key(x, y, z)]
  if h == nil then h = self.base(x, y, z) end
  return h
end

--- Uniform in [-1, 1).
function Sim:rand()
  self.state = self.state * 6364136223846793005 + 1442695040888963407
  return ((self.state >> 11) / (1 << 53)) * 2 - 1
end

--- Like geolyzer.scan(x, z, y, w, d, h): box relative to the geolyzer,
--- result in xzy order (x fastest, then z, then y).
function Sim:scan(gx, gy, gz, x, z, y, w, d, h)
  assert(w * d * h <= 64, "geolyzer scans at most 64 blocks")
  self.scans = self.scans + 1
  local r, n = {}, 0
  for dy = 0, h - 1 do
    for dz = 0, d - 1 do
      for dx = 0, w - 1 do
        local rx, ry, rz = x + dx, y + dy, z + dz
        local hd = self:hardness(gx + rx, gy + ry, gz + rz)
        local dist = math.sqrt(rx * rx + ry * ry + rz * rz)
        n = n + 1
        if hd == 0 then r[n] = 0 else r[n] = hd + self:rand() * self.noise * dist / 33 end
      end
    end
  end
  r.n = n
  return r
end

--- Scans the absolute box (lowest corner x, y, z, size sx, sy, sz) from the
--- geolyzer at (gx, gy, gz) and feeds world. Returns world:observe's totals.
function Sim:observe(world, gx, gy, gz, x, y, z, sx, sy, sz, opts)
  local data = self:scan(gx, gy, gz, x - gx, z - gz, y - gy, sx, sz, sy)
  return world:observe({ x = x, y = y, z = z, sx = sx, sy = sy, sz = sz }, data, gx, gy, gz, opts)
end

--- Scans the whole section that contains block (x, y, z).
function Sim:observeSection(world, gx, gy, gz, x, y, z, opts)
  return self:observe(world, gx, gy, gz, (x // 4) * 4, (y // 4) * 4, (z // 4) * 4, 4, 4, 4, opts)
end

return Sim
