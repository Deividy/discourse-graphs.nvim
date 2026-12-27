local date = require("discourse-graphs.utils.date")

local M = {}

local NANOID_ALPHABET =
  "useandom-26T198340PX75pxJACKVERYMINDBUSHWOLF_GQZbfghjklqvwyzrict"
local NANOID_DEFAULT_SIZE = 21
local NANOID_INDEX_MASK = 63
local DEFAULT_PREFIX = "dg"
local UUID_BYTES = 16
local UUID_VERSION_BYTE = 7
local UUID_VARIANT_BYTE = 9
local UUID_VERSION_DIGIT = "7"
local UUID_VARIANT_BITS = 0x80
local RAND_A_LIMIT = 0x1000
local RAND_B_HIGH_LIMIT = 0x40000000
local TIMESTAMP_LOW_LIMIT = 0x10000
local RANDOM_TAIL_BYTES = 4

local uuidState = { timestamp = -1, randA = 0, randBHigh = 0 }

local readRandomInteger = function(byteCount)
  local value = 0
  for _, byte in ipairs({ vim.uv.random(byteCount):byte(1, byteCount) }) do
    value = value * 256 + byte
  end
  return value
end

local resetCounter = function(timestamp)
  uuidState.timestamp = timestamp
  uuidState.randA = readRandomInteger(2) % RAND_A_LIMIT
  uuidState.randBHigh = readRandomInteger(4) % RAND_B_HIGH_LIMIT
end

local incrementCounter = function()
  uuidState.randBHigh = uuidState.randBHigh + 1
  if uuidState.randBHigh < RAND_B_HIGH_LIMIT then
    return
  end
  uuidState.randBHigh = 0
  uuidState.randA = uuidState.randA + 1
  if uuidState.randA < RAND_A_LIMIT then
    return
  end
  resetCounter(uuidState.timestamp + 1)
end

local advanceUuidState = function()
  local timestamp = date.now()
  if timestamp > uuidState.timestamp then
    resetCounter(timestamp)
    return
  end
  incrementCounter()
end

---@param size? integer
---@return string
function M.nanoid(size)
  size = size or NANOID_DEFAULT_SIZE
  local characters = {}
  for _, byte in ipairs({ vim.uv.random(size):byte(1, size) }) do
    local index = bit.band(byte, NANOID_INDEX_MASK) + 1
    table.insert(characters, NANOID_ALPHABET:sub(index, index))
  end
  return table.concat(characters)
end

---@return string
function M.uuidv4()
  local bytes = { vim.uv.random(UUID_BYTES):byte(1, UUID_BYTES) }
  bytes[UUID_VERSION_BYTE] =
    bit.bor(bit.band(bytes[UUID_VERSION_BYTE], 0x0f), 0x40)
  bytes[UUID_VARIANT_BYTE] =
    bit.bor(bit.band(bytes[UUID_VARIANT_BYTE], 0x3f), 0x80)
  local hex = table.concat(vim.tbl_map(function(byte)
    return string.format("%02x", byte)
  end, bytes))
  return string.format(
    "%s-%s-%s-%s-%s",
    hex:sub(1, 8),
    hex:sub(9, 12),
    hex:sub(13, 16),
    hex:sub(17, 20),
    hex:sub(21, 32)
  )
end

---@return string
function M.uuidv7()
  advanceUuidState()
  local timestamp = uuidState.timestamp
  local randBHigh = uuidState.randBHigh
  return string.format(
    "%08x-%04x-%s%03x-%02x%02x-%04x%08x",
    math.floor(timestamp / TIMESTAMP_LOW_LIMIT),
    timestamp % TIMESTAMP_LOW_LIMIT,
    UUID_VERSION_DIGIT,
    uuidState.randA,
    UUID_VARIANT_BITS + math.floor(randBHigh / 0x1000000),
    math.floor(randBHigh / 0x10000) % 0x100,
    randBHigh % 0x10000,
    readRandomInteger(RANDOM_TAIL_BYTES)
  )
end

---@param prefix? string
---@return string
function M.generateUid(prefix)
  return string.format("%s_%s", prefix or DEFAULT_PREFIX, M.nanoid())
end

return M
