local date = require("discourse-graphs.utils.date")
local generateUid = require("discourse-graphs.utils.generateUid").generateUid
local json = require("discourse-graphs.utils.json")
local nodeShape =
  require("discourse-graphs.components.canvas.shapes.DiscourseNodeShape")
local tldrawColors = require("discourse-graphs.utils.tldrawColors")
local typeUtils = require("discourse-graphs.utils.typeUtils")
local types = require("discourse-graphs.types")

local M = {}

---@class RelationDirection
---@field direct boolean
---@field reverse boolean

---@class RelationDirectionParams
---@field discourseRelations DiscourseRelation[]
---@field relationTypeId string
---@field sourceNodeTypeId string
---@field targetNodeTypeId string

---@class ValidRelationType
---@field id string
---@field label string
---@field color string

---@param shape table?
---@return boolean
function M.isDiscourseNodeShape(shape)
  return type(shape) == "table"
    and shape.type == nodeShape.DISCOURSE_NODE_SHAPE_TYPE
end

---@param shape unknown
---@return string?
function M.getDiscourseNodeTypeId(shape)
  if type(shape) ~= "table" or type(shape.props) ~= "table" then
    return nil
  end
  local nodeTypeId = shape.props.nodeTypeId
  return type(nodeTypeId) == "string" and nodeTypeId or nil
end

---@param params RelationDirectionParams
---@return RelationDirection
function M.getRelationDirection(params)
  local direct = false
  local reverse = false
  for _, relation in ipairs(params.discourseRelations) do
    if relation.relationshipTypeId == params.relationTypeId then
      if
        relation.sourceId == params.sourceNodeTypeId
        and relation.destinationId == params.targetNodeTypeId
      then
        direct = true
      end
      if
        relation.sourceId == params.targetNodeTypeId
        and relation.destinationId == params.sourceNodeTypeId
      then
        reverse = true
      end
    end
  end
  return { direct = direct, reverse = reverse }
end

---@param params { discourseRelations: DiscourseRelation[], relationType: DiscourseRelationType, sourceNodeTypeId: string, targetNodeTypeId: string }
---@return boolean
function M.isReverseOnly(params)
  local direction = M.getRelationDirection({
    discourseRelations = params.discourseRelations,
    relationTypeId = params.relationType.id,
    sourceNodeTypeId = params.sourceNodeTypeId,
    targetNodeTypeId = params.targetNodeTypeId,
  })
  return direction.reverse and not direction.direct
end

---@param params { discourseRelations: DiscourseRelation[], relationType: DiscourseRelationType, sourceNodeTypeId: string, targetNodeTypeId: string }
---@return string
function M.getRelationLabelForDirection(params)
  return M.isReverseOnly(params) and params.relationType.complement
    or params.relationType.label
end

---@param color string?
---@return string
function M.toPaletteColor(color)
  local palette = tldrawColors.COLOR_PALETTE
  return palette[color] or palette["black"]
end

---@param params { settings: Settings, sourceNodeTypeId: string, targetNodeTypeId: string }
---@return ValidRelationType[]
function M.getValidRelationTypesForNodePair(params)
  local validTypes = {}
  for _, relationType in ipairs(params.settings.relationTypes) do
    local direction = M.getRelationDirection({
      discourseRelations = params.settings.discourseRelations,
      relationTypeId = relationType.id,
      sourceNodeTypeId = params.sourceNodeTypeId,
      targetNodeTypeId = params.targetNodeTypeId,
    })
    if direction.direct or direction.reverse then
      table.insert(validTypes, {
        id = relationType.id,
        label = relationType.label,
        color = M.toPaletteColor(relationType.color),
      })
    end
  end
  return validTypes
end

---@param params RelationDirectionParams
---@return boolean
function M.isValidRelationConnection(params)
  local direction = M.getRelationDirection(params)
  return direction.direct or direction.reverse
end

---@param params { settings: Settings, sourceNodeTypeId: string, targetNodeTypeId: string }
---@return DiscourseRelationType[]
function M.getAssociableRelationTypesForNodePair(params)
  return vim.tbl_filter(function(relationType)
    return typeUtils.isAcceptedSchema(relationType)
      and not M.isValidRelationConnection({
        discourseRelations = params.settings.discourseRelations,
        relationTypeId = relationType.id,
        sourceNodeTypeId = params.sourceNodeTypeId,
        targetNodeTypeId = params.targetNodeTypeId,
      })
  end, params.settings.relationTypes)
end

local withoutId = function(items, id)
  return vim.tbl_filter(function(item)
    return item.id ~= id
  end, items)
end

local saveTypes = function(plugin, addedTypes)
  local pluginRegistry = require("discourse-graphs.plugin")
  local result = pluginRegistry.saveSettings(plugin, function(settings)
    for key, item in pairs(addedTypes) do
      table.insert(settings[key], item)
    end
  end)
  if not result.error then
    return true, nil
  end
  for key, item in pairs(addedTypes) do
    plugin.settings[key] = withoutId(plugin.settings[key], item.id)
  end
  return nil, result.error
end

local makeRelation = function(params, relationTypeId)
  local now = date.now()
  return json.object({
    id = generateUid("rel3"),
    sourceId = params.sourceNodeTypeId,
    destinationId = params.targetNodeTypeId,
    relationshipTypeId = relationTypeId,
    created = now,
    modified = now,
  }, types.DISCOURSE_RELATION_KEYS)
end

---@class RelationTypeForNodePairParams
---@field plugin DiscourseGraphPlugin
---@field relationTypeId string
---@field sourceNodeTypeId string
---@field targetNodeTypeId string

---@param params RelationTypeForNodePairParams
---@return boolean?
---@return DgError?
function M.associateRelationTypeWithNodePair(params)
  return saveTypes(params.plugin, {
    discourseRelations = makeRelation(params, params.relationTypeId),
  })
end

---@param params { plugin: DiscourseGraphPlugin, label: string, complement: string, color: TldrawColorName, sourceNodeTypeId: string, targetNodeTypeId: string }
---@return DiscourseRelationType?
---@return DgError?
function M.createRelationTypeForNodePair(params)
  local now = date.now()
  local relationType = json.object({
    id = generateUid("rel"),
    label = params.label,
    complement = params.complement,
    color = params.color,
    created = now,
    modified = now,
  }, types.DISCOURSE_RELATION_TYPE_KEYS)
  local isSaved, saveError = saveTypes(params.plugin, {
    relationTypes = relationType,
    discourseRelations = makeRelation(params, relationType.id),
  })
  if not isSaved then
    return nil, saveError
  end
  return relationType, nil
end

return M
