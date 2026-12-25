local date = require("discourse-graphs.utils.date")
local errors = require("discourse-graphs.utils.errors")
local generateUid = require("discourse-graphs.utils.generateUid").generateUid
local json = require("discourse-graphs.utils.json")
local lazyRequire = require("discourse-graphs.utils.lazyRequire")
local nodeShape =
  require("discourse-graphs.components.canvas.shapes.DiscourseNodeShape")
local typeUtils = require("discourse-graphs.utils.typeUtils")
local types = require("discourse-graphs.types")

local M = {}

local FALLBACK_COLOR = "#1d1d1d"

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
---@return string
function M.getRelationLabelForDirection(params)
  local direction = M.getRelationDirection({
    discourseRelations = params.discourseRelations,
    relationTypeId = params.relationType.id,
    sourceNodeTypeId = params.sourceNodeTypeId,
    targetNodeTypeId = params.targetNodeTypeId,
  })
  if direction.reverse and not direction.direct then
    return params.relationType.complement
  end
  return params.relationType.label
end

---@param color string?
---@return string
function M.toPaletteColor(color)
  local tldrawColors = lazyRequire.optional("utils.tldrawColors")
  local palette = tldrawColors and tldrawColors.COLOR_PALETTE or {}
  return palette[color] or palette["black"] or FALLBACK_COLOR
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

local append = function(items, item)
  return vim.list_extend(vim.list_slice(items), { item })
end

local saveSettings = function(plugin)
  local result = require("discourse-graphs.plugin").saveSettings(plugin)
  local isSaved = result.outcome == "written" or result.outcome == "unchanged"
  if isSaved and not result.error then
    return nil
  end
  return result.error
    or errors.new("diverged", "The settings changed on disk while saving")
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
  local plugin = params.plugin
  local now = date.now()
  local relation = json.object({
    id = generateUid("rel3"),
    sourceId = params.sourceNodeTypeId,
    destinationId = params.targetNodeTypeId,
    relationshipTypeId = params.relationTypeId,
    created = now,
    modified = now,
  }, types.DISCOURSE_RELATION_KEYS)
  plugin.settings.discourseRelations =
    append(plugin.settings.discourseRelations, relation)

  local saveError = saveSettings(plugin)
  if not saveError then
    return true, nil
  end
  plugin.settings.discourseRelations =
    withoutId(plugin.settings.discourseRelations, relation.id)
  return nil, saveError
end

---@param params { plugin: DiscourseGraphPlugin, label: string, complement: string, color: TldrawColorName, sourceNodeTypeId: string, targetNodeTypeId: string }
---@return DiscourseRelationType?
---@return DgError?
function M.createRelationTypeForNodePair(params)
  local plugin = params.plugin
  local now = date.now()
  local relationType = json.object({
    id = generateUid("rel"),
    label = params.label,
    complement = params.complement,
    color = params.color,
    created = now,
    modified = now,
  }, types.DISCOURSE_RELATION_TYPE_KEYS)
  plugin.settings.relationTypes =
    append(plugin.settings.relationTypes, relationType)

  local isAssociated, saveError = M.associateRelationTypeWithNodePair({
    plugin = plugin,
    relationTypeId = relationType.id,
    sourceNodeTypeId = params.sourceNodeTypeId,
    targetNodeTypeId = params.targetNodeTypeId,
  })
  if isAssociated then
    return relationType, nil
  end
  plugin.settings.relationTypes =
    withoutId(plugin.settings.relationTypes, relationType.id)
  return nil, saveError
end

return M
