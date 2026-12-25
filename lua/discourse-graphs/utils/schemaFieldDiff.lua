local toTldrawColor =
  require("discourse-graphs.utils.tldrawColors").toTldrawColor

local M = {}

M.MERGEABLE_NODE_TYPE_FIELDS = {
  "format",
  "template",
  "description",
  "shortcut",
  "color",
  "tag",
  "keyImage",
  "folderPath",
}

M.MERGEABLE_RELATION_TYPE_FIELDS = { "complement", "color" }

M.TEMPLATE_CONTENT_FIELD = "content"

---@alias SchemaConflictCategory "nodeType" | "relationType" | "template"

---@class SchemaFieldChange
---@field field string
---@field localValue? string|boolean
---@field importedValue? string|boolean

---@class SchemaConflict
---@field category SchemaConflictCategory
---@field schemaId string
---@field label string
---@field changes SchemaFieldChange[]

local hasNoImportedValue = function(value)
  return value == nil or value == ""
end

local buildFieldChanges = function(fields, getLocalValue, imported)
  local changes = {}
  for _, field in ipairs(fields) do
    local localValue = getLocalValue(field)
    local importedValue = imported[field]
    local isChange = not hasNoImportedValue(importedValue)
      and localValue ~= importedValue
    if isChange then
      table.insert(changes, {
        field = field,
        localValue = localValue,
        importedValue = importedValue,
      })
    end
  end
  return changes
end

local buildNodeTypeFieldChanges = function(localNodeType, imported)
  return buildFieldChanges(M.MERGEABLE_NODE_TYPE_FIELDS, function(field)
    return localNodeType[field]
  end, imported)
end

local buildRelationTypeFieldChanges = function(localRelationType, imported)
  return buildFieldChanges(M.MERGEABLE_RELATION_TYPE_FIELDS, function(field)
    if field == "color" then
      return toTldrawColor(localRelationType.color)
    end
    return localRelationType[field]
  end, imported)
end

local indexById = function(items)
  local byId = {}
  for _, item in ipairs(items) do
    byId[item.id] = item
  end
  return byId
end

local buildTypeConflicts = function(params)
  local localById = indexById(params.localTypes)
  local conflicts = {}
  for _, imported in ipairs(params.importedTypes) do
    local localId = params.existingIds[imported.id]
      and params.idMapping[imported.id]
    local localType = localId and localById[localId]
    local changes = localType and params.buildChanges(localType, imported) or {}
    if #changes > 0 then
      table.insert(conflicts, {
        category = params.category,
        schemaId = imported.id,
        label = localType[params.labelField],
        changes = changes,
      })
    end
  end
  return conflicts
end

local buildTemplateConflicts = function(params)
  local conflicts = {}
  for _, imported in ipairs(params.schemaFile.templates) do
    local localContent = params.matchPlan.existingTemplateNames[imported.name]
      and params.localTemplateContents[imported.name]
    if localContent and localContent ~= imported.content then
      table.insert(conflicts, {
        category = "template",
        schemaId = imported.name,
        label = string.format("%s.md", imported.name),
        changes = {
          {
            field = M.TEMPLATE_CONTENT_FIELD,
            localValue = localContent,
            importedValue = imported.content,
          },
        },
      })
    end
  end
  return conflicts
end

---@param params { schemaFile: DiscourseSchemaFile, matchPlan: SchemaImportMatchPlan, localNodeTypes: DiscourseNode[], localRelationTypes: DiscourseRelationType[], localTemplateContents: table<string, string> }
---@return SchemaConflict[]
function M.buildSchemaConflicts(params)
  local conflicts = buildTypeConflicts({
    category = "nodeType",
    importedTypes = params.schemaFile.nodeTypes,
    localTypes = params.localNodeTypes,
    existingIds = params.matchPlan.existingNodeTypeIds,
    idMapping = params.matchPlan.nodeTypeIdMapping,
    buildChanges = buildNodeTypeFieldChanges,
    labelField = "name",
  })
  vim.list_extend(
    conflicts,
    buildTypeConflicts({
      category = "relationType",
      importedTypes = params.schemaFile.relationTypes,
      localTypes = params.localRelationTypes,
      existingIds = params.matchPlan.existingRelationTypeIds,
      idMapping = params.matchPlan.relationTypeIdMapping,
      buildChanges = buildRelationTypeFieldChanges,
      labelField = "label",
    })
  )
  vim.list_extend(conflicts, buildTemplateConflicts(params))
  return conflicts
end

return M
