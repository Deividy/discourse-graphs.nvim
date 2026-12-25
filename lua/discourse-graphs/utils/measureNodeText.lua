local nodeConstants =
  require("discourse-graphs.components.canvas.shapes.nodeConstants")

local M = {}

local FONT_SIZES = { s = 18, m = 24, l = 36, xl = 44 }
local GLYPH_WIDTH_RATIOS = { draw = 0.55, sans = 0.55, serif = 0.5, mono = 0.6 }
local DEFAULT_SIZE = "s"
local DEFAULT_FONT_FAMILY = "draw"
local EMPTY_TITLE = "..."
local CHROME_PX = 2
  * (
    nodeConstants.CONTAINER_PADDING_PX
    + nodeConstants.CONTAINER_BORDER_WIDTH_PX
    + nodeConstants.TITLE_MARGIN_PX
  )

---@class NodeSize
---@field w number
---@field h number

---@param params { title: string, size?: string, fontFamily?: string }
---@return NodeSize
function M.measureNodeText(params)
  local fontSize = FONT_SIZES[params.size or DEFAULT_SIZE]
    or FONT_SIZES[DEFAULT_SIZE]
  local ratio = GLYPH_WIDTH_RATIOS[params.fontFamily or DEFAULT_FONT_FAMILY]
    or GLYPH_WIDTH_RATIOS[DEFAULT_FONT_FAMILY]
  local title = params.title ~= "" and params.title or EMPTY_TITLE
  local textWidth = vim.fn.strdisplaywidth(title) * fontSize * ratio

  local width = math.max(
    nodeConstants.MIN_NODE_WIDTH,
    math.min(nodeConstants.MAX_NODE_WIDTH, math.ceil(textWidth) + CHROME_PX)
  )
  local lineCount = math.max(1, math.ceil(textWidth / (width - CHROME_PX)))
  local textHeight = lineCount * fontSize * nodeConstants.TITLE_LINE_HEIGHT
  return { w = width, h = math.ceil(textHeight) + CHROME_PX }
end

return M
