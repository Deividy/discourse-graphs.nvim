local assetLimits = require("discourse-graphs.utils.assetLimits")
local contentBuilder =
  require("discourse-graphs.utils.upsertNodesAsContentWithEmbeddings")
local conceptConversion = require("discourse-graphs.utils.conceptConversion")
local console = require("discourse-graphs.utils.console")
local crossAppConverters = require("discourse-graphs.utils.crossAppConverters")
local errors = require("discourse-graphs.utils.errors")
local files = require("discourse-graphs.utils.files")
local frontmatterUtils = require("discourse-graphs.utils.frontmatter")
local http = require("discourse-graphs.utils.http")
local json = require("discourse-graphs.utils.json")
local jsString = require("discourse-graphs.utils.jsString")
local lazyRequire = require("discourse-graphs.utils.lazyRequire")
local getMimeTypeForPath =
  require("discourse-graphs.utils.mimeType").getMimeTypeForPath
local notice = require("discourse-graphs.utils.notice").notice
local sourceSlot = require("discourse-graphs.utils.sourceSlot")
local supabaseContextUtils = require("discourse-graphs.utils.supabaseContext")
local isAcceptedSchema =
  require("discourse-graphs.utils.typeUtils").isAcceptedSchema
local workspace = require("discourse-graphs.utils.workspace")

local M = {}

M.CONCEPT_BATCH_SIZE = 50

local FEATURE = "Sync discourse nodes to Supabase"
local DEFAULT_TIME_MS = 0
local PAGE_SIZE = 1000
local ERROR_NOTICE_MS = 5000
local ERROR_INDENT = 2
local MARKDOWN_SUFFIX = ".md"
local CORE_TITLE_PROBE_SELECT =
  "source_local_id, core_title:literal_content->>core_title"
local WIKILINK_EMBED_PATTERN = "!%[%[([^%]|]+)[^%]]*%]%]"
local MARKDOWN_EMBED_PATTERN = "!%[[^%]]*%]%(([^)%s]+)[^)]*%)"
local URL_SCHEME_PATTERN = "^%a[%w+.-]*://"
local DELETE_TARGETS = {
  {
    key = "concept",
    table = "Concept",
    label = "concepts",
    isSchemaFilter = "eq.false",
  },
  { key = "content", table = "Content", label = "content" },
  { key = "document", table = "Document", label = "documents" },
}
local STATUS_TEXT_BY_STATE = {
  idle = "",
  syncing = "DG syncing",
  failed = "DG sync failed",
}

---@class DiscourseNodeData
---@field file TFile
---@field frontmatter table
---@field nodeTypeId string
---@field nodeInstanceId string
---@field created integer
---@field last_modified integer
---@field changeTypes ChangeType[]
---@field sourceDocument? string

---@class EmbeddedAttachment
---@field link string
---@field file TFile

---@type table<string, "idle" | "syncing" | "failed">
local syncStateByWorkspacePath = {}

local await = http.await

local isTruthy = function(value)
  return value ~= nil
    and value ~= vim.NIL
    and value ~= false
    and value ~= ""
    and value ~= 0
end

local isAfter = function(time, reference)
  return type(time) == "number" and time > reference
end

local toErrorJson = function(err)
  local cause = type(err.cause) == "table" and err.cause or {}
  local serverError = json.decode(cause.body or "")
  if serverError == nil then
    serverError = json.object(
      { message = err.message, details = "", hint = "", code = "" },
      { "message", "details", "hint", "code" }
    )
  end
  return json.encode(serverError, ERROR_INDENT)
end

local toSet = function(values)
  local set = {}
  for _, value in ipairs(values) do
    set[value] = true
  end
  return set
end

local indexById = function(items, idKey)
  local byId = {}
  for _, item in ipairs(items or {}) do
    byId[item[idKey]] = item
  end
  return byId
end

local listIds = function(items)
  return vim.tbl_map(function(item)
    return item.id
  end, items)
end

local listRelations = function(relationInstancesData)
  local relations = relationInstancesData.relations or {}
  if not json.isObject(relations) then
    return vim.tbl_values(relations)
  end
  return vim.tbl_map(function(id)
    return relations[id]
  end, json.keys(relations))
end

local needModule = function(name)
  return lazyRequire.need(name, FEATURE)
end

local fail = function(message)
  error(errors.new("network", message), 0)
end

local needAccountLocalId = function(plugin)
  return supabaseContextUtils.getLocalSpace(plugin).accountLocalId
end

local getSupabaseContext = function(plugin)
  local err, context = http.try(function(callback)
    supabaseContextUtils.getSupabaseContext(plugin, callback)
  end)
  if err then
    error(err, 0)
  end
  return context
end

local getLoggedInClient = function(plugin)
  local err, client = http.try(function(callback)
    supabaseContextUtils.getLoggedInClient(plugin, callback)
  end)
  if err then
    error(err, 0)
  end
  return client
end

local needSupabaseContext = function(plugin)
  return getSupabaseContext(plugin) or fail("Could not create Supabase context")
end

local needLoggedInClient = function(plugin)
  return getLoggedInClient(plugin)
    or fail("Could not log in to Supabase client")
end

local selectRows = function(client, tableName, query)
  return http.try(function(callback)
    http.select(client, tableName, query, callback)
  end)
end

local getAllPages = function(client, tableName, query)
  return http.try(function(callback)
    http.getAllPages(
      client,
      { table = tableName, query = query, limit = PAGE_SIZE },
      callback
    )
  end)
end

local getAllNodeInstanceIdsFromSupabase = function(supabaseClient, spaceId)
  local err, data = selectRows(supabaseClient, "my_contents", {
    select = "source_local_id",
    space_id = "eq." .. spaceId,
    scale = "eq.document",
    source_local_id = "not.is.null",
  })
  if err then
    console.error("Failed to get discourse node content from Supabase:", err)
    return {}
  end
  local sourceLocalIds = {}
  local seen = {}
  for _, content in ipairs(data) do
    local id = content.source_local_id
    if isTruthy(id) and not seen[id] then
      seen[id] = true
      table.insert(sourceLocalIds, id)
    end
  end
  return sourceLocalIds
end

local deleteNodesFromSupabase = function(
  nodeInstanceIds,
  supabaseClient,
  spaceId
)
  local result = { success = true, errors = {} }
  if #nodeInstanceIds == 0 then
    return result
  end
  for _, target in ipairs(DELETE_TARGETS) do
    local err = http.try(function(callback)
      http.delete(supabaseClient, target.table, {
        space_id = "eq." .. spaceId,
        source_local_id = http.inList(nodeInstanceIds),
        is_schema = target.isSchemaFilter,
      }, callback)
    end)
    if err then
      result.success = false
      table.insert(
        result.errors,
        string.format("%s: %s", target.key, errors.message(err))
      )
      console.error(
        string.format("Failed to delete %s from Supabase:", target.label),
        err
      )
    end
  end
  return result
end

local getLastSyncTime = function(supabaseClient, tableName, filters)
  local query = vim.tbl_extend("force", {
    select = "last_modified",
    order = "last_modified.desc",
    limit = "1",
  }, filters)
  local _, data = selectRows(supabaseClient, tableName, query)
  local lastModified = data and data[1] and data[1].last_modified
  if not lastModified then
    return DEFAULT_TIME_MS
  end
  return crossAppConverters.toEpochMs(lastModified) or DEFAULT_TIME_MS
end

local getLastContentSyncTime = function(supabaseClient, spaceId)
  return getLastSyncTime(
    supabaseClient,
    "my_contents",
    { space_id = "eq." .. spaceId }
  )
end

local getLastConceptSyncTime = function(supabaseClient, spaceId, flags)
  return getLastSyncTime(supabaseClient, "my_concepts", {
    space_id = "eq." .. spaceId,
    is_schema = "eq." .. tostring(flags.isSchema),
    is_relation = "eq." .. tostring(flags.isRelation),
  })
end

local deleteStaleSchemasAndFindMissing = function(params)
  local supabaseClient, spaceId = params.supabaseClient, params.spaceId
  local err, rows = getAllPages(supabaseClient, "my_concepts", {
    select = "source_local_id",
    space_id = "eq." .. spaceId,
    is_schema = "eq.true",
    source_local_id = "not.is.null",
    order = "id",
  })
  if err then
    console.error("Could not list schemas in the database:", err)
    return {}
  end
  local databaseSchemaIds = {}
  for _, row in ipairs(rows) do
    table.insert(databaseSchemaIds, row.source_local_id)
  end
  local diff = needModule("utils.schemaReconciliation").diffSchemaIds({
    databaseSchemaIds = databaseSchemaIds,
    localSchemaIds = params.localSchemaIds,
  })
  local staleSchemaIds = vim.tbl_filter(function(id)
    return diff.staleSchemaIds[id]
  end, databaseSchemaIds)
  if params.deletesOrphans and #staleSchemaIds > 0 then
    local deleteError = http.try(function(callback)
      http.delete(supabaseClient, "Concept", {
        space_id = "eq." .. spaceId,
        is_schema = "eq.true",
        source_local_id = http.inList(staleSchemaIds),
      }, callback)
    end)
    if deleteError then
      console.error("Could not delete stale schemas:", deleteError)
    end
  end
  return diff.missingSchemaIds
end

local findRelationIdsMissingSchema = function(params)
  local err, rows = getAllPages(params.supabaseClient, "my_concepts", {
    select = "source_local_id, schema_id",
    space_id = "eq." .. params.spaceId,
    is_schema = "eq.false",
    schema_id = "is.null",
    order = "id",
  })
  if err then
    console.error("Could not list concepts with no schema:", err)
    return {}
  end
  return needModule("utils.schemaReconciliation").findIdsMissingSchema({
    rows = rows,
    items = vim.tbl_map(function(relation)
      return { id = relation.id, typeId = relation.type }
    end, params.relationInstances),
    typeIds = params.relationTypeIds,
  })
end

local mergeChangeTypes = function(base, additional)
  local merged = vim.list_slice(base)
  for _, changeType in ipairs(additional) do
    if not vim.list_contains(merged, changeType) then
      table.insert(merged, changeType)
    end
  end
  return merged
end

local collectDiscourseNodes = function(plugin, includeImported)
  local nodes, err =
    needModule("utils.getDiscourseNodes").collectDiscourseNodesFromWorkspace(
      plugin,
      includeImported
    )
  if not nodes then
    error(err, 0)
  end
  return nodes
end

local loadRelations = function(plugin)
  local relations, err =
    needModule("utils.relationsStore").loadRelations(plugin)
  if err then
    error(err, 0)
  end
  return relations
end

local getOrphanedNodeInstanceIds = function(params)
  local dgNodesInWorkspace = collectDiscourseNodes(params.plugin)
  local workspaceNodeIds = {}
  for _, node in ipairs(dgNodesInWorkspace) do
    workspaceNodeIds[node.nodeInstanceId] = true
  end
  local supabaseNodeIds = getAllNodeInstanceIdsFromSupabase(
    params.supabaseClient,
    params.context.spaceId
  )
  return vim.tbl_filter(function(nodeId)
    return not workspaceNodeIds[nodeId]
  end, supabaseNodeIds)
end

local getExistingTitlesFromDatabase = function(
  supabaseClient,
  spaceId,
  nodeInstanceIds
)
  local err, existingDirectContent = selectRows(supabaseClient, "my_contents", {
    select = "source_local_id, text",
    space_id = "eq." .. spaceId,
    variant = "eq.direct",
    source_local_id = http.inList(nodeInstanceIds),
  })
  if err then
    console.error("Error fetching existing direct content:", err)
  end
  local titleMap = {}
  for _, content in ipairs(existingDirectContent or {}) do
    if isTruthy(content.source_local_id) and isTruthy(content.text) then
      titleMap[content.source_local_id] = content.text
    end
  end
  return titleMap
end

local detectNodeChanges = function(node, existingTitle, lastSyncTime)
  if existingTitle == nil then
    return { "title", "content" }
  end
  local changeTypes = {}
  if existingTitle ~= node.file.basename then
    table.insert(changeTypes, "title")
  end
  if workspace.stat(node.file).mtime > lastSyncTime then
    table.insert(changeTypes, "content")
  end
  return changeTypes
end

local findMissingCoreTitleIds = function(rows)
  local missingCoreTitleIds = {}
  for _, row in ipairs(rows) do
    if row.source_local_id ~= nil and row.core_title == nil then
      missingCoreTitleIds[row.source_local_id] = true
    end
  end
  return missingCoreTitleIds
end

local probeFullSync = function(params)
  local context = params.context
  local probeSelect = string.format(
    "%s, %s, schema_id",
    CORE_TITLE_PROBE_SELECT,
    sourceSlot.SOURCE_SLOT_PROBE_SELECT
  )
  local err, existingConceptIds =
    getAllPages(params.supabaseClient, "my_concepts", {
      select = probeSelect,
      space_id = "eq." .. context.spaceId,
      is_relation = "eq.false",
      is_schema = "eq.false",
      order = "id",
    })
  if err then
    return {}
  end

  local dbConceptIds = {}
  for _, row in ipairs(existingConceptIds) do
    if row.source_local_id ~= nil then
      dbConceptIds[row.source_local_id] = true
    end
  end
  local forcedIds = findMissingCoreTitleIds(existingConceptIds)
  for _, node in ipairs(params.nodes) do
    if not dbConceptIds[node.nodeInstanceId] then
      forcedIds[node.nodeInstanceId] = true
    end
  end
  if params.sourceSlotByNodeId then
    local stale = sourceSlot.findStaleSourceSlotNodeIds({
      rows = existingConceptIds,
      sourceSlotByNodeId = params.sourceSlotByNodeId,
      spaceId = context.spaceId,
    })
    forcedIds = vim.tbl_extend("force", forcedIds, stale)
  end
  if params.nodeTypeIds then
    local missingSchema =
      needModule("utils.schemaReconciliation").findIdsMissingSchema({
        rows = existingConceptIds,
        items = vim.tbl_map(function(node)
          return { id = node.nodeInstanceId, typeId = node.nodeTypeId }
        end, params.nodes),
        typeIds = params.nodeTypeIds,
      })
    forcedIds = vim.tbl_extend("force", forcedIds, missingSchema)
  end
  return forcedIds
end

local buildChangedNodesFromNodes = function(params)
  local nodes, supabaseClient = params.nodes, params.supabaseClient
  local changeTypesByPath = params.changeTypesByPath or {}
  if #nodes == 0 then
    return { changedNodes = {} }
  end

  local nodeInstanceIds = vim.tbl_map(function(node)
    return node.nodeInstanceId
  end, nodes)
  local existingTitleMap = getExistingTitlesFromDatabase(
    supabaseClient,
    params.context.spaceId,
    nodeInstanceIds
  )
  local lastSyncTime =
    getLastContentSyncTime(supabaseClient, params.context.spaceId)
  local forcedIds = params.fullSync and probeFullSync(params) or {}

  local changedNodes = {}
  for _, node in ipairs(nodes) do
    local detectedChangeTypes = detectNodeChanges(
      node,
      existingTitleMap[node.nodeInstanceId],
      lastSyncTime
    )
    local finalChangeTypes = mergeChangeTypes(
      changeTypesByPath[node.file.path] or {},
      detectedChangeTypes
    )
    local isImported = isTruthy(node.frontmatter.importedFromRid)
    local isChanged = #finalChangeTypes > 0 or forcedIds[node.nodeInstanceId]
    if not isImported and isChanged then
      local stats = workspace.stat(node.file)
      table.insert(changedNodes, {
        file = node.file,
        frontmatter = node.frontmatter,
        nodeTypeId = node.nodeTypeId,
        nodeInstanceId = node.nodeInstanceId,
        created = stats.ctime,
        last_modified = stats.mtime,
        changeTypes = finalChangeTypes,
      })
    end
  end
  return { changedNodes = changedNodes }
end

local indexSourceSlots = function(params)
  local plugin = params.plugin
  return sourceSlot.indexSourceSlotValues({
    relations = params.relations,
    nodes = params.nodes,
    localSpaceUri = supabaseContextUtils.getLocalSpaceUri(plugin),
    nodeTypesById = indexById(plugin.settings.nodeTypes, "id"),
  })
end

local summarizeFailedConceptUpsertIds = function(failedIds)
  local counts = {}
  local order = {}
  for _, id in ipairs(failedIds) do
    if not counts[id] then
      counts[id] = 0
      table.insert(order, id)
    end
    counts[id] = counts[id] + 1
  end
  return table.concat(
    vim.tbl_map(function(id)
      return string.format("%d: %d", id, counts[id])
    end, order),
    ", "
  )
end

local upsertConceptBatches = function(params)
  local concepts = params.concepts
  local batchCount = math.ceil(#concepts / M.CONCEPT_BATCH_SIZE)
  local failures = {}
  for index = 1, batchCount do
    local first = (index - 1) * M.CONCEPT_BATCH_SIZE + 1
    local batch =
      vim.list_slice(concepts, first, first + M.CONCEPT_BATCH_SIZE - 1)
    local err, data = http.try(function(callback)
      http.rpc(params.supabaseClient, "upsert_concepts", {
        data = batch,
        v_space_id = params.spaceId,
      }, callback)
    end)
    local failedIds = vim.tbl_filter(function(id)
      return id < 0
    end, data or {})
    if err then
      table.insert(
        failures,
        string.format(
          "upsert_concepts failed for batch %d/%d: %s",
          index,
          batchCount,
          toErrorJson(err)
        )
      )
    end
    if #failedIds > 0 then
      table.insert(
        failures,
        string.format(
          "upsert_concepts returned row failures for batch %d/%d: %s",
          index,
          batchCount,
          summarizeFailedConceptUpsertIds(failedIds)
        )
      )
    end
  end
  if #failures > 0 then
    fail(table.concat(failures, "\n"))
  end
end

local findMissingTemplateLocalIds = function(supabaseClient, spaceId)
  local _, absentTemplates = http.try(function(callback)
    http.selectWithNulls(supabaseClient, "my_concepts", {
      select = "source_local_id,literal_content",
      is_schema = "eq.true",
      is_relation = "eq.false",
      space_id = "eq." .. spaceId,
      ["literal_content->>template_content"] = "is.null",
    }, callback)
  end)
  local missingTemplateLocalIds = {}
  for _, row in ipairs(absentTemplates or {}) do
    local literalContent = row.literal_content
    local hasNullTemplate = type(literalContent) == "table"
      and literalContent.template_content == vim.NIL
    if not hasNullTemplate and type(row.source_local_id) == "string" then
      missingTemplateLocalIds[row.source_local_id] = true
    end
  end
  return missingTemplateLocalIds
end

local readTemplateContent = function(plugin, nodeType, templatesFolderPath)
  if not isTruthy(nodeType.template) or templatesFolderPath == "" then
    return nil
  end
  local templateFilePath =
    string.format("%s/%s.md", templatesFolderPath, nodeType.template)
  local templateFile = workspace.getFileByPath(plugin, templateFilePath)
  if not templateFile then
    return nil
  end
  return workspace.read(templateFile)
end

local getTemplatesFolderPath = function(plugin)
  local templates = lazyRequire.optional("utils.templates")
  local info = templates and templates.getTemplatePluginInfo(plugin) or {}
  if not info.isEnabled or not isTruthy(info.folderPath) then
    return ""
  end
  return info.folderPath
end

local convertDgToSupabaseConcepts = function(params)
  local supabaseClient, context = params.supabaseClient, params.context
  local plugin, accountLocalId = params.plugin, params.accountLocalId
  local spaceId, userId = context.spaceId, context.userId
  local nodesSince, fullSync = params.nodesSince, params.fullSync == true

  local lastNodeSchemaSync = getLastConceptSyncTime(
    supabaseClient,
    spaceId,
    { isSchema = true, isRelation = false }
  )
  local lastRelationSchemaSync = getLastConceptSyncTime(
    supabaseClient,
    spaceId,
    { isSchema = true, isRelation = true }
  )
  local lastRelationsSync = getLastConceptSyncTime(
    supabaseClient,
    spaceId,
    { isSchema = false, isRelation = true }
  )
  local nodeTypes = plugin.settings.nodeTypes or {}
  local relationTypes =
    vim.tbl_filter(isAcceptedSchema, plugin.settings.relationTypes or {})
  local discourseRelations =
    vim.tbl_filter(isAcceptedSchema, plugin.settings.discourseRelations or {})
  local allNodes = params.allNodes or collectDiscourseNodes(plugin, true)
  local allNodesById = indexById(allNodes, "nodeInstanceId")
  local nodeTypesById = indexById(nodeTypes, "id")
  local relationTypesById = indexById(relationTypes, "id")

  local localSchemaIds = listIds(nodeTypes)
  vim.list_extend(localSchemaIds, listIds(relationTypes))
  vim.list_extend(localSchemaIds, listIds(discourseRelations))
  local missingSchemaIds = fullSync
      and deleteStaleSchemasAndFindMissing({
        supabaseClient = supabaseClient,
        spaceId = spaceId,
        localSchemaIds = localSchemaIds,
        deletesOrphans = params.deletesOrphans,
      })
    or {}

  local templatesFolderPath = getTemplatesFolderPath(plugin)
  local missingTemplateLocalIds = fullSync
      and templatesFolderPath ~= ""
      and findMissingTemplateLocalIds(supabaseClient, spaceId)
    or {}

  local conceptsToUpsert = {}
  for _, nodeType in ipairs(nodeTypes) do
    local isChanged = isAfter(nodeType.modified, lastNodeSchemaSync)
      or missingTemplateLocalIds[nodeType.id]
      or missingSchemaIds[nodeType.id]
    if isChanged then
      table.insert(
        conceptsToUpsert,
        conceptConversion.discourseNodeSchemaToLocalConcept({
          accountLocalId = accountLocalId,
          userId = userId,
          node = nodeType,
          templateContent = readTemplateContent(
            plugin,
            nodeType,
            templatesFolderPath
          ),
        })
      )
    end
  end

  for _, relationType in ipairs(relationTypes) do
    local isChanged = isAfter(relationType.modified, lastRelationSchemaSync)
      or missingSchemaIds[relationType.id]
    if isChanged then
      table.insert(
        conceptsToUpsert,
        conceptConversion.discourseRelationTypeToLocalConcept({
          accountLocalId = accountLocalId,
          userId = userId,
          relationType = relationType,
        })
      )
    end
  end

  local modifiedOf = function(typesById, id)
    return typesById[id] and typesById[id].modified
  end
  for _, relationTriple in ipairs(discourseRelations) do
    local relationTypeModified =
      modifiedOf(relationTypesById, relationTriple.relationshipTypeId)
    local sourceModified = modifiedOf(nodeTypesById, relationTriple.sourceId)
    local destinationModified =
      modifiedOf(nodeTypesById, relationTriple.destinationId)
    local isChanged = isAfter(relationTriple.modified, lastRelationSchemaSync)
      or missingSchemaIds[relationTriple.id]
      or isAfter(relationTypeModified, lastRelationSchemaSync)
      or isAfter(sourceModified, lastNodeSchemaSync)
      or isAfter(destinationModified, lastNodeSchemaSync)
    if isChanged then
      table.insert(
        conceptsToUpsert,
        conceptConversion.discourseRelationTripleSchemaToLocalConcept({
          accountLocalId = accountLocalId,
          userId = userId,
          relation = relationTriple,
          nodeTypesById = nodeTypesById,
          relationTypesById = relationTypesById,
        })
      )
    end
  end

  local relationInstancesData = params.relationInstancesData
    or loadRelations(plugin)
  local relationInstances = listRelations(relationInstancesData)
  local relationIdsMissingSchema = fullSync
      and findRelationIdsMissingSchema({
        supabaseClient = supabaseClient,
        spaceId = spaceId,
        relationInstances = relationInstances,
        relationTypeIds = toSet(listIds(relationTypes)),
      })
    or {}

  local indexedSourceSlots = params.sourceSlotByNodeId
    or indexSourceSlots({
      plugin = plugin,
      nodes = allNodes,
      relations = relationInstances,
    })
  local pendingSourceSlots = {}
  local pendingNodeIds = {}
  for _, node in ipairs(nodesSince) do
    pendingNodeIds[node.nodeInstanceId] = true
    pendingSourceSlots[node.nodeInstanceId] =
      indexedSourceSlots[node.nodeInstanceId]
  end
  local sourceSlotByNodeId = await(function(callback)
    sourceSlot.filterAvailableSourceSlotValues({
      sourceSlotByNodeId = pendingSourceSlots,
      client = supabaseClient,
      spaceId = spaceId,
      pendingNodeIds = pendingNodeIds,
    }, callback)
  end)
  local contentsByNodeId = await(function(callback)
    contentBuilder.buildChangedNodeContent(
      { nodes = nodesSince, plugin = plugin },
      callback
    )
  end)

  for _, node in ipairs(nodesSince) do
    local nodeData = vim.tbl_extend("force", {}, node, {
      sourceDocument = sourceSlotByNodeId[node.nodeInstanceId] or "",
    })
    table.insert(
      conceptsToUpsert,
      conceptConversion.discourseNodeInstanceToLocalConcept({
        accountLocalId = accountLocalId,
        userId = userId,
        nodeData = nodeData,
        nodeTypesById = nodeTypesById,
        changedContent = contentsByNodeId[node.nodeInstanceId],
      })
    )
  end

  for _, relationInstanceData in ipairs(relationInstances) do
    local modified = isTruthy(relationInstanceData.lastModified)
        and relationInstanceData.lastModified
      or relationInstanceData.created
    local isChanged = not isTruthy(relationInstanceData.importedFromRid)
      and relationInstanceData.tentative ~= false
      and (
        isAfter(modified, lastRelationsSync)
        or relationIdsMissingSchema[relationInstanceData.id]
      )
    if isChanged then
      table.insert(
        conceptsToUpsert,
        conceptConversion.relationInstanceToLocalConcept({
          accountLocalId = accountLocalId,
          userId = userId,
          relationTypesById = relationTypesById,
          allNodesById = allNodesById,
          relationInstanceData = relationInstanceData,
        })
      )
    end
  end

  if #conceptsToUpsert > 0 then
    local sorted = conceptConversion.orderConceptsByDependency(conceptsToUpsert)
    upsertConceptBatches({
      concepts = sorted.ordered,
      supabaseClient = supabaseClient,
      spaceId = spaceId,
    })
  end

  local publishNode = lazyRequire.optional("utils.publishNode")
  if fullSync and publishNode then
    await(function(callback)
      publishNode.ensurePublishedRelationsAccuracy({
        client = supabaseClient,
        context = context,
        plugin = plugin,
        allNodesById = allNodesById,
        relationInstancesData = relationInstancesData,
        deletesOrphans = params.deletesOrphans,
      }, callback)
    end)
  end
end

local decodeLink = function(link)
  return (
    link:gsub("%%(%x%x)", function(hex)
      return string.char(tonumber(hex, 16))
    end)
  )
end

local listEmbedLinks = function(file)
  local content = workspace.read(file) or ""
  local lines = vim.split(content, "\n", { plain = true })
  local metadataCache = lazyRequire.optional("utils.metadataCache")
  local nonProseLines = metadataCache and metadataCache.findNonProseLines(lines)
    or {}
  local links = {}
  for number, line in ipairs(lines) do
    if not nonProseLines[number] then
      for link in line:gmatch(WIKILINK_EMBED_PATTERN) do
        table.insert(links, jsString.trim(link))
      end
      for link in line:gmatch(MARKDOWN_EMBED_PATTERN) do
        if not link:match(URL_SCHEME_PATTERN) then
          table.insert(links, decodeLink(link))
        end
      end
    end
  end
  return links
end

local resolveLink = function(plugin, link, sourcePath)
  local metadataCache = lazyRequire.optional("utils.metadataCache")
  if metadataCache then
    return metadataCache.getFirstLinkpathDest(plugin, link, sourcePath)
  end
  return workspace.getFileByPath(plugin, link)
end

local syncPublishedNodeAssets = function(params)
  local plugin, client = params.plugin, params.client
  local nodeId, spaceId = params.nodeId, params.spaceId
  local attachments = params.attachments
    or M.findEmbeddedAttachments(plugin, params.file)
  local referenceQuery =
    { space_id = "eq." .. spaceId, source_local_id = "eq." .. nodeId }

  local selectQuery = vim.tbl_extend("force", { select = "*" }, referenceQuery)
  local err, existingReferences =
    selectRows(client, "my_file_references", selectQuery)
  if err then
    console.error(err)
    return
  end
  local existingReferencesByPath = indexById(existingReferences, "filepath")

  local existingFiles = {}
  for _, attachment in ipairs(attachments) do
    local link, attachmentFile = attachment.link, attachment.file
    local mimetype = getMimeTypeForPath(attachmentFile.path)
    local stats = workspace.stat(attachmentFile)
    local isText = vim.startswith(mimetype, "text/")
    local isTooLarge = not isText and assetLimits.isAssetTooLarge(stats.size)
    if isTooLarge then
      notice(
        string.format(
          "Asset file %s is larger than 6Mb and will not be uploaded",
          attachmentFile.path
        )
      )
    end
    if not isText and not isTooLarge then
      table.insert(existingFiles, link)
      local existingRef = existingReferencesByPath[link]
      local isStale = not existingRef
        or existingRef.source_path ~= attachmentFile.path
        or crossAppConverters.toEpochMs(existingRef.last_modified)
          < stats.mtime
      if isStale then
        await(function(callback)
          files.addFile({
            client = client,
            spaceId = spaceId,
            sourceLocalId = nodeId,
            fname = link,
            sourcePath = attachmentFile.path,
            mimetype = mimetype,
            created = stats.ctime,
            lastModified = stats.mtime,
            filePath = attachmentFile.absolutePath,
          }, callback)
        end)
      end
    end
  end

  local cleanupQuery = vim.tbl_extend("force", {}, referenceQuery)
  if #existingFiles > 0 then
    cleanupQuery.filepath = "not." .. http.inList(existingFiles)
  end
  local cleanupError = http.try(function(callback)
    http.delete(client, "FileReference", cleanupQuery, callback)
  end)
  if cleanupError then
    console.error(cleanupError)
  end
end

local syncPublishedNodesAssets = function(plugin, nodes)
  local context = getSupabaseContext(plugin) or fail("Cannot get context")
  local client = getLoggedInClient(plugin) or fail("Cannot get client")
  for _, node in ipairs(nodes) do
    local publishedToGroups = node.frontmatter.publishedToGroups
    local isPublished = type(publishedToGroups) == "table"
      and #publishedToGroups > 0
    local err = isPublished
      and http.try(function(callback)
        http.run(function()
          local nodeId = node.frontmatter.nodeInstanceId
          if not isTruthy(nodeId) then
            fail("Please sync the node first")
          end
          syncPublishedNodeAssets({
            plugin = plugin,
            client = client,
            nodeId = nodeId,
            spaceId = context.spaceId,
            file = node.file,
          })
        end, callback)
      end)
    if err then
      console.error(
        string.format(
          "Failed to sync published node assets for %s:",
          node.file.path
        ),
        err
      )
    end
  end
end

local syncChangedNodesToSupabase = function(params)
  convertDgToSupabaseConcepts({
    nodesSince = params.changedNodes,
    supabaseClient = params.supabaseClient,
    context = params.context,
    plugin = params.plugin,
    accountLocalId = params.accountLocalId,
  })

  local err = http.try(function(callback)
    http.run(function()
      syncPublishedNodesAssets(params.plugin, params.changedNodes)
    end, callback)
  end)
  if err then
    console.error("Failed to sync published node assets", err)
    notice("Failed to sync published node assets.")
  end
end

local collectDiscourseNodesFromPaths = function(plugin, filePaths)
  local ensureNodeInstanceId =
    needModule("utils.nodeInstanceId").ensureNodeInstanceId
  local dgNodes = {}
  for _, filePath in ipairs(filePaths) do
    local file = workspace.getFileByPath(plugin, filePath)
    local isMarkdown = file ~= nil and vim.endswith(file.path, MARKDOWN_SUFFIX)
    local frontmatter = isMarkdown and frontmatterUtils.getFrontmatter(file)
      or {}
    local isLocalNode = isTruthy(frontmatter.nodeTypeId)
      and not isTruthy(frontmatter.importedFromRid)
    if isLocalNode then
      local nodeInstanceId, err =
        ensureNodeInstanceId(plugin, file, frontmatter)
      if not nodeInstanceId then
        error(err, 0)
      end
      table.insert(dgNodes, {
        file = file,
        frontmatter = frontmatter,
        nodeTypeId = frontmatter.nodeTypeId,
        nodeInstanceId = nodeInstanceId,
      })
    end
  end
  return dgNodes
end

local trackSync = function(plugin, name, run, callback)
  syncStateByWorkspacePath[plugin.workspacePath] = "syncing"
  http.run(run, function(err, result)
    syncStateByWorkspacePath[plugin.workspacePath] = err and "failed" or "idle"
    if err then
      console.error(name .. ": Process failed:", err)
    end
    callback(err, result)
  end)
end

local syncAllNodesAndRelations = function(plugin, options)
  local context = options.supabaseContext or needSupabaseContext(plugin)
  local supabaseClient = needLoggedInClient(plugin)
  local allNodes = collectDiscourseNodes(plugin, true)
  local relationInstancesData = loadRelations(plugin)
  local sourceSlotByNodeId = not options.relationsOnly
      and indexSourceSlots({
        plugin = plugin,
        nodes = allNodes,
        relations = listRelations(relationInstancesData),
      })
    or nil

  local changedNodeInstances = options.relationsOnly and {}
    or buildChangedNodesFromNodes({
      nodes = allNodes,
      supabaseClient = supabaseClient,
      context = context,
      fullSync = true,
      sourceSlotByNodeId = sourceSlotByNodeId,
      nodeTypeIds = toSet(listIds(plugin.settings.nodeTypes or {})),
    }).changedNodes

  convertDgToSupabaseConcepts({
    nodesSince = changedNodeInstances,
    supabaseClient = supabaseClient,
    context = context,
    plugin = plugin,
    accountLocalId = needAccountLocalId(plugin),
    allNodes = allNodes,
    fullSync = true,
    deletesOrphans = options.deletesOrphans,
    relationInstancesData = relationInstancesData,
    sourceSlotByNodeId = sourceSlotByNodeId,
  })

  syncPublishedNodesAssets(
    plugin,
    vim.tbl_filter(function(node)
      return #node.changeTypes > 0
    end, changedNodeInstances)
  )
end

local cleanupOrphanedNodes = function(plugin)
  local context = needSupabaseContext(plugin)
  local supabaseClient = needLoggedInClient(plugin)
  local orphanedNodeIds = getOrphanedNodeInstanceIds({
    plugin = plugin,
    supabaseClient = supabaseClient,
    context = context,
  })
  if #orphanedNodeIds == 0 then
    return 0
  end
  local deleteResult =
    deleteNodesFromSupabase(orphanedNodeIds, supabaseClient, context.spaceId)
  if not deleteResult.success then
    console.error(
      "Partial failure deleting orphaned nodes: "
        .. table.concat(deleteResult.errors, ", ")
    )
  end
  return #orphanedNodeIds
end

M.orderConceptsByDependency = conceptConversion.orderConceptsByDependency

---@param plugin DiscourseGraphPlugin
---@param file TFile
---@return EmbeddedAttachment[]
function M.findEmbeddedAttachments(plugin, file)
  local byLink = {}
  local attachments = {}
  for _, link in ipairs(listEmbedLinks(file)) do
    local resolved = not byLink[link] and resolveLink(plugin, link, file.path)
    if resolved and workspace.isStoredInWorkspace(plugin, resolved) then
      byLink[link] = true
      table.insert(attachments, { link = link, file = resolved })
    end
  end
  return attachments
end

---@param params { concepts: LocalConceptDataInput[], supabaseClient: DGSupabaseClient, spaceId: integer }
---@param callback fun(err?: DgError)
function M.upsertConceptBatches(params, callback)
  http.run(function()
    upsertConceptBatches(params)
  end, callback)
end

---@param params { plugin: DiscourseGraphPlugin, client: DGSupabaseClient, nodeId: string, spaceId: integer, file: TFile, attachments?: EmbeddedAttachment[] }
---@param callback fun(err?: DgError)
function M.syncPublishedNodeAssets(params, callback)
  http.run(function()
    syncPublishedNodeAssets(params)
  end, callback)
end

---@param plugin DiscourseGraphPlugin
---@param options { supabaseContext?: SupabaseContext, relationsOnly?: boolean }
---@param callback fun(err?: DgError)
function M.syncAllNodesAndRelations(plugin, options, callback)
  trackSync(plugin, "syncAllNodesAndRelations", function()
    syncAllNodesAndRelations(plugin, options or {})
  end, callback)
end

---@param plugin DiscourseGraphPlugin
---@param changeTypesByPath table<string, ChangeType[]>
---@param callback fun(err?: DgError)
function M.syncDiscourseNodeChanges(plugin, changeTypesByPath, callback)
  local filePaths = json.keys(changeTypesByPath)
  if #filePaths == 0 then
    callback(nil)
    return
  end
  trackSync(plugin, "syncDiscourseNodeChanges", function()
    local context = needSupabaseContext(plugin)
    local supabaseClient = needLoggedInClient(plugin)
    local dgNodesInWorkspace = collectDiscourseNodesFromPaths(plugin, filePaths)
    if #dgNodesInWorkspace == 0 then
      return
    end
    local changedNodes = buildChangedNodesFromNodes({
      nodes = dgNodesInWorkspace,
      supabaseClient = supabaseClient,
      context = context,
      changeTypesByPath = changeTypesByPath,
    }).changedNodes

    syncChangedNodesToSupabase({
      changedNodes = changedNodes,
      plugin = plugin,
      supabaseClient = supabaseClient,
      context = context,
      accountLocalId = needAccountLocalId(plugin),
    })
  end, callback)
end

---@param plugin DiscourseGraphPlugin
---@param callback fun(err?: DgError, nodeInstanceIds?: string[])
function M.findOrphanedNodes(plugin, callback)
  http.run(function()
    return getOrphanedNodeInstanceIds({
      plugin = plugin,
      supabaseClient = needLoggedInClient(plugin),
      context = needSupabaseContext(plugin),
    })
  end, callback)
end

---@param plugin DiscourseGraphPlugin
---@param callback fun(err?: DgError, deletedCount?: integer)
function M.cleanupOrphanedNodes(plugin, callback)
  http.run(function()
    return cleanupOrphanedNodes(plugin)
  end, callback)
end

---@param plugin DiscourseGraphPlugin
---@param callback fun(err?: DgError)
function M.initializeSupabaseSync(plugin, callback)
  http.run(function()
    local context = getSupabaseContext(plugin)
      or fail("Failed to initialize Supabase sync: could not create context")

    local syncError = http.try(function(done)
      M.syncAllNodesAndRelations(plugin, { supabaseContext = context }, done)
    end)
    if syncError then
      error(syncError, 0)
    end
  end, callback)
end

---@param plugin? DiscourseGraphPlugin
---@return string
function M.statusline(plugin)
  local target = plugin or require("discourse-graphs.plugin").getLoadedPlugin()
  if not target then
    return ""
  end
  local syncState = syncStateByWorkspacePath[target.workspacePath]
  return STATUS_TEXT_BY_STATE[syncState or "idle"]
end

---@param plugin DiscourseGraphPlugin
function M.initialize(plugin)
  if plugin.settings.syncModeEnabled ~= true then
    return
  end
  M.initializeSupabaseSync(plugin, function(err)
    if err then
      notice(
        string.format(
          "Failed to initialize Supabase sync: %s",
          errors.message(err)
        ),
        ERROR_NOTICE_MS,
        vim.log.levels.ERROR
      )
    end
  end)
  lazyRequire.need("utils.fileChangeSync", FEATURE).initialize(plugin)
end

---@param plugin DiscourseGraphPlugin
function M.unload(plugin)
  local fileChangeSync = lazyRequire.optional("utils.fileChangeSync")
  if fileChangeSync then
    fileChangeSync.unload(plugin)
  end
  syncStateByWorkspacePath[plugin.workspacePath] = nil
  supabaseContextUtils.unload(plugin.workspacePath)
end

return M
