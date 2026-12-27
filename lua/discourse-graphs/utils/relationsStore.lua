local async = require("discourse-graphs.utils.async")
local console = require("discourse-graphs.utils.console")
local date = require("discourse-graphs.utils.date")
local discourseLinkFrontmatter =
  require("discourse-graphs.utils.discourseLinkFrontmatter")
local errors = require("discourse-graphs.utils.errors")
local json = require("discourse-graphs.utils.json")
local nodeInstanceIdUtils = require("discourse-graphs.utils.nodeInstanceId")
local listRelations =
  require("discourse-graphs.utils.relationsEndpointIndex").listRelations
local rid = require("discourse-graphs.utils.rid")
local types = require("discourse-graphs.types")
local uuidv7 = require("discourse-graphs.utils.generateUid").uuidv7
local values = require("discourse-graphs.utils.values")
local workspace = require("discourse-graphs.utils.workspace")

local M = {}

local MALFORMED_RELATIONS_MESSAGE = ".discourse-graphs/relations.json is not a "
  .. "valid relations file. Fix it, for example a merge conflict, and try again"

local RELATIONS_FILE_VERSION = 1
local JSON_INDENT = 2
local NODE_RID_SUBTYPE = "note"
local NODE_INSTANCE_ID_CHARACTERS = "^[-.+%w_]+$"

local getFileFrontmatter = discourseLinkFrontmatter.getFileFrontmatter

---@class RelationsFile
---@field version integer
---@field lastModified integer
---@field relations table<string, RelationInstance>

---@class AddRelationParams
---@field type string
---@field source string
---@field destination string
---@field authorId? integer
---@field importedFromRid? string
---@field publishedToGroupId? string[]
---@field tentative? boolean

---@class AddRelationResult
---@field id string
---@field alreadyExisted boolean

---@class RelationsQueryEngine
---@field getImportedNodePages fun(self: RelationsQueryEngine): TFile[]
---@field getFilesWithNodeInstanceId fun(self: RelationsQueryEngine): TFile[]
---@field getFilesWithNodeTypeId fun(self: RelationsQueryEngine, opts?: { excludeImported?: boolean }): TFile[]
---@field getFileByImportedFromRid fun(self: RelationsQueryEngine, importedFromRid: string): TFile?
---@field getFileByEndpoint fun(self: RelationsQueryEngine, endpointId: string): TFile?

local defaultRelationsFile = function()
  return json.object({
    version = RELATIONS_FILE_VERSION,
    lastModified = 0,
    relations = json.object({}),
  }, types.RELATIONS_FILE_KEYS)
end

local isTable = function(value)
  return type(value) == "table"
end

---@param plugin DiscourseGraphPlugin
---@return RelationsFile
---@return DgError?
function M.loadRelations(plugin)
  local path = workspace.getRelationsFilePath(plugin.workspacePath)
  if not workspace.exists(path) then
    return defaultRelationsFile(), nil
  end
  local data = workspace.readJson(path)
  local isValid = type(data) == "table"
    and type(data.version) == "number"
    and type(data.lastModified) == "number"
    and isTable(data.relations)
  if not isValid then
    return defaultRelationsFile(),
      errors.new("malformedJson", MALFORMED_RELATIONS_MESSAGE)
  end
  return json.object({
    version = data.version,
    lastModified = data.lastModified,
    relations = data.relations,
  }, types.RELATIONS_FILE_KEYS)
end

local copyKeys = function(target, source)
  for index, value in ipairs(source) do
    target[tostring(index - 1)] = value
  end
  for _, key in ipairs(json.keys(source)) do
    target[key] = source[key]
  end
  return target
end

local invalidateRelationsIndex = function(plugin)
  require("discourse-graphs.utils.relationsIndex").invalidate(plugin)
end

---@param plugin DiscourseGraphPlugin
---@param data RelationsFile
---@return boolean?
---@return DgError?
function M.saveRelations(plugin, data)
  local _, loadError = M.loadRelations(plugin)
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
  invalidateRelationsIndex(plugin)
  return true, nil
end

local startPublish = function(plugin, instance, callback)
  local isDone = false
  local finish = function(err, published)
    if not isDone then
      isDone = true
      callback(err, published)
    end
  end
  local publishNode = require("discourse-graphs.utils.publishNode")
  local ok, err =
    pcall(publishNode.publishNewRelation, plugin, instance, finish)
  if ok then
    return
  end
  if isDone then
    error(err, 0)
  end
  finish(err, nil)
end

local publishAndSave = function(plugin, instance)
  local publishError, published = async.call(startPublish, plugin, instance)
  if publishError then
    error(publishError, 0)
  end
  if not published then
    return
  end
  local isSaved, saveError = M.updateRelation(
    plugin,
    instance.id,
    { publishedToGroupId = instance.publishedToGroupId }
  )
  if not isSaved then
    error(saveError, 0)
  end
end

local ignoreResult = function() end

---@param plugin DiscourseGraphPlugin
---@param params AddRelationParams
---@param callback? fun(err?: DgError, id?: string)
---@return string?
---@return DgError?
function M.addRelationNoCheck(plugin, params, callback)
  local finish = callback or ignoreResult
  local now = date.now()
  local id = uuidv7()
  local instance = json.object({
    id = id,
    type = params.type,
    source = params.source,
    destination = params.destination,
    created = now,
    authorId = params.authorId,
    importedFromRid = params.importedFromRid,
    publishedToGroupId = params.publishedToGroupId,
    tentative = params.tentative,
  }, types.RELATION_INSTANCE_KEYS)
  local data = M.loadRelations(plugin)
  data.relations[id] = instance
  local isSaved, saveError = M.saveRelations(plugin, data)
  if not isSaved then
    finish(saveError, nil)
    return nil, saveError
  end

  if plugin.settings.syncModeEnabled ~= true then
    finish(nil, id)
    return id, nil
  end

  async.run(function()
    publishAndSave(plugin, instance)
  end, function(publishError)
    if publishError then
      console.error("Could not publish the relation:", publishError)
    end
    finish(nil, id)
  end)
  return id, nil
end

---@param plugin DiscourseGraphPlugin
---@param params AddRelationParams
---@param callback? fun(err?: DgError, result?: AddRelationResult)
---@return AddRelationResult?
---@return DgError?
function M.addRelation(plugin, params, callback)
  local finish = callback or ignoreResult
  local existingId = M.relationExistsBetweenNodes({
    plugin = plugin,
    sourceNodeInstanceId = params.source,
    destNodeInstanceId = params.destination,
    relationTypeId = params.type,
  })
  if existingId then
    local existing = { id = existingId, alreadyExisted = true }
    finish(nil, existing)
    return existing, nil
  end
  local id, addError = M.addRelationNoCheck(plugin, params, function(err, newId)
    finish(err, newId and { id = newId, alreadyExisted = false })
  end)
  if not id then
    return nil, addError
  end
  return { id = id, alreadyExisted = false }, nil
end

---@param plugin DiscourseGraphPlugin
---@param relationInstanceId string
---@return boolean?
---@return DgError?
function M.removeRelationById(plugin, relationInstanceId)
  local data, loadError = M.loadRelations(plugin)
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
  local data, loadError = M.loadRelations(plugin)
  if loadError then
    return nil, loadError
  end
  if not values.isTruthy(data.relations[id]) then
    return true, nil
  end
  local updated = copyKeys(json.object({}), data.relations[id])
  data.relations[id] = copyKeys(updated, patch)
  return M.saveRelations(plugin, data)
end

---@param plugin DiscourseGraphPlugin
---@param nodeInstanceId string
---@param data? RelationsFile
---@return RelationInstance[]
function M.getRelationsForNodeInstanceId(plugin, nodeInstanceId, data)
  local relationsFile = data or M.loadRelations(plugin)
  return vim.tbl_filter(function(relation)
    return relation.source == nodeInstanceId
      or relation.destination == nodeInstanceId
  end, listRelations(relationsFile.relations))
end

---@param plugin DiscourseGraphPlugin
---@param file TFile
---@return RelationInstance[]
function M.getRelationsForFile(plugin, file)
  local frontmatter = getFileFrontmatter(plugin, file)
  local nodeInstanceId = frontmatter and frontmatter.nodeInstanceId
  local importedFromRid = frontmatter and frontmatter.importedFromRid

  local relationsFile = M.loadRelations(plugin)
  local all = listRelations(relationsFile.relations)

  local ids = {}
  if values.isTruthy(nodeInstanceId) then
    ids[nodeInstanceId] = true
  end
  if values.isTruthy(importedFromRid) then
    ids[importedFromRid] = true
  end
  if next(ids) == nil then
    return {}
  end

  return vim.tbl_filter(function(relation)
    return ids[relation.source] or ids[relation.destination] or false
  end, all)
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
  return require("discourse-graphs.services.QueryEngine").new(plugin)
end

local getLocalSpaceUri = function(plugin)
  if not values.isTruthy(plugin.settings.spaceLocalId) then
    return nil
  end
  local supabaseContext = require("discourse-graphs.utils.supabaseContext")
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
  local QueryEngine = require("discourse-graphs.services.QueryEngine")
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

  local spaceFromRid = require("discourse-graphs.utils.spaceFromRid")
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

---@param data RelationsFile
---@param source string
---@param destination string
---@param type string
---@return RelationInstance?
function M.findRelationBySourceDestinationType(data, source, destination, type)
  for _, relation in ipairs(listRelations(data.relations)) do
    local isMatch = relation.source == source
      and relation.destination == destination
      and relation.type == type
    if isMatch then
      return relation
    end
  end
  return nil
end

---@param params { plugin: DiscourseGraphPlugin, sourceNodeInstanceId: string, destNodeInstanceId: string, relationTypeId: string }
---@return string?
function M.relationExistsBetweenNodes(params)
  local data = M.loadRelations(params.plugin)
  local forward = M.findRelationBySourceDestinationType(
    data,
    params.sourceNodeInstanceId,
    params.destNodeInstanceId,
    params.relationTypeId
  )
  if forward then
    return forward.id
  end
  local reverse = M.findRelationBySourceDestinationType(
    data,
    params.destNodeInstanceId,
    params.sourceNodeInstanceId,
    params.relationTypeId
  )
  return reverse and reverse.id or nil
end

---@param plugin DiscourseGraphPlugin
---@param source string
---@param destination string
---@param type string
---@return integer?
---@return DgError?
function M.removeRelationBySourceDestinationType(
  plugin,
  source,
  destination,
  type
)
  local data, loadError = M.loadRelations(plugin)
  if loadError then
    return nil, loadError
  end
  local removed = 0
  for _, id in ipairs(json.keys(data.relations)) do
    local relation = data.relations[id]
    local isMatch = isTable(relation)
      and relation.source == source
      and relation.destination == destination
      and relation.type == type
    if isMatch then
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
