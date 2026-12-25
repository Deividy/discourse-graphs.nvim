local json = require("discourse-graphs.utils.json")

local M = {}

M.DISCOURSE_NODE_SHAPE_TYPE = "discourse-node"

local COMMON_KEYS =
  { "x", "y", "rotation", "isLocked", "opacity", "meta", "id" }

M.SHAPE_RECORD_KEYS = vim.list_extend(
  vim.list_slice(COMMON_KEYS),
  { "typeName", "type", "index", "parentId", "props" }
)
M.CREATED_RECORD_KEYS = vim.list_extend(
  vim.list_slice(COMMON_KEYS),
  { "type", "props", "parentId", "index", "typeName" }
)
M.CONVERTED_NODE_RECORD_KEYS = vim.list_extend(
  vim.list_slice(COMMON_KEYS),
  { "type", "parentId", "props", "index", "typeName" }
)
M.CONVERTED_RELATION_RECORD_KEYS = vim.list_extend(
  vim.list_slice(COMMON_KEYS),
  { "type", "parentId", "index", "props", "typeName" }
)

local PROPS_KEYS = {
  "w",
  "h",
  "src",
  "title",
  "nodeTypeId",
  "imageSrc",
  "size",
  "fontFamily",
}

---@class DiscourseNodeShapeProps
---@field w number
---@field h number
---@field src string|vim.NIL
---@field title string
---@field nodeTypeId string
---@field imageSrc? string
---@field size string
---@field fontFamily string

---@class DiscourseNodeShape
---@field id string
---@field typeName "shape"
---@field type "discourse-node"
---@field x number
---@field y number
---@field rotation number
---@field index string
---@field parentId string
---@field isLocked boolean
---@field opacity number
---@field meta table
---@field props DiscourseNodeShapeProps

---@class BuildDiscourseNodeShapeRecordParams
---@field id string
---@field x number
---@field y number
---@field index string
---@field parentId string
---@field rotation? number
---@field keys? string[]
---@field props table

---@type DiscourseNodeShapeProps
M.DEFAULT_DISCOURSE_NODE_PROPS = {
  w = 200,
  h = 100,
  src = vim.NIL,
  title = "",
  nodeTypeId = "",
  size = "s",
  fontFamily = "sans",
}

---@param params BuildDiscourseNodeShapeRecordParams
---@return DiscourseNodeShape
function M.buildDiscourseNodeShapeRecord(params)
  local props =
    vim.tbl_extend("force", M.DEFAULT_DISCOURSE_NODE_PROPS, params.props)
  return json.object({
    id = params.id,
    typeName = "shape",
    type = M.DISCOURSE_NODE_SHAPE_TYPE,
    x = params.x,
    y = params.y,
    rotation = params.rotation or 0,
    index = params.index,
    parentId = params.parentId,
    isLocked = false,
    opacity = 1,
    meta = json.object({}),
    props = json.object(props, PROPS_KEYS),
  }, params.keys or M.SHAPE_RECORD_KEYS)
end

return M
