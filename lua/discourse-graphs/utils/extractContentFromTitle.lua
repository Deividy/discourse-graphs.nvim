local decorateTitle = require("discourse-graphs.utils.decorateTitle")
local getDiscourseNodeFormatExpression = require(
  "discourse-graphs.utils.getDiscourseNodeFormatExpression"
).getDiscourseNodeFormatExpression
local jsString = require("discourse-graphs.utils.jsString")

local M = {}

local findContentIndex = function(format)
  for index, placeholder in ipairs(decorateTitle.findPlaceholders(format)) do
    if placeholder:lower() == decorateTitle.CONTENT_PLACEHOLDER then
      return index
    end
  end
  return nil
end

---@param format string
---@param title string
---@return string
function M.extractContentFromTitle(format, title)
  local contentIndex = findContentIndex(format)
  if not contentIndex then
    return title
  end
  local captures = { title:match(getDiscourseNodeFormatExpression(format)) }
  local content = captures[contentIndex]
  if content == nil then
    return title
  end
  return jsString.trim(content)
end

return M
