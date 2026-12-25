local jsString = require("discourse-graphs.utils.jsString")
local unicode = require("discourse-graphs.utils.unicode")
local unicodeWords = require("discourse-graphs.utils.unicodeWords")
local utf16 = require("discourse-graphs.utils.utf16")

local M = {}

local GAP_WEIGHT = 1
local MID_WORD_WEIGHT = 1 / 10
local SPAN_DIVISOR = 100
local START_DIVISOR = 1000
local LENGTH_DIVISOR = 10000
local MISSING_ACCENT_PENALTY = 0.05

local NON_ASCII = "[\128-\255]"
local SPACE = " "
local LATIN_CAPITAL_A_GRAVE = 0xC0
local ANGSTROM_SIGN = 0x212B
local PUNCTUATION_RANGES = { { 0x2000, 0x206F }, { 0x2E00, 0x2E7F } }
local IDEOGRAPH_RANGES = {
  { 0x0F00, 0x0FFF },
  { 0x3040, 0x30FF },
  { 0x3400, 0x4DBF },
  { 0x4E00, 0x9FFF },
  { 0xF900, 0xFAFF },
  { 0xFF66, 0xFF9F },
}
local COMBINING_MARK_RANGES = { { 0x0300, 0x036F } }
local CYRILLIC_RANGES = { { 0x0400, 0x052F } }
local MULTIPLE_CAPITAL_RANGES = {
  { 0x149, 0x149 },
  { 0x587, 0x587 },
  { 0x1E9A, 0x1E9A },
  { 0xFB00, 0xFB06 },
  { 0xFB13, 0xFB17 },
}
local FOLDED_CYRILLIC = { ["Ё"] = "Е", ["ё"] = "е" }
local UNFOLDED_BASES = { ["¨"] = true, ["᾿"] = true, ["῾"] = true }
local FOLDED_LETTERS = {
  ["ı"] = "i",
  ["Ø"] = "O",
  ["ø"] = "o",
  ["Ł"] = "L",
  ["ł"] = "l",
  ["Đ"] = "D",
  ["đ"] = "d",
  ["Ð"] = "D",
  ["ð"] = "d",
  ["Ħ"] = "H",
  ["ħ"] = "h",
  ["ẞ"] = "SS",
  ["ß"] = "ss",
  ["Æ"] = "AE",
  ["æ"] = "ae",
  ["Œ"] = "OE",
  ["œ"] = "oe",
  ["Þ"] = "TH",
  ["þ"] = "th",
}

---@class SearchResult
---@field score number
---@field matches integer[][]

---@class FuzzyCharacter
---@field isPunctuation boolean
---@field isSpace boolean
---@field isIdeograph boolean
---@field isUppercase boolean
---@field isLowercase boolean
---@field isWord boolean

---@class FuzzyText
---@field units integer[]
---@field characters FuzzyCharacter[]
---@field sources integer[]
---@field starts integer[]
---@field stops integer[]

---@class FuzzyQuery
---@field length integer
---@field tokens integer[][]
---@field letters integer[][]
---@field accentedWords string[]

local isInRanges = function(codePoint, ranges)
  for _, range in ipairs(ranges) do
    if codePoint >= range[1] and codePoint <= range[2] then
      return true
    end
  end
  return false
end

local wordRanges

local getWordRanges = function()
  if wordRanges then
    return wordRanges
  end
  wordRanges = {}
  for _, line in ipairs(unicodeWords.WORD_CHARACTERS) do
    for first, last in line:gmatch("(%x+)%-?(%x*)") do
      last = last == "" and first or last
      table.insert(wordRanges, { tonumber(first, 16), tonumber(last, 16) })
    end
  end
  return wordRanges
end

local describeCharacter = function(char)
  local codePoint = unicode.toCodePoint(char)
  return {
    isPunctuation = char:match("^%p$") ~= nil
      or isInRanges(codePoint, PUNCTUATION_RANGES),
    isSpace = jsString.isWhitespace(char),
    isIdeograph = isInRanges(codePoint, IDEOGRAPH_RANGES),
    isUppercase = jsString.toLowerCase(char) ~= char,
    isLowercase = vim.fn.toupper(char) ~= char
      or isInRanges(codePoint, MULTIPLE_CAPITAL_RANGES),
    isWord = char:match("^%w$") ~= nil
      or isInRanges(codePoint, getWordRanges()),
  }
end

---@type table<string, FuzzyCharacter>
local characters = setmetatable({}, {
  __index = function(cache, char)
    local character = describeCharacter(char)
    cache[char] = character
    return character
  end,
})

local foldCharacter = function(char)
  local known = FOLDED_LETTERS[char] or FOLDED_CYRILLIC[char]
  local codePoint = unicode.toCodePoint(char)
  if known then
    return known
  end
  if codePoint < LATIN_CAPITAL_A_GRAVE or codePoint > ANGSTROM_SIGN then
    return char
  end
  if isInRanges(codePoint, COMBINING_MARK_RANGES) then
    return ""
  end

  local parts = unicode.decompose(char)
  local base = parts[1]
  local hasMark = parts[2] ~= nil
    and isInRanges(unicode.toCodePoint(parts[2]), COMBINING_MARK_RANGES)
  local isFoldable = hasMark
    and not UNFOLDED_BASES[base]
    and not isInRanges(unicode.toCodePoint(base), CYRILLIC_RANGES)
  if not isFoldable then
    return char
  end
  return FOLDED_LETTERS[base] or base
end

---@type table<string, string>
local foldedCharacters = setmetatable({}, {
  __index = function(cache, char)
    local folded = foldCharacter(char)
    cache[char] = folded
    return folded
  end,
})

local removeDiacritics = function(text)
  if not text:find(NON_ASCII) then
    return text
  end
  return (text:gsub(unicode.CHAR_PATTERN, foldedCharacters))
end

local appendUnit = function(target, unit, character, source)
  local index = #target.units + 1
  target.units[index] = unit
  target.characters[index] = character
  target.sources[index] = source
end

---@param text string
---@return FuzzyText
local readText = function(text)
  local result =
    { units = {}, characters = {}, sources = {}, starts = {}, stops = {} }
  local folded = {}
  local position = 0
  for char in text:gmatch(unicode.CHAR_PATTERN) do
    local replacement = foldedCharacters[char]
    if replacement == "" and #result.stops > 0 then
      result.stops[#result.stops] = position + #char
    elseif replacement ~= "" then
      table.insert(result.starts, position)
      table.insert(result.stops, position + #char)
      for foldedChar in replacement:gmatch(unicode.CHAR_PATTERN) do
        table.insert(folded, { char = foldedChar, source = #result.starts })
      end
    end
    position = position + #char
  end

  local index = 0
  local lowered = jsString.toLowerCase(removeDiacritics(text))
  for char in lowered:gmatch(unicode.CHAR_PATTERN) do
    index = index + 1
    local character = characters[folded[index].char]
    local first, second = utf16.toUnits(char)
    appendUnit(result, first, character, folded[index].source)
    if second then
      appendUnit(result, second, character, folded[index].source)
    end
  end
  return result
end

local listAccentedWords = function(query)
  local words = {}
  local lowered = jsString.toLowerCase(unicode.normalizeNfc(query))
  local collapsed = jsString.collapseWhitespace(lowered)
  for word in collapsed:gmatch("[^ ]+") do
    if removeDiacritics(word) ~= word then
      table.insert(words, word)
    end
  end
  return words
end

local listTokens = function(text)
  local tokens = {}
  local token = {}
  local finishToken = function()
    if #token > 0 then
      table.insert(tokens, token)
      token = {}
    end
  end
  for index, unit in ipairs(text.units) do
    local character = text.characters[index]
    if character.isSpace then
      finishToken()
    elseif character.isPunctuation or character.isIdeograph then
      finishToken()
      table.insert(tokens, { unit })
    else
      table.insert(token, unit)
    end
  end
  finishToken()
  return tokens
end

---@param query string
---@return FuzzyQuery
local readQuery = function(query)
  local text = readText(query)
  local letters = {}
  for _, unit in ipairs(text.units) do
    if unit ~= SPACE:byte() then
      table.insert(letters, { unit })
    end
  end
  return {
    length = utf16.length(query),
    tokens = listTokens(text),
    letters = letters,
    accentedWords = listAccentedWords(query),
  }
end

local startsAt = function(units, part, position)
  for index = 2, #part do
    if units[position + index - 1] ~= part[index] then
      return false
    end
  end
  return true
end

local findPart = function(units, part, position)
  local first = part[1]
  for start = position, #units - #part + 1 do
    if units[start] == first and startsAt(units, part, start) then
      return start
    end
  end
  return nil
end

local isMidWord = function(text, position)
  local character = text.characters[position]
  local previous = text.characters[position - 1]
  if not previous or character.isPunctuation or character.isIdeograph then
    return false
  end
  if character.isUppercase and previous.isUppercase then
    return true
  end
  return character.isLowercase
    and not previous.isPunctuation
    and not previous.isSpace
    and not previous.isIdeograph
end

local hasWordBetween = function(text, first, last)
  for index = first, last do
    if text.characters[index].isWord then
      return true
    end
  end
  return false
end

local scoreRanges = function(params)
  local ranges = params.ranges
  local start = ranges[1][1] - 1
  local stop = ranges[#ranges][2]
  local gapCount = math.max(0, #ranges - 1 - params.wordlessGapCount)
  local score = 0
  score = score - gapCount * GAP_WEIGHT
  score = score - params.midWordCount * MID_WORD_WEIGHT
  score = score - (stop - start + 1 - params.queryLength) / SPAN_DIVISOR
  score = score - start / START_DIVISOR
  return score - params.textLength / LENGTH_DIVISOR
end

local matchParts = function(text, parts, queryLength, isScattered)
  if #parts == 0 then
    return nil
  end
  local ranges = {}
  local midWordCount = 0
  local wordlessGapCount = 0
  local position = 1
  for _, part in ipairs(parts) do
    local start = findPart(text.units, part, position)
    if not start then
      return nil
    end
    local continuesRun = isScattered and start == position
    if not continuesRun and isMidWord(text, start) then
      midWordCount = midWordCount + 1
    end

    local stop = start + #part - 1
    local last = ranges[#ranges]
    if last and last[2] == start - 1 then
      last[2] = stop
    else
      local isWordlessGap = last ~= nil
        and not isScattered
        and not hasWordBetween(text, last[2] + 1, start - 1)
      if isWordlessGap then
        wordlessGapCount = wordlessGapCount + 1
      end
      table.insert(ranges, { start, stop })
    end
    position = stop + 1
  end
  return {
    ranges = ranges,
    score = scoreRanges({
      ranges = ranges,
      midWordCount = midWordCount,
      wordlessGapCount = wordlessGapCount,
      queryLength = queryLength,
      textLength = #text.units,
    }),
  }
end

local toByteRanges = function(text, ranges)
  local matches = {}
  for _, range in ipairs(ranges) do
    local start = text.starts[text.sources[range[1]]]
    local stop = text.stops[text.sources[range[2]]]
    local last = matches[#matches]
    if last and last[2] >= start then
      last[2] = math.max(last[2], stop)
    else
      table.insert(matches, { start, stop })
    end
  end
  return matches
end

local hasAccentedWords = function(title, matches, accentedWords)
  local matched = {}
  for _, match in ipairs(matches) do
    table.insert(matched, title:sub(match[1] + 1, match[2]))
  end
  local lowered =
    jsString.toLowerCase(unicode.normalizeNfc(table.concat(matched)))
  for _, word in ipairs(accentedWords) do
    if not lowered:find(word, 1, true) then
      return false
    end
  end
  return true
end

---@param query string
---@return fun(text: string): SearchResult?
function M.prepareFuzzySearch(query)
  if query == "" then
    return function()
      return { score = 0, matches = {} }
    end
  end
  local prepared = readQuery(query)
  return function(title)
    local text = readText(title)
    local found = matchParts(text, prepared.tokens, prepared.length, false)
      or matchParts(text, prepared.letters, prepared.length, true)
    if not found then
      return nil
    end
    local matches = toByteRanges(text, found.ranges)
    local lacksAccents = #prepared.accentedWords > 0
      and not hasAccentedWords(title, matches, prepared.accentedWords)
    local penalty = lacksAccents and MISSING_ACCENT_PENALTY or 0
    return { score = found.score - penalty, matches = matches }
  end
end

return M
