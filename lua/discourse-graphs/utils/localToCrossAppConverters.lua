local SOURCE_SLOT = require("discourse-graphs.constants").SOURCE_SLOT
local json = require("discourse-graphs.utils.json")
local lazyRequire = require("discourse-graphs.utils.lazyRequire")
local referenceIdOf = require("discourse-graphs.utils.sourceSlot").referenceIdOf

local M = {}

local FULL_CONTENT_TYPE = "text/obsidian+markdown"
local ID_FRONTMATTER_KEYS = { "nodeInstanceId", "nodeTypeId" }

---@class CrossAppBase
---@field localId string
---@field rid? string
---@field createdAt integer
---@field modifiedAt? integer
---@field authorId string

---@class CrossAppNodeSchema: CrossAppBase
---@field label string
---@field template? string
---@field templateTitle? string
---@field format? string
---@field color? string
---@field importedFromRid? string
---@field slotDefinitions? table<string, string>

---@class CrossAppRelationTypeSchema: CrossAppBase
---@field label string
---@field complement string
---@field color? string
---@field importedFromRid? string

---@class CrossAppRelationTripleSchema: CrossAppBase
---@field relation? string
---@field label? string
---@field complement? string
---@field sourceType string
---@field destinationType string
---@field importedFromRid? string

---@class InlineCrossAppContent
---@field localId? string
---@field value string
---@field embedding? { value: number[], embedding?: string }
---@field scale? string
---@field contentType? string
---@field createdAt? integer
---@field modifiedAt? integer
---@field authorId? string

---@class CrossAppNode: CrossAppBase
---@field nodeType string
---@field coreTitle string
---@field slots? table<string, string>
---@field content { direct: InlineCrossAppContent, directAndDescription?: InlineCrossAppContent, full?: InlineCrossAppContent }
---@field sourceData? table

---@class CrossAppRelation: CrossAppBase
---@field relationType string
---@field source string
---@field destination string

local toOptionalString = function(value)
  if type(value) == "string" and value ~= "" then
    return value
  end
  return nil
end

local toSourceData = function(frontmatter)
  local otherFrontmatter = json.copy(json.object(frontmatter))
  for _, key in ipairs(ID_FRONTMATTER_KEYS) do
    otherFrontmatter[key] = nil
  end
  return otherFrontmatter
end

---@param params { nodeType: DiscourseNode, templateContent?: string, accountLocalId: string }
---@return CrossAppNodeSchema
function M.nodeTypeToCrossApp(params)
  local nodeType = params.nodeType
  return {
    localId = nodeType.id,
    label = nodeType.name,
    format = nodeType.format,
    color = nodeType.color,
    templateTitle = toOptionalString(nodeType.template),
    template = toOptionalString(params.templateContent),
    importedFromRid = toOptionalString(nodeType.importedFromRid),
    authorId = params.accountLocalId,
    createdAt = nodeType.created,
    modifiedAt = nodeType.modified,
  }
end

---@param params { relationType: DiscourseRelationType, accountLocalId: string }
---@return CrossAppRelationTypeSchema
function M.relationTypeToCrossApp(params)
  local relationType = params.relationType
  return {
    localId = relationType.id,
    label = relationType.label,
    complement = relationType.complement,
    color = relationType.color,
    importedFromRid = toOptionalString(relationType.importedFromRid),
    authorId = params.accountLocalId,
    createdAt = relationType.created,
    modifiedAt = relationType.modified,
  }
end

---@param params { relation: DiscourseRelation, accountLocalId: string }
---@return CrossAppRelationTripleSchema
function M.relationTripleToCrossApp(params)
  local relation = params.relation
  return {
    localId = relation.id,
    relation = relation.relationshipTypeId,
    sourceType = relation.sourceId,
    destinationType = relation.destinationId,
    importedFromRid = toOptionalString(relation.importedFromRid),
    authorId = params.accountLocalId,
    createdAt = relation.created,
    modifiedAt = relation.modified,
  }
end

---@param params { nodeData: DiscourseNodeData, format?: string, accountLocalId: string, changedContent?: ChangedNodeContent }
---@return CrossAppNode
function M.nodeInstanceToCrossApp(params)
  local nodeData = params.nodeData
  local changedContent = params.changedContent or {}
  local title = nodeData.file.basename
  local extractNodeContent =
    lazyRequire.need("utils.createNode", "Sync").extractNodeContent
  local direct = { localId = nodeData.nodeInstanceId, value = title }
  if changedContent.titleEmbedding then
    direct.embedding = { value = changedContent.titleEmbedding }
  end
  local content = { direct = direct }
  if changedContent.fullText ~= nil then
    content.full = {
      localId = nodeData.nodeInstanceId,
      value = changedContent.fullText,
      contentType = FULL_CONTENT_TYPE,
    }
  end
  local sourceDocument = toOptionalString(nodeData.sourceDocument)
  return {
    localId = nodeData.nodeInstanceId,
    nodeType = nodeData.nodeTypeId,
    coreTitle = extractNodeContent(params.format or "", title),
    authorId = params.accountLocalId,
    createdAt = nodeData.created,
    modifiedAt = nodeData.last_modified,
    slots = sourceDocument and { [SOURCE_SLOT] = sourceDocument } or nil,
    content = content,
    sourceData = toSourceData(nodeData.frontmatter),
  }
end

---@param params { relation: RelationInstance, sourceNode: DiscourseNodeInWorkspace, destinationNode: DiscourseNodeInWorkspace, accountLocalId: string }
---@return CrossAppRelation
function M.relationInstanceToCrossApp(params)
  local relation = params.relation
  return {
    localId = relation.id,
    relationType = relation.type,
    source = referenceIdOf(params.sourceNode),
    destination = referenceIdOf(params.destinationNode),
    authorId = params.accountLocalId,
    createdAt = relation.created,
    modifiedAt = relation.lastModified or relation.created,
  }
end

return M
