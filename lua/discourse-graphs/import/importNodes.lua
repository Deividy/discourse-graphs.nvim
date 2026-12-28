local async = require("discourse-graphs.lib.async")
local console = require("discourse-graphs.lib.console")
local errors = require("discourse-graphs.lib.errors")
local frontmatterUtils = require("discourse-graphs.host.frontmatter")
local importFolderMetadata =
  require("discourse-graphs.import.importFolderMetadata")
local importRelations = require("discourse-graphs.import.importRelations")
local json = require("discourse-graphs.lib.json")
local lists = require("discourse-graphs.lib.lists")
local nodeImport = require("discourse-graphs.import.importNode")
local notice = require("discourse-graphs.lib.notice").notice
local QueryEngine = require("discourse-graphs.search.QueryEngine")
local relationsStore = require("discourse-graphs.relations.relationsStore")
local remoteInfo = require("discourse-graphs.import.remoteInfo")
local sourceDocuments = require("discourse-graphs.import.importSourceDocuments")
local spaceFromRid = require("discourse-graphs.sync.spaceFromRid")
local supabaseContext = require("discourse-graphs.sync.supabaseContext")
local values = require("discourse-graphs.lib.values")

local M = {}

---@class ImportSelectedNodesOptions
---@field plugin DiscourseGraphPlugin
---@field selectedNodes ImportableNode[]
---@field onProgress? fun(current: integer, total: integer)
---@field precomputedData? { nodeKeys: table<string, boolean>, keyToRid: table<string, string>, keyToRelationEndpointId: table<string, string>, relationInstances: RemoteRelationInstance[] }

local importNodes

local getRelationEndpoints = function(params, run)
  local precomputedData = params.precomputedData or {}
  if precomputedData.keyToRelationEndpointId then
    return precomputedData.keyToRelationEndpointId
  end
  local keyToRid = precomputedData.keyToRid
  if not keyToRid then
    local info = async.await(relationsStore.getImportedNodesInfo, {
      queryEngine = run.queryEngine,
      plugin = params.plugin,
      client = run.client,
    })
    keyToRid = info.keyToRid
  end
  local localEndpoints = relationsStore.getLocalNodeKeyToEndpointId(
    params.plugin,
    run.context.spaceId
  )
  return vim.tbl_extend("force", {}, keyToRid, localEndpoints)
end

local getRelationInstances = function(params, run)
  local precomputedData = params.precomputedData or {}
  if precomputedData.relationInstances then
    return precomputedData.relationInstances
  end
  local _, fetched =
    async.call(importRelations.fetchRelationInstancesForImport, {
      client = run.client,
      localSpaceId = run.context.spaceId,
      spaceIds = run.importedSpaceIds,
      nodeConceptIds = run.importedNodeConceptIds,
    })
  return fetched or {}
end

local importRelationsOfImportedNodes = function(params, run)
  local keyToRelationEndpointId = getRelationEndpoints(params, run)
  local result = async.await(importRelations.importRelationsForImportedNodes, {
    plugin = params.plugin,
    client = run.client,
    relationInstances = getRelationInstances(params, run),
    keyToRelationEndpointId = keyToRelationEndpointId,
    importedFiles = params.importedFiles,
  })
  if result.imported > 0 then
    console.log(string.format("Imported %d relation(s)", result.imported))
  end
  if result.failed > 0 then
    notice(
      string.format(
        "Nodes imported, but %d relation(s) could not be imported.",
        result.failed
      )
    )
  end
end

local importSpace = function(params, run, space)
  local plugin, client = params.plugin, run.client
  space.plugin = plugin
  space.client = client
  space.queryEngine = run.queryEngine
  space.importedFiles = params.importedFiles
  space.importFolderPath = importFolderMetadata.resolveFolderForSpaceUri({
    plugin = plugin,
    spaceUri = space.spaceUri,
    spaceName = space.spaceName,
  })

  local _, nodeImportInfoByInstance =
    async.call(remoteInfo.fetchNodeImportInfoForInstances, {
      client = client,
      spaceId = space.spaceId,
      nodeInstanceIds = vim.tbl_map(function(node)
        return node.nodeInstanceId
      end, space.nodes),
    })
  space.nodeImportInfoByInstance = nodeImportInfoByInstance
  table.insert(run.importedSpaceIds, space.spaceId)
  for _, nodeId in ipairs(json.keys(nodeImportInfoByInstance)) do
    table.insert(
      run.importedNodeConceptIds,
      nodeImportInfoByInstance[nodeId].conceptId
    )
  end

  for _, node in ipairs(space.nodes) do
    local err, isImported = async.catch(function()
      return nodeImport.importNode(space, node)
    end)
    if err then
      console.error(
        string.format("Error importing node %s:", node.nodeInstanceId),
        err
      )
    end
    run.count(not err and isImported == true)
  end

  local sourceError = async.catch(function()
    sourceDocuments.importSourceDocumentRelations({
      plugin = plugin,
      client = client,
      localSpaceId = run.context.spaceId,
      spaceUri = space.spaceUri,
      nodeImportInfoByInstance = nodeImportInfoByInstance,
      importedFiles = params.importedFiles,
      importNodes = importNodes,
    })
  end)
  if sourceError then
    console.warn("Could not import source documents:", sourceError)
    notice("Nodes imported, but their source relations could not be imported.")
  end
end

importNodes = function(params)
  local plugin = params.plugin
  local client = supabaseContext.needClient(plugin)
  local context = supabaseContext.needContext(plugin)

  local totalNodes = #params.selectedNodes
  local run = {
    client = client,
    context = context,
    queryEngine = QueryEngine.new(plugin),
    importedSpaceIds = {},
    importedNodeConceptIds = {},
    successCount = 0,
    failedCount = 0,
    processedCount = 0,
  }
  run.count = function(isSuccess)
    local counter = isSuccess and "successCount" or "failedCount"
    run[counter] = run[counter] + 1
    run.processedCount = run.processedCount + 1
    if params.onProgress then
      params.onProgress(run.processedCount, totalNodes)
    end
  end

  local spaceIds, nodesBySpace = lists.groupBy(params.selectedNodes, "spaceId")
  local _, spaceInfoById =
    async.call(remoteInfo.getSpaceInfoFromIds, client, spaceIds)

  for _, spaceId in ipairs(spaceIds) do
    local spaceInfo = spaceInfoById[spaceId]
    if spaceInfo then
      importSpace(params, run, {
        spaceId = spaceId,
        spaceUri = spaceInfo.url,
        spaceName = spaceInfo.name,
        nodes = nodesBySpace[spaceId],
      })
    else
      for _ = 1, #nodesBySpace[spaceId] do
        run.count(false)
      end
    end
  end

  local relationsError = async.catch(function()
    importRelationsOfImportedNodes(params, run)
  end)
  if relationsError then
    console.warn(
      "Failed to import relations for imported nodes:",
      relationsError
    )
  end

  return { success = run.successCount, failed = run.failedCount }
end

---@param plugin DiscourseGraphPlugin
---@return table<string, boolean>
function M.getLocalNodeInstanceIds(plugin)
  local nodeInstanceIds = {}
  for _, file in ipairs(QueryEngine.new(plugin):getFilesWithNodeInstanceId()) do
    local nodeInstanceId = frontmatterUtils.getProperties(file).nodeInstanceId
    if values.toNonEmptyString(nodeInstanceId) then
      nodeInstanceIds[nodeInstanceId] = true
    end
  end
  return nodeInstanceIds
end

---@param options ImportSelectedNodesOptions
---@param callback fun(err?: DgError, result?: { success: integer, failed: integer })
function M.importSelectedNodes(options, callback)
  async.run(function()
    return importNodes({
      plugin = options.plugin,
      selectedNodes = options.selectedNodes,
      onProgress = options.onProgress,
      precomputedData = options.precomputedData,
      importedFiles = {},
    })
  end, callback)
end

---@param params { plugin: DiscourseGraphPlugin, file: TFile, client?: DGSupabaseClient }
---@param callback fun(err?: DgError, result?: { success: boolean, error?: string })
function M.refreshImportedFile(params, callback)
  async.run(function()
    local plugin, file = params.plugin, params.file
    local supabaseClient = params.client or supabaseContext.needClient(plugin)

    local frontmatter = frontmatterUtils.getProperties(file)
    local importedFromRid = frontmatter.importedFromRid
    local nodeInstanceId = frontmatter.nodeInstanceId
    if
      not values.isTruthy(importedFromRid)
      or not values.isTruthy(nodeInstanceId)
    then
      return {
        success = false,
        error = "Missing frontmatter: importedFromRid or nodeInstanceId",
      }
    end
    local isString = type(importedFromRid) == "string"
      and type(nodeInstanceId) == "string"
    if not isString then
      return {
        success = false,
        error = "Non-string frontmatter: importedFromRid or nodeInstanceId",
      }
    end

    local _, space = async.call(
      spaceFromRid.getSpaceNameIdFromRid,
      supabaseClient,
      importedFromRid
    )
    if space.spaceId == -1 then
      return { success = false, error = "Could not get the space Id" }
    end
    local publishedToGroups = frontmatter.publishedToGroups
    local importError, result = async.call(M.importSelectedNodes, {
      plugin = plugin,
      selectedNodes = {
        {
          nodeInstanceId = nodeInstanceId,
          title = file.basename,
          spaceId = space.spaceId,
          spaceName = space.spaceName,
          groupId = type(publishedToGroups) == "table" and publishedToGroups[1]
            or "",
        },
      },
    })
    errors.raiseIf(importError)
    return {
      success = result.success > 0,
      error = result.failed > 0 and "Failed to refresh imported file" or nil,
    }
  end, callback)
end

---@param plugin DiscourseGraphPlugin
---@param callback fun(err?: DgError, result?: { success: integer, failed: integer, errors: { file: string, error: string }[] })
function M.refreshAllImportedFiles(plugin, callback)
  async.run(function()
    local importedFiles = QueryEngine.new(plugin):getImportedNodePages()
    local client = supabaseContext.needClient(plugin)

    local summary = { success = 0, failed = 0, errors = {} }
    for _, file in ipairs(importedFiles) do
      local refreshError, result = async.call(
        M.refreshImportedFile,
        { plugin = plugin, file = file, client = client }
      )
      errors.raiseIf(refreshError)
      if result.success then
        summary.success = summary.success + 1
      else
        summary.failed = summary.failed + 1
        table.insert(summary.errors, {
          file = file.path,
          error = result.error or "Unknown error",
        })
      end
    end
    return summary
  end, callback)
end

return M
