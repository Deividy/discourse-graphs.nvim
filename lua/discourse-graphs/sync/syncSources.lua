local async = require("discourse-graphs.lib.async")
local console = require("discourse-graphs.lib.console")
local date = require("discourse-graphs.lib.date")
local errors = require("discourse-graphs.lib.errors")
local frontmatterUtils = require("discourse-graphs.host.frontmatter")
local getDiscourseNodes = require("discourse-graphs.nodes.getDiscourseNodes")
local http = require("discourse-graphs.lib.http")
local isAcceptedSchema =
  require("discourse-graphs.schema.typeUtils").isAcceptedSchema
local lists = require("discourse-graphs.lib.lists")
local nodeInstanceId = require("discourse-graphs.nodes.nodeInstanceId")
local relationsEndpointIndex =
  require("discourse-graphs.relations.relationsEndpointIndex")
local relationsFile = require("discourse-graphs.relations.relationsFile")
local values = require("discourse-graphs.lib.values")
local workspace = require("discourse-graphs.host.workspace")

local M = {}

local DEFAULT_TIME_MS = 0
local PAGE_SIZE = 1000
local MARKDOWN_SUFFIX = ".md"

---@class DiscourseNodeData
---@field file TFile
---@field frontmatter table
---@field nodeTypeId string
---@field nodeInstanceId string
---@field created integer
---@field last_modified integer
---@field changeTypes ChangeType[]
---@field sourceDocument? string

---@param relationInstancesData RelationsFile
---@return RelationInstance[]
function M.listRelations(relationInstancesData)
  return relationsEndpointIndex.listRelations(relationInstancesData.relations)
end

---@param settings table
---@return string[]
function M.listLocalSchemaIds(settings)
  local ids = lists.listIds(settings.nodeTypes or {})
  for _, key in ipairs({ "relationTypes", "discourseRelations" }) do
    local accepted = vim.tbl_filter(isAcceptedSchema, settings[key] or {})
    vim.list_extend(ids, lists.listIds(accepted))
  end
  return ids
end

---@param client DGSupabaseClient
---@param tableName string
---@param query table
---@return DgError?
---@return table[]?
function M.selectAllPages(client, tableName, query)
  local params = { table = tableName, query = query, limit = PAGE_SIZE }
  return async.call(http.getAllPages, client, params)
end

---@param supabaseClient DGSupabaseClient
---@param tableName string
---@param filters table
---@return number
function M.getLastSyncTime(supabaseClient, tableName, filters)
  local query = vim.tbl_extend("force", {
    select = "last_modified",
    order = "last_modified.desc",
    limit = "1",
  }, filters)
  local err, data = async.call(http.select, supabaseClient, tableName, query)
  if err then
    console.error("Could not get the last sync time:", err)
  end
  local lastModified = data and data[1] and data[1].last_modified
  if not lastModified then
    return DEFAULT_TIME_MS
  end
  return date.toEpochMs(lastModified) or DEFAULT_TIME_MS
end

---@param plugin DiscourseGraphPlugin
---@param includeImported? boolean
---@return table[]
function M.collectDiscourseNodes(plugin, includeImported)
  local nodes, err = getDiscourseNodes.collectDiscourseNodesFromWorkspace(
    plugin,
    includeImported
  )
  if not nodes then
    error(err, 0)
  end
  return nodes
end

---@param plugin DiscourseGraphPlugin
---@return RelationsFile
function M.loadRelations(plugin)
  local relations, err = relationsFile.loadRelations(plugin)
  errors.raiseIf(err)
  return relations
end

---@param plugin DiscourseGraphPlugin
---@param filePaths string[]
---@return table[]
function M.collectDiscourseNodesFromPaths(plugin, filePaths)
  local dgNodes = {}
  for _, filePath in ipairs(filePaths) do
    local file = workspace.getFileByPath(plugin, filePath)
    local isMarkdown = file ~= nil and vim.endswith(file.path, MARKDOWN_SUFFIX)
    local frontmatter = isMarkdown and frontmatterUtils.getFrontmatter(file)
      or {}
    local isLocalNode = values.isTruthy(frontmatter.nodeTypeId)
      and not values.isTruthy(frontmatter.importedFromRid)
    if isLocalNode then
      local id, err =
        nodeInstanceId.ensureNodeInstanceId(plugin, file, frontmatter)
      if not id then
        error(err, 0)
      end
      table.insert(dgNodes, {
        file = file,
        frontmatter = frontmatter,
        nodeTypeId = frontmatter.nodeTypeId,
        nodeInstanceId = id,
      })
    end
  end
  return dgNodes
end

return M
