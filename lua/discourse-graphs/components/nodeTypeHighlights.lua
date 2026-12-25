local getNodeTypeBadge =
  require("discourse-graphs.utils.nodeTypeBadge").getNodeTypeBadge

local M = {}

local HEX_COLOR = "^#%x%x%x%x%x%x$"
local BADGE_GROUP = "DgNodeTypeBadge"
local COLOR_GROUP = "DgNodeTypeCandidate"

---@param nodeIndex integer
---@return string
function M.getBadgeGroup(nodeIndex)
  return BADGE_GROUP .. nodeIndex
end

---@param nodeIndex integer
---@return string
function M.getColorGroup(nodeIndex)
  return COLOR_GROUP .. nodeIndex
end

---@param nodeTypes DiscourseNode[]
function M.define(nodeTypes)
  for nodeIndex, nodeType in ipairs(nodeTypes) do
    local badge = getNodeTypeBadge({
      nodeType = nodeType,
      nodeIndex = nodeIndex,
    })
    local hasHexColors = badge.backgroundColor:match(HEX_COLOR)
      and badge.textColor:match(HEX_COLOR)
      and badge.baseColor:match(HEX_COLOR)
    if hasHexColors then
      vim.api.nvim_set_hl(0, M.getBadgeGroup(nodeIndex), {
        bg = badge.backgroundColor,
        fg = badge.textColor,
        bold = true,
      })
      vim.api.nvim_set_hl(0, M.getColorGroup(nodeIndex), {
        fg = badge.baseColor,
        bold = true,
      })
    end
  end
end

return M
