local assetStore =
  require("discourse-graphs.components.canvas.stores.assetStore")
local notice = require("discourse-graphs.utils.notice").notice
local relationsStore = require("discourse-graphs.utils.relationsStore")
local showToast =
  require("discourse-graphs.components.canvas.utils.toastUtils").showToast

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
  local result, addError = relationsStore.addRelation(plugin, {
    type = params.relationTypeId,
    source = sourceId,
    destination = destId,
  }, function(err, relation)
    finish(err, toAddedRelation(relation))
  end)
  return toAddedRelation(result), addError
end

---@class PersistedRelation
---@field relationInstanceId string
---@field sourceFile TFile
---@field targetFile TFile
---@field alreadyExisted boolean

---@param params { plugin: DiscourseGraphPlugin, canvasFile: TFile, startNode: table, endNode: table, relationTypeId: string }
---@param callback fun(persisted?: PersistedRelation)
function M.persistRelationBetweenNodeShapes(params, callback)
  local plugin = params.plugin
  local getFile = function(shape)
    return assetStore.resolveLinkedFileFromSrc({
      plugin = plugin,
      canvasFile = params.canvasFile,
      src = shape.props.src,
    })
  end
  local sourceFile = getFile(params.startNode)
  local targetFile = getFile(params.endNode)
  if not sourceFile or not targetFile then
    showToast({
      severity = "warning",
      title = "Failed to Save Relation",
      description = "Could not resolve files for the connected nodes",
    })
    callback(nil)
    return
  end

  M.addRelationToRelationsJson({
    plugin = plugin,
    sourceFile = sourceFile,
    targetFile = targetFile,
    relationTypeId = params.relationTypeId,
  }, function(addError, result)
    if addError or not result then
      showToast({
        severity = "error",
        title = "Failed to Save Relation",
        description = "Could not save relation to files",
      })
      callback(nil)
      return
    end
    if not result.relationInstanceId then
      callback(nil)
      return
    end
    callback({
      relationInstanceId = result.relationInstanceId,
      sourceFile = sourceFile,
      targetFile = targetFile,
      alreadyExisted = result.alreadyExisted,
    })
  end)
end

local findRelation = function(plugin, relationshipId)
  for _, relation in ipairs(plugin.settings.discourseRelations) do
    if relation.id == relationshipId then
      return relation
    end
  end
  return nil
end

local isSameFile = function(left, right)
  return left == right or left.path == right.path
end

local findRequestedRelation = function(plugin, file, params)
  local relationshipId = params.relationshipId
  local relationshipTargetFile = params.relationshipTargetFile
  if not relationshipId or relationshipId == "" then
    return nil
  end
  if not relationshipTargetFile or isSameFile(relationshipTargetFile, file) then
    return nil
  end

  local relation = findRelation(plugin, relationshipId)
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
