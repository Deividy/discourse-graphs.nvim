local errors = require("discourse-graphs.utils.errors")

local M = {}

local OBJECT_TYPE = "object"
local MAX_ARRAY_INDEX = 4294967294
local MAX_SAFE_INTEGER = 9007199254740991
local MAX_SHORTEST_PRECISION = 16
local EXACT_PRECISION = 40
local MAX_DECIMAL_POINT_POSITION = 21
local MIN_DECIMAL_POINT_POSITION = -6
local BYTE_ORDER_MARK = "\239\187\191"
local CONTROL_OR_QUOTE_OR_BACKSLASH = '["\\%z\1-\31]'
local LONE_SURROGATE_BYTES = "\237([\160-\191])([\128-\191])"

local ESCAPES = {
  ['"'] = '\\"',
  ["\\"] = "\\\\",
  ["\b"] = "\\b",
  ["\f"] = "\\f",
  ["\n"] = "\\n",
  ["\r"] = "\\r",
  ["\t"] = "\\t",
}

local UNESCAPES = {
  ['"'] = '"',
  ["\\"] = "\\",
  ["/"] = "/",
  b = "\b",
  f = "\f",
  n = "\n",
  r = "\r",
  t = "\t",
}

local LITERALS = {
  { text = "true", value = true },
  { text = "false", value = false },
  { text = "null", value = vim.NIL },
}

local removeItem = function(list, item)
  for index, candidate in ipairs(list) do
    if candidate == item then
      table.remove(list, index)
      return
    end
  end
end

local makeObjectMeta = function(keys, reservedKeys)
  reservedKeys = reservedKeys or {}
  return {
    __jsontype = OBJECT_TYPE,
    __keys = keys,
    __newindex = function(object, key, value)
      if value == nil then
        return
      end
      rawset(object, key, value)
      if type(key) ~= "string" then
        return
      end
      if reservedKeys[key] then
        reservedKeys[key] = nil
        return
      end
      removeItem(keys, key)
      table.insert(keys, key)
    end,
  }
end

local toArrayIndex = function(key)
  if not key:match("^[1-9]%d*$") and key ~= "0" then
    return nil
  end
  local index = tonumber(key)
  if index > MAX_ARRAY_INDEX then
    return nil
  end
  return index
end

local toJavaScriptKeyOrder = function(keys)
  local indexKeys = {}
  local nameKeys = {}
  for _, key in ipairs(keys) do
    if toArrayIndex(key) then
      table.insert(indexKeys, key)
    else
      table.insert(nameKeys, key)
    end
  end
  table.sort(indexKeys, function(left, right)
    return tonumber(left) < tonumber(right)
  end)
  return vim.list_extend(indexKeys, nameKeys)
end

local isMarkedObject = function(value)
  local meta = getmetatable(value)
  if meta == nil then
    return false
  end
  return meta.__jsontype == OBJECT_TYPE
    or meta == getmetatable(vim.empty_dict())
end

local listKeys = function(object, preferredKeys)
  local keys = {}
  local isListed = {}
  for _, key in ipairs(preferredKeys) do
    if not isListed[key] then
      table.insert(keys, key)
      isListed[key] = true
    end
  end

  local unlisted = {}
  for key in pairs(object) do
    if type(key) == "string" and not isListed[key] then
      table.insert(unlisted, key)
    end
  end
  table.sort(unlisted)

  return vim.list_extend(keys, unlisted)
end

local listPresentKeys = function(object, preferredKeys)
  return vim.tbl_filter(function(key)
    return rawget(object, key) ~= nil
  end, listKeys(object, preferredKeys))
end

---@generic T: table
---@param object? T
---@param keys? string[]
---@return T
function M.object(object, keys)
  object = object or {}
  local listedKeys = listKeys(object, keys or {})
  local reservedKeys = {}
  for _, key in ipairs(listedKeys) do
    reservedKeys[key] = object[key] == nil or nil
  end
  return setmetatable(object, makeObjectMeta(listedKeys, reservedKeys))
end

---@param value unknown
---@return boolean
function M.isObject(value)
  if type(value) ~= "table" then
    return false
  end
  if isMarkedObject(value) then
    return true
  end
  return next(value) ~= nil and not vim.islist(value)
end

---@param object table
---@return string[]
function M.keys(object)
  local meta = getmetatable(object)
  local insertionOrder = meta and meta.__keys or {}
  return toJavaScriptKeyOrder(listPresentKeys(object, insertionOrder))
end

---@generic T
---@param value T
---@return T
function M.copy(value)
  if type(value) ~= "table" then
    return value
  end
  if not M.isObject(value) then
    local list = {}
    for index, item in ipairs(value) do
      list[index] = M.copy(item)
    end
    return list
  end

  local keys = M.keys(value)
  local object = {}
  for _, key in ipairs(keys) do
    object[key] = M.copy(value[key])
  end
  return setmetatable(object, makeObjectMeta(keys))
end

local toUtf8 = function(codePoint)
  if codePoint < 0x80 then
    return string.char(codePoint)
  end
  if codePoint < 0x800 then
    return string.char(
      0xC0 + math.floor(codePoint / 0x40),
      0x80 + codePoint % 0x40
    )
  end
  if codePoint < 0x10000 then
    return string.char(
      0xE0 + math.floor(codePoint / 0x1000),
      0x80 + math.floor(codePoint / 0x40) % 0x40,
      0x80 + codePoint % 0x40
    )
  end
  return string.char(
    0xF0 + math.floor(codePoint / 0x40000),
    0x80 + math.floor(codePoint / 0x1000) % 0x40,
    0x80 + math.floor(codePoint / 0x40) % 0x40,
    0x80 + codePoint % 0x40
  )
end

local makeSyntaxError = function(text, position)
  local found = position > #text and "end of JSON input"
    or string.format("token %s", text:sub(position, position))
  return errors.new(
    "malformedJson",
    string.format("Unexpected %s in JSON at position %d", found, position - 1)
  )
end

local fail = function(text, position)
  error(makeSyntaxError(text, position), 0)
end

local skipWhitespace = function(text, position)
  return text:find("[^ \t\r\n]", position) or #text + 1
end

local decodeUnicodeEscape = function(text, position)
  local hex = text:match("^%x%x%x%x", position + 2)
  if not hex then
    fail(text, position)
  end
  local codePoint = tonumber(hex, 16)
  local nextPosition = position + 6

  local isHighSurrogate = codePoint >= 0xD800 and codePoint <= 0xDBFF
  if not isHighSurrogate then
    return toUtf8(codePoint), nextPosition
  end

  local lowHex = text:match("^\\u(%x%x%x%x)", nextPosition)
  local low = lowHex and tonumber(lowHex, 16)
  if not low or low < 0xDC00 or low > 0xDFFF then
    return toUtf8(codePoint), nextPosition
  end
  return toUtf8(0x10000 + (codePoint - 0xD800) * 0x400 + (low - 0xDC00)),
    nextPosition + 6
end

local decodeString = function(text, position)
  local parts = {}
  local cursor = position + 1
  while true do
    local stop = text:find(CONTROL_OR_QUOTE_OR_BACKSLASH, cursor)
    if not stop then
      fail(text, #text + 1)
    end
    table.insert(parts, text:sub(cursor, stop - 1))

    local char = text:sub(stop, stop)
    if char == '"' then
      return table.concat(parts), stop + 1
    end
    if char ~= "\\" then
      fail(text, stop)
    end

    local escaped = text:sub(stop + 1, stop + 1)
    if escaped == "u" then
      local decoded, nextPosition = decodeUnicodeEscape(text, stop)
      table.insert(parts, decoded)
      cursor = nextPosition
    elseif UNESCAPES[escaped] then
      table.insert(parts, UNESCAPES[escaped])
      cursor = stop + 2
    else
      fail(text, stop + 1)
    end
  end
end

local decodeNumber = function(text, position)
  local integer = text:match("^-?%d+", position)
  if not integer then
    fail(text, position + 1)
  end
  local leadingZero = integer:match("^-?0")
  if leadingZero and #integer > #leadingZero then
    fail(text, position + #leadingZero)
  end

  local cursor = position + #integer
  local fraction = text:match("^%.%d+", cursor)
  if not fraction and text:sub(cursor, cursor) == "." then
    fail(text, cursor + 1)
  end
  cursor = cursor + #(fraction or "")

  local exponent = text:match("^[eE][+-]?%d+", cursor)
  if not exponent and text:match("^[eE]", cursor) then
    fail(text, cursor + 1)
  end
  cursor = cursor + #(exponent or "")

  return tonumber(text:sub(position, cursor - 1)), cursor
end

local decodeValue

local decodeArray = function(text, position)
  local list = {}
  local cursor = skipWhitespace(text, position + 1)
  if text:sub(cursor, cursor) == "]" then
    return list, cursor + 1
  end

  while true do
    local value
    value, cursor = decodeValue(text, cursor)
    table.insert(list, value)

    cursor = skipWhitespace(text, cursor)
    local char = text:sub(cursor, cursor)
    if char == "]" then
      return list, cursor + 1
    end
    if char ~= "," then
      fail(text, cursor)
    end
    cursor = skipWhitespace(text, cursor + 1)
  end
end

local decodeObject = function(text, position)
  local object = {}
  local keys = {}
  local cursor = skipWhitespace(text, position + 1)
  if text:sub(cursor, cursor) == "}" then
    return setmetatable(object, makeObjectMeta(keys)), cursor + 1
  end

  while true do
    if text:sub(cursor, cursor) ~= '"' then
      fail(text, cursor)
    end
    local key
    key, cursor = decodeString(text, cursor)

    cursor = skipWhitespace(text, cursor)
    if text:sub(cursor, cursor) ~= ":" then
      fail(text, cursor)
    end

    local value
    value, cursor = decodeValue(text, skipWhitespace(text, cursor + 1))
    if object[key] == nil then
      table.insert(keys, key)
    end
    object[key] = value

    cursor = skipWhitespace(text, cursor)
    local char = text:sub(cursor, cursor)
    if char == "}" then
      return setmetatable(object, makeObjectMeta(toJavaScriptKeyOrder(keys))),
        cursor + 1
    end
    if char ~= "," then
      fail(text, cursor)
    end
    cursor = skipWhitespace(text, cursor + 1)
  end
end

decodeValue = function(text, position)
  local char = text:sub(position, position)
  if char == "{" then
    return decodeObject(text, position)
  end
  if char == "[" then
    return decodeArray(text, position)
  end
  if char == '"' then
    return decodeString(text, position)
  end
  if char == "-" or char:match("%d") then
    return decodeNumber(text, position)
  end
  for _, literal in ipairs(LITERALS) do
    if text:sub(position, position + #literal.text - 1) == literal.text then
      return literal.value, position + #literal.text
    end
  end
  fail(text, position)
end

---@param text string
---@return unknown?
---@return DgError?
function M.decode(text)
  if type(text) ~= "string" then
    return nil, errors.new("malformedJson", "JSON input is not a string")
  end
  if text:sub(1, #BYTE_ORDER_MARK) == BYTE_ORDER_MARK then
    text = text:sub(#BYTE_ORDER_MARK + 1)
  end

  local ok, value, cursor = pcall(decodeValue, text, skipWhitespace(text, 1))
  if not ok and errors.is(value) then
    return nil, value
  end
  if not ok then
    error(value, 0)
  end

  local rest = skipWhitespace(text, cursor)
  if rest <= #text then
    return nil, makeSyntaxError(text, rest)
  end
  return value, nil
end

local escapeLoneSurrogate = function(middle, low)
  local codePoint = 0xD000 + (middle:byte() - 0x80) * 0x40 + (low:byte() - 0x80)
  return string.format("\\u%04x", codePoint)
end

local escapeString = function(text)
  local escaped = text:gsub(CONTROL_OR_QUOTE_OR_BACKSLASH, function(char)
    return ESCAPES[char] or string.format("\\u%04x", char:byte())
  end)
  escaped = escaped:gsub(LONE_SURROGATE_BYTES, escapeLoneSurrogate)
  return '"' .. escaped .. '"'
end

local toDigits = function(absolute, precision)
  local text = string.format("%." .. precision .. "e", absolute)
  local mantissa, exponent = text:match("^(.-)e([+-]%d+)$")
  return (mantissa:gsub("%.", "")), tonumber(exponent)
end

local toNumber = function(digits, exponent)
  return tonumber(
    string.format("%s.%se%d", digits:sub(1, 1), digits:sub(2), exponent)
  )
end

local roundTieToEven = function(exactDigits, count)
  local kept = exactDigits:sub(1, count)
  local isTie = exactDigits:sub(count + 1):match("^50*$") ~= nil
  if not isTie or kept:match("^9+$") then
    return nil
  end
  if kept:byte(-1) % 2 == 0 then
    return kept
  end
  local head, digit, nines = kept:match("^(.-)([0-8])(9*)$")
  return head .. (digit + 1) .. string.rep("0", #nines)
end

local findShortestDigits = function(absolute)
  local exactDigits, exactExponent = toDigits(absolute, EXACT_PRECISION)
  for precision = 0, MAX_SHORTEST_PRECISION do
    local digits, exponent = toDigits(absolute, precision)
    if toNumber(digits, exponent) == absolute then
      local even = exponent == exactExponent
        and roundTieToEven(exactDigits, precision + 1)
      local trimmed = (even or digits):gsub("0+$", "")
      return trimmed, exponent + 1
    end
  end
end

local toJavaScriptNumber = function(value)
  if value ~= value or value == math.huge or value == -math.huge then
    return "null"
  end
  if value == 0 then
    return "0"
  end
  if value == math.floor(value) and math.abs(value) <= MAX_SAFE_INTEGER then
    return string.format("%d", value)
  end

  local sign = value < 0 and "-" or ""
  local digits, pointPosition = findShortestDigits(math.abs(value))
  local count = #digits
  local isDecimal = pointPosition <= MAX_DECIMAL_POINT_POSITION

  if count <= pointPosition and isDecimal then
    return sign .. digits .. string.rep("0", pointPosition - count)
  end
  if 0 < pointPosition and isDecimal then
    return sign
      .. digits:sub(1, pointPosition)
      .. "."
      .. digits:sub(pointPosition + 1)
  end
  if MIN_DECIMAL_POINT_POSITION < pointPosition and pointPosition <= 0 then
    return sign .. "0." .. string.rep("0", -pointPosition) .. digits
  end

  local exponent = pointPosition - 1
  local exponentText = (exponent < 0 and "-" or "+") .. math.abs(exponent)
  local fraction = count > 1 and "." .. digits:sub(2) or ""
  return sign .. digits:sub(1, 1) .. fraction .. "e" .. exponentText
end

local encodeValue

local joinItems = function(items, brackets, gap, indent)
  if #items == 0 then
    return brackets[1] .. brackets[2]
  end
  if gap == "" then
    return brackets[1] .. table.concat(items, ",") .. brackets[2]
  end
  local inner = indent .. gap
  return brackets[1]
    .. "\n"
    .. inner
    .. table.concat(items, ",\n" .. inner)
    .. "\n"
    .. indent
    .. brackets[2]
end

local encodeArray = function(value, gap, indent)
  local items = {}
  for _, item in ipairs(value) do
    table.insert(items, encodeValue(item, gap, indent .. gap))
  end
  return joinItems(items, { "[", "]" }, gap, indent)
end

local encodeObject = function(value, gap, indent)
  for key in pairs(value) do
    if type(key) ~= "string" then
      error("Cannot encode a table with mixed or sparse keys as JSON", 0)
    end
  end
  local separator = gap == "" and ":" or ": "
  local items = {}
  for _, key in ipairs(M.keys(value)) do
    local encoded = encodeValue(value[key], gap, indent .. gap)
    table.insert(items, escapeString(key) .. separator .. encoded)
  end
  return joinItems(items, { "{", "}" }, gap, indent)
end

encodeValue = function(value, gap, indent)
  if value == vim.NIL or value == nil then
    return "null"
  end

  local kind = type(value)
  if kind == "string" then
    return escapeString(value)
  end
  if kind == "number" then
    return toJavaScriptNumber(value)
  end
  if kind == "boolean" then
    return tostring(value)
  end
  if kind ~= "table" then
    error(string.format("Cannot encode a %s as JSON", kind), 0)
  end
  if M.isObject(value) then
    return encodeObject(value, gap, indent)
  end
  return encodeArray(value, gap, indent)
end

---@param value unknown
---@param indent? integer|string
---@return string
function M.encode(value, indent)
  local gap = indent or ""
  if type(gap) == "number" then
    gap = string.rep(" ", gap)
  end
  return encodeValue(value, gap, "")
end

return M
