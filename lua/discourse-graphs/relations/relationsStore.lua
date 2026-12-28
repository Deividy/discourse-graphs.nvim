local date = require("discourse-graphs.lib.date")
local discourseLinkFrontmatter =
  require("discourse-graphs.relations.discourseLinkFrontmatter")
local json = require("discourse-graphs.lib.json")
local listRelations =
  require("discourse-graphs.relations.relationsEndpointIndex").listRelations
local lists = require("discourse-graphs.lib.lists")
local nodeInstanceIdUtils = require("discourse-graphs.nodes.nodeInstanceId")
local QueryEngine = require("discourse-graphs.search.QueryEngine")
local relationsFile = require("discourse-graphs.relations.relationsFile")
local relationsIndex = require("discourse-graphs.relations.relationsIndex")
local rid = require("discourse-graphs.sync.rid")
local spaceFromRid = require("discourse-graphs.sync.spaceFromRid")
local supabaseContext = require("discourse-graphs.sync.supabaseContext")
local types = require("discourse-graphs.types")
local values = require("discourse-graphs.lib.values")
local workspace = require("discourse-graphs.host.workspace")

local M = {}

local JSON_INDENT = 2
local NODE_RID_SUBTYPE = "note"
local NODE_INSTANCE_ID_CHARACTERS = "^[-.+%w_]+$"

---@class RelationsQueryEngine
---@field getImportedNodePages fun(self: RelationsQueryEngine): TFile[]
---@field getFilesWithNodeInstanceId fun(self: RelationsQueryEngine): TFile[]
---@field getFilesWithNodeTypeId fun(self: RelationsQueryEngine, opts?: { excludeImported?: boolean }): TFile[]
---@field getFileByImportedFromRid fun(self: RelationsQueryEngine, importedFromRid: string): TFile?
---@field getFileByEndpoint fun(self: RelationsQueryEngine, endpointId: string): TFile?

local getFileFrontmatter = discourseLinkFrontmatter.getFileFrontmatter

local copyKeys = function(target, source)
  for _, key in ipairs(json.keys(source)) do
    target[key] = source[key]
  end
  return target
end

---@param plugin DiscourseGraphPlugin
---@param data RelationsFile
---@return boolean?
---@return DgError?
function M.saveRelations(plugin, data)
  local _, loadError = relationsFile.loadRelations(plugin)
  if loadError then
    return nil, loadError
  end
  local toWrite = copyKeys(json.object({}, types.RELATIONS_FILE_KEYS), data)
  toWrite.lastModified = date.now()
  local content = json.encode(toWrite, JSON_INDENT)
  local path = workspace.getRelationsFilePath(plugin.workspacePath)
  vim.fn.mkdir(vim.fs.dirname(path), "p")
  local isWritten, writeError = workspace.modify(path, content)
  if not isWritten then
    return nil, writeError
  end
  relationsIndex.invalidate(plugin)
  return true, nil
end

---@param plugin DiscourseGraphPlugin
---@param relationInstanceId string
---@return boolean?
---@return DgError?
function M.removeRelationById(plugin, relationInstanceId)
  local data, loadError = relationsFile.loadRelations(plugin)
  if loadError then
    return nil, loadError
  end
  if data.relations[relationInstanceId] == nil then
    return false, nil
  end
  data.relations[relationInstanceId] = nil
  return M.saveRelations(plugin, data)
end

---@param plugin DiscourseGraphPlugin
---@param id string
---@param patch table
---@return boolean?
---@return DgError?
function M.updateRelation(plugin, id, patch)
  local data, loadError = relationsFile.loadRelations(plugin)
  if loadError then
    return nil, loadError
  end
  if not values.isTruthy(data.relations[id]) then
    return true, nil
  end
  copyKeys(data.relations[id], patch)
  return M.saveRelations(plugin, data)
end

---@param plugin DiscourseGraphPlugin
---@param nodeInstanceId string
---@param data? RelationsFile
---@return RelationInstance[]
function M.getRelationsForNodeInstanceId(plugin, nodeInstanceId, data)
  local relations = (data or relationsFile.loadRelations(plugin)).relations
  return vim.tbl_filter(function(relation)
    return relation.source == nodeInstanceId
      or relation.destination == nodeInstanceId
  end, listRelations(relations))
end

---@param plugin DiscourseGraphPlugin
---@param file TFile
---@return RelationInstance[]
function M.getRelationsForFile(plugin, file)
  local frontmatter = getFileFrontmatter(plugin, file)
  local endpointIds = lists.toSet(
    discourseLinkFrontmatter.getEndpointIdsFromFrontmatter(frontmatter)
  )
  return vim.tbl_filter(function(relation)
    return endpointIds[relation.source]
      or endpointIds[relation.destination]
      or false
  end, listRelations(relationsFile.loadRelations(plugin).relations))
end

---@param plugin DiscourseGraphPlugin
---@param file TFile
---@return string?
---@return DgError?
function M.getNodeInstanceIdForFile(plugin, file)
  local frontmatter = getFileFrontmatter(plugin, file)
  if not frontmatter or not values.isTruthy(frontmatter.nodeTypeId) then
    return nil, nil
  end
  return nodeInstanceIdUtils.ensureNodeInstanceId(plugin, file, frontmatter)
end

---@param plugin DiscourseGraphPlugin
---@param file TFile
---@return string?
function M.getNodeTypeIdForFile(plugin, file)
  local frontmatter = getFileFrontmatter(plugin, file)
  local nodeTypeId = frontmatter and frontmatter.nodeTypeId
  return type(nodeTypeId) == "string" and nodeTypeId or nil
end

---@param plugin DiscourseGraphPlugin
---@return RelationsQueryEngine
function M.getQueryEngine(plugin)
  return QueryEngine.new(plugin)
end

local getLocalSpaceUri = function(plugin)
  if not values.isTruthy(plugin.settings.spaceLocalId) then
    return nil
  end
  return (supabaseContext.getLocalSpaceUri(plugin))
end

---@param plugin DiscourseGraphPlugin
---@param importedFromRid string
---@return TFile?
function M.getFileForImportedFromRid(plugin, importedFromRid)
  local queryEngine = M.getQueryEngine(plugin)
  return queryEngine:getFileByImportedFromRid(importedFromRid)
end

---@param id string
---@return boolean
function M.looksLikeRid(id)
  local hasSlash = id:find("/", 1, true) ~= nil
  return id:find("orn:", 1, true) ~= nil
    or (hasSlash and not id:match(NODE_INSTANCE_ID_CHARACTERS))
end

---@param plugin DiscourseGraphPlugin
---@param endpointId string
---@param endpointToFileMap? table<string, TFile>
---@return TFile?
function M.resolveEndpointToFile(plugin, endpointId, endpointToFileMap)
  local cached = endpointToFileMap and endpointToFileMap[endpointId]
  if cached then
    return cached
  end

  if M.looksLikeRid(endpointId) then
    local byImported = M.getFileForImportedFromRid(plugin, endpointId)
    if byImported then
      return byImported
    end
    local parsed = rid.ridToSpaceUriAndLocalId(endpointId)
    if parsed.spaceUri == getLocalSpaceUri(plugin) then
      return M.resolveEndpointToFile(
        plugin,
        parsed.sourceLocalId,
        endpointToFileMap
      )
    end
    return nil
  end

  local queryEngine = M.getQueryEngine(plugin)
  return queryEngine:getFileByEndpoint(endpointId)
end

---@param plugin DiscourseGraphPlugin
---@param nodeInstanceIdOrRid string
---@return TFile?
function M.getFileForNodeInstanceId(plugin, nodeInstanceIdOrRid)
  return M.resolveEndpointToFile(plugin, nodeInstanceIdOrRid)
end

local toLocalRid = function(localSpaceUri, nodeInstanceId)
  return rid.spaceUriAndLocalIdToRid(
    localSpaceUri,
    nodeInstanceId,
    NODE_RID_SUBTYPE
  )
end

local listLocalNodes = function(plugin, queryEngine)
  local nodes = {}
  for _, file in ipairs(queryEngine:getFilesWithNodeTypeId()) do
    local frontmatter = getFileFrontmatter(plugin, file) or {}
    local isNode = values.isTruthy(frontmatter.nodeInstanceId)
      and values.isTruthy(frontmatter.nodeTypeId)
    if isNode then
      table.insert(
        nodes,
        { file = file, nodeInstanceId = frontmatter.nodeInstanceId }
      )
    end
  end
  return nodes
end

---@param plugin DiscourseGraphPlugin
---@param localSpaceId integer
---@return table<string, string>
function M.getLocalNodeKeyToEndpointId(plugin, localSpaceId)
  local map = {}
  local localSpaceUri = getLocalSpaceUri(plugin)
  if not localSpaceUri then
    return map
  end
  local queryEngine = M.getQueryEngine(plugin)

  for _, node in ipairs(listLocalNodes(plugin, queryEngine)) do
    local key = string.format("%s:%s", localSpaceId, node.nodeInstanceId)
    map[key] = toLocalRid(localSpaceUri, node.nodeInstanceId)
  end
  return map
end

---@param params { queryEngine?: RelationsQueryEngine, plugin: DiscourseGraphPlugin, client: unknown }
---@param callback fun(err?: DgError, result?: { nodeKeys: table<string, boolean>, keyToRid: table<string, string> })
function M.getImportedNodesInfo(params, callback)
  local raw = QueryEngine.getImportedNodesRaw({
    queryEngine = params.queryEngine,
    plugin = params.plugin,
  })
  if #raw == 0 then
    callback(nil, { nodeKeys = {}, keyToRid = {} })
    return
  end

  local spaceUris = {}
  local isListed = {}
  for _, entry in ipairs(raw) do
    local spaceUri = rid.ridToSpaceUriAndLocalId(entry.importedFromRid).spaceUri
    if not isListed[spaceUri] then
      isListed[spaceUri] = true
      table.insert(spaceUris, spaceUri)
    end
  end

  spaceFromRid.getSpaceIdsBySpaceUris(
    params.client,
    spaceUris,
    function(err, spaceIdsByUri)
      if err then
        callback(err, nil)
        return
      end
      local nodeKeys = {}
      local keyToRid = {}
      for _, entry in ipairs(raw) do
        local spaceUri =
          rid.ridToSpaceUriAndLocalId(entry.importedFromRid).spaceUri
        local spaceId = spaceIdsByUri[spaceUri] or -1
        if spaceId >= 0 then
          local key = string.format("%s:%s", spaceId, entry.nodeInstanceId)
          nodeKeys[key] = true
          keyToRid[key] = entry.importedFromRid
        end
      end
      callback(nil, { nodeKeys = nodeKeys, keyToRid = keyToRid })
    end
  )
end

local isSameRelation = function(relation, wanted)
  return type(relation) == "table"
    and relation.source == wanted.source
    and relation.destination == wanted.destination
    and relation.type == wanted.type
end

---@param data RelationsFile
---@param wanted { source: string, destination: string, type: string }
---@return RelationInstance?
function M.findRelationBySourceDestinationType(data, wanted)
  return lists.find(listRelations(data.relations), function(relation)
    return isSameRelation(relation, wanted)
  end)
end

---@param params { plugin: DiscourseGraphPlugin, sourceNodeInstanceId: string, destNodeInstanceId: string, relationTypeId: string }
---@return string?
function M.relationExistsBetweenNodes(params)
  local data = relationsFile.loadRelations(params.plugin)
  local source, destination =
    params.sourceNodeInstanceId, params.destNodeInstanceId
  local type = params.relationTypeId
  local relation = M.findRelationBySourceDestinationType(
    data,
    { source = source, destination = destination, type = type }
  ) or M.findRelationBySourceDestinationType(
    data,
    { source = destination, destination = source, type = type }
  )
  return relation and relation.id or nil
end

---@param plugin DiscourseGraphPlugin
---@param wanted { source: string, destination: string, type: string }
---@return integer?
---@return DgError?
function M.removeRelationBySourceDestinationType(plugin, wanted)
  local data, loadError = relationsFile.loadRelations(plugin)
  if loadError then
    return nil, loadError
  end
  local removed = 0
  for _, id in ipairs(json.keys(data.relations)) do
    if isSameRelation(data.relations[id], wanted) then
      data.relations[id] = nil
      removed = removed + 1
    end
  end
  if removed > 0 then
    local isSaved, saveError = M.saveRelations(plugin, data)
    if not isSaved then
      return nil, saveError
    end
  end
  return removed, nil
end

return M
