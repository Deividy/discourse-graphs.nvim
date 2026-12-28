local addRelation = require("discourse-graphs.relations.addRelation")
local assetStore = require("discourse-graphs.canvas.document.assetStore")
local console = require("discourse-graphs.lib.console")
local notice = require("discourse-graphs.lib.notice").notice
local relationsStore = require("discourse-graphs.relations.relationsStore")
local showToast =
  require("discourse-graphs.canvas.overlays.toastUtils").showToast

local M = {}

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

  addRelation.addRelationToRelationsJson({
    plugin = plugin,
    sourceFile = sourceFile,
    targetFile = targetFile,
    relationTypeId = params.relationTypeId,
  }, function(addError, result)
    if addError or not result then
      console.error("Failed to save relation", addError)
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

---@param plugin DiscourseGraphPlugin
---@param persisted PersistedRelation
function M.undoPersistedRelation(plugin, persisted)
  if persisted.alreadyExisted then
    return
  end
  local _, removeError =
    relationsStore.removeRelationById(plugin, persisted.relationInstanceId)
  if removeError then
    console.error("Could not remove the relation", removeError)
  end
end

---@param label string
---@param persisted PersistedRelation
function M.showRelationCreated(label, persisted)
  if persisted.alreadyExisted then
    return
  end
  showToast({
    severity = "success",
    title = "Relation Created",
    description = string.format(
      "Added %s relation between %s and %s",
      label,
      persisted.sourceFile.basename,
      persisted.targetFile.basename
    ),
  })
end

return M
