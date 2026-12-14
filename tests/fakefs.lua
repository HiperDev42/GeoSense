-- In-memory file system with the same interface as geosense/store/fs.lua,
-- plus failure injection to simulate crashes and full disks:
--
--   fs:failNext(op, mode)   op = "writeAll" | "remove" | "rename"
--     mode "crash"   : raise an error BEFORE doing anything (power loss)
--     mode "partial" : (writeAll) write half of the data, then raise
--     mode "fail"    : return nil, "disk full" (the call fails cleanly)
--
-- fs.files[path] = data, so tests can inspect or corrupt files.

local FakeFS = {}
FakeFS.__index = FakeFS

local function dirname(p) return (p:match("^(.*)/[^/]*$")) or "" end
local function basename(p) return (p:match("([^/]*)$")) end

function FakeFS.new()
  local self = setmetatable({ files = {}, dirs = { [""] = true }, failures = {} }, FakeFS)
  -- the store calls fs.op(...) (no self): bind every operation
  for _, op in ipairs({ "exists", "mkdir", "list", "remove", "rename", "readAll", "readHead", "writeAll" }) do
    local m = FakeFS[op]
    self[op] = function(...) return m(self, ...) end
  end
  return self
end

function FakeFS:failNext(op, mode)
  self.failures[op] = mode
end

local function injected(self, op)
  local mode = self.failures[op]
  if mode then self.failures[op] = nil end
  if mode == "crash" then error("CRASH during " .. op, 0) end
  return mode
end

function FakeFS:exists(p) return self.files[p] ~= nil or self.dirs[p] == true end
function FakeFS:mkdir(p) self.dirs[p] = true; return true end

function FakeFS:list(dir)
  local names = {}
  for p in pairs(self.files) do
    if dirname(p) == dir then names[#names + 1] = basename(p) end
  end
  table.sort(names)
  return names
end

function FakeFS:remove(p)
  if injected(self, "remove") == "fail" then return nil, "disk full" end
  self.files[p] = nil
  return true
end

function FakeFS:rename(a, b)
  if injected(self, "rename") == "fail" then return nil, "disk full" end
  if self.files[a] == nil then return nil, "no such file" end
  if self.files[b] ~= nil then return nil, "file exists" end -- like OC
  self.files[b], self.files[a] = self.files[a], nil
  return true
end

function FakeFS:readAll(p) return self.files[p] end
function FakeFS:readHead(p, n)
  local d = self.files[p]
  return d and d:sub(1, n)
end

function FakeFS:writeAll(p, data)
  local mode = injected(self, "writeAll")
  if mode == "fail" then return nil, "disk full" end
  if mode == "partial" then
    self.files[p] = data:sub(1, #data // 2)
    error("CRASH during writeAll", 0)
  end
  self.files[p] = data
  return true
end

return FakeFS
