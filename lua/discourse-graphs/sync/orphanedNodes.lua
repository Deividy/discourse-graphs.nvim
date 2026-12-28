local async = require("discourse-graphs.lib.async")
local console = require("discourse-graphs.lib.console")
local errors = require("discourse-graphs.lib.errors")
local http = require("discourse-graphs.lib.http")
local lists = require("discourse-graphs.lib.lists")
local supabaseContext = require("discourse-graphs.sync.supabaseContext")
local syncSources = require("discourse-graphs.sync.syncSources")
local values = require("discourse-graphs.lib.values")

local M = {}

local NO_CONTEXT_MESSAGE = "Could not create Supabase context"
local NO_CLIENT_MESSAGE = "Could not log in to Supabase client"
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

local getAllNodeInstanceIdsFromSupabase = function(supabaseClient, spaceId)
  local err, data = async.call(http.select, supabaseClient, "my_contents", {
    select = "source_local_id",
    space_id = "eq." .. spaceId,
    scale = "eq.document",
    source_local_id = "not.is.null",
  })
  if err then
    console.error("Failed to get discourse node content from Supabase:", err)
    return {}
  end
  local sourceLocalIds = vim.tbl_map(function(content)
    return content.source_local_id
  end, data)
  return lists.toUniqueList(vim.tbl_filter(values.isTruthy, sourceLocalIds))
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
    local err = async.call(http.delete, supabaseClient, target.table, {
      space_id = "eq." .. spaceId,
      source_local_id = http.inList(nodeInstanceIds),
      is_schema = target.isSchemaFilter,
    })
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

local getOrphanedNodeInstanceIds = function(params)
  local dgNodesInWorkspace = syncSources.collectDiscourseNodes(params.plugin)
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

local findStaleConceptIds = function(params)
  local localIds =
    lists.toSet(syncSources.listLocalSchemaIds(params.plugin.settings))
  for _, relation in
    ipairs(syncSources.listRelations(syncSources.loadRelations(params.plugin)))
  do
    localIds[relation.id] = true
  end
  local err, rows =
    syncSources.selectAllPages(params.supabaseClient, "my_concepts", {
      select = "source_local_id",
      space_id = "eq." .. params.context.spaceId,
      ["or"] = "(is_schema.eq.true,is_relation.eq.true)",
      source_local_id = "not.is.null",
      order = "id",
    })
  if err then
    console.error("Could not list types and relations in the database:", err)
    return {}
  end
  local ids = vim.tbl_map(function(row)
    return row.source_local_id
  end, rows)
  return vim.tbl_filter(function(id)
    return not localIds[id]
  end, ids)
end

local deleteOrphanedNodes = function(plugin)
  local context = supabaseContext.needContext(plugin, NO_CONTEXT_MESSAGE)
  local supabaseClient = supabaseContext.needClient(plugin, NO_CLIENT_MESSAGE)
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

---@param plugin DiscourseGraphPlugin
---@param callback fun(err?: DgError, ids?: string[])
function M.findOrphans(plugin, callback)
  async.run(function()
    local params = {
      plugin = plugin,
      supabaseClient = supabaseContext.needClient(plugin, NO_CLIENT_MESSAGE),
      context = supabaseContext.needContext(plugin, NO_CONTEXT_MESSAGE),
    }
    return vim.list_extend(
      getOrphanedNodeInstanceIds(params),
      findStaleConceptIds(params)
    )
  end, callback)
end

---@param plugin DiscourseGraphPlugin
---@param callback fun(err?: DgError, deletedCount?: integer)
function M.cleanupOrphanedNodes(plugin, callback)
  async.run(function()
    return deleteOrphanedNodes(plugin)
  end, callback)
end

return M
