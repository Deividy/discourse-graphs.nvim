local decorateTitle = require("discourse-graphs.utils.decorateTitle")
local jsString = require("discourse-graphs.utils.jsString")

local M = {}

local INVALID_FILENAME_CHARS = "[#%^%[%]|/\\]"

---@class ValidationResult
---@field isValid boolean
---@field error? string

---@class NodeFormatValidationParams
---@field format string
---@field currentNode DiscourseNode
---@field allNodes DiscourseNode[]

---@class NodeNameValidationParams
---@field name string
---@field currentNode DiscourseNode
---@field allNodes DiscourseNode[]

---@class AllNodesValidation
---@field hasErrors boolean
---@field errorMap table<integer, string>

local makeInvalid = function(message)
  return { isValid = false, error = message }
end

local findUnsupportedPlaceholders = function(format)
  local unsupported = {}
  local isListed = {}
  for _, placeholder in ipairs(decorateTitle.findPlaceholders(format)) do
    local isContent = placeholder:lower() == decorateTitle.CONTENT_PLACEHOLDER
    if not isContent and not isListed[placeholder] then
      isListed[placeholder] = true
      table.insert(unsupported, placeholder)
    end
  end
  return unsupported
end

local hasOtherNodeWith = function(params, field, value)
  for _, node in ipairs(params.allNodes) do
    if node.id ~= params.currentNode.id and node[field] == value then
      return true
    end
  end
  return false
end

---@param format string
---@return ValidationResult
function M.checkInvalidChars(format)
  local invalidChar = format:match(INVALID_FILENAME_CHARS)
  if invalidChar then
    return makeInvalid(
      string.format(
        "Node contains invalid character: %s. "
          .. "Characters #, ^, [, ], |, /, \\ cannot be used in filenames.",
        invalidChar
      )
    )
  end
  return { isValid = true }
end

---@param params NodeFormatValidationParams
---@return ValidationResult
function M.validateNodeFormat(params)
  local format = params.format
  if not format or format == "" then
    return makeInvalid("Format cannot be empty")
  end

  if format:find("[[", 1, true) or format:find("]]", 1, true) then
    return makeInvalid("Format should not contain double brackets [[ or ]]")
  end

  if not format:find("{content}", 1, true) then
    return makeInvalid('Format must include the placeholder "{content}"')
  end

  local unsupportedPlaceholders = findUnsupportedPlaceholders(format)
  if #unsupportedPlaceholders > 0 then
    return makeInvalid(
      string.format(
        "Format contains unsupported placeholder%s: %s. Only %s is supported.",
        #unsupportedPlaceholders > 1 and "s" or "",
        table.concat(unsupportedPlaceholders, ", "),
        decorateTitle.CONTENT_PLACEHOLDER
      )
    )
  end

  local invalidCharsResult = M.checkInvalidChars(format)
  if not invalidCharsResult.isValid then
    return invalidCharsResult
  end

  if hasOtherNodeWith(params, "format", format) then
    return makeInvalid("Format must be unique across all node types")
  end

  return { isValid = true }
end

---@param format string
---@return string
function M.normalizeImportedNodeFormat(format)
  if M.checkInvalidChars(format).isValid then
    return format
  end
  local withoutInvalidChars = format:gsub(INVALID_FILENAME_CHARS, "")
  return jsString.trim(jsString.collapseWhitespace(withoutInvalidChars))
end

---@param params NodeNameValidationParams
---@return ValidationResult
function M.validateNodeName(params)
  local name = params.name
  if not name or jsString.trim(name) == "" then
    return makeInvalid("Name is required")
  end

  if hasOtherNodeWith(params, "name", name) then
    return makeInvalid("Name must be unique")
  end

  return { isValid = true }
end

return M
