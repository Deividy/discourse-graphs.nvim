local canvasRecords =
  require("discourse-graphs.components.canvas.utils.canvasRecords")
local indexKey = require("discourse-graphs.components.canvas.utils.indexKey")
local relationShape =
  require("discourse-graphs.components.canvas.shapes.DiscourseRelationShape")
local relationUtils =
  require("discourse-graphs.components.canvas.utils.relationUtils")

local M = {}

local isAbove = function(left, right)
  return indexKey.isBelow(tostring(right.index), tostring(left.index))
end

local getHighestSibling = function(model, arrow, bindings)
  local toSibling = function(binding)
    local shape = binding and model.recordsById[binding.toId]
    return canvasRecords.getShapeNearestSibling(model, arrow, shape)
  end
  local startSibling = toSibling(bindings.start)
  local endSibling = toSibling(bindings["end"])
  if not startSibling or not endSibling then
    return startSibling or endSibling
  end
  return isAbove(startSibling, endSibling) and startSibling or endSibling
end

local getNextParentId = function(model, arrow, bindings)
  local pageId = canvasRecords.getPageId(model, arrow)
  local startShape = bindings.start and model.recordsById[bindings.start.toId]
  local endShape = bindings["end"] and model.recordsById[bindings["end"].toId]
  if startShape and endShape then
    return canvasRecords.findCommonAncestor(model, startShape, endShape)
      or pageId
  end
  local boundShape = startShape or endShape
  if boundShape and boundShape.parentId == arrow.parentId then
    return arrow.parentId
  end
  return pageId
end

local moveAboveSibling = function(model, arrow, highestSibling)
  local higherSiblings = vim.tbl_filter(function(sibling)
    return isAbove(sibling, highestSibling)
  end, model.childrenByParentId[highestSibling.parentId] or {})
  if #higherSiblings == 0 then
    arrow.index = indexKey.getIndexAbove(highestSibling.index)
    return
  end

  local nextNonArrow = vim.iter(higherSiblings):find(function(sibling)
    return sibling.type ~= arrow.type
  end)
  local isInPlace = isAbove(arrow, highestSibling)
    and (not nextNonArrow or isAbove(nextNonArrow, arrow))
  if isInPlace then
    return
  end
  arrow.index =
    indexKey.getIndexBetween(highestSibling.index, higherSiblings[1].index)
end

---@param data TLData
---@param arrowId string
function M.reparentArrow(data, arrowId)
  local model = canvasRecords.makeModel(data)
  local arrow = model.recordsById[arrowId]
  if not arrow or not canvasRecords.getPageId(model, arrow) then
    return
  end
  local bindings = relationUtils.getArrowBindings(model, arrow)
  if not bindings.start and not bindings["end"] then
    return
  end

  local nextParentId = getNextParentId(model, arrow, bindings)
  if nextParentId ~= arrow.parentId then
    canvasRecords.reparentShape(data, arrowId, nextParentId)
    model = canvasRecords.makeModel(data)
  end
  local highestSibling = getHighestSibling(model, arrow, bindings)
  if highestSibling then
    moveAboveSibling(model, arrow, highestSibling)
  end
end

---@param data TLData
---@param params BuildRelationBindingRecordParams
function M.createBinding(data, params)
  canvasRecords.addRecord(
    data,
    relationShape.buildRelationBindingRecord(params)
  )
  M.reparentArrow(data, params.fromId)
end

---@param params { model: CanvasModel, arrow: table, terminal: "start"|"end" }
function M.updateArrowTerminal(params)
  local arrow, terminal = params.arrow, params.terminal
  local point = relationUtils.getArrowInfo(params.model, arrow)[terminal]
  arrow.props[terminal] = relationShape.makePoint(point.x, point.y)
end

return M
