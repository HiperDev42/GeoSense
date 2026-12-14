-- geosense/palette.lua
-- World-wide palette of block names: sections store a small id (1..65535)
-- instead of "minecraft:iron_ore". Ids are never reused or renumbered, so
-- an id written in a region file always means the same name.
--
-- Optional file (text): the line "GSP1", then one name per line; line k
-- after the header is id k. A new name is saved at once (they are rare: a
-- few dozen per world), so a region file written later never refers to an
-- id the palette file does not have.
--
-- Writes are atomic like region files: <file>.tmp, remove <file>, rename.

local Palette = {}
Palette.__index = Palette

local MAGIC = "GSP1"
local MAX = 65535

local function parse(data)
  local names = {}
  local first = true
  for line in (data .. "\n"):gmatch("([^\n]*)\n") do
    if first then
      if line ~= MAGIC then return nil, "not a palette file" end
      first = false
    elseif line ~= "" then
      names[#names + 1] = line
    end
  end
  if first then return nil, "empty palette file" end
  return names
end

--- opts (all optional):
---   file  path of the palette file (nil = memory only)
---   fs    file system adapter (default: geosense.store.fs)
---   log   function(level, fmt, ...)
function Palette.new(opts)
  opts = opts or {}
  local self = setmetatable({
    file = opts.file,
    fs = opts.fs,
    log = opts.log or function() end,
    names = {}, -- id -> name
    ids = {},   -- name -> id
  }, Palette)
  if self.file then
    self.fs = self.fs or require("geosense.store.fs")
    self:load()
  end
  return self
end

function Palette:load()
  local fs, file, tmp = self.fs, self.file, self.file .. ".tmp"
  if fs.exists(tmp) then
    if fs.exists(file) then
      fs.remove(tmp) -- interrupted write: the old file is complete
    else
      fs.rename(tmp, file) -- crash between remove and rename
    end
  end
  if not fs.exists(file) then return end
  local names, err = parse(fs.readAll(file) or "")
  if not names then
    self.log("error", "palette %s unreadable: %s", file, err)
    error("palette file " .. file .. " is unreadable: " .. err)
  end
  self.names, self.ids = {}, {}
  for id, name in ipairs(names) do
    self.names[id] = name
    self.ids[name] = id
  end
end

function Palette:save()
  if not self.file then return true end
  local fs, file, tmp = self.fs, self.file, self.file .. ".tmp"
  local parent = file:match("^(.+)/[^/]*$")
  if parent and not fs.exists(parent) then fs.mkdir(parent) end
  local data = MAGIC .. "\n" .. table.concat(self.names, "\n") .. "\n"
  local ok, err = fs.writeAll(tmp, data)
  if not ok then
    if fs.exists(tmp) then fs.remove(tmp) end
    return nil, err or "write failed"
  end
  if fs.exists(file) then fs.remove(file) end
  ok, err = fs.rename(tmp, file)
  if not ok then return nil, err or "rename failed" end
  return true
end

--- Id of name, created (and saved) if new.
function Palette:id(name)
  assert(type(name) == "string" and name ~= "" and not name:find("\n", 1, true),
    "a block name must be a non-empty string without newlines")
  local id = self.ids[name]
  if id then return id end
  id = #self.names + 1
  assert(id <= MAX, "palette is full")
  self.names[id] = name
  self.ids[name] = id
  local ok, err = self:save()
  self.dirty = not ok
  if not ok then
    -- keep the name in memory; sections may still use the id, so it must
    -- reach the file before them: try again on every new name and flush
    self.log("error", "cannot save palette %s: %s", tostring(self.file), tostring(err))
  end
  return id
end

--- Id of name if known, without creating it.
function Palette:find(name)
  return self.ids[name]
end

--- Name of id, or nil.
function Palette:name(id)
  return self.names[id]
end

--- Number of names.
function Palette:size()
  return #self.names
end

--- Saves if an earlier save failed. Returns true when the file is current.
function Palette:flush()
  if not self.dirty then return true end
  local ok, err = self:save()
  if ok then self.dirty = false end
  return ok, err
end

return Palette
