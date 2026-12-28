local unicode = require("discourse-graphs.lib.unicode")
local unicodeData = require("discourse-graphs.lib.unicodeData")

local M = {}

local NON_ASCII = "[\128-\255]"
local ASCII_WHITESPACE = "[\t\n\v\f\r ]"
local CAPITAL_SIGMA = "Σ"
local FINAL_SIGMA = "ς"
local SPACE_LIKE_CODE_POINTS = {
  0xA0,
  0x1680,
  0x2000,
  0x2001,
  0x2002,
  0x2003,
  0x2004,
  0x2005,
  0x2006,
  0x2007,
  0x2008,
  0x2009,
  0x200A,
  0x202F,
  0x205F,
  0x3000,
}
local LINE_SEPARATOR = 0x2028
local PARAGRAPH_SEPARATOR = 0x2029
local BYTE_ORDER_MARK = 0xFEFF

local PRIMARY = 1
local SECONDARY = 2
local TERTIARY = 3
local LEVELS = { PRIMARY, SECONDARY, TERTIARY }
local PLAIN = 1
local COMPATIBLE = 1
local UPPERCASE = 2
local FIRST_VARIANT_WEIGHT = 1000
local UNLISTED_MARK_WEIGHT = 2000
local CONTROL_ORDER =
  { 0x09, 0x0A, 0x0B, 0x0C, 0x0D, 0x85, 0x2028, 0x2029, 0x20 }
local IGNORED_RANGES = {
  { 0x00, 0x1F },
  { 0x7F, 0x9F },
  { 0xAD, 0xAD },
  { 0x34F, 0x34F },
  { 0x200B, 0x200F },
  { 0x202A, 0x202E },
  { 0x2060, 0x206F },
  { 0xFE00, 0xFE0F },
  { 0xFEFF, 0xFEFF },
}
local EMOJI_FIRST = 0x1F000
local EMOJI_LAST = 0x1FAFF
local LAST_SYMBOL_BEFORE_EMOJI = 0x2BFF
local HIGHEST_CODE_POINT = 0x110000
local HAN_FIRST = 0x3400
local HAN_LAST = 0x9FFF
local HAN_OFFSET = 2 * HIGHEST_CODE_POINT
local KANA_FIRST = 0x3040
local KANA_LAST = 0x30FF
local KANA_OFFSET = HIGHEST_CODE_POINT
local MAX_CACHED_KEYS = 5000

local isWhitespaceChar = {}
for _, char in ipairs({ "\t", "\n", "\v", "\f", "\r", " " }) do
  isWhitespaceChar[char] = true
end
for _, codePoint in ipairs(SPACE_LIKE_CODE_POINTS) do
  isWhitespaceChar[unicode.toChar(codePoint)] = true
end
for _, codePoint in ipairs({
  LINE_SEPARATOR,
  PARAGRAPH_SEPARATOR,
  BYTE_ORDER_MARK,
}) do
  isWhitespaceChar[unicode.toChar(codePoint)] = true
end

local lowercaseByChar
local casedChars
local caseIgnorableChars
local collation
local keyCache = {}
local cachedKeyCount = 0

---@param char string
---@return boolean
function M.isWhitespace(char)
  return isWhitespaceChar[char] == true
end

local findCharStart = function(value, position)
  local start = position
  while start > 1 and value:byte(start) >= 0x80 and value:byte(start) < 0xC0 do
    start = start - 1
  end
  return start
end

---@param value string
---@return string
function M.trimStart(value)
  local first = 1
  while first <= #value do
    local char = value:match("^" .. unicode.CHAR_PATTERN, first)
    if not char or not isWhitespaceChar[char] then
      break
    end
    first = first + #char
  end
  return value:sub(first)
end

---@param value string
---@return string
function M.trimEnd(value)
  local last = #value
  while last > 0 do
    local start = findCharStart(value, last)
    if not isWhitespaceChar[value:sub(start, last)] then
      break
    end
    last = start - 1
  end
  return value:sub(1, last)
end

---@param value string
---@return string
function M.trim(value)
  return M.trimEnd(M.trimStart(value))
end

---@param value string
---@return string
function M.collapseWhitespace(value)
  local spaced = value
  if value:find(NON_ASCII) then
    spaced = value:gsub(unicode.CHAR_PATTERN, function(char)
      return isWhitespaceChar[char] and " " or nil
    end)
  end
  return (spaced:gsub(ASCII_WHITESPACE .. "+", " "))
end

local readLowercase = function()
  local byChar = {}
  for _, line in ipairs(unicodeData.LOWERCASE) do
    for entry in line:gmatch("%S+") do
      local range, delta = entry:match("^(.-)([+-]%d+)$")
      local first = tonumber(range:match("^%x+"), 16)
      local last = tonumber(range:match("%.%.(%x+)") or range:match("^%x+"), 16)
      local step = tonumber(range:match("/(%d)$")) or 1
      for codePoint = first, last, step do
        byChar[unicode.toChar(codePoint)] =
          unicode.toChar(codePoint + tonumber(delta))
      end
    end
  end
  byChar["İ"] = "i\204\135"
  return byChar
end

local readCharSet = function(lines)
  local set = {}
  for _, line in ipairs(lines) do
    for range in line:gmatch("%S+") do
      local first = tonumber(range:match("^%x+"), 16)
      local last = tonumber(range:match("%x+$"), 16)
      for codePoint = first, last do
        set[unicode.toChar(codePoint)] = true
      end
    end
  end
  return set
end

local findCasedNeighbour = function(chars, index, step)
  local cursor = index + step
  while chars[cursor] do
    local char = chars[cursor]
    if not caseIgnorableChars[char] then
      return casedChars[char] == true
    end
    cursor = cursor + step
  end
  return false
end

local lowerFinalSigmas = function(value)
  if not casedChars then
    casedChars = readCharSet(unicodeData.CASED)
    caseIgnorableChars = readCharSet(unicodeData.CASE_IGNORABLE)
  end
  local chars = unicode.listChars(value)
  local lowered = {}
  for index, char in ipairs(chars) do
    local isFinal = char == CAPITAL_SIGMA
      and findCasedNeighbour(chars, index, -1)
      and not findCasedNeighbour(chars, index, 1)
    lowered[index] = isFinal and FINAL_SIGMA or char
  end
  return table.concat(lowered)
end

---@param value string
---@return string
function M.toLowerCase(value)
  if not value:find(NON_ASCII) then
    return value:lower()
  end
  if not lowercaseByChar then
    lowercaseByChar = readLowercase()
  end
  local prepared = value
  if value:find(CAPITAL_SIGMA, 1, true) and unicode.isValid(value) then
    prepared = lowerFinalSigmas(value)
  end
  return (prepared:gsub(unicode.CHAR_PATTERN, lowercaseByChar))
end

local isUppercase = function(char)
  return M.toLowerCase(char) ~= char
end

local addLetterGroup = function(weights, group, primary)
  for index, char in ipairs(unicode.listChars(group)) do
    local tertiary = isUppercase(char) and UPPERCASE or index - 1
    weights[char] = { { primary, PLAIN, index == 1 and 0 or tertiary } }
  end
end

local readOrder = function(weights)
  local primary = 0
  local nextPrimary = function()
    primary = primary + 1
    return primary
  end
  for _, codePoint in ipairs(CONTROL_ORDER) do
    weights[unicode.toChar(codePoint)] = { { nextPrimary(), PLAIN, 0 } }
  end
  for _, line in ipairs(unicodeData.COLLATION_ORDER) do
    for token in line:gmatch("[^ ]+") do
      local first, last = token:match("^U%+(%x+)%-(%x+)$")
      if first then
        for codePoint = tonumber(first, 16), tonumber(last, 16) do
          weights[unicode.toChar(codePoint)] = { { nextPrimary(), PLAIN, 0 } }
        end
      else
        addLetterGroup(weights, token, nextPrimary())
      end
    end
  end
  return primary
end

local readMarks = function(weights)
  local secondary = PLAIN
  for _, line in ipairs(unicodeData.COLLATION_MARKS) do
    for token in line:gmatch("[^ ]+") do
      secondary = secondary + 1
      for hex in token:gmatch("%x+") do
        weights[unicode.toChar(tonumber(hex, 16))] = { { 0, secondary, 0 } }
      end
    end
  end
end

local readVariant = function(weights, token)
  local char, base, mark, second =
    token:match("^(" .. unicode.CHAR_PATTERN .. "):([^:]+):([^:]*):?(.*)$")
  local elements = { weights[base][1] }
  local variant = mark:match("^V(%d+)$")
  if variant then
    local weight = FIRST_VARIANT_WEIGHT + tonumber(variant)
    table.insert(elements, { 0, weight, 0 })
  elseif mark ~= "" then
    table.insert(elements, weights[unicode.toChar(tonumber(mark, 16))][1])
  end
  if second ~= "" then
    table.insert(elements, weights[second][1])
  end
  weights[char] = elements
end

local toCompatibleElements = function(weights, text)
  local elements = {}
  for _, char in ipairs(unicode.decompose(text)) do
    for _, element in ipairs(weights[char] or {}) do
      table.insert(
        elements,
        { element[PRIMARY], element[SECONDARY], element[TERTIARY] + COMPATIBLE }
      )
    end
  end
  return elements
end

local readCollation = function()
  local weights = {}
  for _, range in ipairs(IGNORED_RANGES) do
    for codePoint = range[1], range[2] do
      weights[unicode.toChar(codePoint)] = {}
    end
  end
  local primaryCount = readOrder(weights)
  readMarks(weights)
  for _, line in ipairs(unicodeData.COLLATION_VARIANTS) do
    for token in line:gmatch("[^ ]+") do
      readVariant(weights, token)
    end
  end
  for _, line in ipairs(unicodeData.COLLATION_COMPATIBLES) do
    for token in line:gmatch("[^ ]+") do
      local char, text = token:match("^(" .. unicode.CHAR_PATTERN .. ")(.*)$")
      weights[char] = toCompatibleElements(weights, text)
    end
  end
  for _, codePoint in ipairs(SPACE_LIKE_CODE_POINTS) do
    weights[unicode.toChar(codePoint)] = toCompatibleElements(weights, " ")
  end
  return { weights = weights, primaryCount = primaryCount }
end

local getUnlistedPrimary = function(codePoint)
  if codePoint >= EMOJI_FIRST and codePoint <= EMOJI_LAST then
    local lastSymbol = unicode.toChar(LAST_SYMBOL_BEFORE_EMOJI)
    return collation.weights[lastSymbol][1][PRIMARY]
      + codePoint / HIGHEST_CODE_POINT
  end
  local primary = collation.primaryCount + codePoint
  if codePoint >= KANA_FIRST and codePoint <= KANA_LAST then
    return primary + KANA_OFFSET
  end
  if codePoint >= HAN_FIRST and codePoint <= HAN_LAST then
    return primary + HAN_OFFSET
  end
  return primary
end

local getElements = function(char)
  local elements = collation.weights[char]
  if elements then
    return elements
  end
  local codePoint = unicode.toCodePoint(char)
  if unicode.getCombiningClass(char) > 0 then
    elements = { { 0, UNLISTED_MARK_WEIGHT + codePoint, 0 } }
  else
    elements = { { getUnlistedPrimary(codePoint), PLAIN, 0 } }
  end
  collation.weights[char] = elements
  return elements
end

local makeKey = function(value)
  local key = { {}, {}, {} }
  for _, char in ipairs(unicode.decompose(value)) do
    for _, element in ipairs(getElements(char)) do
      if element[PRIMARY] > 0 then
        table.insert(key[PRIMARY], element[PRIMARY])
      end
      table.insert(key[SECONDARY], element[SECONDARY])
      table.insert(key[TERTIARY], element[TERTIARY])
    end
  end
  return key
end

local getKey = function(value)
  local key = keyCache[value]
  if key then
    return key
  end
  if cachedKeyCount >= MAX_CACHED_KEYS then
    keyCache = {}
    cachedKeyCount = 0
  end
  key = makeKey(value)
  keyCache[value] = key
  cachedKeyCount = cachedKeyCount + 1
  return key
end

local compareWeights = function(left, right)
  for index = 1, math.min(#left, #right) do
    if left[index] ~= right[index] then
      return left[index] < right[index] and -1 or 1
    end
  end
  if #left == #right then
    return 0
  end
  return #left < #right and -1 or 1
end

---@param a string
---@param b string
---@return -1|0|1
function M.localeCompare(a, b)
  if a == b then
    return 0
  end
  collation = collation or readCollation()
  local left = getKey(a)
  local right = getKey(b)
  for _, level in ipairs(LEVELS) do
    local order = compareWeights(left[level], right[level])
    if order ~= 0 then
      return order
    end
  end
  return 0
end

local merge = function(sorting, first, middle, last)
  local list, buffer = sorting.list, sorting.buffer
  local left = first
  local right = middle + 1
  for index = first, last do
    local takesLeft = right > last
      or (left <= middle and sorting.compare(list[left], list[right]) <= 0)
    if takesLeft then
      buffer[index] = list[left]
      left = left + 1
    else
      buffer[index] = list[right]
      right = right + 1
    end
  end
  for index = first, last do
    list[index] = buffer[index]
  end
end

---@generic T
---@param list T[]
---@param compare fun(a: T, b: T): number
---@return T[]
function M.sortStable(list, compare)
  local sorting = { list = list, buffer = {}, compare = compare }
  local width = 1
  while width < #list do
    for first = 1, #list - width, 2 * width do
      local middle = first + width - 1
      local last = math.min(first + 2 * width - 1, #list)
      merge(sorting, first, middle, last)
    end
    width = 2 * width
  end
  return list
end

return M
