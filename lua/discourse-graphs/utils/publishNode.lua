local console = require("discourse-graphs.utils.console")
local contextFunctions = require("discourse-graphs.utils.contextFunctions")
local crossAppConverters = require("discourse-graphs.utils.crossAppConverters")
local errors = require("discourse-graphs.utils.errors")
local frontmatterUtils = require("discourse-graphs.utils.frontmatter")
local groups = require("discourse-graphs.utils.groups")
local http = require("discourse-graphs.utils.http")
local json = require("discourse-graphs.utils.json")
local lazyRequire = require("discourse-graphs.utils.lazyRequire")
local supabaseContext = require("discourse-graphs.utils.supabaseContext")
local typeUtils = require("discourse-graphs.utils.typeUtils")
local workspace = require("discourse-graphs.utils.workspace")

local M = {}

local FEATURE = "Publish current node to lab space"

---@class PublishNodeParams
---@field plugin DiscourseGraphPlugin
---@field file TFile
---@field frontmatter table
---@field groupId? string

---@class PublishNodeToGroupParams
---@field plugin DiscourseGraphPlugin
---@field file TFile
---@field frontmatter table
---@field myGroup string
---@field skipFrontmatterUpdate? boolean

local needRelationsStore = function()
  return lazyRequire.need("utils.relationsStore", FEATURE)
end

local needSync = function()
  return lazyRequire.need("utils.syncDgNodesToSupabase", FEATURE)
end

local toSet = function(values)
  local set = json.object({})
  for _, value in ipairs(values) do
    set[value] = true
  end
  return set
end

local toUniqueList = function(values)
  return json.keys(toSet(values))
end

local listGroupIds = function(relation)
  local groupIds = relation.publishedToGroupId
  return type(groupIds) == "table" and groupIds or {}
end

local toNonEmptyString = function(value)
  if type(value) == "string" and value ~= "" then
    return value
  end
  return nil
end

local listRelations = function(relationInstancesData)
  local relations = relationInstancesData.relations or {}
  return vim.tbl_map(function(id)
    return relations[id]
  end, json.keys(relations))
end

local forEachSeries = function(items, step, done)
  local visit
  visit = function(index)
    if index > #items then
      done(nil)
      return
    end
    step(items[index], function(err)
      if err then
        done(err)
        return
      end
      visit(index + 1)
    end)
  end
  visit(1)
end

local getClient = function(plugin, callback)
  supabaseContext.getLoggedInClient(plugin, function(err, client)
    if not client then
      callback(err or errors.new("network", "Cannot get client"), nil)
      return
    end
    callback(nil, client)
  end)
end

local getContext = function(plugin, callback)
  supabaseContext.getSupabaseContext(plugin, function(err, context)
    if not context then
      callback(err or errors.new("network", "Cannot get context"), nil)
      return
    end
    callback(nil, context)
  end)
end

local findTriple = function(relationTriples, relation, nodeTypeIds)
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

local toAccessRecord = function(groupId, sourceLocalId, spaceId)
  return {
    account_uid = groupId,
    source_local_id = sourceLocalId,
    space_id = spaceId,
  }
end

local upsertResourceAccess = function(client, records, callback)
  http.upsert(client, {
    table = "ResourceAccess",
    values = records,
    options = { ignoreDuplicates = true },
  }, function(err)
    if not contextFunctions.isIgnorableUpsertError(err) then
      callback(err)
      return
    end
    callback(nil)
  end)
end

local getGroupIdsWithSpaceAccess = function(params, callback)
  if #params.groupIds == 0 then
    callback(nil, {})
    return
  end
  groups.ensurePartialSpaceAccess({
    client = params.client,
    groupIds = params.groupIds,
    spaceId = params.spaceId,
  }, function(err, access)
    if err then
      callback(err, nil)
      return
    end
    if access.missing then
      console.error(
        "Could not give these groups access to the space",
        access.missing
      )
    end
    local withAccess = json.object({})
    for _, groupId in ipairs(params.groupIds) do
      if access.existing[groupId] ~= nil then
        withAccess[groupId] = true
      end
    end
    callback(nil, withAccess)
  end)
end

local publishSchema = function(params, callback)
  http.maybeSingle(params.client, "Concept", {
    select = "source_local_id",
    space_id = "eq." .. params.spaceId,
    is_schema = "eq.true",
    source_local_id = "eq." .. params.nodeTypeId,
  }, function(err, schema)
    if err then
      console.error("Error checking schema existence:", err)
    end
    if not schema then
      callback()
      return
    end
    http.upsert(params.client, {
      table = "ResourceAccess",
      values = toAccessRecord(
        params.groupId,
        params.nodeTypeId,
        params.spaceId
      ),
      options = { ignoreDuplicates = true },
    }, function(publishError)
      if not contextFunctions.isIgnorableUpsertError(publishError) then
        console.error("Error publishing schema:", publishError)
      end
      callback()
    end)
  end)
end

local readFrontmatterById = function(plugin, nodeIds)
  local relationsStore = needRelationsStore()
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
  M.getPublishedGroupsByNode({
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

local markRelationsPublished = function(plugin, relations, params)
  local relationsStore = needRelationsStore()
  local relData = relationsStore.loadRelations(plugin)
  local dataChanged = false
  for _, relation in ipairs(relations) do
    local savedRel = params.resourceIds[relation.id]
      and relData.relations[relation.id]
    if savedRel then
      local publishedTo = savedRel.publishedToGroupId
      if type(publishedTo) ~= "table" then
        savedRel.publishedToGroupId = { params.myGroup }
        dataChanged = true
      elseif not vim.list_contains(publishedTo, params.myGroup) then
        table.insert(publishedTo, params.myGroup)
        dataChanged = true
      end
    end
  end
  if not dataChanged then
    return nil
  end
  local _, err = relationsStore.saveRelations(plugin, relData)
  return err
end

local removeGroup = function(relation, group)
  local publishedTo = relation and listGroupIds(relation) or {}
  for position, publishedGroup in ipairs(publishedTo) do
    if publishedGroup == group then
      table.remove(publishedTo, position)
      return true
    end
  end
  return false
end

local addGroup = function(relation, group)
  if not relation then
    return false
  end
  local groupIds = listGroupIds(relation)
  if vim.list_contains(groupIds, group) then
    return false
  end
  table.insert(groupIds, group)
  relation.publishedToGroupId = groupIds
  return true
end

local difference = function(left, right)
  return toSet(vim.tbl_filter(function(value)
    return not right[value]
  end, json.keys(left)))
end

local intersection = function(left, right)
  local isLeftSmaller = #json.keys(left) <= #json.keys(right)
  local smaller = isLeftSmaller and left or right
  local larger = isLeftSmaller and right or left
  return toSet(vim.tbl_filter(function(value)
    return larger[value]
  end, json.keys(smaller)))
end

local getSyncedRelationIds = function(params, callback)
  local relationIds = toSet(vim.tbl_map(function(relation)
    return relation.id
  end, params.relationInstances))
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
    local syncedRelationIds = toSet(vim.tbl_map(function(row)
      return row.source_local_id
    end, rows or {}))
    local orphanRelationIds = difference(syncedRelationIds, relationIds)
    if not params.deletesOrphans or next(orphanRelationIds) == nil then
      callback(nil, syncedRelationIds)
      return
    end
    http.delete(params.client, "Concept", {
      space_id = "eq." .. params.spaceId,
      source_local_id = http.inList(json.keys(orphanRelationIds)),
    }, function(deleteError)
      if not deleteError then
        syncedRelationIds = difference(syncedRelationIds, orphanRelationIds)
      end
      callback(nil, syncedRelationIds)
    end)
  end)
end

local readRelationEndpoints = function(plugin, relation)
  local frontmatterById =
    readFrontmatterById(plugin, { relation.source, relation.destination })
  local source = frontmatterById[relation.source]
  local destination = frontmatterById[relation.destination]
  if not source or not destination then
    return nil
  end
  return { source = source, destination = destination }
end

local isPublishable = function(plugin, relation, triple)
  local relationType = typeUtils.getRelationTypeById(plugin, relation.type)
  local isProvisionalType = relationType
    and typeUtils.isProvisionalSchema(relationType)
  return not typeUtils.isProvisionalSchema(triple)
    and not isProvisionalType
    and relation.tentative ~= false
end

---@param frontmatter table
---@return string[]
function M.getPublishedToGroups(frontmatter)
  local publishedToGroups = frontmatter.publishedToGroups
  if type(publishedToGroups) ~= "table" or json.isObject(publishedToGroups) then
    return {}
  end
  return vim.tbl_filter(function(group)
    return type(group) == "string"
  end, publishedToGroups)
end

---@param params { client: DGSupabaseClient, frontmatterByNode: table<string, table> }
---@param callback fun(err?: DgError, groupsByNode?: table<string, table<string, true>>)
function M.getPublishedGroupsByNode(params, callback)
  local importedRidByNode = {}
  local importedRids = {}
  for _, node in ipairs(json.keys(params.frontmatterByNode)) do
    local importedFromRid = params.frontmatterByNode[node].importedFromRid
    if type(importedFromRid) == "string" then
      importedRidByNode[node] = importedFromRid
      table.insert(importedRids, importedFromRid)
    end
  end
  groups.getPublishedGroupIdsByRid({
    client = params.client,
    rids = toUniqueList(importedRids),
  }, function(err, groupIdsByRid)
    if err then
      callback(err, nil)
      return
    end
    local groupsByNode = {}
    for node, frontmatter in pairs(params.frontmatterByNode) do
      local importedRid = importedRidByNode[node]
      local groupIds = importedRid == nil
          and M.getPublishedToGroups(frontmatter)
        or (groupIdsByRid[importedRid] or {})
      groupsByNode[node] = toSet(groupIds)
    end
    callback(nil, groupsByNode)
  end)
end

---@param plugin DiscourseGraphPlugin
---@param relation RelationInstance
---@param callback fun(err?: DgError, published?: boolean)
function M.publishNewRelation(plugin, relation, callback)
  http.run(function()
    local client = http.await(function(done)
      getClient(plugin, done)
    end)
    local context = http.await(function(done)
      getContext(plugin, done)
    end)
    local endpoints = readRelationEndpoints(plugin, relation)
    local triple = endpoints
      and findTriple(plugin.settings.discourseRelations or {}, relation, {
        source = endpoints.source.nodeTypeId,
        destination = endpoints.destination.nodeTypeId,
      })
    if not triple or not isPublishable(plugin, relation, triple) then
      return false
    end

    local groupsByNode = http.await(function(done)
      M.getPublishedGroupsByNode({
        client = client,
        frontmatterByNode = json.object(endpoints, { "source", "destination" }),
      }, done)
    end)
    local isEitherUnpublished = next(groupsByNode.source) == nil
      or next(groupsByNode.destination) == nil
    if isEitherUnpublished then
      return false
    end
    local myGroups = http.await(function(done)
      groups.getAvailableGroupIds(client, done)
    end)
    local commonGroups =
      intersection(groupsByNode.source, groupsByNode.destination)
    local targetGroupsWithAccess = http.await(function(done)
      getGroupIdsWithSpaceAccess({
        client = client,
        spaceId = context.spaceId,
        groupIds = json.keys(intersection(toSet(myGroups), commonGroups)),
      }, done)
    end)
    local targetGroups = json.keys(targetGroupsWithAccess)
    if #targetGroups == 0 then
      return false
    end

    http.await(function(done)
      needSync().syncAllNodesAndRelations(
        plugin,
        { supabaseContext = context, relationsOnly = true },
        done
      )
    end)
    local entries = {}
    for _, group in ipairs(targetGroups) do
      for _, id in ipairs({ relation.id, relation.type, triple.id }) do
        table.insert(entries, toAccessRecord(group, id, context.spaceId))
      end
    end
    http.await(function(done)
      upsertResourceAccess(client, entries, done)
    end)
    relation.publishedToGroupId = toUniqueList(
      vim.list_extend(vim.list_slice(listGroupIds(relation)), targetGroups)
    )
    return true
  end, callback)
end

---@param params { plugin: DiscourseGraphPlugin, client: DGSupabaseClient, nodeId: string, myGroup: string, spaceId: integer }
---@param callback fun(err?: DgError)
function M.publishNodeRelations(params, callback)
  local plugin = params.plugin
  local myGroup = params.myGroup
  local relations = vim.tbl_filter(
    function(relation)
      return not toNonEmptyString(relation.importedFromRid)
    end,
    needRelationsStore().getRelationsForNodeInstanceId(plugin, params.nodeId)
  )
  local relevantNodeIds = {}
  for _, relation in ipairs(relations) do
    vim.list_extend(relevantNodeIds, { relation.source, relation.destination })
  end
  local frontmatterById =
    readFrontmatterById(plugin, toUniqueList(relevantNodeIds))
  local otherNodeFrontmatterById = json.object({})
  for _, id in ipairs(json.keys(frontmatterById)) do
    local frontmatter = frontmatterById[id]
    if frontmatter.nodeInstanceId ~= params.nodeId then
      otherNodeFrontmatterById[id] = frontmatter
    end
  end

  getVisibleOtherNodes({
    client = params.client,
    myGroup = myGroup,
    spaceId = params.spaceId,
    otherNodeFrontmatterById = otherNodeFrontmatterById,
  }, function(visibleError, visibleOtherNodes)
    if visibleError then
      callback(visibleError)
      return
    end
    local relevantNodeTypeById = {}
    for id, frontmatter in pairs(frontmatterById) do
      local isRelevant = frontmatter.nodeInstanceId == params.nodeId
        or visibleOtherNodes[id]
      if isRelevant then
        relevantNodeTypeById[id] = frontmatter.nodeTypeId
      end
    end

    local resourceIds = json.object({})
    for _, relation in ipairs(relations) do
      local isAlreadyPublished =
        vim.list_contains(listGroupIds(relation), myGroup)
      local triple = not isAlreadyPublished
        and findTriple(plugin.settings.discourseRelations or {}, relation, {
          source = relevantNodeTypeById[relation.source],
          destination = relevantNodeTypeById[relation.destination],
        })
      if triple then
        resourceIds[relation.id] = true
        resourceIds[relation.type] = true
        resourceIds[triple.id] = true
      end
    end
    if next(resourceIds) == nil then
      callback(nil)
      return
    end

    local records = vim.tbl_map(function(sourceLocalId)
      return toAccessRecord(myGroup, sourceLocalId, params.spaceId)
    end, json.keys(resourceIds))
    upsertResourceAccess(params.client, records, function(publishError)
      if publishError then
        callback(publishError)
        return
      end
      callback(
        markRelationsPublished(
          plugin,
          relations,
          { resourceIds = resourceIds, myGroup = myGroup }
        )
      )
    end)
  end)
end

---@param params PublishNodeParams
---@param callback fun(err?: DgError)
function M.publishNode(params, callback)
  local plugin = params.plugin
  getClient(plugin, function(clientError, client)
    if clientError then
      callback(clientError)
      return
    end
    groups.getAvailableGroupIds(client, function(groupsError, groupIds)
      if groupsError then
        callback(groupsError)
        return
      end
      if #groupIds == 0 then
        callback(errors.new("invalidArgument", "Cannot get group"))
        return
      end
      local myGroups = toSet(groupIds)
      local existingPublish = M.getPublishedToGroups(params.frontmatter)
      needSync().syncAllNodesAndRelations(plugin, {}, function(syncError)
        if syncError then
          callback(syncError)
          return
        end
        local commonGroups = vim.tbl_filter(function(group)
          return myGroups[group] == true
        end, existingPublish)
        local myGroup = params.groupId
          or (#commonGroups > 0 and commonGroups or groupIds)[1]
        if not myGroups[myGroup] then
          callback(
            errors.new("invalidArgument", "You are not a member of that group")
          )
          return
        end
        M.publishNodeToGroup({
          plugin = plugin,
          file = params.file,
          frontmatter = params.frontmatter,
          myGroup = myGroup,
        }, callback)
      end)
    end)
  end)
end

---@param params { client: DGSupabaseClient, context: SupabaseContext, plugin: DiscourseGraphPlugin, allNodesById: table<string, table>, relationInstancesData: table }
---@param callback fun(err?: DgError)
function M.ensurePublishedRelationsAccuracy(params, callback)
  local client = params.client
  local spaceId = params.context.spaceId
  local allNodesById = params.allNodesById
  local relationInstancesData = params.relationInstancesData
  local relationInstances = listRelations(relationInstancesData)
  local relationTriples = vim.tbl_filter(
    typeUtils.isAcceptedSchema,
    params.plugin.settings.discourseRelations or {}
  )
  local changed = false
  local missingPublishRecords = {}

  local schemaIdsOf = function(relation)
    local triple = findTriple(relationTriples, relation, {
      source = (allNodesById[relation.source] or {}).nodeTypeId,
      destination = (allNodesById[relation.destination] or {}).nodeTypeId,
    })
    if triple then
      return { relation.type, triple.id }
    end
    return { relation.type }
  end

  local saveIfChanged = function()
    if not changed then
      callback(nil)
      return
    end
    local _, saveError =
      needRelationsStore().saveRelations(params.plugin, relationInstancesData)
    callback(saveError)
  end

  local publishMissingRecords = function()
    local groupIds = toUniqueList(vim.tbl_map(function(record)
      return record.account_uid
    end, missingPublishRecords))
    getGroupIdsWithSpaceAccess(
      { client = client, spaceId = spaceId, groupIds = groupIds },
      function(accessError, groupIdsWithSpaceAccess)
        if accessError then
          console.error(
            "Could not give groups access to the space",
            accessError
          )
        end
        local publishRecords = vim.tbl_filter(function(record)
          return (groupIdsWithSpaceAccess or {})[record.account_uid] == true
        end, missingPublishRecords)
        if #publishRecords == 0 then
          saveIfChanged()
          return
        end
        http.upsert(
          client,
          { table = "ResourceAccess", values = publishRecords },
          function(upsertError)
            if upsertError then
              console.error(upsertError)
            else
              for _, record in ipairs(publishRecords) do
                local relation =
                  relationInstancesData.relations[record.source_local_id]
                if addGroup(relation, record.account_uid) then
                  changed = true
                end
              end
            end
            saveIfChanged()
          end
        )
      end
    )
  end

  groups.getAvailableGroupIds(client, function(groupsError, myGroups)
    if groupsError then
      callback(groupsError)
      return
    end
    getSyncedRelationIds({
      client = client,
      spaceId = spaceId,
      relationInstances = relationInstances,
      deletesOrphans = params.deletesOrphans,
    }, function(syncedError, syncedRelationIds)
      if syncedError then
        console.error("Could not get synced relation ids", syncedError)
        callback(nil)
        return
      end
      local ownRelations = vim.tbl_filter(function(relation)
        return not toNonEmptyString(relation.importedFromRid)
          and syncedRelationIds[relation.id] == true
      end, relationInstances)
      local frontmatterByNode = json.object({})
      for _, relation in ipairs(ownRelations) do
        for _, id in ipairs({ relation.source, relation.destination }) do
          local node = allNodesById[id]
          if node and node.frontmatter then
            frontmatterByNode[id] = node.frontmatter
          end
        end
      end

      M.getPublishedGroupsByNode({
        client = client,
        frontmatterByNode = frontmatterByNode,
      }, function(publishedError, groupsByNodeId)
        if publishedError then
          console.error(
            "Could not get the groups of imported nodes",
            publishedError
          )
          callback(nil)
          return
        end

        local reconcileGroup = function(group, done)
          local publishableRelations = vim.tbl_filter(function(relation)
            return (groupsByNodeId[relation.source] or {})[group] == true
              and (groupsByNodeId[relation.destination] or {})[group] == true
          end, ownRelations)
          local publishableRelationIds = toSet(vim.tbl_map(function(relation)
            return relation.id
          end, publishableRelations))
          local wantedIds = json.keys(publishableRelationIds)
          for _, relation in ipairs(publishableRelations) do
            vim.list_extend(wantedIds, schemaIdsOf(relation))
          end
          http.select(client, "ResourceAccess", {
            select = "source_local_id",
            account_uid = "eq." .. group,
            space_id = "eq." .. spaceId,
          }, function(selectError, rows)
            if selectError then
              console.error("Could not get synced relation ids", selectError)
              done(nil)
              return
            end
            local publishedLocalIds = toSet(vim.tbl_map(function(row)
              return row.source_local_id
            end, rows or {}))
            local missingIds = difference(toSet(wantedIds), publishedLocalIds)
            for _, sourceLocalId in ipairs(json.keys(missingIds)) do
              table.insert(
                missingPublishRecords,
                toAccessRecord(group, sourceLocalId, spaceId)
              )
            end
            local extraPublishableIds = difference(
              intersection(syncedRelationIds, publishedLocalIds),
              publishableRelationIds
            )
            if next(extraPublishableIds) == nil then
              done(nil)
              return
            end
            http.delete(client, "ResourceAccess", {
              account_uid = "eq." .. group,
              space_id = "eq." .. spaceId,
              source_local_id = http.inList(json.keys(extraPublishableIds)),
            }, function(deleteError)
              if deleteError then
                console.error(deleteError)
              else
                for _, id in ipairs(json.keys(extraPublishableIds)) do
                  local relation = relationInstancesData.relations[id]
                  if removeGroup(relation, group) then
                    changed = true
                  end
                end
              end
              done(nil)
            end)
          end)
        end

        forEachSeries(myGroups, reconcileGroup, publishMissingRecords)
      end)
    end)
  end)
end

---@param params PublishNodeToGroupParams
---@param callback fun(err?: DgError)
function M.publishNodeToGroup(params, callback)
  local plugin = params.plugin
  local file = params.file
  local frontmatter = params.frontmatter
  local myGroup = params.myGroup
  local fail = function(code, message)
    callback(errors.new(code, message))
  end

  local nodeId = toNonEmptyString(frontmatter.nodeInstanceId)
  if not nodeId then
    fail("invalidArgument", "Please sync the node first")
    return
  end

  local updateFrontmatter = function()
    local existingPublish = M.getPublishedToGroups(frontmatter)
    local isListed = vim.list_contains(existingPublish, myGroup)
    if params.skipFrontmatterUpdate or isListed then
      callback(nil)
      return
    end
    local result = frontmatterUtils.processFrontMatter(file, function(fm)
      local current = M.getPublishedToGroups(fm)
      if not vim.list_contains(current, myGroup) then
        table.insert(current, myGroup)
        fm.publishedToGroups = current
      end
    end)
    callback(result.error)
  end

  local publish = function(client, spaceId)
    local sync = needSync()

    local publishRelationsAndAssets = function(attachments)
      M.publishNodeRelations({
        plugin = plugin,
        client = client,
        nodeId = nodeId,
        myGroup = myGroup,
        spaceId = spaceId,
      }, function(relationsError)
        if relationsError then
          console.error("Could not publish relations", relationsError)
        end
        sync.syncPublishedNodeAssets({
          plugin = plugin,
          client = client,
          nodeId = nodeId,
          spaceId = spaceId,
          file = file,
          attachments = attachments,
        }, function(assetsError)
          if assetsError then
            callback(assetsError)
            return
          end
          updateFrontmatter()
        end)
      end)
    end

    local publishAccess = function(attachments)
      http.upsert(client, {
        table = "SpaceAccess",
        values = {
          account_uid = myGroup,
          space_id = spaceId,
          permissions = "partial",
        },
        options = { ignoreDuplicates = true },
      }, function(spaceAccessError)
        if not contextFunctions.isIgnorableUpsertError(spaceAccessError) then
          callback(spaceAccessError)
          return
        end
        upsertResourceAccess(
          client,
          toAccessRecord(myGroup, nodeId, spaceId),
          function(publishError)
            if publishError then
              callback(publishError)
              return
            end
            local nodeTypeId = toNonEmptyString(frontmatter.nodeTypeId)
            if not nodeTypeId then
              publishRelationsAndAssets(attachments)
              return
            end
            publishSchema({
              client = client,
              spaceId = spaceId,
              nodeTypeId = nodeTypeId,
              groupId = myGroup,
            }, function()
              publishRelationsAndAssets(attachments)
            end)
          end
        )
      end)
    end

    http.maybeSingle(client, "my_contents", {
      select = "last_modified",
      source_local_id = "eq." .. nodeId,
      space_id = "eq." .. spaceId,
      variant = "eq.full",
    }, function(idError, content)
      if idError or not content then
        callback(
          idError or errors.new("network", "no data while fetching node")
        )
        return
      end
      local lastModifiedDb = crossAppConverters.toEpochMs(content.last_modified)
      local attachments = sync.findEmbeddedAttachments(plugin, file)
      local lastModified = (workspace.stat(file) or { mtime = 0 }).mtime
      for _, attachment in ipairs(attachments) do
        local stats = workspace.stat(attachment.file) or { mtime = 0 }
        lastModified = math.max(lastModified, stats.mtime)
      end
      local skipPublishAccess = vim.list_contains(
        M.getPublishedToGroups(frontmatter),
        myGroup
      ) and lastModified <= lastModifiedDb
      if skipPublishAccess then
        publishRelationsAndAssets(attachments)
        return
      end
      publishAccess(attachments)
    end)
  end

  getContext(plugin, function(contextError, context)
    if contextError then
      callback(contextError)
      return
    end
    getClient(plugin, function(clientError, client)
      if clientError then
        callback(clientError)
        return
      end
      publish(client, context.spaceId)
    end)
  end)
end

return M
