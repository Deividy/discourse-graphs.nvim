local unicodeData = require("discourse-graphs.utils.unicodeData")

local M = {}

M.CHAR_PATTERN = "[%z\1-\127\194-\244][\128-\191]*"

local NON_ASCII = "[\128-\255]"
local HANGUL_FIRST = 0xAC00
local HANGUL_LAST = 0xD7A3
local HANGUL_LEAD = 0x1100
local HANGUL_VOWEL = 0x1161
local HANGUL_TAIL = 0x11A7
local HANGUL_LEADS = 19
local HANGUL_VOWELS = 21
local HANGUL_TAILS = 28
local HANGUL_SYLLABLES_PER_LEAD = HANGUL_VOWELS * HANGUL_TAILS
local HIGHEST_CODE_POINT = 0x10FFFF
local CONTINUATION_BASE = 0x80

local tables

---@param codePoint integer
---@return string
function M.toChar(codePoint)
  if codePoint < 0x80 then
    return string.char(codePoint)
  end
  if codePoint < 0x800 then
    return string.char(
      0xC0 + math.floor(codePoint / 0x40),
      CONTINUATION_BASE + codePoint % 0x40
    )
  end
  if codePoint < 0x10000 then
    return string.char(
      0xE0 + math.floor(codePoint / 0x1000),
      CONTINUATION_BASE + math.floor(codePoint / 0x40) % 0x40,
      CONTINUATION_BASE + codePoint % 0x40
    )
  end
  return string.char(
    0xF0 + math.floor(codePoint / 0x40000),
    CONTINUATION_BASE + math.floor(codePoint / 0x1000) % 0x40,
    CONTINUATION_BASE + math.floor(codePoint / 0x40) % 0x40,
    CONTINUATION_BASE + codePoint % 0x40
  )
end

---@param char string
---@return integer
function M.toCodePoint(char)
  local first, second, third, fourth = char:byte(1, -1)
  if first < 0x80 or not second then
    return first
  end
  if first < 0xE0 then
    return (first - 0xC0) * 0x40 + second - CONTINUATION_BASE
  end
  if first < 0xF0 and third then
    return (first - 0xE0) * 0x1000
      + (second - CONTINUATION_BASE) * 0x40
      + third
      - CONTINUATION_BASE
  end
  if not fourth then
    return first
  end
  return (first - 0xF0) * 0x40000
    + (second - CONTINUATION_BASE) * 0x1000
    + (third - CONTINUATION_BASE) * 0x40
    + fourth
    - CONTINUATION_BASE
end

---@param text string
---@return string[]
function M.listChars(text)
  local chars = {}
  for char in text:gmatch(M.CHAR_PATTERN) do
    table.insert(chars, char)
  end
  return chars
end

local readCombiningClasses = function()
  local classes = {}
  for _, line in ipairs(unicodeData.COMBINING_CLASSES) do
    local class, ranges = line:match("^(%d+) (.*)$")
    for range in ranges:gmatch("%S+") do
      local first, last = range:match("^(%x+)%-?(%x*)$")
      last = last == "" and first or last
      for codePoint = tonumber(first, 16), tonumber(last, 16) do
        classes[M.toChar(codePoint)] = tonumber(class)
      end
    end
  end
  return classes
end

local readTables = function()
  local decompositions = {}
  local compositions = {}
  for _, line in ipairs(unicodeData.COMPOSITIONS) do
    local hex, pairsText = line:match("^(%x+) (.*)$")
    local mark = M.toChar(tonumber(hex, 16))
    compositions[mark] = compositions[mark] or {}
    local chars = M.listChars(pairsText)
    for index = 1, #chars, 2 do
      decompositions[chars[index + 1]] = { chars[index], mark }
      compositions[mark][chars[index]] = chars[index + 1]
    end
  end
  for _, line in ipairs(unicodeData.SINGLETONS) do
    local chars = M.listChars(line)
    for index = 1, #chars, 2 do
      decompositions[chars[index + 1]] = { chars[index] }
    end
  end
  for _, line in ipairs(unicodeData.COMPOSITION_EXCLUSIONS) do
    for _, char in ipairs(M.listChars(line)) do
      local base, mark = unpack(decompositions[char])
      compositions[mark][base] = nil
    end
  end
  return {
    decompositions = decompositions,
    compositions = compositions,
    classes = readCombiningClasses(),
  }
end

local getTables = function()
  tables = tables or readTables()
  return tables
end

---@param char string
---@return integer
function M.getCombiningClass(char)
  return getTables().classes[char] or 0
end

local appendHangul = function(chars, codePoint)
  local index = codePoint - HANGUL_FIRST
  local tail = index % HANGUL_TAILS
  local vowel = math.floor(index % HANGUL_SYLLABLES_PER_LEAD / HANGUL_TAILS)
  local lead = math.floor(index / HANGUL_SYLLABLES_PER_LEAD)
  table.insert(chars, M.toChar(HANGUL_LEAD + lead))
  table.insert(chars, M.toChar(HANGUL_VOWEL + vowel))
  if tail > 0 then
    table.insert(chars, M.toChar(HANGUL_TAIL + tail))
  end
end

local appendDecomposed
appendDecomposed = function(chars, char)
  local parts = getTables().decompositions[char]
  if parts then
    for _, part in ipairs(parts) do
      appendDecomposed(chars, part)
    end
    return
  end
  local codePoint = M.toCodePoint(char)
  if codePoint >= HANGUL_FIRST and codePoint <= HANGUL_LAST then
    appendHangul(chars, codePoint)
    return
  end
  table.insert(chars, char)
end

local orderMarks = function(chars)
  local classes = getTables().classes
  for index = 2, #chars do
    local class = classes[chars[index]]
    local cursor = index
    while class and cursor > 1 do
      if (classes[chars[cursor - 1]] or 0) <= class then
        break
      end
      chars[cursor], chars[cursor - 1] = chars[cursor - 1], chars[cursor]
      cursor = cursor - 1
    end
  end
end

---@param text string
---@return string[]
function M.decompose(text)
  if not text:find(NON_ASCII) then
    return M.listChars(text)
  end
  local chars = {}
  for char in text:gmatch(M.CHAR_PATTERN) do
    appendDecomposed(chars, char)
  end
  orderMarks(chars)
  return chars
end

local composeHangul = function(first, second)
  local left = M.toCodePoint(first)
  local right = M.toCodePoint(second)
  local lead = left - HANGUL_LEAD
  local vowel = right - HANGUL_VOWEL
  local isLeadAndVowel = lead >= 0
    and lead < HANGUL_LEADS
    and vowel >= 0
    and vowel < HANGUL_VOWELS
  if isLeadAndVowel then
    return M.toChar(
      HANGUL_FIRST + (lead * HANGUL_VOWELS + vowel) * HANGUL_TAILS
    )
  end
  local tail = right - HANGUL_TAIL
  local isSyllableAndTail = left >= HANGUL_FIRST
    and left <= HANGUL_LAST
    and (left - HANGUL_FIRST) % HANGUL_TAILS == 0
    and tail > 0
    and tail < HANGUL_TAILS
  return isSyllableAndTail and M.toChar(left + tail) or nil
end

local composePair = function(first, second)
  local byBase = getTables().compositions[second]
  return byBase and byBase[first] or composeHangul(first, second)
end

local compose = function(chars)
  local classes = getTables().classes
  local composed = {}
  local starter
  local lastClass = 0
  for _, char in ipairs(chars) do
    local class = classes[char] or 0
    local isAdjacent = starter == #composed
    local isBlocked = not isAdjacent and lastClass >= class
    local pair = starter
      and not isBlocked
      and composePair(composed[starter], char)
    if pair then
      composed[starter] = pair
    else
      table.insert(composed, char)
      starter = class == 0 and #composed or starter
      lastClass = class
    end
  end
  return composed
end

---@param text string
---@return string
function M.normalizeNfc(text)
  if not text:find(NON_ASCII) or not M.isValid(text) then
    return text
  end
  return table.concat(compose(M.decompose(text)))
end

---@param text string
---@return boolean
function M.isValid(text)
  local position = 1
  while position <= #text do
    local char = text:match("^" .. M.CHAR_PATTERN, position)
    if not char then
      return false
    end
    local codePoint = M.toCodePoint(char)
    if codePoint > HIGHEST_CODE_POINT or M.toChar(codePoint) ~= char then
      return false
    end
    position = position + #char
  end
  return true
end

return M
