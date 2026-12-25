local helpers = dofile("tests/helpers.lua")
local json = require("discourse-graphs.utils.json")

local eq = MiniTest.expect.equality
local T = MiniTest.new_set({ hooks = { post_case = helpers.cleanup } })

local DATA_FILE = helpers.FIXTURE_WORKSPACE .. "/.discourse-graphs/data.json"
local RELATIONS_FILE = helpers.FIXTURE_WORKSPACE
  .. "/.discourse-graphs/relations.json"

local NUMBERS_FILE = helpers.ROOT .. "/tests/fixtures/json/numbers.txt"
local MIN_NUMBER_PAIRS = 400
local SIGN_BIT = 0x800
local EXPONENT_BIAS = 1023
local MANTISSA_SCALE = 2 ^ 52

local toDouble = function(bits)
  local head = tonumber(bits:sub(1, 3), 16)
  local mantissa = tonumber(bits:sub(4), 16) / MANTISSA_SCALE
  local sign = head >= SIGN_BIT and -1 or 1
  local exponent = head % SIGN_BIT
  if exponent == 0 then
    return sign * math.ldexp(mantissa, 1 - EXPONENT_BIAS)
  end
  return sign * math.ldexp(1 + mantissa, exponent - EXPONENT_BIAS)
end

local roundTrip = function(text, indent)
  return json.encode(assert(json.decode(text)), indent)
end

T["json: data.json written back is the same bytes"] = function()
  local content = helpers.readFile(DATA_FILE)
  eq(roundTrip(content, 2), content)
end

T["json: relations.json written back is the same bytes"] = function()
  local content = helpers.readFile(RELATIONS_FILE)
  eq(roundTrip(content, 2), content)
end

T["json: a tab indent writes what the canvas block holds"] = function()
  local content = '{\n\t"meta": {\n\t\t"uuid": "a"\n\t},\n\t"raw": []\n}'
  eq(roundTrip(content, "\t"), content)
end

T["json: a key deleted and set again moves to the end"] = function()
  local object = assert(json.decode('{"a":1,"b":2,"c":3}'))
  object.a = nil
  object.a = 4
  object.b = 5
  eq(json.encode(object), '{"b":5,"c":3,"a":4}')
end

T["json: a reserved key keeps its place on its first value only"] = function()
  local object = json.object({ b = 1 }, { "a", "b" })
  object.c = 3
  object.a = 2
  eq(json.encode(object), '{"a":2,"b":1,"c":3}')
  object.a = nil
  object.a = 2
  eq(json.encode(object), '{"b":1,"c":3,"a":2}')
end

T["json: without an indent the output is compact"] = function()
  eq(roundTrip('{ "a" : [ 1 , { "b" : null } ] }'), '{"a":[1,{"b":null}]}')
end

T["json: an empty array and an empty object stay apart"] = function()
  eq(roundTrip('{"list":[],"map":{}}'), '{"list":[],"map":{}}')
  eq(json.encode({}), "[]")
  eq(json.encode(json.object({})), "{}")
  eq(json.encode(vim.empty_dict()), "{}")
end

T["json: a timestamp stays an integer"] = function()
  eq(json.encode({ 1775758395954 }), "[1775758395954]")
  eq(roundTrip("[1775758395954,-7,0,-0]"), "[1775758395954,-7,0,0]")
end

T["json: numbers are written the way JavaScript writes them"] = function()
  local source = "[1e21,1.5e-7,123456789012345680000,0.30000000000000004,"
    .. "-12.5,1e-7,123456.789,0.000001,1.0,2.50,1E3,5e-324]"
  local wanted = "[1e+21,1.5e-7,123456789012345680000,0.30000000000000004,"
    .. "-12.5,1e-7,123456.789,0.000001,1,2.5,1000,5e-324]"
  eq(roundTrip(source), wanted)
  eq(json.encode({ 0 / 0, math.huge }), "[null,null]")
end

T["json: every double is written with the digits Node writes"] = function()
  local differences = {}
  local count = 0
  for line in io.lines(NUMBERS_FILE) do
    local bits, wanted = line:match("^(%x+) (%S+)$")
    count = count + 1
    local got = json.encode(toDouble(bits))
    local reread = json.encode(assert(json.decode(wanted)))
    if got ~= wanted or reread ~= wanted then
      table.insert(differences, { bits, wanted, got, reread })
    end
  end
  eq(differences, {})
  eq(count >= MIN_NUMBER_PAIRS, true)
end

T["json: strings are escaped the way JavaScript escapes them"] = function()
  local source =
    [==["a\"b\\c\/d\n\t\r\b\f\u0001\u007f\u00e9\u2028\ud83d\ude00"]==]
  local wanted = '"a\\"b\\\\c/d\\n\\t\\r\\b\\f\\u0001\127\195\169'
    .. '\226\128\168\240\159\152\128"'
  eq(roundTrip(source), wanted)
  eq(roundTrip([==["\ud800 alone"]==]), [==["\ud800 alone"]==])
end

T["json: keys keep the order of the file"] = function()
  local text = '{"zeta":1,"alpha":2,"mid":{"b":1,"a":2}}'
  local value = assert(json.decode(text))
  eq(json.keys(value), { "zeta", "alpha", "mid" })
  eq(json.encode(value), text)
end

T["json: integer keys come first in numeric order"] = function()
  eq(
    roundTrip('{"b":1,"12":"Ada","3":"Grace"}'),
    '{"3":"Grace","12":"Ada","b":1}'
  )
end

T["json: a new key goes last and a removed key is not written"] = function()
  local value = assert(json.decode('{"a":1,"b":2,"c":3}'))
  value.d = 4
  value.b = nil
  eq(json.encode(value), '{"a":1,"c":3,"d":4}')
end

T["json: object fixes the order of a new table"] = function()
  local relation = json.object(
    { created = 1, id = "x", type = "t", extra = true },
    { "id", "type", "source", "created" }
  )
  eq(json.encode(relation), '{"id":"x","type":"t","created":1,"extra":true}')
  relation.source = "s"
  eq(
    json.encode(relation),
    '{"id":"x","type":"t","source":"s","created":1,"extra":true}'
  )
end

T["json: an unknown key survives a change next to it"] = function()
  local data = assert(json.decode(helpers.readFile(RELATIONS_FILE)))
  data.relations["019d7373-0a10-7c22-b1aa-2f4e6d8c0b13"].tentative = true
  local wanted = '"author": "9f8e7d6c5b4a3921",\n      "tentative": true'
  eq(json.encode(data, 2):find(wanted, 1, true) ~= nil, true)
end

T["json: copy keeps the order and shares nothing"] = function()
  local text = '{"z":[1,{"y":1,"x":2}],"a":{}}'
  local value = assert(json.decode(text))
  local copied = json.copy(value)
  copied.z[2].w = 3
  eq(json.encode(value), text)
  eq(json.encode(copied), '{"z":[1,{"y":1,"x":2,"w":3}],"a":{}}')
end

T["json: null is vim.NIL in both directions"] = function()
  local value = assert(json.decode('{"a":null,"b":[null]}'))
  eq(value.a, vim.NIL)
  eq(json.encode(value), '{"a":null,"b":[null]}')
end

T["json: malformed input is an error with a code, never a value"] = function()
  local samples = {
    "",
    "{",
    '{"a":1,}',
    "[1,]",
    '{"a" 1}',
    "01",
    "1.",
    "-",
    '"unterminated',
    '"bad \\x escape"',
    "nul",
    "{} trailing",
    "[1 2]",
  }
  for _, sample in ipairs(samples) do
    local value, err = json.decode(sample)
    eq(value, nil)
    eq(err.code, "malformedJson")
  end
end

T["json: a value that cannot be JSON raises"] = function()
  MiniTest.expect.error(function()
    json.encode({ fn = print })
  end)
  MiniTest.expect.error(function()
    json.encode({ 1, 2, key = "mixed" })
  end)
end

return T
