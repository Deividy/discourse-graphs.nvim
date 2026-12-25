local date = require("discourse-graphs.utils.date")
local errors = require("discourse-graphs.utils.errors")
local json = require("discourse-graphs.utils.json")
local lazyRequire = require("discourse-graphs.utils.lazyRequire")
local nativeJsonFileDialogs =
  require("discourse-graphs.utils.nativeJsonFileDialogs")
local pluginRegistry = require("discourse-graphs.plugin")
local schemaFieldDiff = require("discourse-graphs.utils.schemaFieldDiff")
local schemaMatching = require("discourse-graphs.utils.schemaMatching")
local specValidation = require("discourse-graphs.utils.specValidation")
local supabaseContext = require("discourse-graphs.utils.supabaseContext")
local toTldrawColor =
  require("discourse-graphs.utils.tldrawColors").toTldrawColor
local uuidv7 = require("discourse-graphs.utils.generateUid").uuidv7

local M = {}

local BYTE_ORDER_MARK = "\239\187\191"
local ERROR_CONTEXT_LENGTH = 11
local MAX_QUOTED_LENGTH = 20
local TEMPLATE_EXISTS_REASON = "template already exists"
local TEMPLATES_UNAVAILABLE_REASON = "templates are not available"
local ACCEPTED_STATUS = "accepted"
local STAT_KEYS = { "nodeTypes", "relationTypes", "discourseRelations" }
local MISSING_NODE_TYPE_WARNING =
  'Node type "%s" was selected but missing from schema file.'
local MISSING_RELATION_TYPE_WARNING =
  'Relation type "%s" was selected but missing from schema file.'

---@class SchemaMergePlan
---@field nodeTypeFields table<string, table<string, boolean>>
---@field relationTypeFields table<string, table<string, boolean>>
---@field templateNames table<string, boolean>

---@class LoadedSchemaFile
---@field sourcePath string
---@field schemaFile DiscourseSchemaFile
---@field matchPlan SchemaImportMatchPlan

---@class ImportPreviewCount
---@field total integer
---@field new integer
---@field existing integer

---@class ImportPreviewStats
---@field nodeTypes ImportPreviewCount
---@field relationTypes ImportPreviewCount
---@field discourseRelations ImportPreviewCount
---@field templates ImportPreviewCount

---@class SpecImportPreview
---@field loadedSchemaFile LoadedSchemaFile
---@field previewStats ImportPreviewStats
---@field conflicts SchemaConflict[]

---@class SpecImportApplyResult
---@field created { nodeTypes: integer, relationTypes: integer, discourseRelations: integer, templates: integer }
---@field merged { nodeTypes: integer, relationTypes: integer, templates: integer }

local find = function(items, isMatch)
  for _, item in ipairs(items) do
    if isMatch(item) then
      return item
    end
  end
  return nil
end

local toSet = function(values)
  local set = {}
  for _, value in ipairs(values) do
    set[value] = true
  end
  return set
end

local unique = function(values)
  local seen = {}
  return vim.tbl_filter(function(value)
    local isFirst = not seen[value]
    seen[value] = true
    return isFirst
  end, values)
end

local indexBy = function(items, key)
  local byKey = {}
  for _, item in ipairs(items) do
    byKey[item[key]] = item
  end
  return byKey
end

local indexOf = function(items, wanted)
  for index, item in ipairs(items) do
    if item == wanted then
      return index
    end
  end
  return nil
end

local isEmptySet = function(set)
  return set == nil or next(set) == nil
end

local matchTypes = function(schemaTypes, findLocalMatch)
  local idMapping, existingIds = {}, {}
  for _, schemaType in ipairs(schemaTypes) do
    local localMatch = findLocalMatch(schemaType)
    idMapping[schemaType.id] = localMatch and localMatch.id or schemaType.id
    existingIds[schemaType.id] = localMatch and true or nil
  end
  return idMapping, existingIds
end

---@param params { schemaFile: DiscourseSchemaFile, localNodeTypes: DiscourseNode[], localRelationTypes: DiscourseRelationType[], localDiscourseRelations: DiscourseRelation[], localTemplateNames: table<string, boolean> }
---@return SchemaImportMatchPlan
function M.buildSchemaImportMatchPlan(params)
  local schemaFile = params.schemaFile
  local nodeTypeIdMapping, existingNodeTypeIds = matchTypes(
    schemaFile.nodeTypes,
    function(nodeType)
      return schemaMatching.findLocalNodeTypeMatch({
        localNodeTypes = params.localNodeTypes,
        id = nodeType.id,
        name = nodeType.name,
      })
    end
  )
  local relationTypeIdMapping, existingRelationTypeIds = matchTypes(
    schemaFile.relationTypes,
    function(relationType)
      return schemaMatching.findLocalRelationTypeMatch({
        localRelationTypes = params.localRelationTypes,
        id = relationType.id,
        label = relationType.label,
      })
    end
  )

  local existingDiscourseRelationIds = {}
  for _, relation in ipairs(schemaFile.discourseRelations) do
    local existing = schemaMatching.findExistingTriple({
      discourseRelations = params.localDiscourseRelations,
      sourceId = nodeTypeIdMapping[relation.sourceId] or relation.sourceId,
      destinationId = nodeTypeIdMapping[relation.destinationId]
        or relation.destinationId,
      relationshipTypeId = relationTypeIdMapping[relation.relationshipTypeId]
        or relation.relationshipTypeId,
    })
    existingDiscourseRelationIds[relation.id] = existing and true or nil
  end

  local existingTemplateNames = {}
  for _, template in ipairs(schemaFile.templates) do
    local name = template.name
    existingTemplateNames[name] = params.localTemplateNames[name]
  end

  return {
    nodeTypeIdMapping = nodeTypeIdMapping,
    relationTypeIdMapping = relationTypeIdMapping,
    existingNodeTypeIds = existingNodeTypeIds,
    existingRelationTypeIds = existingRelationTypeIds,
    existingDiscourseRelationIds = existingDiscourseRelationIds,
    existingTemplateNames = existingTemplateNames,
    localTemplateNames = params.localTemplateNames,
  }
end

local countItems = function(items, existingSet)
  local existing = vim.tbl_count(existingSet)
  return { total = #items, existing = existing, new = #items - existing }
end

local buildPreviewStats = function(schemaFile, matchPlan)
  local stats = {
    templates = countItems(
      schemaFile.templates,
      matchPlan.existingTemplateNames
    ),
  }
  local existingSets = {
    nodeTypes = matchPlan.existingNodeTypeIds,
    relationTypes = matchPlan.existingRelationTypeIds,
    discourseRelations = matchPlan.existingDiscourseRelationIds,
  }
  for _, key in ipairs(STAT_KEYS) do
    stats[key] = countItems(schemaFile[key], existingSets[key])
  end
  return stats
end

local readOverlappingTemplateContents = function(plugin, matchPlan)
  local templates = lazyRequire.optional("utils.templates")
  local contents = {}
  if not templates then
    return contents
  end
  for templateName in pairs(matchPlan.existingTemplateNames) do
    contents[templateName] = templates.readTemplateContent({
      plugin = plugin,
      templateName = templateName,
    })
  end
  return contents
end

local getLocalTemplateNames = function(plugin)
  local templates = lazyRequire.optional("utils.templates")
  return toSet(templates and templates.getTemplateFiles(plugin) or {})
end

local parseJson = function(content)
  if not vim.startswith(content, BYTE_ORDER_MARK) then
    return json.decode(content)
  end
  local isLong = vim.fn.strchars(content) > MAX_QUOTED_LENGTH
  return nil,
    errors.new(
      "malformedJson",
      string.format(
        "Unexpected token '%s', \"%s\"%s is not valid JSON",
        BYTE_ORDER_MARK,
        vim.fn.strcharpart(
          content,
          0,
          isLong and ERROR_CONTEXT_LENGTH or MAX_QUOTED_LENGTH
        ),
        isLong and "..." or ""
      )
    )
end

---@param params { plugin: DiscourseGraphPlugin, sourcePath: string, content: string }
---@return SpecImportPreview?
---@return DgError?
function M.previewSchemaImport(params)
  local plugin = params.plugin
  local decoded, decodeError = parseJson(params.content)
  if decodeError then
    return nil, decodeError
  end
  local schemaFile, parseError = specValidation.parseDgSchemaFile(decoded)
  if not schemaFile then
    return nil, parseError
  end

  local matchPlan = M.buildSchemaImportMatchPlan({
    schemaFile = schemaFile,
    localNodeTypes = plugin.settings.nodeTypes,
    localRelationTypes = plugin.settings.relationTypes,
    localDiscourseRelations = plugin.settings.discourseRelations,
    localTemplateNames = getLocalTemplateNames(plugin),
  })
  return {
    loadedSchemaFile = {
      sourcePath = params.sourcePath,
      schemaFile = schemaFile,
      matchPlan = matchPlan,
    },
    previewStats = buildPreviewStats(schemaFile, matchPlan),
    conflicts = schemaFieldDiff.buildSchemaConflicts({
      schemaFile = schemaFile,
      matchPlan = matchPlan,
      localNodeTypes = plugin.settings.nodeTypes,
      localRelationTypes = plugin.settings.relationTypes,
      localTemplateContents = readOverlappingTemplateContents(
        plugin,
        matchPlan
      ),
    }),
  },
    nil
end

---@param params { plugin: DiscourseGraphPlugin }
---@param callback fun(err: DgError?, preview: SpecImportPreview?)
function M.pickAndPreviewSchemaImport(params, callback)
  nativeJsonFileDialogs.openJsonFromUserLocation({
    title = "Import discourse graph schema",
  }, function(err, file)
    if err or not file then
      callback(err, nil)
      return
    end
    local isRead, preview, previewError = pcall(M.previewSchemaImport, {
      plugin = params.plugin,
      sourcePath = file.sourcePath,
      content = file.content,
    })
    if not isRead then
      callback(preview, nil)
      return
    end
    callback(previewError, preview)
  end)
end

local resolveTemplateReference = function(template, context)
  if not template or template == "" then
    return nil
  end
  local importedName = context.importedTemplateNames[template]
  if importedName then
    return importedName
  end
  return context.matchPlan.localTemplateNames[template] and template or nil
end

local mergeNodeTypeFields = function(localNodeType, imported, fields, context)
  local merged = json.copy(localNodeType)
  merged.modified = date.now()
  for _, field in ipairs(schemaFieldDiff.MERGEABLE_NODE_TYPE_FIELDS) do
    if fields[field] then
      merged[field] = imported[field]
    end
  end

  if not fields.template then
    local template = merged.template
    merged.template = template
      and (context.importedTemplateNames[template] or template)
    return merged
  end

  merged.template = resolveTemplateReference(merged.template, context)
  local hasLostTemplate = imported.template
    and imported.template ~= ""
    and not merged.template
  if hasLostTemplate then
    table.insert(
      context.warnings,
      string.format(
        'Template "%s" was not imported and is not in this workspace, '
          .. 'so "%s" was merged without a template reference.',
        imported.template,
        merged.name
      )
    )
  end
  return merged
end

local mergeRelationTypeFields = function(localRelationType, imported, fields)
  local merged = json.copy(localRelationType)
  merged.modified = date.now()
  for _, field in ipairs(schemaFieldDiff.MERGEABLE_RELATION_TYPE_FIELDS) do
    if fields[field] then
      merged[field] = imported[field]
    end
  end
  if fields.color then
    merged.color = toTldrawColor(merged.color)
  end
  return merged
end

local makeNodeType = function(imported, context)
  local newNodeType = json.copy(imported)
  newNodeType.template = resolveTemplateReference(imported.template, context)
  newNodeType.importedFromRid = schemaMatching.buildSchemaRid({
    spaceUri = context.sourceSpaceUri,
    localId = imported.id,
  })
  newNodeType.modified = date.now()
  return newNodeType
end

local makeRelationType = function(imported, context)
  local newRelationType = json.copy(imported)
  newRelationType.color = toTldrawColor(imported.color)
  newRelationType.importedFromRid = schemaMatching.buildSchemaRid({
    spaceUri = context.sourceSpaceUri,
    localId = imported.id,
  })
  newRelationType.status = ACCEPTED_STATUS
  newRelationType.modified = date.now()
  return newRelationType
end

local findLocalMatch = function(params, imported, createdIds)
  local types = params.settings[params.listKey]
  local labelField = params.labelField
  local workspaceTypes = vim.tbl_filter(function(localType)
    return not createdIds[localType.id]
  end, types)
  local plannedId = params.idMapping[imported.id] or imported.id

  return find(workspaceTypes, function(localType)
    return localType.id == plannedId
  end) or find(types, function(localType)
    return createdIds[localType.id]
      and (
        localType.id == imported.id
        or localType[labelField] == imported[labelField]
      )
  end) or params.findWorkspaceMatch(
    workspaceTypes,
    plannedId,
    imported[labelField]
  )
end

local importTypes = function(params)
  local types = params.settings[params.listKey]
  local schemaTypesById = indexBy(params.schemaTypes, "id")
  local outcome = { effectiveIds = {}, created = 0, merged = 0 }
  local createdIds = {}

  for _, schemaId in ipairs(unique(params.selectedIds)) do
    local imported = schemaTypesById[schemaId]
    local localMatch = imported and findLocalMatch(params, imported, createdIds)
    local mergedFields = params.mergedFields[schemaId]
    if not imported then
      table.insert(
        params.context.warnings,
        string.format(params.missingWarning, schemaId)
      )
    elseif not localMatch then
      local newType = params.make(imported, params.context)
      outcome.effectiveIds[schemaId] = imported.id
      table.insert(types, newType)
      createdIds[newType.id] = true
      outcome.created = outcome.created + 1
    elseif isEmptySet(mergedFields) then
      outcome.effectiveIds[schemaId] = localMatch.id
    else
      outcome.effectiveIds[schemaId] = localMatch.id
      types[indexOf(types, localMatch)] =
        params.merge(localMatch, imported, mergedFields, params.context)
      outcome.merged = outcome.merged + 1
    end
  end
  return outcome
end

local hasId = function(items, id)
  return find(items, function(item)
    return item.id == id
  end) ~= nil
end

local importDiscourseRelations = function(params)
  local settings = params.settings
  local schemaFile = params.context.schemaFile
  local matchPlan = params.context.matchPlan
  local selectedRelationIds = toSet(params.selectedIds)
  local nodeTypesById = indexBy(schemaFile.nodeTypes, "id")
  local relationTypesById = indexBy(schemaFile.relationTypes, "id")
  local created = 0

  for _, relation in ipairs(schemaFile.discourseRelations) do
    local triple = {
      discourseRelations = settings.discourseRelations,
      sourceId = params.nodeTypeIds[relation.sourceId]
        or matchPlan.nodeTypeIdMapping[relation.sourceId]
        or relation.sourceId,
      destinationId = params.nodeTypeIds[relation.destinationId]
        or matchPlan.nodeTypeIdMapping[relation.destinationId]
        or relation.destinationId,
      relationshipTypeId = params.relationTypeIds[relation.relationshipTypeId]
        or matchPlan.relationTypeIdMapping[relation.relationshipTypeId]
        or relation.relationshipTypeId,
    }
    local isWanted = selectedRelationIds[relation.id]
      and not schemaMatching.findExistingTriple(triple)
    local hasEndpoints = hasId(settings.nodeTypes, triple.sourceId)
      and hasId(settings.nodeTypes, triple.destinationId)
      and hasId(settings.relationTypes, triple.relationshipTypeId)

    if isWanted and hasEndpoints then
      local newRelation = json.copy(relation)
      newRelation.id = uuidv7()
      newRelation.sourceId = triple.sourceId
      newRelation.destinationId = triple.destinationId
      newRelation.relationshipTypeId = triple.relationshipTypeId
      newRelation.importedFromRid = schemaMatching.buildSchemaRid({
        spaceUri = params.context.sourceSpaceUri,
        localId = relation.id,
      })
      newRelation.status = ACCEPTED_STATUS
      newRelation.modified = date.now()
      table.insert(settings.discourseRelations, newRelation)
      created = created + 1
    elseif isWanted then
      local sourceType = nodeTypesById[relation.sourceId]
      local destinationType = nodeTypesById[relation.destinationId]
      local relationType = relationTypesById[relation.relationshipTypeId]
      table.insert(
        params.context.warnings,
        string.format(
          'Relation "%s %s %s" skipped: '
            .. "it references a type that is not in this workspace.",
          sourceType and sourceType.name or relation.sourceId,
          relationType and relationType.label or relation.relationshipTypeId,
          destinationType and destinationType.name or relation.destinationId
        )
      )
    end
  end
  return created
end

local callTemplates = function(functionName, params)
  local templates = lazyRequire.optional("utils.templates")
  if not templates then
    return { created = false, reason = TEMPLATES_UNAVAILABLE_REASON }
  end
  return templates[functionName](params)
end

local importTemplates = function(params)
  local schemaFile = params.context.schemaFile
  local matchPlan = params.context.matchPlan
  local templatesByName = indexBy(schemaFile.templates, "name")
  local outcome = { importedTemplateNames = {}, created = 0, merged = 0 }
  local warn = params.onWarning

  for _, templateName in ipairs(unique(params.selectedNames)) do
    local template = templatesByName[templateName]
    local isExisting = matchPlan.existingTemplateNames[templateName]
    if not template then
      warn(
        string.format(
          'Template "%s" was selected but not found in schema file.',
          templateName
        )
      )
    elseif isExisting and params.mergedTemplateNames[templateName] then
      local copyResult = callTemplates("createTemplateFileWithUniqueName", {
        plugin = params.plugin,
        templateName = template.name,
        sourceName = schemaFile.vaultName,
        content = template.content,
      })
      if copyResult.created then
        outcome.importedTemplateNames[template.name] = copyResult.templateName
        outcome.merged = outcome.merged + 1
      else
        warn(
          string.format(
            'Template "%s" not imported: %s.',
            template.name,
            copyResult.reason
          )
        )
      end
    elseif not isExisting then
      local result = callTemplates("createTemplateFile", {
        plugin = params.plugin,
        templateName = template.name,
        content = template.content,
      })
      if result.created then
        outcome.importedTemplateNames[template.name] = result.templateName
        outcome.created = outcome.created + 1
      elseif result.reason ~= TEMPLATE_EXISTS_REASON then
        warn(
          string.format(
            'Template "%s" skipped: %s.',
            template.name,
            result.reason
          )
        )
      end
    end
  end
  return outcome
end

local applyToSettings = function(settings, params, context)
  local selection = params.selection
  local mergePlan = params.mergePlan or {}
  local matchPlan = context.matchPlan
  local nodeTypes = importTypes({
    settings = settings,
    listKey = "nodeTypes",
    labelField = "name",
    schemaTypes = context.schemaFile.nodeTypes,
    selectedIds = selection.nodeTypeIds,
    idMapping = matchPlan.nodeTypeIdMapping,
    mergedFields = mergePlan.nodeTypeFields or {},
    missingWarning = MISSING_NODE_TYPE_WARNING,
    make = makeNodeType,
    merge = mergeNodeTypeFields,
    context = context,
    findWorkspaceMatch = function(workspaceTypes, plannedId, name)
      return schemaMatching.findLocalNodeTypeMatch({
        localNodeTypes = workspaceTypes,
        id = plannedId,
        name = name,
      })
    end,
  })
  local relationTypes = importTypes({
    settings = settings,
    listKey = "relationTypes",
    labelField = "label",
    schemaTypes = context.schemaFile.relationTypes,
    selectedIds = selection.relationTypeIds,
    idMapping = matchPlan.relationTypeIdMapping,
    mergedFields = mergePlan.relationTypeFields or {},
    missingWarning = MISSING_RELATION_TYPE_WARNING,
    make = makeRelationType,
    merge = mergeRelationTypeFields,
    context = context,
    findWorkspaceMatch = function(workspaceTypes, plannedId, label)
      return schemaMatching.findLocalRelationTypeMatch({
        localRelationTypes = workspaceTypes,
        id = plannedId,
        label = label,
      })
    end,
  })
  local discourseRelationsCreated = importDiscourseRelations({
    settings = settings,
    selectedIds = selection.discourseRelationIds,
    nodeTypeIds = nodeTypes.effectiveIds,
    relationTypeIds = relationTypes.effectiveIds,
    context = context,
  })

  return {
    created = {
      nodeTypes = nodeTypes.created,
      relationTypes = relationTypes.created,
      discourseRelations = discourseRelationsCreated,
    },
    merged = {
      nodeTypes = nodeTypes.merged,
      relationTypes = relationTypes.merged,
    },
  }
end

local applySelection = function(params)
  local schemaFile = params.loadedSchemaFile.schemaFile
  local onWarning = params.onWarning or function() end
  local context = {
    schemaFile = schemaFile,
    matchPlan = params.loadedSchemaFile.matchPlan,
    sourceSpaceUri = supabaseContext.canonicalSpaceUrl(schemaFile.vaultId),
    warnings = {},
  }
  local templates = importTemplates({
    plugin = params.plugin,
    selectedNames = params.selection.templateNames,
    mergedTemplateNames = (params.mergePlan or {}).templateNames or {},
    onWarning = onWarning,
    context = context,
  })
  context.importedTemplateNames = templates.importedTemplateNames

  local result
  local writeResult = pluginRegistry.saveSettings(
    params.plugin,
    function(settings)
      context.warnings = {}
      result = applyToSettings(settings, params, context)
    end
  )
  if writeResult.error then
    error(writeResult.error, 0)
  end

  vim.iter(context.warnings):each(onWarning)
  result.created.templates = templates.created
  result.merged.templates = templates.merged
  return result
end

---@param params { plugin: DiscourseGraphPlugin, loadedSchemaFile: LoadedSchemaFile, selection: SchemaSelection, mergePlan?: SchemaMergePlan, onWarning?: fun(message: string) }
---@return SpecImportApplyResult?
---@return DgError|string?
function M.applySchemaImportSelection(params)
  local isApplied, result = pcall(applySelection, params)
  if not isApplied then
    return nil, result
  end
  return result, nil
end

return M
