local unicode = require("discourse-graphs.utils.unicode")

local M = {}

local NON_ASCII = "[\128-\255]"
local FIRST_ASTRAL_CODE_POINT = 0x10000
local HIGH_SURROGATE_BASE = 0xD800
local LOW_SURROGATE_BASE = 0xDC00
local SURROGATE_PAYLOAD = 0x400

---@param char string
---@return integer
---@return integer?
function M.toUnits(char)
  local codePoint = unicode.toCodePoint(char)
  if codePoint < FIRST_ASTRAL_CODE_POINT then
    return codePoint, nil
  end
  local offset = codePoint - FIRST_ASTRAL_CODE_POINT
  return HIGH_SURROGATE_BASE + math.floor(offset / SURROGATE_PAYLOAD),
    LOW_SURROGATE_BASE + offset % SURROGATE_PAYLOAD
end

---@param text string
---@return integer[]
function M.listUnits(text)
  local units = {}
  for char in text:gmatch(unicode.CHAR_PATTERN) do
    local first, second = M.toUnits(char)
    units[#units + 1] = first
    units[#units + 1] = second
  end
  return units
end

---@param text string
---@return integer
function M.length(text)
  if not text:find(NON_ASCII) then
    return #text
  end
  return #M.listUnits(text)
end

return M
