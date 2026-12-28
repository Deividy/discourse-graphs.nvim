local date = require("discourse-graphs.lib.date")
local json = require("discourse-graphs.lib.json")
local ridToSpaceUriAndLocalId =
  require("discourse-graphs.sync.rid").ridToSpaceUriAndLocalId

local M = {}

local DEFAULT_EMBEDDING_NAME = "openai_text_embedding_3_small_1536"
local CONTENT_KEY_BY_VARIANT = {
  direct = "direct",
  direct_and_description = "directAndDescription",
  full = "full",
}
local CONTENT_VARIANTS = { "direct", "direct_and_description", "full" }

local toSpaceUri = function(node)
  if not node.rid then
    return nil
  end
  return ridToSpaceUriAndLocalId(node.rid).spaceUri
end

local toOptionalISOString = function(epochMs)
  if epochMs == nil then
    return nil
  end
  return date.toISOString(epochMs)
end

local crossAppEmbeddingToDbEmbedding = function(embedding)
  if embedding == nil then
    return nil
  end
  return {
    vector = embedding.value,
    model = embedding.embedding or DEFAULT_EMBEDDING_NAME,
  }
end

local inlineCrossAppContentToDbContent = function(content, variant)
  if content == nil then
    return nil
  end
  return {
    source_local_id = content.localId,
    text = content.value,
    scale = content.scale or "document",
    content_type = content.contentType or "text/plain",
    variant = variant,
    created = toOptionalISOString(content.createdAt),
    last_modified = toOptionalISOString(content.modifiedAt),
    author_local_id = content.authorId,
    embedding_inline = crossAppEmbeddingToDbEmbedding(content.embedding),
  }
end

---@param node? CrossAppNode
---@param variant "direct" | "direct_and_description" | "full"
---@return table?
function M.crossAppNodeToDbContent(node, variant)
  if node == nil then
    return nil
  end
  local content = node.content[CONTENT_KEY_BY_VARIANT[variant]]
  if content == nil then
    return nil
  end
  return inlineCrossAppContentToDbContent(
    vim.tbl_extend("force", {}, content, {
      createdAt = content.createdAt or node.createdAt,
      modifiedAt = content.modifiedAt or node.modifiedAt,
      authorId = content.authorId or node.authorId,
    }),
    variant
  )
end

---@param node CrossAppNode
---@return table
function M.crossAppNodeToDbConcept(node)
  local contentsInline = {}
  for _, variant in ipairs(CONTENT_VARIANTS) do
    table.insert(contentsInline, M.crossAppNodeToDbContent(node, variant))
  end
  return {
    space_url = toSpaceUri(node),
    source_local_id = node.localId,
    name = node.content.direct.value,
    author_local_id = node.authorId,
    schema_represented_by_local_id = node.nodeType,
    literal_content = {
      core_title = node.coreTitle,
      source_data = node.sourceData,
    },
    contents_inline = contentsInline,
    created = toOptionalISOString(node.createdAt),
    last_modified = toOptionalISOString(node.modifiedAt),
    local_reference_content = node.slots,
  }
end

---@param node CrossAppNodeSchema
---@return table
function M.crossAppNodeSchemaToDbConcept(node)
  local slots = json.keys(node.slotDefinitions or {})
  local literalInfo = {
    label = node.label,
    template = node.templateTitle,
    template_content = node.template,
    format = node.format,
    color = node.color,
    roles = #slots > 0 and slots or nil,
    importedFromRid = node.importedFromRid,
  }
  return {
    space_url = toSpaceUri(node),
    source_local_id = node.localId,
    name = node.label,
    author_local_id = node.authorId,
    is_schema = true,
    literal_content = next(literalInfo) ~= nil and literalInfo or nil,
    local_reference_content = #slots > 0 and node.slotDefinitions or nil,
    created = toOptionalISOString(node.createdAt),
    last_modified = toOptionalISOString(node.modifiedAt),
  }
end

---@param node CrossAppRelationTypeSchema
---@return table
function M.crossAppRelationTypeSchemaToDbConcept(node)
  return {
    space_url = toSpaceUri(node),
    source_local_id = node.localId,
    name = node.label,
    author_local_id = node.authorId,
    is_schema = true,
    literal_content = {
      roles = { "source", "destination" },
      label = node.label,
      complement = node.complement,
      color = node.color,
      importedFromRid = node.importedFromRid,
    },
    created = toOptionalISOString(node.createdAt),
    last_modified = toOptionalISOString(node.modifiedAt),
  }
end

---@param node CrossAppRelationTripleSchema
---@param relationType? CrossAppRelationTypeSchema
---@return table?
function M.crossAppRelationTripleSchemaToDbConcept(node, relationType)
  if node.label == nil and relationType == nil then
    return nil
  end
  local labels = node.label ~= nil and node or relationType
  return {
    space_url = toSpaceUri(node),
    source_local_id = node.localId,
    name = node.localId,
    author_local_id = node.authorId,
    is_schema = true,
    literal_content = {
      roles = { "source", "destination" },
      label = labels.label,
      complement = labels.complement,
      importedFromRid = node.importedFromRid,
    },
    local_reference_content = {
      relation_type = node.relation,
      source = node.sourceType,
      destination = node.destinationType,
    },
    created = toOptionalISOString(node.createdAt),
    last_modified = toOptionalISOString(node.modifiedAt),
  }
end

---@param node CrossAppRelation
---@return table
function M.crossAppRelationToDbConcept(node)
  return {
    name = string.format(
      "%s: %s -%s-> %s",
      node.localId,
      node.source,
      node.relationType,
      node.destination
    ),
    space_url = toSpaceUri(node),
    source_local_id = node.localId,
    author_local_id = node.authorId,
    schema_represented_by_local_id = node.relationType,
    local_reference_content = {
      source = node.source,
      destination = node.destination,
    },
    created = toOptionalISOString(node.createdAt),
    last_modified = toOptionalISOString(node.modifiedAt),
  }
end

return M
