local canvasOperations =
  require("discourse-graphs.components.canvas.utils.canvasOperations")
local console = require("discourse-graphs.utils.console")
local relationJsonUtils =
  require("discourse-graphs.components.canvas.utils.relationJsonUtils")
local relationTypeUtils =
  require("discourse-graphs.components.canvas.utils.relationTypeUtils")
local relationUtils =
  require("discourse-graphs.components.canvas.utils.relationUtils")
local relationsStore = require("discourse-graphs.utils.relationsStore")
local showToast =
  require("discourse-graphs.components.canvas.utils.toastUtils").showToast
local typeUtils = require("discourse-graphs.utils.typeUtils")

local M = {}

local ARROW_SHAPE_TYPE = "arrow"
local FAILURE_MESSAGES = {
  ["same-node"] = "Target must be a different discourse node",
  unbound = "Arrow must connect two discourse nodes",
  ["not-discourse-node"] = "Arrow must connect two discourse nodes",
  ["missing-type-id"] = "Could not convert this arrow to a relation",
}

---@class ArrowParams
---@field plugin DiscourseGraphPlugin
---@field model CanvasModel
---@field arrowId string

local resolveNativeArrowDiscoursePair = function(model, arrowId)
  local arrow = model.recordsById[arrowId]
  if not arrow or arrow.type ~= ARROW_SHAPE_TYPE then
    return nil, "not-arrow"
  end
  local bindings = relationUtils.getArrowBindings(model, arrow)
  if not bindings.start or not bindings["end"] then
    return nil, "unbound"
  end
  if bindings.start.toId == bindings["end"].toId then
    return nil, "same-node"
  end

  local startNode = model.recordsById[bindings.start.toId]
  local endNode = model.recordsById[bindings["end"].toId]
  local areNodes = relationTypeUtils.isDiscourseNodeShape(startNode)
    and relationTypeUtils.isDiscourseNodeShape(endNode)
  if not areNodes then
    return nil, "not-discourse-node"
  end
  local startNodeTypeId = relationTypeUtils.getDiscourseNodeTypeId(startNode)
  local endNodeTypeId = relationTypeUtils.getDiscourseNodeTypeId(endNode)
  if (startNodeTypeId or "") == "" or (endNodeTypeId or "") == "" then
    return nil, "missing-type-id"
  end
  return {
    startNode = startNode,
    endNode = endNode,
    startNodeTypeId = startNodeTypeId,
    endNodeTypeId = endNodeTypeId,
  }
end

---@param params ArrowParams
---@return ValidRelationType[]
function M.getValidRelationTypesForArrow(params)
  local pair = resolveNativeArrowDiscoursePair(params.model, params.arrowId)
  if not pair then
    return {}
  end
  return relationTypeUtils.getValidRelationTypesForNodePair({
    settings = params.plugin.settings,
    sourceNodeTypeId = pair.startNodeTypeId,
    targetNodeTypeId = pair.endNodeTypeId,
  })
end

local undoRelation = function(plugin, persisted, convertError)
  console.error("Could not convert the arrow", convertError)
  if not persisted.alreadyExisted then
    local _, removeError =
      relationsStore.removeRelationById(plugin, persisted.relationInstanceId)
    if removeError then
      console.error("Could not remove the relation", removeError)
    end
  end
  showToast({
    severity = "error",
    title = "Relation",
    description = "Could not convert the arrow on canvas. "
      .. "The relation was not saved.",
  })
end

local convertPersisted = function(params, label, persisted)
  local plugin = params.plugin
  local result = canvasOperations.replaceArrowWithRelation({
    plugin = plugin,
    canvasFile = params.canvasFile,
    arrowId = params.arrowId,
    relationTypeId = params.relationTypeId,
    relationInstanceId = persisted.relationInstanceId,
    text = label,
  })
  if result.outcome ~= "written" or not result.shapeId then
    undoRelation(plugin, persisted, result.error)
    return
  end
  if not persisted.alreadyExisted then
    showToast({
      severity = "success",
      title = "Relation Created",
      description = string.format(
        "Added %s relation between %s and %s",
        label,
        persisted.sourceFile.basename,
        persisted.targetFile.basename
      ),
    })
  end
  if params.onChange then
    params.onChange(result.shapeId)
  end
end

---@param params ArrowParams|{ canvasFile: TFile, relationTypeId: string, onChange?: fun(shapeId: string) }
function M.convertArrowToDiscourseRelation(params)
  local plugin = params.plugin
  local pair, reason =
    resolveNativeArrowDiscoursePair(params.model, params.arrowId)
  if not pair then
    if FAILURE_MESSAGES[reason] then
      showToast({
        severity = "warning",
        title = "Relation",
        description = FAILURE_MESSAGES[reason],
      })
    end
    return
  end
  local relationType =
    typeUtils.getRelationTypeById(plugin, params.relationTypeId)
  if not relationType then
    return
  end

  local isReverseOnly = relationTypeUtils.isReverseOnly({
    discourseRelations = plugin.settings.discourseRelations,
    relationType = relationType,
    sourceNodeTypeId = pair.startNodeTypeId,
    targetNodeTypeId = pair.endNodeTypeId,
  })
  local label = isReverseOnly and relationType.complement or relationType.label
  relationJsonUtils.persistRelationBetweenNodeShapes({
    plugin = plugin,
    canvasFile = params.canvasFile,
    startNode = isReverseOnly and pair.endNode or pair.startNode,
    endNode = isReverseOnly and pair.startNode or pair.endNode,
    relationTypeId = params.relationTypeId,
  }, function(persisted)
    if persisted then
      convertPersisted(params, label, persisted)
    end
  end)
end

return M
