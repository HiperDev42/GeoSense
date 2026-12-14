-- geominer/log.lua
-- Logging to the screen and to a file, plus telemetry over a Modem or
-- Linked Card (when present).

local computer = require("computer")
local component = require("component")
local filesystem = require("filesystem")
local serialization = require("serialization")

local log = {}

local cfg, caps
local lastStatus = -math.huge

function log.init(c, k)
  cfg, caps = c, k
end

local function appendFile(line)
  local path = cfg and cfg.log.file
  if not path then return end
  local dir = filesystem.path(path)
  if dir and dir ~= "" and not filesystem.exists(dir) then
    filesystem.makeDirectory(dir)
  end
  if filesystem.exists(path) and filesystem.size(path) > cfg.log.maxSize then
    local old = path .. ".old"
    if filesystem.exists(old) then filesystem.remove(old) end
    filesystem.rename(path, old)
  end
  local f = io.open(path, "a")
  if f then
    f:write(line, "\n")
    f:close()
  end
end

local function write(level, fmt, ...)
  local msg = select("#", ...) > 0 and string.format(fmt, ...) or tostring(fmt)
  local line = string.format("[%7.1f] %s %s", computer.uptime(), level, msg)
  if not cfg or cfg.log.echo then
    print(line)
  end
  if cfg then appendFile(line) end
  return msg
end

function log.info(fmt, ...) return write("  ", fmt, ...) end
function log.warn(fmt, ...) return write("!!", fmt, ...) end
function log.error(fmt, ...)
  local msg = write("XX", fmt, ...)
  log.send({ event = "error", message = msg }, true)
  return msg
end

--- Sends a telemetry message (if a modem or linked card is installed).
--- Regular status messages are rate limited; pass force = true for events.
function log.send(tbl, force)
  if not cfg or not cfg.telemetry.enabled or not caps then return end
  local now = computer.uptime()
  if not force and now - lastStatus < cfg.telemetry.interval then return end
  lastStatus = now
  local payload = serialization.serialize(tbl)
  if caps.tunnel then
    pcall(component.tunnel.send, "geominer", payload)
  end
  if caps.modem then
    pcall(component.modem.broadcast, cfg.telemetry.port, "geominer", payload)
  end
end

return log
