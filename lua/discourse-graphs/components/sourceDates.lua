local localeDate = require("discourse-graphs.utils.localeDate")

local M = {}

local MAX_EPOCH_MS = 8.64e15

---@class SourceDate
---@field label string
---@field title string

---@class SourceDates
---@field createdAt SourceDate
---@field modifiedAt SourceDate

local isValidEpochMs = function(value)
  return type(value) == "number"
    and value == value
    and math.abs(value) <= MAX_EPOCH_MS
end

local formatSourceDate = function(params)
  return {
    label = localeDate.formatDate(params),
    title = localeDate.formatTimestamp(params),
  }
end

---@param params { isImported: boolean, lastModified: unknown, stat?: { ctime: integer, mtime: integer }, locale?: string, timeZone?: string }
---@return SourceDates?
function M.getSourceDates(params)
  local stat = params.stat
  if not params.isImported or not stat then
    return nil
  end

  local modifiedAt = isValidEpochMs(params.lastModified) and params.lastModified
    or stat.mtime

  return {
    createdAt = formatSourceDate({
      epochMs = stat.ctime,
      locale = params.locale,
      timeZone = params.timeZone,
    }),
    modifiedAt = formatSourceDate({
      epochMs = modifiedAt,
      locale = params.locale,
      timeZone = params.timeZone,
    }),
  }
end

return M
