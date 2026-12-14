-- geosense/store/fs.lua
-- File system adapter for OpenOS. The store only talks to the disk through
-- these functions, so tests can replace them with an in-memory fake.
--
--   exists(path) -> bool          mkdir(path) -> bool
--   list(dir) -> {names}          (files only, no directories)
--   remove(path) -> bool          rename(from, to) -> bool | nil, err
--   readAll(path) -> data | nil   readHead(path, n) -> first n bytes | nil
--   writeAll(path, data) -> true | nil, err

local filesystem = require("filesystem")

local fs = {}

function fs.exists(path)
  return filesystem.exists(path)
end

function fs.mkdir(path)
  return filesystem.makeDirectory(path)
end

function fs.list(dir)
  local names = {}
  local it = filesystem.list(dir)
  if not it then return names end
  for name in it do
    if name:sub(-1) ~= "/" then names[#names + 1] = name end
  end
  return names
end

function fs.remove(path)
  return filesystem.remove(path)
end

function fs.rename(from, to)
  return filesystem.rename(from, to)
end

local function read(path, n)
  local f = io.open(path, "rb")
  if not f then return nil end
  local data = f:read(n)
  f:close()
  return data or ""
end

function fs.readAll(path)
  return read(path, "*a")
end

function fs.readHead(path, n)
  return read(path, n)
end

function fs.writeAll(path, data)
  local f, err = io.open(path, "wb")
  if not f then return nil, err end
  local ok, werr = f:write(data)
  f:close()
  if not ok then return nil, werr end
  return true
end

return fs
