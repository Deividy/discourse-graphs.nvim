local lists = require("discourse-graphs.lib.lists")
local notice = require("discourse-graphs.lib.notice").notice
local relationsStore = require("discourse-graphs.relations.relationsStore")
local storeNewRelation = require("discourse-graphs.relations.storeNewRelation")

local M = {}

local NOTICE_MS = 3000

local ignoreResult = function() end

---@class RelationParams
---@field relationshipId? string
---@field relationshipTargetFile? TFile

---@class AddedRelation
---@field alreadyExisted boolean
---@field relationInstanceId? string

---@param params { plugin: DiscourseGraphPlugin, sourceFile: TFile, targetFile: TFile, relationTypeId: string }
---@param callback? fun(err?: DgError, result?: AddedRelation)
---@return AddedRelation?
---@return DgError?
function M.addRelationToRelationsJson(params, callback)
  local finish = callback or ignoreResult
  local plugin = params.plugin
  local sourceFile, targetFile = params.sourceFile, params.targetFile
  local sourceId = relationsStore.getNodeInstanceIdForFile(plugin, sourceFile)
  local destId = relationsStore.getNodeInstanceIdForFile(plugin, targetFile)

  if not sourceId or not destId then
    local missing = {}
    if not sourceId then
      table.insert(missing, string.format("source (%s)", sourceFile.basename))
    end
    if not destId then
      table.insert(missing, string.format("target (%s)", targetFile.basename))
    end
    notice(
      string.format(
        "Could not create relation: %s could not be resolved as discourse nodes.",
        table.concat(missing, " and ")
      ),
      NOTICE_MS
    )
    local unresolved = { alreadyExisted = false }
    finish(nil, unresolved)
    return unresolved, nil
  end

  local toAddedRelation = function(relation)
    return relation
      and {
        alreadyExisted = relation.alreadyExisted,
        relationInstanceId = relation.id,
      }
  end
  local result, addError = storeNewRelation.addRelation(plugin, {
    type = params.relationTypeId,
    source = sourceId,
    destination = destId,
  }, function(err, relation)
    finish(err, toAddedRelation(relation))
  end)
  return toAddedRelation(result), addError
end

local findRequestedRelation = function(plugin, file, params)
  local relationshipId = params.relationshipId
  local relationshipTargetFile = params.relationshipTargetFile
  if not relationshipId or relationshipId == "" then
    return nil
  end
  if not relationshipTargetFile or relationshipTargetFile.path == file.path then
    return nil
  end

  local relation =
    lists.findById(plugin.settings.discourseRelations, relationshipId)
  if not relation then
    return nil
  end
  local typeA = relationsStore.getNodeTypeIdForFile(plugin, file)
  local typeB =
    relationsStore.getNodeTypeIdForFile(plugin, relationshipTargetFile)
  if not typeA or not typeB then
    return nil
  end

  local request = {
    plugin = plugin,
    sourceFile = file,
    targetFile = relationshipTargetFile,
    relationTypeId = relation.relationshipTypeId,
  }
  if relation.sourceId == typeA and relation.destinationId == typeB then
    return request
  end
  if relation.sourceId == typeB and relation.destinationId == typeA then
    request.sourceFile = relationshipTargetFile
    request.targetFile = file
    return request
  end
  return relation.sourceId == relation.destinationId and request or nil
end

---@param plugin DiscourseGraphPlugin
---@param createdOrSelectedFile TFile
---@param params RelationParams
---@param callback? fun(err?: DgError)
function M.addRelationIfRequested(
  plugin,
  createdOrSelectedFile,
  params,
  callback
)
  local request = findRequestedRelation(plugin, createdOrSelectedFile, params)
  if not request then
    if callback then
      callback(nil)
    end
    return
  end
  local _, addError = M.addRelationToRelationsJson(request, callback)
  if addError and not callback then
    error(addError, 0)
  end
end

return M
