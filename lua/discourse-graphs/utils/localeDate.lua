local M = {}

local MS_PER_SECOND = 1000
local UTC_TIME_ZONE = "UTC"
local UTC_FORMAT_PREFIX = "!"
local NOON_HOUR = 12
local DEFAULT_LOCALE = "en-US"
local LOCALE_VARIABLES = { "LC_ALL", "LC_TIME", "LANG" }
local LOCALE_NAME = "^(%a%a%a?)[_-]?(%a*)"
local ENGLISH_MONTHS = "Jan Feb Mar Apr May Jun Jul Aug Sep Oct Nov Dec"
local BRITISH_MONTHS = "Jan Feb Mar Apr May Jun Jul Aug Sept Oct Nov Dec"
local PORTUGUESE_MONTHS =
  "jan. fev. mar. abr. mai. jun. jul. ago. set. out. nov. dez."
local SPANISH_MONTHS = "ene feb mar abr may jun jul ago sept oct nov dic"
local FRENCH_MONTHS =
  "janv. févr. mars avr. mai juin juil. août sept. oct. nov. déc."
local GERMAN_MONTHS =
  "Jan. Feb. März Apr. Mai Juni Juli Aug. Sept. Okt. Nov. Dez."
local ITALIAN_MONTHS = "gen feb mar apr mag giu lug ago set ott nov dic"
local DUTCH_MONTHS = "jan feb mrt apr mei jun jul aug sep okt nov dec"

---@class LocaleDateFormat
---@field months string
---@field date string
---@field timestampDate? string
---@field hasTwelveHours? boolean

---@type table<string, LocaleDateFormat>
local FORMATS = {
  ["en-US"] = {
    months = ENGLISH_MONTHS,
    date = "{month} {day}, {year}",
    hasTwelveHours = true,
  },
  ["en-GB"] = { months = BRITISH_MONTHS, date = "{day} {month} {year}" },
  en = {
    months = ENGLISH_MONTHS,
    date = "{month} {day}, {year}",
    hasTwelveHours = true,
  },
  pt = { months = PORTUGUESE_MONTHS, date = "{day} de {month} de {year}" },
  es = { months = SPANISH_MONTHS, date = "{day} {month} {year}" },
  fr = { months = FRENCH_MONTHS, date = "{day} {month} {year}" },
  de = {
    months = GERMAN_MONTHS,
    date = "{day}. {month} {year}",
    timestampDate = "{paddedDay}.{paddedMonth}.{year}",
  },
  it = { months = ITALIAN_MONTHS, date = "{day} {month} {year}" },
  nl = { months = DUTCH_MONTHS, date = "{day} {month} {year}" },
}

---@class LocaleDateParams
---@field epochMs number
---@field locale? string
---@field timeZone? string

---@return string
function M.getRuntimeLocale()
  for _, name in ipairs(LOCALE_VARIABLES) do
    local value = vim.env[name]
    if value and value ~= "" then
      return value
    end
  end
  return DEFAULT_LOCALE
end

local getFormat = function(locale)
  local language, region = (locale or M.getRuntimeLocale()):match(LOCALE_NAME)
  if not language then
    return FORMATS[DEFAULT_LOCALE]
  end
  language = language:lower()
  return FORMATS[language .. "-" .. region:upper()]
    or FORMATS[language]
    or FORMATS[DEFAULT_LOCALE]
end

local readParts = function(params)
  local prefix = params.timeZone == UTC_TIME_ZONE and UTC_FORMAT_PREFIX or ""
  local seconds = math.floor(params.epochMs / MS_PER_SECOND)
  return os.date(prefix .. "*t", seconds)
end

local fillDate = function(pattern, format, parts)
  local values = {
    day = tostring(parts.day),
    month = vim.split(format.months, " ")[parts.month],
    year = tostring(parts.year),
    paddedDay = string.format("%02d", parts.day),
    paddedMonth = string.format("%02d", parts.month),
  }
  return (pattern:gsub("{(%a+)}", values))
end

local formatTime = function(format, parts)
  if not format.hasTwelveHours then
    return string.format("%02d:%02d", parts.hour, parts.min)
  end
  local hour = parts.hour % NOON_HOUR
  return string.format(
    "%d:%02d %s",
    hour == 0 and NOON_HOUR or hour,
    parts.min,
    parts.hour < NOON_HOUR and "AM" or "PM"
  )
end

---@param params LocaleDateParams
---@return string
function M.formatDate(params)
  local format = getFormat(params.locale)
  return fillDate(format.date, format, readParts(params))
end

---@param params LocaleDateParams
---@return string
function M.formatTimestamp(params)
  local format = getFormat(params.locale)
  local parts = readParts(params)
  local date = fillDate(format.timestampDate or format.date, format, parts)
  return date .. ", " .. formatTime(format, parts)
end

return M
