local console = require("discourse-graphs.utils.console")
local converters = require("discourse-graphs.utils.localToCrossAppConverters")
local crossAppConverters = require("discourse-graphs.utils.crossAppConverters")
local json = require("discourse-graphs.utils.json")

local M = {}

local NODE_SCHEMA_KEYS = {
  "description",
  "template",
  "id",
  "name",
  "format",
  "color",
  "created",
  "modified",
  "importedFromRid",
}
local RELATION_TYPE_KEYS = {
  "id",
  "label",
  "complement",
  "color",
  "created",
  "modified",
  "importedFromRid",
  "status",
}
local REFERENCE_KEY_ORDER = { "relation_type", "source", "destination" }

---@class ChangedNodeContent
---@field titleEmbedding? number[]
---@field fullText? string

---@class LocalConceptDataInput
---@field source_local_id? string
---@field name? string
---@field author_id? integer
---@field author_local_id? string
---@field is_schema? boolean
---@field schema_represented_by_local_id? string
---@field literal_content? table
---@field local_reference_content? table<string, string|string[]>
---@field contents_inline? table[]
---@field created? string
---@field last_modified? string
---@field description? string

local withAuthorId = function(concept, authorId)
  concept.author_id = authorId
  concept.author_local_id = nil
  return concept
end

local toOtherData = function(typeObject, knownKeys)
  local otherData = json.copy(json.object(typeObject))
  for _, key in ipairs(knownKeys) do
    otherData[key] = nil
  end
  return otherData
end

local hasText = function(value)
  return type(value) == "string" and value ~= ""
end

local listReferenceKeys = function(referenceContent)
  local keys = {}
  for _, key in ipairs(REFERENCE_KEY_ORDER) do
    if referenceContent[key] ~= nil then
      table.insert(keys, key)
    end
  end
  local otherKeys = vim.tbl_filter(function(key)
    return not vim.list_contains(REFERENCE_KEY_ORDER, key)
  end, vim.tbl_keys(referenceContent))
  table.sort(otherKeys)
  return vim.list_extend(keys, otherKeys)
end

local orderConceptsRec
orderConceptsRec = function(params)
  local concept = params.concept
  params.processed[concept.source_local_id] = true
  for _, relatedConceptId in ipairs(M.relatedConcepts(concept)) do
    local relatedConcept = params.remainder[relatedConceptId]
    local isMissing = not params.processed[relatedConceptId]
      and relatedConcept == nil
    if
      isMissing and not vim.list_contains(params.missing, relatedConceptId)
    then
      table.insert(params.missing, relatedConceptId)
    end
    if not params.processed[relatedConceptId] and relatedConcept ~= nil then
      orderConceptsRec({
        ordered = params.ordered,
        concept = relatedConcept,
        remainder = params.remainder,
        processed = params.processed,
        missing = params.missing,
      })
      params.remainder[relatedConceptId] = nil
    end
  end
  table.insert(params.ordered, concept)
  params.remainder[concept.source_local_id] = nil
end

---@param params { accountLocalId: string, userId: integer, node: DiscourseNode, templateContent?: string }
---@return LocalConceptDataInput
function M.discourseNodeSchemaToLocalConcept(params)
  local node = params.node
  local concept = crossAppConverters.crossAppNodeSchemaToDbConcept(
    converters.nodeTypeToCrossApp({
      nodeType = node,
      templateContent = params.templateContent,
      accountLocalId = params.accountLocalId,
    })
  )
  withAuthorId(concept, params.userId)
  concept.description = node.description
  if not hasText(params.templateContent) then
    concept.literal_content.template_content = vim.NIL
  end
  concept.literal_content.source_data = toOtherData(node, NODE_SCHEMA_KEYS)
  return concept
end

---@param params { accountLocalId: string, userId: integer, relationType: DiscourseRelationType }
---@return LocalConceptDataInput
function M.discourseRelationTypeToLocalConcept(params)
  local concept = crossAppConverters.crossAppRelationTypeSchemaToDbConcept(
    converters.relationTypeToCrossApp({
      relationType = params.relationType,
      accountLocalId = params.accountLocalId,
    })
  )
  withAuthorId(concept, params.userId)
  concept.literal_content.source_data =
    toOtherData(params.relationType, RELATION_TYPE_KEYS)
  return concept
end

---@param params { accountLocalId: string, userId: integer, relation: DiscourseRelation, nodeTypesById: table<string, DiscourseNode>, relationTypesById: table<string, DiscourseRelationType> }
---@return LocalConceptDataInput?
function M.discourseRelationTripleSchemaToLocalConcept(params)
  local relation = params.relation
  local sourceType = params.nodeTypesById[relation.sourceId]
  local destinationType = params.nodeTypesById[relation.destinationId]
  local relationType = params.relationTypesById[relation.relationshipTypeId]
  if not relationType then
    return nil
  end
  local concept = crossAppConverters.crossAppRelationTripleSchemaToDbConcept(
    converters.relationTripleToCrossApp({
      relation = relation,
      accountLocalId = params.accountLocalId,
    }),
    converters.relationTypeToCrossApp({
      relationType = relationType,
      accountLocalId = params.accountLocalId,
    })
  )
  if concept == nil then
    return nil
  end
  withAuthorId(concept, params.userId)
  concept.name = string.format(
    "%s -%s-> %s",
    sourceType and sourceType.name or relation.sourceId,
    relationType.label,
    destinationType and destinationType.name or relation.destinationId
  )
  return concept
end

---@param params { accountLocalId: string, userId: integer, nodeData: DiscourseNodeData, nodeTypesById: table<string, DiscourseNode>, changedContent?: ChangedNodeContent }
---@return LocalConceptDataInput
function M.discourseNodeInstanceToLocalConcept(params)
  local nodeData = params.nodeData
  local nodeType = params.nodeTypesById[nodeData.nodeTypeId]
  local concept = crossAppConverters.crossAppNodeToDbConcept(
    converters.nodeInstanceToCrossApp({
      nodeData = nodeData,
      format = nodeType and nodeType.format,
      accountLocalId = params.accountLocalId,
      changedContent = params.changedContent,
    })
  )
  local hasTitleChange = vim.list_contains(nodeData.changeTypes, "title")
  local contents = {}
  for _, content in ipairs(concept.contents_inline) do
    local isDirect = content.variant == "direct"
    if not isDirect or hasTitleChange then
      content.creator_local_id = params.accountLocalId
      content.metadata = isDirect and { filePath = nodeData.file.path }
        or json.object(nodeData.frontmatter)
      table.insert(contents, content)
    end
  end

  withAuthorId(concept, params.userId)
  concept.name = nodeData.file.path
  concept.literal_content.label = nodeData.file.basename
  concept.contents_inline = #contents > 0 and contents or nil
  return concept
end

---@param params { accountLocalId: string, userId: integer, relationTypesById: table<string, DiscourseRelationType>, allNodesById: table<string, DiscourseNodeInWorkspace>, relationInstanceData: RelationInstance }
---@return LocalConceptDataInput?
function M.relationInstanceToLocalConcept(params)
  local relationInstanceData = params.relationInstanceData
  local relationType = params.relationTypesById[relationInstanceData.type]
  local sourceNode = params.allNodesById[relationInstanceData.source]
  local destinationNode = params.allNodesById[relationInstanceData.destination]
  if not relationType then
    console.error(
      "Missing relationType id " .. tostring(relationInstanceData.type)
    )
    return nil
  end
  if not sourceNode or not destinationNode then
    console.error("Cannot find the nodes")
    return nil
  end

  local concept = crossAppConverters.crossAppRelationToDbConcept(
    converters.relationInstanceToCrossApp({
      relation = relationInstanceData,
      sourceNode = sourceNode,
      destinationNode = destinationNode,
      accountLocalId = params.accountLocalId,
    })
  )
  local authorId = relationInstanceData.authorId
  local hasAuthorId = authorId ~= nil and authorId ~= vim.NIL
  withAuthorId(concept, hasAuthorId and authorId or params.userId)
  concept.name = string.format(
    "[[%s]] -%s-> [[%s]]",
    sourceNode.file.basename,
    relationType.label,
    destinationNode.file.basename
  )
  return concept
end

---@param concept LocalConceptDataInput
---@return string[]
function M.relatedConcepts(concept)
  local referenceContent = concept.local_reference_content or {}
  local relations = {}
  local seen = {}
  local add = function(id)
    if not seen[id] then
      seen[id] = true
      table.insert(relations, id)
    end
  end
  for _, key in ipairs(listReferenceKeys(referenceContent)) do
    local value = referenceContent[key]
    for _, id in ipairs(type(value) == "table" and value or { value }) do
      add(id)
    end
  end
  if hasText(concept.schema_represented_by_local_id) then
    add(concept.schema_represented_by_local_id)
  end
  return relations
end

---@param concepts LocalConceptDataInput[]
---@return { ordered: LocalConceptDataInput[], missing: string[] }
function M.orderConceptsByDependency(concepts)
  if #concepts == 0 then
    return { ordered = concepts, missing = {} }
  end
  local conceptById = {}
  local ids = {}
  for _, concept in ipairs(concepts) do
    local id = concept.source_local_id
    if hasText(id) and conceptById[id] == nil then
      table.insert(ids, id)
    end
    if hasText(id) then
      conceptById[id] = concept
    end
  end

  local ordered = {}
  local missing = {}
  local processed = {}
  for _, id in ipairs(ids) do
    if conceptById[id] ~= nil then
      orderConceptsRec({
        ordered = ordered,
        concept = conceptById[id],
        remainder = conceptById,
        processed = processed,
        missing = missing,
      })
    end
  end
  if #missing > 0 then
    console.error("missing: " .. table.concat(missing, ", "))
  end
  return { ordered = ordered, missing = missing }
end

return M
