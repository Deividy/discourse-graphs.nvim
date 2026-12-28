local async = require("discourse-graphs.lib.async")
local conceptConversion = require("discourse-graphs.sync.conceptConversion")
local console = require("discourse-graphs.lib.console")
local contentBuilder =
  require("discourse-graphs.sync.upsertNodesAsContentWithEmbeddings")
local errors = require("discourse-graphs.lib.errors")
local http = require("discourse-graphs.lib.http")
local isAcceptedSchema =
  require("discourse-graphs.schema.typeUtils").isAcceptedSchema
local json = require("discourse-graphs.lib.json")
local lists = require("discourse-graphs.lib.lists")
local publishRelations = require("discourse-graphs.sync.publishRelations")
local schemaReconciliation =
  require("discourse-graphs.sync.schemaReconciliation")
local sourceSlot = require("discourse-graphs.sync.sourceSlot")
local supabaseContext = require("discourse-graphs.sync.supabaseContext")
local syncSources = require("discourse-graphs.sync.syncSources")
local templates = require("discourse-graphs.templates.templates")
local values = require("discourse-graphs.lib.values")

local M = {}

local ERROR_INDENT = 2

M.CONCEPT_BATCH_SIZE = 50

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

local getLastConceptSyncTime = function(supabaseClient, spaceId, flags)
  return syncSources.getLastSyncTime(supabaseClient, "my_concepts", {
    space_id = "eq." .. spaceId,
    is_schema = "eq." .. tostring(flags.isSchema),
    is_relation = "eq." .. tostring(flags.isRelation),
  })
end

local deleteStaleSchemasAndFindMissing = function(params)
  local supabaseClient, spaceId = params.supabaseClient, params.spaceId
  local err, rows = syncSources.selectAllPages(supabaseClient, "my_concepts", {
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
  local diff = schemaReconciliation.diffSchemaIds({
    databaseSchemaIds = databaseSchemaIds,
    localSchemaIds = syncSources.listLocalSchemaIds(params.plugin.settings),
  })
  local staleSchemaIds = vim.tbl_filter(function(id)
    return diff.staleSchemaIds[id]
  end, databaseSchemaIds)
  if params.deletesOrphans and #staleSchemaIds > 0 then
    local deleteError = async.call(http.delete, supabaseClient, "Concept", {
      space_id = "eq." .. spaceId,
      is_schema = "eq.true",
      source_local_id = http.inList(staleSchemaIds),
    })
    if deleteError then
      console.error("Could not delete stale schemas:", deleteError)
    end
  end
  return diff.missingSchemaIds
end

local findRelationIdsMissingSchema = function(params)
  local err, rows =
    syncSources.selectAllPages(params.supabaseClient, "my_concepts", {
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
  return schemaReconciliation.findIdsMissingSchema({
    rows = rows,
    items = vim.tbl_map(function(relation)
      return { id = relation.id, typeId = relation.type }
    end, params.relationInstances),
    typeIds = lists.toSet(lists.listIds(params.relationTypes)),
  })
end

---@param params { plugin: DiscourseGraphPlugin, relations: RelationInstance[], nodes: table[] }
---@return table<string, string>
function M.indexSourceSlots(params)
  local plugin = params.plugin
  return sourceSlot.indexSourceSlotValues({
    relations = params.relations,
    nodes = params.nodes,
    localSpaceUri = supabaseContext.getLocalSpaceUri(plugin),
    nodeTypesById = lists.indexBy(plugin.settings.nodeTypes or {}, "id"),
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

local upsertInBatches = function(params)
  local concepts = params.concepts
  local batchCount = math.ceil(#concepts / M.CONCEPT_BATCH_SIZE)
  local failures = {}
  for index = 1, batchCount do
    local first = (index - 1) * M.CONCEPT_BATCH_SIZE + 1
    local batch =
      vim.list_slice(concepts, first, first + M.CONCEPT_BATCH_SIZE - 1)
    local err, data = async.call(
      http.rpc,
      params.supabaseClient,
      "upsert_concepts",
      { data = batch, v_space_id = params.spaceId }
    )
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
    errors.raise("network", table.concat(failures, "\n"))
  end
end

local findMissingTemplateLocalIds = function(supabaseClient, spaceId)
  local err, absentTemplates =
    async.call(http.selectWithNulls, supabaseClient, "my_concepts", {
      select = "source_local_id,literal_content",
      is_schema = "eq.true",
      is_relation = "eq.false",
      space_id = "eq." .. spaceId,
      ["literal_content->>template_content"] = "is.null",
    })
  if err then
    console.error("Could not list types with no template:", err)
  end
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

local toConcept = function(params, convert, fields)
  return convert(vim.tbl_extend("force", params, fields))
end

local listNodeTypeConcepts = function(params, sync)
  local missingTemplateIds = params.fullSync
      and templates.getTemplatesFolder() ~= ""
      and findMissingTemplateLocalIds(params.supabaseClient, params.spaceId)
    or {}
  local concepts = {}
  for _, nodeType in ipairs(params.nodeTypes) do
    local isChanged = isAfter(nodeType.modified, sync.lastNodeSync)
      or missingTemplateIds[nodeType.id]
      or sync.missingIds[nodeType.id]
    if isChanged then
      local templateContent = values.isTruthy(nodeType.template)
          and templates.readTemplateContent({
            plugin = params.plugin,
            templateName = nodeType.template,
          })
        or nil
      table.insert(
        concepts,
        toConcept(
          params,
          conceptConversion.discourseNodeSchemaToLocalConcept,
          { node = nodeType, templateContent = templateContent }
        )
      )
    end
  end
  return concepts
end

local listRelationTypeConcepts = function(params, sync)
  local changed = vim.tbl_filter(function(relationType)
    return isAfter(relationType.modified, sync.lastRelationSync)
      or sync.missingIds[relationType.id] == true
  end, params.relationTypes)
  return vim.tbl_map(function(relationType)
    return toConcept(
      params,
      conceptConversion.discourseRelationTypeToLocalConcept,
      { relationType = relationType }
    )
  end, changed)
end

local listTripleConcepts = function(params, sync)
  local isNodeTypeChanged = function(id)
    local nodeType = params.nodeTypesById[id] or {}
    return isAfter(nodeType.modified, sync.lastNodeSync)
  end
  local changed = vim.tbl_filter(function(relation)
    local relationType = params.relationTypesById[relation.relationshipTypeId]
    return isAfter(relation.modified, sync.lastRelationSync)
      or sync.missingIds[relation.id] == true
      or isAfter((relationType or {}).modified, sync.lastRelationSync)
      or isNodeTypeChanged(relation.sourceId)
      or isNodeTypeChanged(relation.destinationId)
  end, params.discourseRelations)
  return vim.tbl_map(function(relation)
    return toConcept(
      params,
      conceptConversion.discourseRelationTripleSchemaToLocalConcept,
      { relation = relation }
    )
  end, changed)
end

local listSchemaConcepts = function(params)
  local getLastSync = function(isRelation)
    return getLastConceptSyncTime(
      params.supabaseClient,
      params.spaceId,
      { isSchema = true, isRelation = isRelation }
    )
  end
  local sync = {
    lastNodeSync = getLastSync(false),
    lastRelationSync = getLastSync(true),
    missingIds = params.fullSync and deleteStaleSchemasAndFindMissing(params)
      or {},
  }
  local concepts = listNodeTypeConcepts(params, sync)
  vim.list_extend(concepts, listRelationTypeConcepts(params, sync))
  return vim.list_extend(concepts, listTripleConcepts(params, sync))
end

local listNodeConcepts = function(params)
  local indexedSourceSlots = params.sourceSlotByNodeId
    or M.indexSourceSlots({
      plugin = params.plugin,
      nodes = params.allNodes,
      relations = params.relationInstances,
    })
  local pendingSourceSlots = {}
  local pendingNodeIds = {}
  for _, node in ipairs(params.nodesSince) do
    local id = node.nodeInstanceId
    pendingNodeIds[id] = true
    pendingSourceSlots[id] = indexedSourceSlots[id]
  end
  local sourceSlotByNodeId =
    async.await(sourceSlot.filterAvailableSourceSlotValues, {
      sourceSlotByNodeId = pendingSourceSlots,
      client = params.supabaseClient,
      spaceId = params.spaceId,
      pendingNodeIds = pendingNodeIds,
    })
  local contentsByNodeId = async.await(
    contentBuilder.buildChangedNodeContent,
    { nodes = params.nodesSince, plugin = params.plugin }
  )

  return vim.tbl_map(function(node)
    local id = node.nodeInstanceId
    return conceptConversion.discourseNodeInstanceToLocalConcept({
      accountLocalId = params.accountLocalId,
      userId = params.userId,
      nodeData = vim.tbl_extend("force", node, {
        sourceDocument = sourceSlotByNodeId[id] or "",
      }),
      nodeTypesById = params.nodeTypesById,
      changedContent = contentsByNodeId[id],
    })
  end, params.nodesSince)
end

local listRelationConcepts = function(params)
  local lastSync = getLastConceptSyncTime(
    params.supabaseClient,
    params.spaceId,
    { isSchema = false, isRelation = true }
  )
  local missingSchemaIds = params.fullSync
      and findRelationIdsMissingSchema(params)
    or {}

  local concepts = {}
  for _, relation in ipairs(params.relationInstances) do
    local modified = values.isTruthy(relation.lastModified)
        and relation.lastModified
      or relation.created
    local isLocal = not values.isTruthy(relation.importedFromRid)
      and relation.tentative ~= false
    local isChanged = isAfter(modified, lastSync)
      or missingSchemaIds[relation.id]
    if isLocal and isChanged then
      table.insert(
        concepts,
        conceptConversion.relationInstanceToLocalConcept({
          accountLocalId = params.accountLocalId,
          userId = params.userId,
          relationTypesById = params.relationTypesById,
          allNodesById = params.allNodesById,
          relationInstanceData = relation,
        })
      )
    end
  end
  return concepts
end

---@param params table
function M.convertDgToSupabaseConcepts(params)
  local plugin, context = params.plugin, params.context
  local settings = plugin.settings
  local nodeTypes = settings.nodeTypes or {}
  local relationTypes =
    vim.tbl_filter(isAcceptedSchema, settings.relationTypes or {})
  local allNodes = params.allNodes
    or syncSources.collectDiscourseNodes(plugin, true)
  local allNodesById = lists.indexBy(allNodes, "nodeInstanceId")
  local relationInstancesData = params.relationInstancesData
    or syncSources.loadRelations(plugin)

  local source = vim.tbl_extend("force", params, {
    spaceId = context.spaceId,
    userId = context.userId,
    nodeTypes = nodeTypes,
    nodeTypesById = lists.indexBy(nodeTypes, "id"),
    relationTypes = relationTypes,
    relationTypesById = lists.indexBy(relationTypes, "id"),
    discourseRelations = vim.tbl_filter(
      isAcceptedSchema,
      settings.discourseRelations or {}
    ),
    allNodes = allNodes,
    allNodesById = allNodesById,
    relationInstances = syncSources.listRelations(relationInstancesData),
  })
  local concepts = listSchemaConcepts(source)
  vim.list_extend(concepts, listNodeConcepts(source))
  vim.list_extend(concepts, listRelationConcepts(source))

  if #concepts > 0 then
    upsertInBatches({
      concepts = conceptConversion.orderConceptsByDependency(concepts).ordered,
      supabaseClient = params.supabaseClient,
      spaceId = context.spaceId,
    })
  end

  if params.fullSync then
    async.await(publishRelations.ensurePublishedRelationsAccuracy, {
      client = params.supabaseClient,
      context = context,
      plugin = plugin,
      allNodesById = allNodesById,
      relationInstancesData = relationInstancesData,
      deletesOrphans = params.deletesOrphans,
    })
  end
end

---@param params { concepts: LocalConceptDataInput[], supabaseClient: DGSupabaseClient, spaceId: integer }
---@param callback fun(err?: DgError)
function M.upsertConceptBatches(params, callback)
  async.run(function()
    upsertInBatches(params)
  end, callback)
end

return M
