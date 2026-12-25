local decorateTitle = require("discourse-graphs.utils.decorateTitle")

local M = {}

local CONTENT_CAPTURE = "(.-)"
local EMPTY_FORMAT_EXPRESSION = "^$"

local splitByPlaceholder = function(format)
  local parts = {}
  local position = 1
  while true do
    local first, last = format:find(decorateTitle.FORMAT_PLACEHOLDER, position)
    if not first then
      table.insert(parts, format:sub(position))
      return parts
    end
    table.insert(parts, format:sub(position, first - 1))
    position = last + 1
  end
end

---@param format string
---@return string
function M.getDiscourseNodeFormatInnerExpression(format)
  local parts = vim.tbl_map(vim.pesc, splitByPlaceholder(format))
  return table.concat(parts, CONTENT_CAPTURE)
end

---@param format string
---@return string
function M.getDiscourseNodeFormatExpression(format)
  if not format or format == "" then
    return EMPTY_FORMAT_EXPRESSION
  end
  return string.format("^%s$", M.getDiscourseNodeFormatInnerExpression(format))
end

return M
