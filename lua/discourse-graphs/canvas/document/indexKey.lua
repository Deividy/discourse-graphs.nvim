local M = {}

local CHARS = "0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz"
local BASE = #CHARS
local FIRST_CHAR = "0"
local LAST_CHAR = "z"
local UNIT = "1"
local FIRST_POSITIVE = "a"
local MOST_POSITIVE = "z"
local FIRST_NEGATIVE = "Z"
local MOST_NEGATIVE = "A"
local START_KEY = "a0"
local JITTER_RANGE = math.floor(BASE ^ 3 / 5)
local HEAD_PATTERNS = {
  [MOST_POSITIVE] = "^z+.?",
  [MOST_NEGATIVE] = "^A+.?",
}

M.FIRST_INDEX = "a1"

local codeByChar = {}
for code = 1, BASE do
  codeByChar[CHARS:sub(code, code)] = code - 1
end

local getRandom = function()
  local high, low, last = vim.uv.random(3):byte(1, 3)
  return (high * 0x10000 + low * 0x100 + last) / 0x1000000
end

local toChar = function(code)
  return CHARS:sub(code + 1, code + 1)
end

local distanceBetween = function(left, right)
  return math.abs(codeByChar[left] - codeByChar[right])
end

local padEnd = function(key, length)
  return key .. FIRST_CHAR:rep(length - #key)
end

local padStart = function(key, length)
  return FIRST_CHAR:rep(length - #key) .. key
end

local addKeys = function(left, right)
  local length = math.max(#left, #right)
  local paddedLeft, paddedRight =
    padStart(left, length), padStart(right, length)
  local digits = {}
  local carry = 0
  for position = length, 1, -1 do
    local sum = codeByChar[paddedLeft:sub(position, position)]
      + codeByChar[paddedRight:sub(position, position)]
      + carry
    carry = math.floor(sum / BASE)
    table.insert(digits, 1, toChar(sum % BASE))
  end
  if carry > 0 then
    table.insert(digits, 1, toChar(carry))
  end
  return table.concat(digits)
end

local subtractKeys = function(left, right)
  local length = math.max(#left, #right)
  local paddedLeft, paddedRight =
    padStart(left, length), padStart(right, length)
  local digits = {}
  local borrow = 0
  for position = length, 1, -1 do
    local difference = codeByChar[paddedLeft:sub(position, position)]
      - codeByChar[paddedRight:sub(position, position)]
      - borrow
    borrow = difference < 0 and 1 or 0
    table.insert(digits, 1, toChar(difference % BASE))
  end
  while #digits > 1 and digits[1] == FIRST_CHAR do
    table.remove(digits, 1)
  end
  return table.concat(digits)
end

local encode = function(number)
  if number == 0 then
    return FIRST_CHAR
  end
  local key = ""
  while number > 0 do
    key = toChar(math.fmod(number, BASE)) .. key
    number = math.floor(number / BASE)
  end
  return key
end

local decode = function(key)
  local number = 0
  for position = 1, #key do
    local digit = codeByChar[key:sub(position, position)]
    number = number + digit * BASE ^ (#key - position)
  end
  return number
end

---@param left string
---@param right string
---@return boolean
function M.isBelow(left, right)
  local shared = math.min(#left, #right)
  for position = 1, shared do
    local leftByte, rightByte = left:byte(position), right:byte(position)
    if leftByte ~= rightByte then
      return leftByte < rightByte
    end
  end
  return #left < #right
end

local lexicalDistance = function(left, right)
  local length = math.max(#left, #right)
  local lower, upper = padEnd(left, length), padEnd(right, length)
  if M.isBelow(upper, lower) then
    lower, upper = upper, lower
  end
  return decode(subtractKeys(upper, lower))
end

local getLengthFromSecondLevel
getLengthFromSecondLevel = function(tail, limit, oppositeLimit)
  local first = tail:sub(1, 1)
  if not first:match("%a") then
    return nil
  end
  local room = distanceBetween(first, oppositeLimit)
  if first ~= limit then
    return room + 2
  end
  local rest = getLengthFromSecondLevel(tail:sub(2), limit, oppositeLimit)
  return rest and room + 1 + rest
end

local getHead = function(key)
  local pattern = HEAD_PATTERNS[key:sub(1, 1)]
  return pattern and key:match(pattern) or key:sub(1, 1)
end

local getIntegerLength = function(head)
  local first = head:sub(1, 1)
  if not first:match("%a") then
    return nil
  end
  if first == MOST_POSITIVE then
    local rest = getLengthFromSecondLevel(head:sub(2), first, MOST_NEGATIVE)
    return rest and distanceBetween(first, FIRST_POSITIVE) + 1 + rest
  end
  if first == MOST_NEGATIVE then
    local rest = getLengthFromSecondLevel(head:sub(2), first, MOST_POSITIVE)
    return rest and distanceBetween(first, FIRST_NEGATIVE) + 1 + rest
  end
  local isPositive = first >= FIRST_POSITIVE
  local neutral = isPositive and FIRST_POSITIVE or FIRST_NEGATIVE
  return distanceBetween(first, neutral) + 2
end

local getInteger = function(key)
  return key:sub(1, getIntegerLength(getHead(key)))
end

local startOnNewHead = function(head, fillChar)
  return head .. fillChar:rep(getIntegerLength(head) - #head)
end

local incrementHead = function(head)
  local nextHead = addKeys(head, UNIT)
  local isPositive = head:sub(1, 1) >= FIRST_POSITIVE
  if isPositive and vim.endswith(nextHead, MOST_POSITIVE) then
    return nextHead .. MOST_NEGATIVE
  end
  if not isPositive and vim.endswith(head, MOST_POSITIVE) then
    return head:sub(1, -2)
  end
  return head == FIRST_NEGATIVE and FIRST_POSITIVE or nextHead
end

local incrementInteger = function(integer)
  local head = getHead(integer)
  local digits = integer:sub(#head + 1)
  if digits:find("[^" .. LAST_CHAR .. "]") then
    return head .. addKeys(digits, UNIT)
  end
  return startOnNewHead(incrementHead(head), FIRST_CHAR)
end

local getMidPoint = function(lower, upper)
  local length = math.max(#lower, #upper)
  local paddedLower = padEnd(lower, length)
  local distance = lexicalDistance(paddedLower, padEnd(upper, length))
  if distance == 1 then
    paddedLower = paddedLower .. FIRST_CHAR
    distance = BASE
  end
  return addKeys(paddedLower, encode(math.floor(distance / 2)))
end

---@param lower? string
---@param upper? string
---@return string
function M.generateKeyBetween(lower, upper)
  if not lower then
    return START_KEY
  end
  if not upper then
    return incrementInteger(getInteger(lower))
  end
  return getMidPoint(lower, upper)
end

local getPaddingForDistance = function(distance)
  if distance >= JITTER_RANGE + 1 then
    return 0
  end
  local padding = 0
  while BASE ^ padding <= JITTER_RANGE - distance do
    padding = padding + 1
  end
  return padding
end

local getPaddingForJitter = function(key, upper)
  local nextInteger = incrementInteger(getInteger(key))
  local toInteger = getPaddingForDistance(lexicalDistance(key, nextInteger))
  if not upper then
    return toInteger
  end
  local toUpper = getPaddingForDistance(lexicalDistance(key, upper))
  return math.max(toInteger, toUpper)
end

local generateJitteredKeyBetween = function(lower, upper, random)
  local key = M.generateKeyBetween(lower, upper)
  local padded = padEnd(key, #key + getPaddingForJitter(key, upper))
  return addKeys(padded, encode(math.floor(random() * JITTER_RANGE)))
end

---@param index unknown
---@return boolean
function M.isValidIndex(index)
  if type(index) ~= "string" or not index:match("^%w+$") then
    return false
  end
  local integerLength = getIntegerLength(getHead(index))
  return integerLength ~= nil and #index >= integerLength
end

---@param index? string
---@param random? fun(): number
---@return string
function M.getIndexAbove(index, random)
  if not M.isValidIndex(index) then
    return M.FIRST_INDEX
  end
  return generateJitteredKeyBetween(index, nil, random or getRandom)
end

---@param below string
---@param above? string
---@param random? fun(): number
---@return string
function M.getIndexBetween(below, above, random)
  local hasRoom = M.isValidIndex(above) and M.isBelow(below, above)
  if not hasRoom then
    return M.getIndexAbove(below, random)
  end
  return generateJitteredKeyBetween(below, above, random or getRandom)
end

return M
