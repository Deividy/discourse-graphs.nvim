local M = {}

local MS_PER_SECOND = 1000
local MICROSECONDS_PER_MS = 1000
local SECONDS_PER_DAY = 86400
local TIMESTAMP_PATTERN = "^(%d+)-(%d+)-(%d+)[T ](%d+):(%d+):(%d+)%.?(%d*)"
local FRACTION_DIGITS = 3

local toDaysFromCivil = function(year, month, day)
  local shiftedYear = month <= 2 and year - 1 or year
  local era = math.floor(shiftedYear / 400)
  local yearOfEra = shiftedYear - era * 400
  local shiftedMonth = (month + 9) % 12
  local dayOfYear = math.floor((153 * shiftedMonth + 2) / 5) + day - 1
  local dayOfEra = yearOfEra * 365
    + math.floor(yearOfEra / 4)
    - math.floor(yearOfEra / 100)
    + dayOfYear
  return era * 146097 + dayOfEra - 719468
end

---@return integer
function M.now()
  local seconds, microseconds = vim.uv.gettimeofday()
  return seconds * MS_PER_SECOND
    + math.floor(microseconds / MICROSECONDS_PER_MS)
end

---@param epochMs integer
---@return string
function M.toISOString(epochMs)
  local seconds = math.floor(epochMs / MS_PER_SECOND)
  return string.format(
    "%s.%03dZ",
    os.date("!%Y-%m-%dT%H:%M:%S", seconds),
    epochMs % MS_PER_SECOND
  )
end

---@param text string
---@return integer?
function M.toEpochMs(text)
  local year, month, day, hour, minute, second, fraction =
    text:match(TIMESTAMP_PATTERN)
  if not year then
    return nil
  end
  local days = toDaysFromCivil(tonumber(year), tonumber(month), tonumber(day))
  local seconds = days * SECONDS_PER_DAY
    + tonumber(hour) * 3600
    + tonumber(minute) * 60
    + tonumber(second)
  local milliseconds = (fraction .. "000"):sub(1, FRACTION_DIGITS)
  return seconds * MS_PER_SECOND + tonumber(milliseconds)
end

return M
