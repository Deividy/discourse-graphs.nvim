local canvasRecords =
  require("discourse-graphs.components.canvas.utils.canvasRecords")
local relationBinding =
  require("discourse-graphs.components.canvas.shapes.DiscourseRelationBinding")

local M = {}

local ARROW_BINDING_TYPE = "arrow"

local isolateArrow = function(data, binding)
  local model = canvasRecords.makeModel(data)
  local arrow = model.recordsById[binding.fromId]
  local hasTerminal = arrow
    and type(arrow.props) == "table"
    and type(binding.props) == "table"
    and arrow.props[binding.props.terminal] ~= nil
  if hasTerminal then
    relationBinding.updateArrowTerminal({
      model = model,
      arrow = arrow,
      terminal = binding.props.terminal,
    })
  end
  canvasRecords.removeRecords(data, { [binding.id] = true })
end

local isolateArrows = function(data, removedIds)
  local model = canvasRecords.makeModel(data)
  local arrowIds = {}
  for id in pairs(removedIds) do
    for _, binding in ipairs(model.bindingsByToId[id] or {}) do
      local isKeptArrow = binding.type == ARROW_BINDING_TYPE
        and not removedIds[binding.fromId]
      if isKeptArrow then
        isolateArrow(data, binding)
        arrowIds[binding.fromId] = true
      end
    end
  end
  return arrowIds
end

local listGroupIds = function(model, removedIds)
  local groupIds = {}
  for id in pairs(removedIds) do
    local record = model.recordsById[id]
    local parent = record and model.recordsById[record.parentId]
    local isKeptGroup = parent
      and parent.type == canvasRecords.GROUP_SHAPE_TYPE
      and not removedIds[parent.id]
    if isKeptGroup then
      groupIds[parent.id] = true
    end
  end
  return groupIds
end

local leaveGroup = function(data, child, group)
  canvasRecords.reparentShape(data, child.id, group.parentId)
  local model = canvasRecords.makeModel(data)
  for _, binding in ipairs(model.bindingsByToId[child.id] or {}) do
    relationBinding.reparentArrow(data, binding.fromId)
  end
end

local deleteShape
local dissolveGroup = function(data, groupId, removedIds)
  local model = canvasRecords.makeModel(data)
  local group = model.recordsById[groupId]
  local children = model.childrenByParentId[groupId] or {}
  if not group or #children > 1 then
    return
  end
  if children[1] then
    leaveGroup(data, children[1], group)
  end
  deleteShape(data, groupId, removedIds)
end

deleteShape = function(data, shapeId, allRemovedIds)
  local model = canvasRecords.makeModel(data)
  local removedIds = canvasRecords.collectRemovals(model, shapeId)
  local groupIds = listGroupIds(model, removedIds)
  local arrowIds = isolateArrows(data, removedIds)
  canvasRecords.removeRecords(data, removedIds)
  for id in pairs(removedIds) do
    allRemovedIds[id] = true
  end
  for groupId in pairs(groupIds) do
    dissolveGroup(data, groupId, allRemovedIds)
  end
  for arrowId in pairs(arrowIds) do
    relationBinding.reparentArrow(data, arrowId)
  end
  return allRemovedIds
end

---@param data TLData
---@param shapeId string
---@return table<string, boolean>
function M.deleteShape(data, shapeId)
  return deleteShape(data, shapeId, {})
end

return M
