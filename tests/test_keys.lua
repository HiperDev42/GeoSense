local T = require("t")
local keys = require("geosense.store.keys")

T.test("keys: pack/unpack ida e volta, inclusive extremos e negativos", function()
  local cases = {
    { 0, 0, 0 }, { 1, -1, -1 }, { -8388608, -32768, -8388608 }, { 8388607, 32767, 8388607 },
    { 7499999, 79, -7500000 }, { -3, 5, 12 },
  }
  for _, c in ipairs(cases) do
    local x, y, z = keys.unpack(keys.pack(c[1], c[2], c[3]))
    T.eq(x, c[1], "x"); T.eq(y, c[2], "y"); T.eq(z, c[3], "z")
  end
end)

T.test("keys: chaves diferentes para coordenadas diferentes", function()
  local seen = {}
  for x = -3, 3 do for y = -3, 3 do for z = -3, 3 do
    local k = keys.pack(x, y, z)
    T.ok(not seen[k], "colisão em " .. x .. "," .. y .. "," .. z)
    seen[k] = true
  end end end
end)

T.test("keys: fora da faixa e não-inteiros dão erro", function()
  T.raises(function() keys.pack(8388608, 0, 0) end, "out of range")
  T.raises(function() keys.pack(0, 32768, 0) end, "out of range")
  T.raises(function() keys.pack(0.5, 0, 0) end, "must be an integer")
  T.eq(keys.pack(13.0, 2.0, 7.0), keys.pack(13, 2, 7), "float inteiro é aceito")
end)

T.test("keys: exemplo do plano (13, -42, 7) -> bloco 45", function()
  local skey, i = keys.fromBlock(13, -42, 7)
  T.eq(i, 45)
  local sx, sy, sz = keys.unpack(skey)
  T.eq(sx, 3); T.eq(sy, -11); T.eq(sz, 1)
end)

T.test("keys: bloco -1 fica na seção -1, posição local 3", function()
  local skey, i = keys.fromBlock(-1, -1, -1)
  T.eq(i, 3 + 4 * 3 + 16 * 3)
  local sx, sy, sz = keys.unpack(skey)
  T.eq(sx, -1); T.eq(sy, -1); T.eq(sz, -1)
end)

T.test("keys: index e local3 são inversos (ordem xzy)", function()
  for i = 0, 63 do
    local a, b, c = keys.local3(i)
    T.eq(keys.index(a, b, c), i)
  end
  T.eq(keys.index(1, 0, 0), 1, "x é o mais rápido")
  T.eq(keys.index(0, 0, 1), 4, "depois z")
  T.eq(keys.index(0, 1, 0), 16, "depois y")
end)

T.test("keys: region e section são inversos, inclusive negativos", function()
  for sx = -5, 5 do for sy = -5, 5 do for sz = -5, 5 do
    local skey = keys.pack(sx, sy, sz)
    local rkey, j = keys.region(skey)
    T.ok(j >= 0 and j <= 63)
    T.eq(keys.section(rkey, j), skey)
  end end end
end)

T.test("keys: popcount", function()
  T.eq(keys.popcount(0), 0)
  T.eq(keys.popcount(0xFFFF000000000000), 16)
  T.eq(keys.popcount(math.mininteger), 1)
  T.eq(keys.popcount(-1), 64)
end)
