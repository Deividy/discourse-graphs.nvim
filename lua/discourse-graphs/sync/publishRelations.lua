local async = require("discourse-graphs.lib.async")
local console = require("discourse-graphs.lib.console")
local errors = require("discourse-graphs.lib.errors")
local frontmatterUtils = require("discourse-graphs.host.frontmatter")
local groupAccess = require("discourse-graphs.sync.groupAccess")
local groups = require("discourse-graphs.sync.groups")
local http = require("discourse-graphs.lib.http")
local json = require("discourse-graphs.lib.json")
local lists = require("discourse-graphs.lib.lists")
local orderedSet = require("discourse-graphs.lib.orderedSet")
local relationsEndpointIndex =
  require("discourse-graphs.relations.relationsEndpointIndex")
local relationsFile = require("discourse-graphs.relations.relationsFile")
local relationsStore = require("discourse-graphs.relations.relationsStore")
local typeUtils = require("discourse-graphs.schema.typeUtils")
local values = require("discourse-graphs.lib.values")

local M = {}

---@param relation RelationInstance
---@return string[]
function M.listGroupIds(relation)
  local groupIds = relation.publishedToGroupId
  return type(groupIds) == "table" and groupIds or {}
end

---@param relationTriples table[]
---@param relation RelationInstance
---@param nodeTypeIds { source?: string, destination?: string }
---@return table?
function M.findTriple(relationTriples, relation, nodeTypeIds)
  for _, triple in ipairs(relationTriples) do
    local isMatch = triple.relationshipTypeId == relation.type
      and triple.sourceId == nodeTypeIds.source
      and triple.destinationId == nodeTypeIds.destination
    if isMatch then
      return triple
    end
  end
  return nil
end

---@param plugin DiscourseGraphPlugin
---@param nodeIds string[]
---@return table<string, table>
function M.readFrontmatterById(plugin, nodeIds)
  local frontmatterById = json.object({})
  for _, id in ipairs(nodeIds) do
    local file = relationsStore.getFileForNodeInstanceId(plugin, id)
    local frontmatter = file and frontmatterUtils.getFrontmatter(file)
    if frontmatter then
      frontmatterById[id] = frontmatter
    end
  end
  return frontmatterById
end

local getVisibleOtherNodes = function(params, callback)
  groupAccess.getPublishedGroupsByNode({
    client = params.client,
    frontmatterByNode = params.otherNodeFrontmatterById,
  }, function(err, groupsByNode)
    if err then
      callback(err, nil)
      return
    end
    local visible = {}
    for id, nodeGroups in pairs(groupsByNode) do
      if nodeGroups[params.myGroup] then
        visible[id] = true
      end
    end
    callback(nil, visible)
  end)
end

local addGroup = function(relation, group)
  if not relation then
    return false
  end
  local groupIds = M.listGroupIds(relation)
  if vim.list_contains(groupIds, group) then
    return false
  end
  table.insert(groupIds, group)
  relation.publishedToGroupId = groupIds
  return true
end

local removeGroup = function(relation, group)
  local publishedTo = relation and M.listGroupIds(relation) or {}
  for position, publishedGroup in ipairs(publishedTo) do
    if publishedGroup == group then
      table.remove(publishedTo, position)
      return true
    end
  end
  return false
end

local savePublishedGroups = function(plugin, changes)
  local data, loadError = relationsFile.loadRelations(plugin)
  if loadError then
    return loadError
  end
  local hasChanged = false
  for _, change in ipairs(changes) do
    local relation = data.relations[change.id]
    hasChanged = change.apply(relation, change.group) or hasChanged
  end
  if not hasChanged then
    return nil
  end
  local _, saveError = relationsStore.saveRelations(plugin, data)
  return saveError
end

local getSyncedRelationIds = function(params, callback)
  local relationIds = orderedSet.from(lists.listIds(params.relationInstances))
  http.select(params.client, "Concept", {
    select = "source_local_id",
    space_id = "eq." .. params.spaceId,
    is_schema = "eq.false",
    is_relation = "eq.true",
  }, function(err, rows)
    if err then
      callback(err, nil)
      return
    end
    local syncedRelationIds = orderedSet.from(vim.tbl_map(function(row)
      return row.source_local_id
    end, rows or {}))
    local orphanRelationIds =
      orderedSet.difference(syncedRelationIds, relationIds)
    syncedRelationIds =
      orderedSet.difference(syncedRelationIds, orphanRelationIds)
    if not params.deletesOrphans or next(orphanRelationIds) == nil then
      callback(nil, syncedRelationIds)
      return
    end
    http.delete(params.client, "Concept", {
      space_id = "eq." .. params.spaceId,
      source_local_id = http.inList(json.keys(orphanRelationIds)),
    }, function(deleteError)
      if deleteError then
        console.error("Could not delete orphan relations:", deleteError)
      end
      callback(nil, syncedRelationIds)
    end)
  end)
end

local splitEndpoints = function(plugin, relations, nodeId)
  local nodeIds = {}
  for _, relation in ipairs(relations) do
    vim.list_extend(nodeIds, { relation.source, relation.destination })
  end
  local frontmatterById =
    M.readFrontmatterById(plugin, lists.toUniqueList(nodeIds))
  local nodeTypeById = {}
  local otherNodeFrontmatterById = json.object({})
  for _, id in ipairs(json.keys(frontmatterById)) do
    local frontmatter = frontmatterById[id]
    if frontmatter.nodeInstanceId == nodeId then
      nodeTypeById[id] = frontmatter.nodeTypeId
    else
      otherNodeFrontmatterById[id] = frontmatter
    end
  end
  return nodeTypeById, otherNodeFrontmatterById
end

local listNewResourceIds = function(params, relations, nodeTypeById)
  local relationTriples = params.plugin.settings.discourseRelations or {}
  local resourceIds = json.object({})
  for _, relation in ipairs(relations) do
    local isPublished =
      vim.list_contains(M.listGroupIds(relation), params.myGroup)
    local triple = not isPublished
      and M.findTriple(relationTriples, relation, {
        source = nodeTypeById[relation.source],
        destination = nodeTypeById[relation.destination],
      })
    if triple then
      resourceIds[relation.id] = true
      resourceIds[relation.type] = true
      resourceIds[triple.id] = true
    end
  end
  return json.keys(resourceIds)
end

---@param params { plugin: DiscourseGraphPlugin, client: DGSupabaseClient, nodeId: string, myGroup: string, spaceId: integer }
---@param callback fun(err?: DgError)
function M.publishNodeRelations(params, callback)
  async.run(function()
    local plugin, myGroup = params.plugin, params.myGroup
    local data, loadError = relationsFile.loadRelations(plugin)
    errors.raiseIf(loadError)
    local relations = vim.tbl_filter(
      function(relation)
        return not values.toNonEmptyString(relation.importedFromRid)
      end,
      relationsStore.getRelationsForNodeInstanceId(plugin, params.nodeId, data)
    )
    local nodeTypeById, otherNodeFrontmatterById =
      splitEndpoints(plugin, relations, params.nodeId)
    local visibleOtherNodes = async.await(getVisibleOtherNodes, {
      client = params.client,
      myGroup = myGroup,
      otherNodeFrontmatterById = otherNodeFrontmatterById,
    })
    for id in pairs(visibleOtherNodes) do
      nodeTypeById[id] = otherNodeFrontmatterById[id].nodeTypeId
    end

    local resourceIds = listNewResourceIds(params, relations, nodeTypeById)
    if #resourceIds == 0 then
      return
    end
    local records = vim.tbl_map(function(id)
      return groupAccess.toAccessRecord(myGroup, id, params.spaceId)
    end, resourceIds)
    async.await(groupAccess.upsertResourceAccess, params.client, records)
    errors.raiseIf(savePublishedGroups(
      plugin,
      vim.tbl_map(function(id)
        return { id = id, group = myGroup, apply = addGroup }
      end, resourceIds)
    ))
  end, callback)
end

local listWantedIds = function(params, relations)
  local wantedIds = {}
  for _, relation in ipairs(relations) do
    vim.list_extend(wantedIds, { relation.id, relation.type })
    local source = params.allNodesById[relation.source] or {}
    local destination = params.allNodesById[relation.destination] or {}
    local triple = M.findTriple(params.relationTriples, relation, {
      source = source.nodeTypeId,
      destination = destination.nodeTypeId,
    })
    if triple then
      table.insert(wantedIds, triple.id)
    end
  end
  return wantedIds
end

local reconcileGroup = function(params, group)
  local spaceId = params.spaceId
  local selectError, rows =
    async.call(http.select, params.client, "ResourceAccess", {
      select = "source_local_id",
      account_uid = "eq." .. group,
      space_id = "eq." .. spaceId,
    })
  if selectError then
    console.error("Could not get synced relation ids", selectError)
    return {}, {}
  end

  local publishable = vim.tbl_filter(function(relation)
    return (params.groupsByNodeId[relation.source] or {})[group] == true
      and (params.groupsByNodeId[relation.destination] or {})[group] == true
  end, params.ownRelations)
  local publishedIds = orderedSet.from(vim.tbl_map(function(row)
    return row.source_local_id
  end, rows or {}))
  local wantedIds = orderedSet.from(listWantedIds(params, publishable))
  local missingRecords = vim.tbl_map(function(id)
    return groupAccess.toAccessRecord(group, id, spaceId)
  end, json.keys(orderedSet.difference(wantedIds, publishedIds)))
  local extraIds = json.keys(
    orderedSet.difference(
      orderedSet.intersection(params.syncedRelationIds, publishedIds),
      orderedSet.from(lists.listIds(publishable))
    )
  )
  if #extraIds == 0 then
    return missingRecords, {}
  end

  local deleteError = async.call(http.delete, params.client, "ResourceAccess", {
    account_uid = "eq." .. group,
    space_id = "eq." .. spaceId,
    source_local_id = http.inList(extraIds),
  })
  if deleteError then
    console.error("Could not unpublish relations", deleteError)
    return missingRecords, {}
  end
  return missingRecords, extraIds
end

local publishMissingRecords = function(client, spaceId, records)
  local groupIds = lists.toUniqueList(vim.tbl_map(function(record)
    return record.account_uid
  end, records))
  local accessError, withAccess = async.call(
    groupAccess.getGroupIdsWithSpaceAccess,
    { client = client, spaceId = spaceId, groupIds = groupIds }
  )
  if accessError then
    console.error("Could not give groups access to the space", accessError)
    return {}
  end
  local publishable = vim.tbl_filter(function(record)
    return withAccess[record.account_uid] == true
  end, records)
  if #publishable == 0 then
    return {}
  end

  local upsertError = async.call(
    http.upsert,
    client,
    { table = "ResourceAccess", values = publishable }
  )
  if upsertError then
    console.error("Could not publish relations", upsertError)
    return {}
  end
  return publishable
end

local reconcileGroups = function(params, groupIds)
  local missingRecords, changes = {}, {}
  for _, group in ipairs(groupIds) do
    local missing, unpublishedIds = reconcileGroup(params, group)
    vim.list_extend(missingRecords, missing)
    for _, id in ipairs(unpublishedIds) do
      table.insert(changes, { id = id, group = group, apply = removeGroup })
    end
  end
  local published =
    publishMissingRecords(params.client, params.spaceId, missingRecords)
  for _, record in ipairs(published) do
    table.insert(changes, {
      id = record.source_local_id,
      group = record.account_uid,
      apply = addGroup,
    })
  end
  return changes
end

local collectEndpointFrontmatter = function(relations, allNodesById)
  local frontmatterByNode = json.object({})
  for _, relation in ipairs(relations) do
    for _, id in ipairs({ relation.source, relation.destination }) do
      frontmatterByNode[id] = (allNodesById[id] or {}).frontmatter
    end
  end
  return frontmatterByNode
end

---@param params { client: DGSupabaseClient, context: SupabaseContext, plugin: DiscourseGraphPlugin, allNodesById: table<string, table>, relationInstancesData: table, deletesOrphans?: boolean }
---@param callback fun(err?: DgError)
function M.ensurePublishedRelationsAccuracy(params, callback)
  local client, spaceId = params.client, params.context.spaceId
  local relationInstances =
    relationsEndpointIndex.listRelations(params.relationInstancesData.relations)

  async.run(function()
    local myGroups = async.await(groups.getAvailableGroupIds, client)
    local syncedError, syncedRelationIds = async.call(getSyncedRelationIds, {
      client = client,
      spaceId = spaceId,
      relationInstances = relationInstances,
      deletesOrphans = params.deletesOrphans,
    })
    if syncedError then
      console.error("Could not get synced relation ids", syncedError)
      return
    end

    local ownRelations = vim.tbl_filter(function(relation)
      return not values.toNonEmptyString(relation.importedFromRid)
        and syncedRelationIds[relation.id] == true
    end, relationInstances)
    local publishedError, groupsByNodeId =
      async.call(groupAccess.getPublishedGroupsByNode, {
        client = client,
        frontmatterByNode = collectEndpointFrontmatter(
          ownRelations,
          params.allNodesById
        ),
      })
    if publishedError then
      console.error(
        "Could not get the groups of imported nodes",
        publishedError
      )
      return
    end

    local changes = reconcileGroups({
      client = client,
      spaceId = spaceId,
      ownRelations = ownRelations,
      syncedRelationIds = syncedRelationIds,
      groupsByNodeId = groupsByNodeId,
      allNodesById = params.allNodesById,
      relationTriples = vim.tbl_filter(
        typeUtils.isAcceptedSchema,
        params.plugin.settings.discourseRelations or {}
      ),
    }, myGroups)
    errors.raiseIf(savePublishedGroups(params.plugin, changes))
  end, callback)
end

return M
