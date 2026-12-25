local jsString = require("discourse-graphs.utils.jsString")
local colorUtils = require("discourse-graphs.utils.colorUtils")

local M = {}

local BADGE_TEXT_LENGTH = 3

---@class NodeTypeBadge
---@field text string
---@field baseColor string
---@field backgroundColor string
---@field textColor string

---@param source string
---@return string
function M.formatNodeTypeBadgeText(source)
  local text = jsString.trim((source:gsub("^#+", "")))
  return vim.fn.toupper(vim.fn.strcharpart(text, 0, BADGE_TEXT_LENGTH))
end

---@param params { nodeType: DiscourseNode, nodeIndex: integer }
---@return NodeTypeBadge
function M.getNodeTypeBadge(params)
  local nodeType = params.nodeType
  local hasTag = type(nodeType.tag) == "string"
    and jsString.trim(nodeType.tag) ~= ""
  local colors = colorUtils.getNodeTagColors(nodeType, params.nodeIndex)
  return {
    text = M.formatNodeTypeBadgeText(
      hasTag and jsString.trim(nodeType.tag) or nodeType.name
    ),
    baseColor = colors.baseColor,
    backgroundColor = colors.backgroundColor,
    textColor = colors.textColor,
  }
end

return M
