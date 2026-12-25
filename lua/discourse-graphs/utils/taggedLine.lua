local jsString = require("discourse-graphs.utils.jsString")

local M = {}

local ORDERED_MARKER = "^%d+[.)]"
local BULLET_MARKER = "^[-*+]"
local TASK_BOX = "^%[[ xX]%]"
local HEADING_MARKER = "^#+"
local QUOTE_MARKER = "^>"
local MAX_HEADING_LEVEL = 6
local CHARACTER = "()([^\128-\191][\128-\191]*)"

local skipWhitespace = function(text, first)
  return #text - #jsString.trimStart(text:sub(first)) + 1
end

local findSpacedMarker = function(text, marker, first)
  local _, last = text:find(marker, first)
  if not last then
    return nil
  end
  local textStart = skipWhitespace(text, last + 1)
  return textStart > last + 1 and textStart or nil
end

local removeBlockMarker = function(lineText)
  local first = skipWhitespace(lineText, 1)
  local _, lastHash = lineText:find(HEADING_MARKER, first)
  local isHeading = lastHash and lastHash - first < MAX_HEADING_LEVEL
  local textStart = isHeading
    and findSpacedMarker(lineText, HEADING_MARKER, first)
  if textStart then
    return lineText:sub(textStart)
  end
  if lineText:find(QUOTE_MARKER, first) then
    return lineText:sub(skipWhitespace(lineText, first + 1))
  end
  return lineText
end

---@param line string
---@return string
function M.extractListPrefix(line)
  local first = skipWhitespace(line, 1)
  local textStart = findSpacedMarker(line, ORDERED_MARKER, first)
  if textStart then
    return line:sub(1, textStart - 1)
  end
  textStart = findSpacedMarker(line, BULLET_MARKER, first)
  if not textStart then
    return ""
  end
  textStart = findSpacedMarker(line, TASK_BOX, textStart) or textStart
  return line:sub(1, textStart - 1)
end

local removeTags = function(text)
  local kept = {}
  local isInTag = false
  for position, char in text:gmatch(CHARACTER) do
    local isSpace = jsString.isWhitespace(char)
    local nextChar = text:match("^[^\128-\191][\128-\191]*", position + 1)
    local startsTag = char == "#"
      and nextChar ~= nil
      and not jsString.isWhitespace(nextChar)
    isInTag = not isSpace and (isInTag or startsTag)
    if not isInTag then
      table.insert(kept, char)
    end
  end
  return table.concat(kept)
end

local sanitizeTitle = function(title)
  local withoutList = title:sub(#M.extractListPrefix(title) + 1)
  local withoutPathChars = withoutList:gsub("[\\/:]", "")
  return jsString.trim(jsString.collapseWhitespace(withoutPathChars))
end

---@param lineText string
---@return string
function M.titleFromTaggedLine(lineText)
  return sanitizeTitle(removeTags(removeBlockMarker(lineText)))
end

return M
