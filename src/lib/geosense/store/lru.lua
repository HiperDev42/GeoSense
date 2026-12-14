-- geosense/store/lru.lua
-- Least-recently-used order of keys: a doubly linked list kept in two
-- tables (prev/next), so touch, remove and "oldest" are all O(1).

local LRU = {}
LRU.__index = LRU

local HEAD = {} -- sentinel: next[HEAD] = most recent, prev[HEAD] = oldest

function LRU.new()
  local self = setmetatable({ prev = {}, next = {}, n = 0 }, LRU)
  self.prev[HEAD], self.next[HEAD] = HEAD, HEAD
  return self
end

function LRU:contains(k)
  return self.next[k] ~= nil
end

function LRU:remove(k)
  local p, n = self.prev[k], self.next[k]
  if n == nil then return end
  self.next[p], self.prev[n] = n, p
  self.prev[k], self.next[k] = nil, nil
  self.n = self.n - 1
end

--- Marks k as the most recently used (inserting it if needed).
function LRU:touch(k)
  self:remove(k)
  local first = self.next[HEAD]
  self.next[HEAD], self.prev[first] = k, k
  self.prev[k], self.next[k] = HEAD, first
  self.n = self.n + 1
end

--- The least recently used key, or nil if empty.
function LRU:oldest()
  local k = self.prev[HEAD]
  if k == HEAD then return nil end
  return k
end

function LRU:size()
  return self.n
end

return LRU
