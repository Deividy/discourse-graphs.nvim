local async = require("discourse-graphs.lib.async")
local groupAccess = require("discourse-graphs.sync.groupAccess")
local groups = require("discourse-graphs.sync.groups")
local json = require("discourse-graphs.lib.json")
local lists = require("discourse-graphs.lib.lists")
local orderedSet = require("discourse-graphs.lib.orderedSet")
local publishRelations = require("discourse-graphs.sync.publishRelations")
local supabaseContext = require("discourse-graphs.sync.supabaseContext")
local sync = require("discourse-graphs.sync.syncDgNodesToSupabase")
local typeUtils = require("discourse-graphs.schema.typeUtils")

local M = {}

local readRelationEndpoints = function(plugin, relation)
  local frontmatterById = publishRelations.readFrontmatterById(
    plugin,
    { relation.source, relation.destination }
  )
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

---@param plugin DiscourseGraphPlugin
---@param relation RelationInstance
---@param callback fun(err?: DgError, published?: boolean)
function M.publishNewRelation(plugin, relation, callback)
  async.run(function()
    local client = supabaseContext.needClient(plugin, "Cannot get client")
    local context = supabaseContext.needContext(plugin, "Cannot get context")
    local endpoints = readRelationEndpoints(plugin, relation)
    local triple = endpoints
      and publishRelations.findTriple(
        plugin.settings.discourseRelations or {},
        relation,
        {
          source = endpoints.source.nodeTypeId,
          destination = endpoints.destination.nodeTypeId,
        }
      )
    if not triple or not isPublishable(plugin, relation, triple) then
      return false
    end

    local groupsByNode = async.await(groupAccess.getPublishedGroupsByNode, {
      client = client,
      frontmatterByNode = json.object(endpoints, { "source", "destination" }),
    })
    local isEitherUnpublished = next(groupsByNode.source) == nil
      or next(groupsByNode.destination) == nil
    if isEitherUnpublished then
      return false
    end
    local myGroups = async.await(groups.getAvailableGroupIds, client)
    local commonGroups =
      orderedSet.intersection(groupsByNode.source, groupsByNode.destination)
    local targetGroupsWithAccess =
      async.await(groupAccess.getGroupIdsWithSpaceAccess, {
        client = client,
        spaceId = context.spaceId,
        groupIds = json.keys(
          orderedSet.intersection(orderedSet.from(myGroups), commonGroups)
        ),
      })
    local targetGroups = json.keys(targetGroupsWithAccess)
    if #targetGroups == 0 then
      return false
    end

    async.await(
      sync.syncAllNodesAndRelations,
      plugin,
      { supabaseContext = context, relationsOnly = true }
    )
    local entries = {}
    for _, group in ipairs(targetGroups) do
      for _, id in ipairs({ relation.id, relation.type, triple.id }) do
        table.insert(
          entries,
          groupAccess.toAccessRecord(group, id, context.spaceId)
        )
      end
    end
    async.await(groupAccess.upsertResourceAccess, client, entries)
    relation.publishedToGroupId = lists.toUniqueList(
      vim.list_extend(
        vim.list_slice(publishRelations.listGroupIds(relation)),
        targetGroups
      )
    )
    return true
  end, callback)
end

return M
