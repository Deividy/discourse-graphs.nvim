local async = require("discourse-graphs.lib.async")
local console = require("discourse-graphs.lib.console")
local errors = require("discourse-graphs.lib.errors")
local frontmatterUtils = require("discourse-graphs.host.frontmatter")
local http = require("discourse-graphs.lib.http")
local json = require("discourse-graphs.lib.json")
local jsString = require("discourse-graphs.lib.jsString")
local lists = require("discourse-graphs.lib.lists")
local notice = require("discourse-graphs.lib.notice").notice
local QueryEngine = require("discourse-graphs.search.QueryEngine")
local relationsFile = require("discourse-graphs.relations.relationsFile")
local relationsStore = require("discourse-graphs.relations.relationsStore")
local remoteInfo = require("discourse-graphs.import.remoteInfo")
local rid = require("discourse-graphs.sync.rid")
local storeNewRelation = require("discourse-graphs.relations.storeNewRelation")
local supabaseContext = require("discourse-graphs.sync.supabaseContext")
local typeUtils = require("discourse-graphs.schema.typeUtils")

local M = {}

---@class SourceDocumentsParams
---@field plugin DiscourseGraphPlugin
---@field client DGSupabaseClient
---@field localSpaceId integer
---@field spaceUri string
---@field nodeImportInfoByInstance table<string, NodeInstanceImportInfo>
---@field importedFiles table<string, TFile>
---@field importNodes fun(params: table)

local findLocalFileByNodeInstanceId = function(queryEngine, nodeInstanceId)
  return lists.find(
    queryEngine:getFilesWithNodeTypeId({ excludeImported = true }),
    function(file)
      return frontmatterUtils.getProperties(file).nodeInstanceId
        == nodeInstanceId
    end
  )
end

local resolveSourceFiles = function(params, sources)
  local plugin, client, importedFiles =
    params.plugin, params.client, params.importedFiles
  local spaceIds = {}
  for _, source in ipairs(sources) do
    table.insert(spaceIds, source.space_id)
  end
  local _, sourceSpaceInfo = async.call(
    remoteInfo.getSpaceInfoFromIds,
    client,
    lists.toUniqueList(spaceIds)
  )
  local queryEngine = QueryEngine.new(plugin)

  local pendingSources = {}
  local sourceRids = {}
  for _, source in ipairs(sources) do
    local sourceSpaceUri = source.id ~= nil
      and source.space_id ~= nil
      and source.source_local_id ~= nil
      and (sourceSpaceInfo[source.space_id] or {}).url
    if sourceSpaceUri then
      local sourceRid = rid.spaceUriAndLocalIdToRid(
        sourceSpaceUri,
        source.source_local_id,
        "note"
      )
      sourceRids[source.id] = sourceRid
      local isLocal = source.space_id == params.localSpaceId
      local file = importedFiles[sourceRid]
        or (isLocal and findLocalFileByNodeInstanceId(
          queryEngine,
          source.source_local_id
        ))
        or (not isLocal and queryEngine:getFileByImportedFromRid(sourceRid))
        or nil
      importedFiles[sourceRid] = file
      if not file then
        table.insert(pendingSources, {
          nodeInstanceId = source.source_local_id,
          spaceId = source.space_id,
          title = "",
          spaceName = "",
          groupId = "",
        })
      end
    end
  end
  if #pendingSources > 0 then
    params.importNodes({
      plugin = plugin,
      selectedNodes = pendingSources,
      importedFiles = importedFiles,
    })
  end

  local sourceFiles = {}
  for id, sourceRid in pairs(sourceRids) do
    sourceFiles[id] = importedFiles[sourceRid]
  end
  return sourceFiles, queryEngine
end

local makeLegacyEndpointLister = function(params, queryEngine)
  local localSpaceUri = supabaseContext.getLocalSpaceUri(params.plugin)
  local indexedFiles = queryEngine:getFilesWithNodeInstanceId()

  return function(file, nodeInstanceId)
    local hasOtherIndexedFile = lists.find(indexedFiles, function(candidate)
      return candidate.path ~= file.path
        and frontmatterUtils.getProperties(candidate).nodeInstanceId
          == nodeInstanceId
    end)
    local hasOtherImportedFile = false
    for importedRid, candidate in pairs(params.importedFiles) do
      local sourceLocalId =
        rid.ridToSpaceUriAndLocalId(importedRid).sourceLocalId
      hasOtherImportedFile = hasOtherImportedFile
        or (candidate.path ~= file.path and sourceLocalId == nodeInstanceId)
    end
    if hasOtherIndexedFile or hasOtherImportedFile then
      return {}
    end
    return {
      nodeInstanceId,
      rid.spaceUriAndLocalIdToRid(localSpaceUri, nodeInstanceId, "note"),
    }
  end
end

local findSourceTriple = function(plugin, currentNodeTypeId, sourceNodeTypeId)
  local settings = plugin.settings
  return lists.find(settings.discourseRelations, function(relation)
    return typeUtils.isAcceptedSchema(relation)
      and relation.sourceId == currentNodeTypeId
      and relation.destinationId == sourceNodeTypeId
      and lists.find(settings.relationTypes, function(relationType)
          return relationType.id == relation.relationshipTypeId
            and typeUtils.isAcceptedSchema(relationType)
        end)
        ~= nil
  end)
end

local addSourceRelation = function(params, node, sourceFile, listLegacy)
  local plugin = params.plugin
  local current = frontmatterUtils.parseFile(node.file)
  local source = frontmatterUtils.parseFile(sourceFile)
  local sourceNodeType =
    lists.findById(plugin.settings.nodeTypes, source.nodeTypeId)
  local isSource = sourceNodeType
    and jsString.toLowerCase(sourceNodeType.name) == "source"
  if not isSource then
    return
  end
  local triple = findSourceTriple(plugin, current.nodeTypeId, source.nodeTypeId)
  if not triple or type(source.nodeInstanceId) ~= "string" then
    return
  end

  local currentEndpoint =
    rid.spaceUriAndLocalIdToRid(params.spaceUri, node.nodeId, "note")
  local sourceEndpoint = type(source.importedFromRid) == "string"
      and source.importedFromRid
    or source.nodeInstanceId
  local currentEndpoints = { currentEndpoint }
  vim.list_extend(currentEndpoints, listLegacy(node.file, node.nodeId))
  local sourceEndpoints = { sourceEndpoint }
  vim.list_extend(
    sourceEndpoints,
    listLegacy(sourceFile, source.nodeInstanceId)
  )

  local relations = relationsFile.loadRelations(plugin)
  for _, from in ipairs(currentEndpoints) do
    for _, to in ipairs(sourceEndpoints) do
      local existing = relationsStore.findRelationBySourceDestinationType(
        relations,
        { source = from, destination = to, type = triple.relationshipTypeId }
      )
      if existing then
        return
      end
    end
  end
  local addError = async.call(storeNewRelation.addRelationNoCheck, plugin, {
    type = triple.relationshipTypeId,
    source = currentEndpoint,
    destination = sourceEndpoint,
  })
  errors.raiseIf(addError)
end

---@param params SourceDocumentsParams
function M.importSourceDocumentRelations(params)
  local nodesWithSource = {}
  local sourceDocumentIds = {}
  for _, nodeId in ipairs(json.keys(params.nodeImportInfoByInstance)) do
    local info = params.nodeImportInfoByInstance[nodeId]
    local file = params.importedFiles[rid.spaceUriAndLocalIdToRid(
      params.spaceUri,
      nodeId,
      "note"
    )]
    if file and info.sourceDocumentId ~= nil then
      table.insert(nodesWithSource, {
        file = file,
        nodeId = nodeId,
        sourceDocumentId = info.sourceDocumentId,
      })
      table.insert(sourceDocumentIds, info.sourceDocumentId)
    end
  end
  if #nodesWithSource == 0 then
    return
  end

  local err, sources = async.call(http.select, params.client, "my_concepts", {
    select = "id, source_local_id, space_id",
    is_schema = "eq.false",
    is_relation = "eq.false",
    id = http.inList(lists.toUniqueList(sourceDocumentIds)),
  })
  errors.raiseIf(err)

  local sourceFiles, queryEngine = resolveSourceFiles(params, sources or {})
  local listLegacy = makeLegacyEndpointLister(params, queryEngine)
  for _, node in ipairs(nodesWithSource) do
    local sourceFile = sourceFiles[node.sourceDocumentId]
    if sourceFile then
      addSourceRelation(params, node, sourceFile, listLegacy)
    else
      local warning = string.format(
        "Imported %s, but its Source is unavailable."
          .. " No source relation was created.",
        node.file.basename
      )
      console.warn(warning)
      notice(warning)
    end
  end
end

return M
