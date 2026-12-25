local json = require("discourse-graphs.utils.json")
local nodeShape =
  require("discourse-graphs.components.canvas.shapes.DiscourseNodeShape")

local M = {}

M.DISCOURSE_RELATION_SHAPE_TYPE = "discourse-relation"

local PROPS_KEYS = {
  "dash",
  "size",
  "fill",
  "color",
  "labelColor",
  "bend",
  "start",
  "end",
  "arrowheadStart",
  "arrowheadEnd",
  "text",
  "labelPosition",
  "font",
  "scale",
  "kind",
  "elbowMidPoint",
  "relationTypeId",
}
local POINT_KEYS = { "x", "y" }
local BINDING_RECORD_KEYS =
  { "meta", "id", "type", "fromId", "toId", "props", "typeName" }
local BINDING_PROPS_KEYS =
  { "isPrecise", "isExact", "normalizedAnchor", "snap", "terminal" }

---@class VecLike
---@field x number
---@field y number

---@class BuildDiscourseRelationShapeRecordParams
---@field id string
---@field x number
---@field y number
---@field index string
---@field parentId string
---@field rotation? number
---@field opacity? number
---@field keys? string[]
---@field meta? table
---@field props table

---@class BuildRelationBindingRecordParams
---@field id string
---@field fromId string
---@field toId string
---@field terminal "start"|"end"
---@field normalizedAnchor VecLike
---@field isPrecise? boolean
---@field isExact? boolean
---@field snap? string

---@param x number
---@param y number
---@return VecLike
function M.makePoint(x, y)
  return json.object({ x = x, y = y }, POINT_KEYS)
end

---@return table
function M.getDefaultProps()
  return {
    dash = "draw",
    size = "m",
    fill = "none",
    color = "black",
    labelColor = "black",
    bend = 0,
    start = M.makePoint(0, 0),
    ["end"] = M.makePoint(100, 0),
    arrowheadStart = "none",
    arrowheadEnd = "arrow",
    text = "",
    labelPosition = 0.5,
    font = "draw",
    scale = 1,
    kind = "arc",
    elbowMidPoint = 0,
    relationTypeId = "",
  }
end

---@param params BuildDiscourseRelationShapeRecordParams
---@return table
function M.buildDiscourseRelationShapeRecord(params)
  local props = vim.tbl_extend("force", M.getDefaultProps(), params.props)
  return json.object({
    id = params.id,
    typeName = "shape",
    type = M.DISCOURSE_RELATION_SHAPE_TYPE,
    x = params.x,
    y = params.y,
    rotation = params.rotation or 0,
    index = params.index,
    parentId = params.parentId,
    isLocked = false,
    opacity = params.opacity or 1,
    meta = params.meta and json.isObject(params.meta) and params.meta
      or json.object({}),
    props = json.object(props, PROPS_KEYS),
  }, params.keys or nodeShape.SHAPE_RECORD_KEYS)
end

---@param params BuildRelationBindingRecordParams
---@return table
function M.buildRelationBindingRecord(params)
  local anchor = params.normalizedAnchor
  return json.object({
    meta = json.object({}),
    id = params.id,
    type = M.DISCOURSE_RELATION_SHAPE_TYPE,
    fromId = params.fromId,
    toId = params.toId,
    props = json.object({
      isPrecise = params.isPrecise == true,
      isExact = params.isExact == true,
      normalizedAnchor = M.makePoint(anchor.x, anchor.y),
      snap = params.snap or "none",
      terminal = params.terminal,
    }, BINDING_PROPS_KEYS),
    typeName = "binding",
  }, BINDING_RECORD_KEYS)
end

return M
