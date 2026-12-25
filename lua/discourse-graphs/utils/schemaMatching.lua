local jsString = require("discourse-graphs.utils.jsString")
local rid = require("discourse-graphs.utils.rid")

local M = {}

local SCHEMA_RID_SUBTYPE = "schema"

---@class SchemaImportMatchPlan
---@field nodeTypeIdMapping table<string, string>
---@field relationTypeIdMapping table<string, string>
---@field existingNodeTypeIds table<string, boolean>
---@field existingRelationTypeIds table<string, boolean>
---@field existingDiscourseRelationIds table<string, boolean>
---@field existingTemplateNames table<string, boolean>
---@field localTemplateNames table<string, boolean>

local find = function(items, isMatch)
  for _, item in ipairs(items) do
    if isMatch(item) then
      return item
    end
  end
  return nil
end

---@param value string
---@return string
function M.normalizeSchemaLabel(value)
  return jsString.toLowerCase(jsString.trim(value))
end

---@param params { localNodeTypes: DiscourseNode[], id: string, name: string }
---@return DiscourseNode?
function M.findLocalNodeTypeMatch(params)
  local matchById = find(params.localNodeTypes, function(nodeType)
    return nodeType.id == params.id
  end)
  if matchById then
    return matchById
  end

  local normalizedName = M.normalizeSchemaLabel(params.name)
  return find(params.localNodeTypes, function(nodeType)
    return M.normalizeSchemaLabel(nodeType.name) == normalizedName
  end)
end

---@param params { localRelationTypes: DiscourseRelationType[], id: string, label: string }
---@return DiscourseRelationType?
function M.findLocalRelationTypeMatch(params)
  local matchById = find(params.localRelationTypes, function(relationType)
    return relationType.id == params.id
  end)
  if matchById then
    return matchById
  end

  local normalizedLabel = M.normalizeSchemaLabel(params.label)
  return find(params.localRelationTypes, function(relationType)
    return M.normalizeSchemaLabel(relationType.label) == normalizedLabel
  end)
end

---@param params { discourseRelations: DiscourseRelation[], sourceId: string, destinationId: string, relationshipTypeId: string }
---@return DiscourseRelation?
function M.findExistingTriple(params)
  return find(params.discourseRelations, function(relation)
    return relation.sourceId == params.sourceId
      and relation.destinationId == params.destinationId
      and relation.relationshipTypeId == params.relationshipTypeId
  end)
end

---@param params { spaceUri: string, localId: string }
---@return string
function M.buildSchemaRid(params)
  return rid.spaceUriAndLocalIdToRid(
    params.spaceUri,
    params.localId,
    SCHEMA_RID_SUBTYPE
  )
end

return M
