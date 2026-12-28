local async = require("discourse-graphs.lib.async")
local console = require("discourse-graphs.lib.console")
local date = require("discourse-graphs.lib.date")
local errors = require("discourse-graphs.lib.errors")
local json = require("discourse-graphs.lib.json")
local publishNewRelation = require("discourse-graphs.sync.publishNewRelation")
local relationsFile = require("discourse-graphs.relations.relationsFile")
local relationsStore = require("discourse-graphs.relations.relationsStore")
local types = require("discourse-graphs.types")
local uuidv7 = require("discourse-graphs.lib.generateUid").uuidv7

local M = {}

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

local startPublish = function(plugin, instance, callback)
  local isDone = false
  local finish = function(err, published)
    if not isDone then
      isDone = true
      callback(err, published)
    end
  end
  local ok, err =
    pcall(publishNewRelation.publishNewRelation, plugin, instance, finish)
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
  errors.raiseIf(publishError)
  if not published then
    return
  end
  local isSaved, saveError = relationsStore.updateRelation(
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
  local data = relationsFile.loadRelations(plugin)
  data.relations[id] = instance
  local isSaved, saveError = relationsStore.saveRelations(plugin, data)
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
  local existingId = relationsStore.relationExistsBetweenNodes({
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

return M
