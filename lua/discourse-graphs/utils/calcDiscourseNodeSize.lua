local measureNodeText =
  require("discourse-graphs.utils.measureNodeText").measureNodeText
local nodeConstants =
  require("discourse-graphs.components.canvas.shapes.nodeConstants")
local typeUtils = require("discourse-graphs.utils.typeUtils")

local M = {}

---@class CalcNodeSizeParams
---@field title string
---@field nodeTypeId string
---@field imageSrc? string
---@field plugin DiscourseGraphPlugin
---@field size? string
---@field fontFamily? string

---@param params CalcNodeSizeParams
---@return NodeSize
function M.calcDiscourseNodeSize(params)
  local nodeType = typeUtils.getNodeTypeById(params.plugin, params.nodeTypeId)
  local measured = measureNodeText({
    title = params.title,
    size = params.size,
    fontFamily = params.fontFamily,
  })
  if params.imageSrc and nodeType and nodeType.keyImage then
    return measured
  end
  return {
    w = measured.w,
    h = measured.h + nodeConstants.EXTRA_BOTTOM_SPACING,
  }
end

return M
