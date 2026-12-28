local async = require("discourse-graphs.lib.async")
local changedNodes = require("discourse-graphs.sync.changedNodes")
local console = require("discourse-graphs.lib.console")
local json = require("discourse-graphs.lib.json")
local lists = require("discourse-graphs.lib.lists")
local nodeAssets = require("discourse-graphs.sync.syncPublishedNodeAssets")
local notice = require("discourse-graphs.lib.notice").notice
local pluginRegistry = require("discourse-graphs.plugin")
local supabaseContext = require("discourse-graphs.sync.supabaseContext")
local syncConcepts = require("discourse-graphs.sync.syncConcepts")
local syncSources = require("discourse-graphs.sync.syncSources")

local M = {}

local NO_CONTEXT_MESSAGE = "Could not create Supabase context"
local NO_CLIENT_MESSAGE = "Could not log in to Supabase client"
local STATUS_TEXT_BY_STATE = {
  idle = "",
  syncing = "DG syncing",
  failed = "DG sync failed",
}

---@type table<string, "idle" | "syncing" | "failed">
local syncStateByWorkspacePath = {}

local needAccountLocalId = function(plugin)
  return supabaseContext.getLocalSpace(plugin).accountLocalId
end

local syncChangedNodesToSupabase = function(params)
  syncConcepts.convertDgToSupabaseConcepts({
    nodesSince = params.changedNodes,
    supabaseClient = params.supabaseClient,
    context = params.context,
    plugin = params.plugin,
    accountLocalId = params.accountLocalId,
  })

  local err = async.catch(function()
    nodeAssets.syncPublishedNodesAssets(params.plugin, params.changedNodes)
  end)
  if err then
    console.error("Failed to sync published node assets", err)
    notice("Failed to sync published node assets.")
  end
end

local trackSync = function(plugin, name, run, callback)
  syncStateByWorkspacePath[plugin.workspacePath] = "syncing"
  async.run(run, function(err, result)
    syncStateByWorkspacePath[plugin.workspacePath] = err and "failed" or "idle"
    if err then
      console.error(name .. ": Process failed:", err)
    end
    callback(err, result)
  end)
end

local syncEverything = function(plugin, options)
  local context = options.supabaseContext
    or supabaseContext.needContext(plugin, NO_CONTEXT_MESSAGE)
  local supabaseClient = supabaseContext.needClient(plugin, NO_CLIENT_MESSAGE)
  local allNodes = syncSources.collectDiscourseNodes(plugin, true)
  local relationInstancesData = syncSources.loadRelations(plugin)
  local sourceSlotByNodeId = not options.relationsOnly
      and syncConcepts.indexSourceSlots({
        plugin = plugin,
        nodes = allNodes,
        relations = syncSources.listRelations(relationInstancesData),
      })
    or nil

  local changedNodeInstances = options.relationsOnly and {}
    or changedNodes.buildChangedNodesFromNodes({
      nodes = allNodes,
      supabaseClient = supabaseClient,
      context = context,
      fullSync = true,
      sourceSlotByNodeId = sourceSlotByNodeId,
      nodeTypeIds = lists.toSet(lists.listIds(plugin.settings.nodeTypes or {})),
    }).changedNodes

  syncConcepts.convertDgToSupabaseConcepts({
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

  nodeAssets.syncPublishedNodesAssets(
    plugin,
    vim.tbl_filter(function(node)
      return #node.changeTypes > 0
    end, changedNodeInstances)
  )
end

---@param plugin DiscourseGraphPlugin
---@param options { supabaseContext?: SupabaseContext, relationsOnly?: boolean }
---@param callback fun(err?: DgError)
function M.syncAllNodesAndRelations(plugin, options, callback)
  trackSync(plugin, "syncAllNodesAndRelations", function()
    syncEverything(plugin, options or {})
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
    local context = supabaseContext.needContext(plugin, NO_CONTEXT_MESSAGE)
    local supabaseClient = supabaseContext.needClient(plugin, NO_CLIENT_MESSAGE)
    local dgNodesInWorkspace =
      syncSources.collectDiscourseNodesFromPaths(plugin, filePaths)
    if #dgNodesInWorkspace == 0 then
      return
    end
    syncChangedNodesToSupabase({
      changedNodes = changedNodes.buildChangedNodesFromNodes({
        nodes = dgNodesInWorkspace,
        supabaseClient = supabaseClient,
        context = context,
        changeTypesByPath = changeTypesByPath,
      }).changedNodes,
      plugin = plugin,
      supabaseClient = supabaseClient,
      context = context,
      accountLocalId = needAccountLocalId(plugin),
    })
  end, callback)
end

---@param plugin DiscourseGraphPlugin
---@param callback fun(err?: DgError)
function M.initializeSupabaseSync(plugin, callback)
  async.run(function()
    local context = supabaseContext.needContext(
      plugin,
      "Failed to initialize Supabase sync: could not create context"
    )
    async.await(
      M.syncAllNodesAndRelations,
      plugin,
      { supabaseContext = context }
    )
  end, callback)
end

---@param plugin? DiscourseGraphPlugin
---@return string
function M.statusline(plugin)
  local target = plugin or pluginRegistry.getLoadedPlugin()
  if not target then
    return ""
  end
  local syncState = syncStateByWorkspacePath[target.workspacePath]
  return STATUS_TEXT_BY_STATE[syncState or "idle"]
end

---@param plugin DiscourseGraphPlugin
function M.unload(plugin)
  syncStateByWorkspacePath[plugin.workspacePath] = nil
end

return M
