local async = require("discourse-graphs.lib.async")
local console = require("discourse-graphs.lib.console")
local http = require("discourse-graphs.lib.http")
local lists = require("discourse-graphs.lib.lists")
local schemaReconciliation =
  require("discourse-graphs.sync.schemaReconciliation")
local sourceSlot = require("discourse-graphs.sync.sourceSlot")
local syncSources = require("discourse-graphs.sync.syncSources")
local values = require("discourse-graphs.lib.values")
local workspace = require("discourse-graphs.host.workspace")

local M = {}

local TITLE_BATCH_SIZE = 100
local CORE_TITLE_PROBE_SELECT =
  "source_local_id, core_title:literal_content->>core_title"

local getLastContentSyncTime = function(supabaseClient, spaceId)
  return syncSources.getLastSyncTime(
    supabaseClient,
    "my_contents",
    { space_id = "eq." .. spaceId }
  )
end

local mergeChangeTypes = function(base, additional)
  return lists.toUniqueList(vim.list_extend(vim.list_slice(base), additional))
end

local getExistingTitlesFromDatabase = function(
  supabaseClient,
  spaceId,
  nodeInstanceIds
)
  local titleMap = {}
  for first = 1, #nodeInstanceIds, TITLE_BATCH_SIZE do
    local batch =
      vim.list_slice(nodeInstanceIds, first, first + TITLE_BATCH_SIZE - 1)
    local err, contents =
      async.call(http.select, supabaseClient, "my_contents", {
        select = "source_local_id, text",
        space_id = "eq." .. spaceId,
        variant = "eq.direct",
        source_local_id = http.inList(batch),
      })
    if err then
      console.error("Error fetching existing direct content:", err)
    end
    for _, content in ipairs(contents or {}) do
      if values.isTruthy(content.text) then
        titleMap[content.source_local_id] = content.text
      end
    end
  end
  return titleMap
end

local detectNodeChanges = function(node, stats, existingTitle, lastSyncTime)
  if existingTitle == nil then
    return { "title", "content" }
  end
  local changeTypes = {}
  if existingTitle ~= node.file.basename then
    table.insert(changeTypes, "title")
  end
  if stats.mtime > lastSyncTime then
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
    syncSources.selectAllPages(params.supabaseClient, "my_concepts", {
      select = probeSelect,
      space_id = "eq." .. context.spaceId,
      is_relation = "eq.false",
      is_schema = "eq.false",
      order = "id",
    })
  if err then
    console.error("Could not check the nodes in the backend:", err)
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
    local missingSchema = schemaReconciliation.findIdsMissingSchema({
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

---@param params { nodes: table[], supabaseClient: DGSupabaseClient, context: SupabaseContext, changeTypesByPath?: table<string, ChangeType[]>, fullSync?: boolean, sourceSlotByNodeId?: table<string, string>, nodeTypeIds?: table<string, boolean> }
---@return { changedNodes: DiscourseNodeData[] }
function M.buildChangedNodesFromNodes(params)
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
    local stats = workspace.stat(node.file)
    local detectedChangeTypes = stats
        and detectNodeChanges(
          node,
          stats,
          existingTitleMap[node.nodeInstanceId],
          lastSyncTime
        )
      or {}
    local finalChangeTypes = mergeChangeTypes(
      changeTypesByPath[node.file.path] or {},
      detectedChangeTypes
    )
    local isImported = values.isTruthy(node.frontmatter.importedFromRid)
    local isChanged = #finalChangeTypes > 0 or forcedIds[node.nodeInstanceId]
    if stats and not isImported and isChanged then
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

return M
