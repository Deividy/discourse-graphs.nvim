local async = require("discourse-graphs.utils.async")
local errors = require("discourse-graphs.utils.errors")
local http = require("discourse-graphs.utils.http")
local importRelations = require("discourse-graphs.utils.importRelations")
local json = require("discourse-graphs.utils.json")
local lazyRequire = require("discourse-graphs.utils.lazyRequire")
local rid = require("discourse-graphs.utils.rid")
local supabaseContext = require("discourse-graphs.utils.supabaseContext")

local M = {}

local FEATURE = "Import nodes from another space"

---@class RelationTriplet
---@field sourceNodeTypeName string
---@field relationTypeLabel string
---@field destNodeTypeName string
---@field isNewTriplet boolean

---@class ImportPreviewData
---@field selectedNodeCount integer
---@field newNodeTypeSchemas { id: string, name: string }[]
---@field relationInstanceCount integer
---@field newRelationTypeSchemas { id: string, label: string, complement: string }[]
---@field relationTriplets RelationTriplet[]
---@field nodeKeys table<string, boolean>
---@field keyToRid table<string, string>
---@field keyToRelationEndpointId table<string, string>
---@field relationInstances RemoteRelationInstance[]

local find = function(items, predicate)
  for _, item in ipairs(items) do
    if predicate(item) then
      return item
    end
  end
  return nil
end

local toUniqueList = function(values)
  local unique = {}
  local isListed = {}
  for _, value in ipairs(values) do
    if not isListed[value] then
      isListed[value] = true
      table.insert(unique, value)
    end
  end
  return unique
end

local toLiteralObject = function(literalContent)
  if type(literalContent) == "string" then
    return vim.json.decode(literalContent, { luanil = { object = true } })
  end
  return type(literalContent) == "table" and literalContent or {}
end

local toNonEmptyString = function(value)
  if type(value) == "string" and value ~= "" then
    return value
  end
  return nil
end

local needValue = function(err, value, message)
  if err or not value then
    error(err or errors.new("network", message), 0)
  end
  return value
end

local groupBySpace = function(selectedNodes)
  local spaceIds = {}
  local nodesBySpace = {}
  for _, node in ipairs(selectedNodes) do
    if not nodesBySpace[node.spaceId] then
      nodesBySpace[node.spaceId] = {}
      table.insert(spaceIds, node.spaceId)
    end
    table.insert(nodesBySpace[node.spaceId], node)
  end
  return spaceIds, nodesBySpace
end

local selectByIds = function(client, columns, ids)
  if #ids == 0 then
    return {}
  end
  local _, rows = async.call(
    http.select,
    client,
    "my_concepts",
    { select = columns, id = http.inList(ids) }
  )
  return rows or {}
end

local resolveLocalNodeTypeId = function(plugin, remoteId, remoteName)
  local nodeTypes = plugin.settings.nodeTypes
  local match = find(nodeTypes, function(nodeType)
    return nodeType.id == remoteId
  end) or find(nodeTypes, function(nodeType)
    return nodeType.name == remoteName
  end)
  return match and match.id or remoteId
end

local resolveLocalRelTypeId = function(plugin, remoteId, remoteLabel)
  local relationTypes = plugin.settings.relationTypes
  local match = find(relationTypes, function(relationType)
    return relationType.id == remoteId
  end) or find(relationTypes, function(relationType)
    return relationType.label == remoteLabel
  end)
  return match and match.id or remoteId
end

local collectNodeTypes = function(state, client)
  local plugin = state.plugin
  local importNodes = require("discourse-graphs.utils.importNodes")
  local seenNodeTypeIds = {}
  for _, nodeType in ipairs(plugin.settings.nodeTypes) do
    state.nodeTypeIdToName[nodeType.id] = nodeType.name
  end

  for _, spaceId in ipairs(state.spaceIds) do
    local nodeInstanceIds = vim.tbl_map(function(node)
      return node.nodeInstanceId
    end, state.nodesBySpace[spaceId])
    local _, infoByInstance =
      async.call(importNodes.fetchNodeImportInfoForInstances, {
        client = client,
        spaceId = spaceId,
        nodeInstanceIds = nodeInstanceIds,
      })
    for _, nodeInstanceId in ipairs(json.keys(infoByInstance)) do
      local info = infoByInstance[nodeInstanceId]
      table.insert(state.selectedNodeConceptIds, info.conceptId)
      local schema = info.schema
      if schema and not state.nodeTypeIdToName[schema.nodeTypeId] then
        state.nodeTypeIdToName[schema.nodeTypeId] = schema.name
      end
      if schema and not seenNodeTypeIds[schema.nodeTypeId] then
        seenNodeTypeIds[schema.nodeTypeId] = true
        local localId =
          resolveLocalNodeTypeId(plugin, schema.nodeTypeId, schema.name)
        local isKnown = find(plugin.settings.nodeTypes, function(nodeType)
          return nodeType.id == localId
        end)
        if not isKnown then
          table.insert(
            state.newNodeTypeSchemas,
            { id = schema.nodeTypeId, name = schema.name }
          )
        end
      end
    end
  end
end

local findMatchingRelations = function(relationInstances, keyToEndpointId)
  local matchingRelations = {}
  for _, rel in ipairs(relationInstances) do
    local ends = importRelations.resolveRelationEnds(rel, keyToEndpointId)
    if ends then
      table.insert(matchingRelations, {
        rel = rel,
        sourceConceptId = ends.sourceData.id,
        destConceptId = ends.destData.id,
      })
    end
  end
  return matchingRelations
end

local collectRelationTypes = function(state, client, matchingRelations)
  local plugin = state.plugin
  for _, relationType in ipairs(plugin.settings.relationTypes) do
    state.relationTypeIdToInfo[relationType.id] = {
      label = relationType.label,
      complement = relationType.complement or "",
    }
  end

  local relationSchemaIds = {}
  for _, match in ipairs(matchingRelations) do
    table.insert(relationSchemaIds, match.rel.schema_id)
  end
  local schemaRows = selectByIds(
    client,
    "id, source_local_id, name, literal_content",
    toUniqueList(relationSchemaIds)
  )

  local seenRelationTypeIds = {}
  for _, row in ipairs(schemaRows) do
    state.relSchemaIdToLocalId[row.id] = row.source_local_id
  end
  for _, row in ipairs(schemaRows) do
    local relTypeLocalId = row.source_local_id
    local isLocal = find(plugin.settings.relationTypes, function(relationType)
      return relationType.id == relTypeLocalId
    end)
    local isNew = not seenRelationTypeIds[relTypeLocalId]
      and not isLocal
      and toNonEmptyString(row.name)
    seenRelationTypeIds[relTypeLocalId] = true
    if isNew then
      local literal = toLiteralObject(row.literal_content)
      local label = toNonEmptyString(literal.label) or row.name
      local complement = toNonEmptyString(literal.complement) or ""
      state.relationTypeIdToInfo[relTypeLocalId] =
        { label = label, complement = complement }
      local matchByLabel = find(plugin.settings.relationTypes, function(rt)
        return rt.label == label
      end)
      if not matchByLabel then
        table.insert(
          state.newRelationTypeSchemas,
          { id = relTypeLocalId, label = label, complement = complement }
        )
      end
    end
  end
end

local fetchNodeSchemas = function(state, client, matchingRelations)
  local endpointConceptIds = {}
  for _, match in ipairs(matchingRelations) do
    table.insert(endpointConceptIds, match.sourceConceptId)
    table.insert(endpointConceptIds, match.destConceptId)
  end
  local conceptIdToSchemaId = {}
  local schemaIds = {}
  local conceptRows =
    selectByIds(client, "id, schema_id", toUniqueList(endpointConceptIds))
  for _, row in ipairs(conceptRows) do
    if row.schema_id ~= nil then
      conceptIdToSchemaId[row.id] = row.schema_id
      table.insert(schemaIds, row.schema_id)
    end
  end

  local nodeSchemaIdToInfo = {}
  local schemaRows =
    selectByIds(client, "id, source_local_id, name", toUniqueList(schemaIds))
  for _, row in ipairs(schemaRows) do
    nodeSchemaIdToInfo[row.id] =
      { source_local_id = row.source_local_id, name = row.name }
    if not state.nodeTypeIdToName[row.source_local_id] then
      state.nodeTypeIdToName[row.source_local_id] = row.name
    end
  end
  return conceptIdToSchemaId, nodeSchemaIdToInfo
end

local toTriplet = function(state, match, lookups)
  local plugin = state.plugin
  local relTypeLocalId = state.relSchemaIdToLocalId[match.rel.schema_id or -1]
  local relInfo = relTypeLocalId and state.relationTypeIdToInfo[relTypeLocalId]
  local sourceSchemaId = lookups.conceptIdToSchemaId[match.sourceConceptId]
  local destSchemaId = lookups.conceptIdToSchemaId[match.destConceptId]
  local sourceSchema = lookups.nodeSchemaIdToInfo[sourceSchemaId or -1]
  local destSchema = lookups.nodeSchemaIdToInfo[destSchemaId or -1]
  if not relInfo or not sourceSchema or not destSchema then
    return nil, nil
  end

  local names = state.nodeTypeIdToName
  local sourceNodeTypeName = names[sourceSchema.source_local_id]
    or sourceSchema.name
  local destNodeTypeName = names[destSchema.source_local_id] or destSchema.name
  local tripletKey = string.format(
    "%s:%s:%s",
    sourceSchema.source_local_id,
    relTypeLocalId,
    destSchema.source_local_id
  )

  local localSourceId = resolveLocalNodeTypeId(
    plugin,
    sourceSchema.source_local_id,
    sourceNodeTypeName
  )
  local localDestId =
    resolveLocalNodeTypeId(plugin, destSchema.source_local_id, destNodeTypeName)
  local localRelTypeId =
    resolveLocalRelTypeId(plugin, relTypeLocalId, relInfo.label)
  local existing = find(
    plugin.settings.discourseRelations or {},
    function(relation)
      return relation.sourceId == localSourceId
        and relation.destinationId == localDestId
        and relation.relationshipTypeId == localRelTypeId
    end
  )
  return tripletKey,
    {
      sourceNodeTypeName = sourceNodeTypeName,
      relationTypeLabel = relInfo.label,
      destNodeTypeName = destNodeTypeName,
      isNewTriplet = existing == nil,
    }
end

local computeImportPreview = function(params)
  local plugin, selectedNodes = params.plugin, params.selectedNodes
  local relationsStore = lazyRequire.need("utils.relationsStore", FEATURE)
  local clientError, client =
    async.call(supabaseContext.getLoggedInClient, plugin)
  needValue(clientError, client, "Cannot get Supabase client")
  local contextError, context =
    async.call(supabaseContext.getSupabaseContext, plugin)
  needValue(contextError, context, "Cannot get Supabase context")
  local importNodes = require("discourse-graphs.utils.importNodes")

  local spaceIds, nodesBySpace = groupBySpace(selectedNodes)
  local state = {
    plugin = plugin,
    spaceIds = spaceIds,
    nodesBySpace = nodesBySpace,
    nodeTypeIdToName = {},
    selectedNodeConceptIds = {},
    newNodeTypeSchemas = {},
    relationTypeIdToInfo = {},
    relSchemaIdToLocalId = {},
    newRelationTypeSchemas = {},
  }
  local _, spaceInfoById =
    async.call(importNodes.getSpaceInfoFromIds, client, spaceIds)
  collectNodeTypes(state, client)

  local queryEngine =
    lazyRequire.need("services.QueryEngine", FEATURE).new(plugin)
  local infoError, importedInfo =
    async.call(relationsStore.getImportedNodesInfo, {
      queryEngine = queryEngine,
      plugin = plugin,
      client = client,
    })
  if infoError then
    error(infoError, 0)
  end
  local nodeKeys, keyToRid = importedInfo.nodeKeys, importedInfo.keyToRid
  for _, spaceId in ipairs(spaceIds) do
    local spaceUri = (spaceInfoById[spaceId] or {}).url
    for _, node in ipairs(spaceUri and nodesBySpace[spaceId] or {}) do
      local key = string.format("%s:%s", spaceId, node.nodeInstanceId)
      nodeKeys[key] = true
      keyToRid[key] = keyToRid[key]
        or rid.spaceUriAndLocalIdToRid(spaceUri, node.nodeInstanceId, "note")
    end
  end

  local keyToRelationEndpointId = vim.tbl_extend(
    "force",
    {},
    keyToRid,
    relationsStore.getLocalNodeKeyToEndpointId(plugin, context.spaceId)
  )
  local _, relationInstances =
    async.call(importRelations.fetchRelationInstancesForImport, {
      client = client,
      localSpaceId = context.spaceId,
      spaceIds = spaceIds,
      nodeConceptIds = state.selectedNodeConceptIds,
    })
  local matchingRelations =
    findMatchingRelations(relationInstances, keyToRelationEndpointId)
  collectRelationTypes(state, client, matchingRelations)
  local conceptIdToSchemaId, nodeSchemaIdToInfo =
    fetchNodeSchemas(state, client, matchingRelations)

  local seenTriplets = {}
  local relationTriplets = {}
  for _, match in ipairs(matchingRelations) do
    local tripletKey, triplet = toTriplet(state, match, {
      conceptIdToSchemaId = conceptIdToSchemaId,
      nodeSchemaIdToInfo = nodeSchemaIdToInfo,
    })
    if tripletKey and not seenTriplets[tripletKey] then
      seenTriplets[tripletKey] = true
      table.insert(relationTriplets, triplet)
    end
  end

  return {
    selectedNodeCount = #selectedNodes,
    newNodeTypeSchemas = state.newNodeTypeSchemas,
    relationInstanceCount = #matchingRelations,
    newRelationTypeSchemas = state.newRelationTypeSchemas,
    relationTriplets = relationTriplets,
    nodeKeys = nodeKeys,
    keyToRid = keyToRid,
    keyToRelationEndpointId = keyToRelationEndpointId,
    relationInstances = relationInstances,
  }
end

---@param params { plugin: DiscourseGraphPlugin, selectedNodes: ImportableNode[] }
---@param callback fun(err?: DgError, preview?: ImportPreviewData)
function M.computeImportPreview(params, callback)
  async.run(function()
    return computeImportPreview(params)
  end, callback)
end

return M
